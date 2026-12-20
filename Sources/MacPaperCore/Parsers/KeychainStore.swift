import CryptoKit
import Darwin
import Foundation
import IOKit

/// Stores optional user credentials locally using a silent, zero-prompt, machine-bound
/// CryptoKit AES-256-GCM encrypted file store under `~/Library/Application Support/MacPaper/`:
/// - Optional user-supplied Steam Web API Key (`steam_api_key.enc`)
/// - Optional Steam account login session for native Workshop sync (`steam_session.enc`)
///
/// Using encrypted owner-only (`0600`) files avoids macOS Keychain permission prompts
/// on ad-hoc rebuilt binaries. MacPaper never bundles, embeds, or shares any Steam API key.
public final class KeychainStore: @unchecked Sendable {
    public struct SteamAccountSession: Codable, Equatable, Sendable {
        public var accountName: String
        public var steamID: String
        public var refreshToken: String
        public var guardData: String?
        public var savedAt: Date

        public init(
            accountName: String,
            steamID: String,
            refreshToken: String,
            guardData: String? = nil,
            savedAt: Date = Date()
        ) {
            self.accountName = accountName
            self.steamID = steamID
            self.refreshToken = refreshToken
            self.guardData = guardData
            self.savedAt = savedAt
        }
    }

    public static let shared = KeychainStore()
    public static let defaultAPIKeyAccount = "byo_steam_api_key"
    public static let defaultSteamSessionAccount = "steam_session"

    private let service: String
    private let account: String
    private let steamSessionAccount: String
    private let storageDirectory: URL
    private let lock = NSLock()
    private let platformUUID: String
    private var _lastError: String?

    /// Non-secret diagnostic error from the most recent read/write operation.
    public var lastError: String? {
        lock.lock()
        defer { lock.unlock() }
        return _lastError
    }

    public init(
        service: String = "com.macpaper.app",
        account: String = defaultAPIKeyAccount,
        steamSessionAccount: String = defaultSteamSessionAccount,
        storageDirectory: URL? = nil
    ) {
        self.service = service
        self.account = account
        self.steamSessionAccount = steamSessionAccount
        self.storageDirectory = (storageDirectory ?? Self.defaultStorageDirectory()).standardizedFileURL
        self.platformUUID = Self.readPlatformUUID()
    }

    public func readAPIKey() -> String? {
        guard let data = readData(account: account) else {
            return nil
        }
        let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (key?.isEmpty == false) ? key : nil
    }

    @discardableResult
    public func saveAPIKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return deleteAPIKey()
        }
        return saveData(Data(trimmed.utf8), account: account)
    }

    @discardableResult
    public func deleteAPIKey() -> Bool {
        deleteData(account: account)
    }

    @discardableResult
    public func saveSteamSession(_ session: SteamAccountSession) -> Bool {
        guard let data = try? JSONEncoder().encode(session) else {
            return false
        }
        return saveData(data, account: steamSessionAccount)
    }

    public func readSteamSession() -> SteamAccountSession? {
        guard let data = readData(account: steamSessionAccount) else {
            return nil
        }
        return try? JSONDecoder().decode(SteamAccountSession.self, from: data)
    }

    @discardableResult
    public func deleteSteamSession() -> Bool {
        deleteData(account: steamSessionAccount)
    }

    // MARK: - Encrypted File Store

    private func readData(account: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }

        let fileURL = fileURL(forAccount: account)
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let combined = try? Data(contentsOf: fileURL) else {
            return nil
        }
        do {
            let sealedBox = try AES.GCM.SealedBox(combined: combined)
            let key = deriveKey(forAccount: account)
            let plain = try AES.GCM.open(sealedBox, using: key)
            _lastError = nil
            return plain
        } catch {
            _lastError = "Failed to decrypt \(fileURL.lastPathComponent): \(error.localizedDescription)"
            return nil
        }
    }

    private func saveData(_ data: Data, account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard ensureStorageDirectory() else {
            return false
        }

        let fileURL = fileURL(forAccount: account)
        do {
            let key = deriveKey(forAccount: account)
            let sealedBox = try AES.GCM.seal(data, using: key)
            guard let combined = sealedBox.combined else {
                return false
            }
            try combined.write(to: fileURL, options: [.atomic])
            _ = chmod(fileURL.path, 0o600)
            _lastError = nil
            return true
        } catch {
            _lastError = "Failed to save \(fileURL.lastPathComponent): \(error.localizedDescription)"
            return false
        }
    }

    private func deleteData(account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        let fileURL = fileURL(forAccount: account)
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            return true
        }
        do {
            try fm.removeItem(at: fileURL)
            return true
        } catch {
            return false
        }
    }

    private func ensureStorageDirectory() -> Bool {
        let fm = FileManager.default
        let existed = fm.fileExists(atPath: storageDirectory.path)
        if !existed {
            do {
                try fm.createDirectory(
                    at: storageDirectory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: NSNumber(value: 0o700)]
                )
            } catch {
                _lastError = "Failed to create storage directory: \(error.localizedDescription)"
                return false
            }
        }
        // Only tighten permissions on a newly created dir or MacPaper's own folder (never shared dirs like /tmp).
        if !existed || storageDirectory.lastPathComponent == "MacPaper" {
            _ = chmod(storageDirectory.path, 0o700)
        }
        return true
    }

    private func fileURL(forAccount account: String) -> URL {
        let fileName: String
        switch account {
        case Self.defaultSteamSessionAccount:
            fileName = "steam_session.enc"
        case Self.defaultAPIKeyAccount:
            fileName = "steam_api_key.enc"
        default:
            let digest = SHA256.hash(data: Data("\(service):\(account)".utf8))
            let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
            fileName = "secret_\(hex).enc"
        }
        return storageDirectory.appendingPathComponent(fileName)
    }

    private func deriveKey(forAccount account: String) -> SymmetricKey {
        let material = "\(platformUUID)|\(service)|\(account)"
        let digest = SHA256.hash(data: Data(material.utf8))
        return SymmetricKey(data: digest)
    }

    private static func defaultStorageDirectory() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacPaper", isDirectory: true)
    }

    private static func readPlatformUUID() -> String {
        let matching = IOServiceMatching("IOPlatformExpertDevice")
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        if entry != 0 {
            defer { IOObjectRelease(entry) }
            if let uuidProp = IORegistryEntryCreateCFProperty(
                entry,
                kIOPlatformUUIDKey as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? String {
                let trimmed = uuidProp.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return Host.current().localizedName ?? "macpaper-local-host"
    }
}

public typealias SteamAccountSession = KeychainStore.SteamAccountSession
