//
//  Bytes.swift
//  NinebotDebug
//
//  hex / 小端读写 / IAP 校验和 / SHA-256 / MD5 / AES-ECB 单块运算。
//

import Foundation
import CryptoKit
import CommonCrypto

enum ByteError: LocalizedError {
    case invalidHex(String)
    case aesBlockFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .invalidHex(let value):
            return "无效的十六进制字符串：\(value)"
        case .aesBlockFailed(let status):
            return "AES-ECB 运算失败，status=\(status)"
        }
    }
}

extension Array where Element == UInt8 {

    // MARK: - Hex

    var hexString: String {
        map { String(format: "%02X", $0) }.joined()
    }

    var spacedHexString: String {
        map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    init?(hex: String) {
        let cleaned = hex.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "0x", with: "")
            .replacingOccurrences(of: "\n", with: "")
        guard cleaned.count % 2 == 0 else { return nil }
        var result: [UInt8] = []
        result.reserveCapacity(cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<next], radix: 16) else { return nil }
            result.append(byte)
            index = next
        }
        self = result
    }

    var asciiString: String {
        String(decoding: self, as: UTF8.self)
    }

    // MARK: - 摘要

    var sha256Hex: String {
        SHA256.hash(data: Data(self)).map { String(format: "%02x", $0) }.joined()
    }

    var sha1Digest: [UInt8] {
        Array(Insecure.SHA1.hash(data: Data(self)))
    }

    var md5Digest: [UInt8] {
        Array(Insecure.MD5.hash(data: Data(self)))
    }

    // MARK: - 小端整数

    func uint32LE(at offset: Int) -> UInt32 {
        UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }

    func uint16LE(at offset: Int) -> UInt16 {
        UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    static func uint32LEBytes(_ value: UInt32) -> [UInt8] {
        [
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF)
        ]
    }

    static func uint16LEBytes(_ value: UInt16) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)]
    }

    // MARK: - 组合

    func xor(_ other: [UInt8]) throws -> [UInt8] {
        guard count == other.count else {
            throw ByteError.invalidHex("异或长度不一致")
        }
        return zip(self, other).map { $0 ^ $1 }
    }

    /// IAP 校验：所有字节按 8 位累加后按位取反。
    var iapChecksum32: UInt32 {
        var sum: UInt32 = 0
        for byte in self { sum = sum &+ UInt32(byte) }
        return ~sum
    }

    /// IAP 写入的数据按 128 字节补齐，最后一包不足时补 0。
    func paddedPacket(_ length: Int) -> [UInt8] {
        if count >= length { return Array(prefix(length)) }
        return self + [UInt8](repeating: 0, count: length - count)
    }
}

// MARK: - AES-ECB（NoPadding，单块）

enum AESECB {

    /// Ninebot 的密钥都是“摘要前 16 字节”。
    static func key(fromDigest digest: [UInt8]) throws -> [UInt8] {
        guard digest.count >= 16 else {
            throw ByteError.invalidHex("AES 密钥长度不足 16 字节")
        }
        return Array(digest.prefix(16))
    }

    static func encryptBlock(key: [UInt8], block: [UInt8]) throws -> [UInt8] {
        guard block.count == 16, key.count == 16 else {
            throw ByteError.invalidHex("AES-ECB 需要 16 字节密钥与 16 字节分组")
        }
        var output = [UInt8](repeating: 0, count: 32)
        var outputLength = 0
        let capacity = output.count
        let status: Int32 = key.withUnsafeBytes { keyPtr -> Int32 in
            block.withUnsafeBytes { blockPtr -> Int32 in
                output.withUnsafeMutableBytes { outPtr -> Int32 in
                    CCCrypt(
                        CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyPtr.baseAddress,
                        key.count,
                        nil,
                        blockPtr.baseAddress,
                        block.count,
                        outPtr.baseAddress,
                        capacity,
                        &outputLength
                    )
                }
            }
        }
        guard status == Int32(kCCSuccess) else {
            throw ByteError.aesBlockFailed(status)
        }
        return Array(output.prefix(16))
    }
}
