//
//  PairingKeyStore.swift
//  NinebotDebug
//
//  Keychain 里的临时配对密钥：主密钥存 Keychain，车辆密钥用 AES-GCM 封装后按设备 UUID 归档。
//

import Foundation
import CryptoKit
import Security

enum PairingKeyStoreError: LocalizedError {
    case keychain(OSStatus)
    case invalidKeyLength(Int)
    case sealFailed

    var errorDescription: String? {
        switch self {
        case .keychain(let status):
            return "Keychain 操作失败，status=\(status)"
        case .invalidKeyLength(let length):
            return "配对密钥必须为 16 字节，当前 \(length) 字节"
        case .sealFailed:
            return "配对密钥封装失败"
        }
}
}

final class PairingKeyStore {

    private let service = "com.ninebotdebug.pairing.v2"
    private let masterAccount = "master-key-v2"

    // MARK: - 对外接口

    func save(deviceID: UUID, key16: [UInt8]) throws {
        guard key16.count == 16 else {
            throw PairingKeyStoreError.invalidKeyLength(key16.count)
        }
        let master = try masterKey()
        let sealed = try AES.GCM.seal(Data(key16), using: master)
        guard let combined = sealed.combined else {
            throw PairingKeyStoreError.sealFailed
        }
        try write(account: deviceID.uuidString, data: combined)
    }

    func load(deviceID: UUID) -> [UInt8]? {
        guard let data = read(account: deviceID.uuidString),
              let master = try? masterKey(),
              let box = try? AES.GCM.SealedBox(combined: data),
              let plain = try? AES.GCM.open(box, using: master),
              plain.count == 16 else {
            return nil
        }
        return [UInt8](plain)
    }

    func remove(deviceID: UUID) {
        let query = baseQuery(account: deviceID.uuidString)
        SecItemDelete(query as CFDictionary)
    }

    func hasKey(deviceID: UUID) -> Bool {
        read(account: deviceID.uuidString) != nil
    }

    // MARK: - 主密钥

    private func masterKey() throws -> SymmetricKey {
        if let data = read(account: masterAccount), data.count == 32 {
            return SymmetricKey(data: data)
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw PairingKeyStoreError.keychain(status)
        }
        let data = Data(bytes)
        try write(account: masterAccount, data: data)
        return SymmetricKey(data: data)
    }

    // MARK: - Keychain 基础操作

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    private func read(account: String) -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return data
    }

    private func write(account: String, data: Data) throws {
        let query = baseQuery(account: account)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery.merge(attributes) { _, new in new }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw PairingKeyStoreError.keychain(addStatus)
            }
        } else if updateStatus != errSecSuccess {
            throw PairingKeyStoreError.keychain(updateStatus)
        }
    }
}
