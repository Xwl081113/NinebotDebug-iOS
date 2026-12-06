//
//  NinebotTEA.swift
//  NinebotDebug
//
//  固件容器使用的 TEA 变体：32 轮、每 1024 字节轮换密钥、分组输出链式异或。
//  仅用于离线解密 .bin 后校验容器完整性，写入流程直接下发原始容器字节。
//

import Foundation

enum NinebotTEAError: LocalizedError {
    case sizeNotAligned(Int)
    case checksumMismatch(expected: UInt32, actual: UInt32)

    var errorDescription: String? {
        switch self {
        case .sizeNotAligned(let size):
            return "加密固件长度必须是 8 的倍数，当前 \(size) 字节"
        case .checksumMismatch(let expected, let actual):
            return String(
                format: "Ninebot TEA 校验和不匹配：容器 0x%08X，重算 0x%08X",
                expected,
                actual
            )
        }
    }
}

enum NinebotTEA {

    static let defaultKey: [UInt8] = [
        0xFE, 0x80, 0x1C, 0xB2,
        0xD1, 0xEF, 0x41, 0xA6,
        0xA4, 0x17, 0x31, 0xF5,
        0xA0, 0x68, 0x24, 0xF0
    ]

    private static let delta: UInt32 = 0x9E3779B9
    private static let rounds = 32
    private static let rekeyInterval = 1024

    // MARK: - 解密

    static func decrypt(_ input: [UInt8]) throws -> [UInt8] {
        guard !input.isEmpty, input.count % 8 == 0 else {
            throw NinebotTEAError.sizeNotAligned(input.count)
        }

        var plainPadded = [UInt8](repeating: 0, count: input.count)
        var key = initialKey()
        var previous = [UInt8](repeating: 0, count: 8)
        var processed = 0

        var offset = 0
        while offset < input.count {
            if processed == rekeyInterval {
                key = updateKey(key)
                processed = 0
            }

            var y = input.uint32LE(at: offset)
            var z = input.uint32LE(at: offset + 4)
            var sum = delta &* UInt32(rounds)

            for _ in 0..<rounds {
                z = z &- (((y << 4) &+ key[2]) ^ (y &+ sum) ^ ((y >> 5) &+ key[3]))
                y = y &- (((z << 4) &+ key[0]) ^ (z &+ sum) ^ ((z >> 5) &+ key[1]))
                sum = sum &- delta
            }

            let plainY = y ^ previous.uint32LE(at: 0)
            let plainZ = z ^ previous.uint32LE(at: 4)
            writeUInt32LE(&plainPadded, at: offset, value: plainY)
            writeUInt32LE(&plainPadded, at: offset + 4, value: plainZ)

            previous = Array(input[offset..<(offset + 8)])
            processed += 8
            offset += 8
        }

        let bodyLength = plainPadded.count - 4
        let expected = plainPadded.uint32LE(at: bodyLength)
        let actual = checksum(plainPadded, length: bodyLength)
        guard expected == actual else {
            throw NinebotTEAError.checksumMismatch(expected: expected, actual: actual)
        }
        return Array(plainPadded.prefix(bodyLength))
    }

    // MARK: - 加密

    static func encrypt(_ input: [UInt8]) -> [UInt8] {
        let padded = putChecksumAndPad(input)
        var output = [UInt8](repeating: 0, count: padded.count)
        var key = initialKey()
        var previous = [UInt8](repeating: 0, count: 8)
        var processed = 0

        var offset = 0
        while offset < padded.count {
            if processed == rekeyInterval {
                key = updateKey(key)
                processed = 0
            }

            var y = padded.uint32LE(at: offset) ^ previous.uint32LE(at: 0)
            var z = padded.uint32LE(at: offset + 4) ^ previous.uint32LE(at: 4)
            var sum: UInt32 = 0

            for _ in 0..<rounds {
                sum = sum &+ delta
                y = y &+ (((z << 4) &+ key[0]) ^ (z &+ sum) ^ ((z >> 5) &+ key[1]))
                z = z &+ (((y << 4) &+ key[2]) ^ (y &+ sum) ^ ((y >> 5) &+ key[3]))
            }

            writeUInt32LE(&output, at: offset, value: y)
            writeUInt32LE(&output, at: offset + 4, value: z)
            previous = Array(output[offset..<(offset + 8)])
            processed += 8
            offset += 8
        }
        return output
    }

    // MARK: - 内部

    private static func putChecksumAndPad(_ input: [UInt8]) -> [UInt8] {
        var alignedLength = (input.count + 3) & ~3
        if alignedLength & 7 == 0 {
            alignedLength += 4
        }
        var data = input
        if data.count < alignedLength {
            data += [UInt8](repeating: 0, count: alignedLength - data.count)
        }
        let value = checksum(data, length: data.count)
        data.append(contentsOf: [UInt8](repeating: 0, count: 4))
        writeUInt32LE(&data, at: data.count - 4, value: value)
        return data
    }

    private static func checksum(_ data: [UInt8], length: Int) -> UInt32 {
        var sum: UInt32 = 0
        var offset = 0
        while offset < length {
            sum = sum &+ data.uint32LE(at: offset)
            offset += 4
        }
        let folded = ((sum >> 16) & 0xFFFF) | ((sum & 0xFFFF) << 16)
        return ~folded
    }

    private static func initialKey() -> [UInt32] {
        (0..<4).map { index in
            defaultKey.uint32LE(at: index * 4)
        }
    }

    private static func updateKey(_ key: [UInt32]) -> [UInt32] {
        (0..<4).map { index in
            var updated: UInt32 = 0
            for byteIndex in 0..<4 {
                let source = (key[index] >> UInt32(byteIndex * 8)) & 0xFF
                let transformed = (source &+ UInt32(index * 4 + byteIndex)) & 0xFF
                updated |= transformed << UInt32(byteIndex * 8)
            }
            return updated
        }
    }

    private static func writeUInt32LE(_ buffer: inout [UInt8], at offset: Int, value: UInt32) {
        buffer[offset] = UInt8(value & 0xFF)
        buffer[offset + 1] = UInt8((value >> 8) & 0xFF)
        buffer[offset + 2] = UInt8((value >> 16) & 0xFF)
        buffer[offset + 3] = UInt8((value >> 24) & 0xFF)
    }
}
