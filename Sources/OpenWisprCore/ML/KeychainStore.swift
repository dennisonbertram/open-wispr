import Foundation
import Security
import os

public enum KeychainError: Error, Equatable, LocalizedError, Sendable {
    case unexpectedData
    case osStatus(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .unexpectedData: return "Keychain returned data in an unexpected format."
        case let .osStatus(status): return "Keychain error \(status)."
        }
    }
}

public protocol KeychainStore: Sendable {
    func save(data: Data, service: String, account: String) throws
    func load(service: String, account: String) -> Data?
    func delete(service: String, account: String) throws
    @discardableResult
    func deleteAll(service: String) throws -> Int
}

/// macOS Keychain generic password storage (`kSecAttrAccessibleAfterFirstUnlock`).
public struct SystemKeychainStore: KeychainStore {
    public init() {}

    public func save(data: Data, service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let updateAttributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError.osStatus(addStatus) }
        } else if updateStatus != errSecSuccess {
            throw KeychainError.osStatus(updateStatus)
        }
    }

    public func load(service: String, account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    public func delete(service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.osStatus(status)
        }
    }

    @discardableResult
    public func deleteAll(service: String) throws -> Int {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.osStatus(status)
        }
        return status == errSecSuccess ? 1 : 0
    }
}

/// Thread-safe in-memory keychain for unit tests and deterministic previews.
public final class InMemoryKeychainStore: KeychainStore, @unchecked Sendable {
    private let storage = OSAllocatedUnfairLock<[String: Data]>(initialState: [:])

    public init() {}

    private func compositeKey(service: String, account: String) -> String {
        "\(service)|\(account)"
    }

    public func save(data: Data, service: String, account: String) throws {
        storage.withLock { $0[compositeKey(service: service, account: account)] = data }
    }

    public func load(service: String, account: String) -> Data? {
        storage.withLock { $0[compositeKey(service: service, account: account)] }
    }

    public func delete(service: String, account: String) throws {
        _ = storage.withLock { $0.removeValue(forKey: compositeKey(service: service, account: account)) }
    }

    @discardableResult
    public func deleteAll(service: String) throws -> Int {
        storage.withLock { store in
            let keys = store.keys.filter { $0.hasPrefix(service + "|") }
            for key in keys { store.removeValue(forKey: key) }
            return keys.count
        }
    }

    public var storedKeys: [String] {
        storage.withLock { Array($0.keys).sorted() }
    }

    public var isEmpty: Bool {
        storage.withLock { $0.isEmpty }
    }
}
