//
//  NinebotEncryption2.swift
//  NinebotDebug
//
//  Encryption2：首帧掩码、会话流加密（AES-ECB 计数器密钥流）与 4 字节 MAC。
//  算法与上游实现逐字节对齐：认证参数 16 字节，nonce 取前 8 字节。
//

import Foundation
import Security

enum Encryption2Error: LocalizedError {
    case invalidParameter(String)
    case notInitialized
    case sessionMissing
    case counterOutOfRange(Int)
    case invalidFrame
    case frameTooShort

    var errorDescription: String? {
        switch self {
        case .invalidParameter(let message):
            return message
        case .notInitialized:
            return "Encryption2 尚未初始化"
        case .sessionMissing:
            return "Encryption2 会话尚未建立"
        case .counterOutOfRange(let value):
            return "Encryption2 计数器越界：\(value)"
        case .invalidFrame:
            return "无效的 Ninebot 明文帧"
        case .frameTooShort:
            return "Encryption2 帧长度不足"
        }
    }
}

final class NinebotEncryption2 {

    struct DecryptedFrame {
        let counter: Int
        let valid: Bool
        let plain: [UInt8]
    }

    /// App 侧固定常数，参与首帧掩码派生。
    private static let apkConstant: [UInt8] = [
        0x97, 0xCF, 0xB8, 0x02, 0x84, 0x41, 0x43, 0xDE,
        0x56, 0x00, 0x2B, 0x3B, 0x34, 0x78, 0x0A, 0x5D
    ]

    private let fallbackPassword: [UInt8]
    private let initialMask: [UInt8]

    private var sessionKey: [UInt8]?
    private var authParameter: [UInt8]?

    /// - Parameter bluetoothName: BLE 广播名（通常是车辆 SN），用于派生初始掩码。
    init(bluetoothName: String) throws {
        let ascii = NinebotEncryption2.asciiBytes(bluetoothName)
        var first16 = [UInt8](repeating: 0, count: 16)
        for index in 0..<min(16, ascii.count) {
            first16[index] = ascii[index]
        }
        if ascii.count > 16 {
            fallbackPassword = Array(ascii.suffix(16))
        } else {
            fallbackPassword = first16
        }
        let key = try AESECB.key(fromDigest: ((first16 + NinebotEncryption2.apkConstant).sha1Digest))
        initialMask = try AESECB.encryptBlock(key: key, block: NinebotEncryption2.apkConstant)
    }

    // MARK: - 会话

    func establish(password16: [UInt8], auth16: [UInt8]) throws {
        guard password16.count == 16 else {
            throw Encryption2Error.invalidParameter("password 必须为 16 字节")
        }
        guard auth16.count == 16 else {
            throw Encryption2Error.invalidParameter("auth 必须为 16 字节")
        }
        sessionKey = try AESECB.key(fromDigest: ((password16 + auth16).sha1Digest))
        authParameter = auth16
    }

    func establishPairing(auth16: [UInt8]) throws {
        try establish(password16: fallbackPassword, auth16: auth16)
    }

    var hasSession: Bool {
        sessionKey != nil && authParameter != nil
    }

    // MARK: - 首帧

    func encryptInitial(_ plainFrame: [UInt8]) throws -> [UInt8] {
        try NinebotEncryption2.requirePlainFrame(plainFrame)
        guard plainFrame.count > 3 else { throw Encryption2Error.frameTooShort }

        var encryptedBody = [UInt8](repeating: 0, count: plainFrame.count - 3)
        var sum: UInt16 = 0
        for index in 3..<plainFrame.count {
            let value = plainFrame[index]
            encryptedBody[index - 3] = value ^ initialMask[(index - 3) & 15]
            sum = sum &+ UInt16(value)
        }
        let complemented = ~sum
        let trailer: [UInt8] = [
            0, 0,
            UInt8(complemented & 0xFF),
            UInt8((complemented >> 8) & 0xFF),
            0, 0
        ]

        return Array(plainFrame.prefix(3)) + encryptedBody + trailer
    }

    func decryptInitial(_ encryptedFrame: [UInt8]) throws -> [UInt8] {
        guard encryptedFrame.count >= 9 else { throw Encryption2Error.frameTooShort }
        var plain = Array(encryptedFrame.prefix(encryptedFrame.count - 6))
        for index in 3..<plain.count {
            plain[index] ^= initialMask[(index - 3) & 15]
        }
        return plain
    }

    // MARK: - 会话帧

    func encryptFrame(counter: Int, plainFrame: [UInt8]) throws -> [UInt8] {
        try requireSession()
        try NinebotEncryption2.requirePlainFrame(plainFrame)
        guard counter >= 1, counter <= 0xFFFF else {
            throw Encryption2Error.counterOutOfRange(counter)
        }
        let encryptedBody = try counterXor(counter: counter, body: Array(plainFrame.dropFirst(3)))
        let mac = try mac(counter: counter, plainFrame: plainFrame)
        return Array(plainFrame.prefix(3))
            + encryptedBody
            + mac
            + [UInt8((counter >> 8) & 0xFF), UInt8(counter & 0xFF)]
    }

