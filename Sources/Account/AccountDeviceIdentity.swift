// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CryptoKit
import Security

struct AccountCredentials: Codable, Sendable {
    var cookie: String
    var source: String
    var deviceID: String = ""
    var installID: String = ""
    var device: [String: String] = [:]
    var appDeviceCookie: String = ""

    func appDevice(base: [String: String]) -> [String: String] {
        var profile = base.merging(device) { _, registered in registered }
        profile["device_id"] = deviceID
        profile["iid"] = installID
        return profile
    }

    var appRequestCookie: String {
        var pairs = Self.cookiePairs(cookie)
        for (key, value) in Self.cookiePairs(appDeviceCookie) where ["install_id", "ttreq", "store-region", "store-region-src"].contains(key) {
            pairs[key] = value
        }
        pairs["install_id"] = installID
        return pairs.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }

    static func cookiePairs(_ value: String) -> [String: String] {
        value.split(separator: ";").reduce(into: [:]) { result, part in
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, !pair[0].isEmpty, !pair[1].isEmpty { result[pair[0]] = pair[1] }
        }
    }
}

struct AccountDeviceIdentity: Codable, Equatable, Sendable {
    let deviceID: String
    let installID: String
    let profile: [String: String]
    let appDeviceCookie: String

    func credentials(cookie: String) -> AccountCredentials {
        AccountCredentials(cookie: cookie, source: "APP", deviceID: deviceID, installID: installID,
                           device: profile, appDeviceCookie: appDeviceCookie)
    }
}

/// Registration belongs to the installation. Its storage and key outlive individual account sessions.
actor AccountDeviceStore {
    private let file: URL
    private let key: @Sendable (Bool) throws -> SymmetricKey
    private var registration: Task<AccountDeviceIdentity, Error>?

    init(file: URL, key: @escaping @Sendable (Bool) throws -> SymmetricKey) {
        self.file = file
        self.key = key
    }

    func identity(register: @escaping @Sendable () async throws -> AccountDeviceIdentity) async throws -> AccountDeviceIdentity {
        try Task.checkCancellation()
        if let registration { return try await registration.value }
        if let saved = try load() { return saved }

        let encryptionKey = try key(true)
        let task = Task {
            let registered = try await register()
            try save(registered, key: encryptionKey)
            return registered
        }
        registration = task
        defer { registration = nil }
        return try await task.value
    }

    private func load() throws -> AccountDeviceIdentity? {
        let encrypted: Data
        do { encrypted = try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        catch { throw HGError.message("账号设备档案无法读取，请稍后重试。") }
        guard encrypted.count <= 64 * 1024 else { throw HGError.message("账号设备档案格式无效。") }
        let encryptionKey = try key(false)
        do {
            let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: encrypted), using: encryptionKey)
            return try JSONDecoder().decode(AccountDeviceIdentity.self, from: clear)
        } catch { throw HGError.message("账号设备档案无法读取，请稍后重试。") }
    }

    private func save(_ identity: AccountDeviceIdentity, key encryptionKey: SymmetricKey) throws {
        do {
            let clear = try JSONEncoder().encode(identity)
            guard let encrypted = try AES.GCM.seal(clear, using: encryptionKey).combined else {
                throw HGError.message("账号设备档案无法加密。")
            }
            var directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            #if os(iOS)
            try encrypted.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try encrypted.write(to: file, options: .atomic)
            #endif
        } catch let error as HGError { throw error }
        catch { throw HGError.message("账号设备档案无法保存，请稍后重试（错误码 \((error as NSError).code)）。") }
    }
}

enum AccountStorageKey {
    private static func query(service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "encryption-v1"]
    }

    static func key(service: String, create: Bool) throws -> SymmetricKey {
        #if targetEnvironment(macCatalyst) || os(tvOS)
        // Ad-hoc signed Catalyst builds have no keychain entitlement: SecItemAdd
        // fails with errSecMissingEntitlement (-34018) with or without
        // kSecAttrAccessible (verified on device). A previously stored file key
        // stays authoritative so a later signed build keeps decrypting old data.
        if let stored = try fileKey(service: service) { return stored }
        #endif
        let query = query(service: service)
        var read = query
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &result)
        if status == errSecSuccess, let bytes = result as? Data, bytes.count == 32 { return SymmetricKey(data: bytes) }
        guard create else {
            throw HGError.message(status == errSecItemNotFound ? "账号安全存储暂不可用" : "账号安全存储暂不可用（\(status)）")
        }
        guard status == errSecItemNotFound else { throw HGError.message("账号安全存储暂不可用（\(status)）") }
        let key = SymmetricKey(size: .bits256)
        var add = query
        add[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        if addStatus == errSecSuccess { return key }
        #if targetEnvironment(macCatalyst) || os(tvOS)
        // Keychain unavailable (missing entitlement): fall back to a 0600 file
        // inside the app container. Weaker than the keychain — anyone who can
        // read the user's container can read the key — but it is the only
        // storage an unsigned/ad-hoc Mac build can rely on. A future
        // developer-signed build will find this file first (see above) and
        // keep working; migrating it into the keychain can happen then.
        return try storeFileKey(key, service: service, keychainStatus: addStatus)
        #else
        throw HGError.message("账号加密密钥保存失败（\(addStatus)）")
        #endif
    }

    static func clear(service: String) throws {
        #if targetEnvironment(macCatalyst) || os(tvOS)
        try removeFileKey(service: service)
        #endif
        let result = SecItemDelete(query(service: service) as CFDictionary)
        #if targetEnvironment(macCatalyst) || os(tvOS)
        // -34018: nothing could ever have been stored in the keychain.
        guard result == errSecSuccess || result == errSecItemNotFound || result == errSecMissingEntitlement else {
            throw HGError.message("账号密钥清理失败（\(result)）")
        }
        #else
        guard result == errSecSuccess || result == errSecItemNotFound else {
            throw HGError.message("账号密钥清理失败（\(result)）")
        }
        #endif
    }

    #if targetEnvironment(macCatalyst) || os(tvOS)
    private static func fileURL(service: String) -> URL {
        let safe = service.replacingOccurrences(of: "/", with: "_")
        #if os(tvOS)
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Hongguo/AccountKeys/\(safe).key")
        #else
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Hongguo/AccountKeys/\(safe).key")
        #endif
    }

    private static func fileKey(service: String) throws -> SymmetricKey? {
        let url = fileURL(service: service)
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        catch { throw HGError.message("账号加密密钥读取失败") }
        guard data.count == 32 else { throw HGError.message("账号加密密钥文件已损坏") }
        return SymmetricKey(data: data)
    }

    private static func storeFileKey(_ key: SymmetricKey, service: String, keychainStatus: OSStatus) throws -> SymmetricKey {
        let url = fileURL(service: service)
        do {
            var directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            var dirValues = URLResourceValues(); dirValues.isExcludedFromBackup = true
            try? directory.setResourceValues(dirValues)
            let bytes = key.withUnsafeBytes { Data($0) }
            try bytes.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            var file = url
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try? file.setResourceValues(values)
        } catch {
            // Another writer may have stored a key first; prefer the stored one.
            if let stored = try? fileKey(service: service) { return stored }
            throw HGError.message("账号加密密钥保存失败（钥匙串 \(keychainStatus)，文件兜底也失败）")
        }
        return key
    }

    private static func removeFileKey(service: String) throws {
        let url = fileURL(service: service)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) }
        catch { throw HGError.message("账号密钥清理失败") }
    }
    #endif
}
