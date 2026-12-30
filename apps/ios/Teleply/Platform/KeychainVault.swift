import Foundation
import Security
import TeleplyModel

/// The sign-in in the keychain (spec 12; Android SecureCookieVault): one item per service address, readable after
/// the first unlock, on this phone only, never in iCloud. A read while the phone is locked throws, so it is not
/// taken as signed out.
nonisolated struct KeychainItems: Sendable {
    struct Locked: UserFacingError {
        var message: String { "手机锁着，暂时读不到登录信息，解锁后再试。" }
    }

    let service: String
    /// Who can read it besides the app itself; nil: nobody.
    var group: String?

    func read(_ key: String) throws -> SessionCookie? {
        var query = base(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data, let cookie = try? JSONDecoder().decode(SessionCookie.self, from: data) else {
                SecItemDelete(base(key) as CFDictionary)
                return nil
            }
            return cookie
        case errSecItemNotFound:
            return nil
        case errSecInteractionNotAllowed:
            throw Locked()
        default:
            return nil
        }
    }

    func write(_ key: String, _ cookie: SessionCookie?) throws {
        guard let cookie else {
            SecItemDelete(base(key) as CFDictionary)
            return
        }
        // Written over, not away first: whoever reads at that very moment would find nobody signed in.
        let value = try JSONEncoder().encode(cookie)
        var status = SecItemUpdate(base(key) as CFDictionary, [kSecValueData as String: value] as CFDictionary)
        if status == errSecItemNotFound {
            var item = base(key)
            item[kSecValueData as String] = value
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            item[kSecAttrSynchronizable as String] = false
            status = SecItemAdd(item as CFDictionary, nil)
        }
        if status == errSecInteractionNotAllowed { throw Locked() }
        if status != errSecSuccess { DiagnosticsLog.shared.note("keychain \(group == nil ? "own" : "shared") \(status)") }
    }

    func keys() -> [String] {
        var query = all
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let rows = found as? [[String: Any]] else { return [] }
        return rows.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    func clear() { SecItemDelete(all as CFDictionary) }

    private var all: [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if let group { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    private func base(_ key: String) -> [String: Any] {
        all.merging([kSecAttrAccount as String: key]) { $1 }
    }
}

/// The app's own sign-ins.
nonisolated final class KeychainVault: CookieVault {
    private let own = KeychainItems(service: "com.pocketagentdesk.teleply.account")
    private let shared = ShareVault.items

    func read(_ key: String) throws -> SessionCookie? { try own.read(key) }

    func write(_ key: String, _ cookie: SessionCookie?) throws {
        // Signed out here is signed out there, at once.
        if cookie == nil { try? shared.write(key, nil) }
        try own.write(key, cookie)
    }

    /// Before another app comes to the front: the page in the share sheet finds the same sign-ins there.
    func share() {
        for key in Set(own.keys() + shared.keys()) {
            do {
                let mine = try own.read(key)
                if try shared.read(key) != mine { try shared.write(key, mine) }
            } catch {
                // While the phone is locked nothing is known, and nothing is changed.
                continue
            }
        }
    }

    /// Keychain items outlive the app; after a reinstall the old sign-ins go (UserDefaults does not survive one).
    func forgetAfterReinstall() {
        let marker = "teleply.installed"
        guard !UserDefaults.standard.bool(forKey: marker) else { return }
        own.clear()
        shared.clear()
        UserDefaults.standard.set(true, forKey: marker)
    }
}

/// The copy that the page in the system's share sheet signs its requests with, in the group it shares with the app. What happens to it
/// there leaves the app's own alone.
nonisolated struct ShareVault: CookieVault {
    static let items = KeychainItems(service: "com.pocketagentdesk.teleply.share", group: MediaGroup.id)

    func read(_ key: String) throws -> SessionCookie? { try Self.items.read(key) }
    func write(_ key: String, _ cookie: SessionCookie?) throws { try Self.items.write(key, cookie) }
}

/// Where this phone's records live: Application Support/Teleply, kept out of iCloud backups (Android disables
/// backup too).
nonisolated enum StoreFolder {
    static func url() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var folder = base.appendingPathComponent("Teleply", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return folder
    }
}