    func decryptFrame(_ encryptedFrame: [UInt8]) throws -> DecryptedFrame {
        try requireSession()
        guard encryptedFrame.count >= 9 else { throw Encryption2Error.frameTooShort }

        let counter = (Int(encryptedFrame[encryptedFrame.count - 2]) << 8)
            | Int(encryptedFrame[encryptedFrame.count - 1])
        let body = try counterXor(
            counter: counter,
            body: Array(encryptedFrame[3..<(encryptedFrame.count - 6)])
        )
        let plain = Array(encryptedFrame.prefix(3)) + body
        let expectedMac = try mac(counter: counter, plainFrame: plain)
        let actualMac = Array(encryptedFrame[(encryptedFrame.count - 6)..<(encryptedFrame.count - 2)])
        let valid = zip(expectedMac, actualMac).allSatisfy { $0 == $1 }
        return DecryptedFrame(counter: counter, valid: valid, plain: plain)
    }

    // MARK: - 内部

    private func counterXor(counter: Int, body: [UInt8]) throws -> [UInt8] {
        let nonce = self.nonce(counter: counter)
        var result = [UInt8](repeating: 0, count: body.count)
        var blockIndex: UInt8 = 1
        var offset = 0
        while offset < body.count {
            var block = [UInt8](repeating: 0, count: 16)
            block[0] = 1
            for index in 0..<nonce.count {
                block[1 + index] = nonce[index]
            }
            block[15] = blockIndex
            let mask = try AESECB.encryptBlock(key: try requireKey(), block: block)
            let count = min(16, body.count - offset)
            for index in 0..<count {
                result[offset + index] = body[offset + index] ^ mask[index]
            }
            offset += 16
            blockIndex = blockIndex &+ 1
        }
        return result
    }

    private func mac(counter: Int, plainFrame: [UInt8]) throws -> [UInt8] {
        let nonce = self.nonce(counter: counter)
        var block = [UInt8](repeating: 0, count: 16)
        block[0] = 0x59
        for index in 0..<nonce.count {
            block[1 + index] = nonce[index]
        }
        block[15] = UInt8((plainFrame.count - 3) & 0xFF)
        let key = try requireKey()
        var state = try AESECB.encryptBlock(key: key, block: block)

        var headerBlock = [UInt8](repeating: 0, count: 16)
        for index in 0..<min(3, plainFrame.count) {
            headerBlock[index] = plainFrame[index]
        }
        state = try AESECB.encryptBlock(key: key, block: state.xor(headerBlock))

        var offset = 3
        while offset < plainFrame.count {
            let length = min(16, plainFrame.count - offset)
            var bodyBlock = [UInt8](repeating: 0, count: 16)
            for index in 0..<length {
                bodyBlock[index] = plainFrame[offset + index]
            }
            state = try AESECB.encryptBlock(key: key, block: state.xor(bodyBlock))
            offset += 16
        }

        var maskBlock = [UInt8](repeating: 0, count: 16)
        maskBlock[0] = 1
        maskBlock[15] = 0
        let mask = try AESECB.encryptBlock(key: key, block: maskBlock)
        return (0..<4).map { state[$0] ^ mask[$0] }
    }

    /// nonce：2 字节 0 + 计数器（大端）+ 认证参数前 8 字节。
    private func nonce(counter: Int) -> [UInt8] {
        var nonce = [UInt8](repeating: 0, count: 13)
        nonce[2] = UInt8((counter >> 8) & 0xFF)
        nonce[3] = UInt8(counter & 0xFF)
        if let authParameter, authParameter.count >= 8 {
            for index in 0..<8 {
                nonce[4 + index] = authParameter[index]
            }
        }
        return nonce
    }

    private func requireSession() throws {
        guard sessionKey != nil, authParameter != nil else {
            throw Encryption2Error.sessionMissing
        }
    }

    private func requireKey() throws -> [UInt8] {
        guard let sessionKey else { throw Encryption2Error.sessionMissing }
        return sessionKey
    }

    // MARK: - 工具

    static func randomBytes(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if status != errSecSuccess {
            for index in 0..<count {
                bytes[index] = UInt8.random(in: 0...255)
            }
        }
        return bytes
    }

    private static func requirePlainFrame(_ frame: [UInt8]) throws {
        guard frame.count >= 3, frame[0] == 0x5A, frame[1] == 0xA5 else {
            throw Encryption2Error.invalidFrame
        }
    }

    private static func asciiBytes(_ value: String) -> [UInt8] {
        value.unicodeScalars.map { scalar in
            scalar.value <= 0x7F ? UInt8(scalar.value) : UInt8(ascii: "?")
        }
    }
}
