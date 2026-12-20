import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import MacPaperCore

public enum SteamGuardCodeType: String, Sendable, Equatable {
    case email
    case totp
}

public enum SteamAuthState: Equatable {
    case signedOut
    case connecting
    case awaitingQRScan(url: String, qrImage: NSImage?)
    case awaitingCredentials
    case awaitingGuardCode(type: SteamGuardCodeType, hint: String)
    case awaitingMobileConfirmation(message: String)
    case loggingIn
    case loggedIn(accountName: String, steamID: UInt64)
    case error(String)
}

public enum SteamSessionError: Error, LocalizedError, Sendable {
    case notLoggedIn
    case invalidWorkshopInput(String)
    case emptyCredentials
    case invalidGuardCode
    case authSessionExpired
    case depotKeyDenied(UInt32)
    case serverListEmpty

    public var errorDescription: String? {
        switch self {
        case .notLoggedIn:
            return "Please sign in to Steam first."
        case .invalidWorkshopInput(let raw):
            return "Could not parse a valid Steam Workshop ID from \"\(raw)\"."
        case .emptyCredentials:
            return "Please enter both your Steam username and password."
        case .invalidGuardCode:
            return "Please enter your Steam Guard verification code."
        case .authSessionExpired:
            return "Steam login session expired. Please try again."
        case .depotKeyDenied(let appID):
            return "Your Steam account does not appear to own Wallpaper Engine (AppID \(appID))."
        case .serverListEmpty:
            return "Steam returned no available CDN content servers."
        }
    }
}

/// Pure-Swift Steam session manager handling QR login, credentials + Steam Guard login,
/// Keychain persistence, Workshop subscriptions/favorites sync, and CDN auth tokens.
@MainActor
public final class SteamSessionManager: ObservableObject {
    @Published public private(set) var authState: SteamAuthState = .signedOut
    @Published public private(set) var accountName: String?
    @Published public private(set) var steamID: UInt64?
    @Published public private(set) var ownsWallpaperEngine: Bool = false
    @Published public private(set) var subscriptions: [SteamWorkshopItem] = []
    @Published public private(set) var favorites: [SteamWorkshopItem] = []
    @Published public private(set) var isSyncingWorkshop: Bool = false
    @Published public private(set) var lastSyncError: String?
    @Published public private(set) var licensePackageIDs: Set<UInt32> = []
    @Published public private(set) var hasReceivedLicenseList: Bool = false
    @Published public private(set) var isReconnecting: Bool = false

    public var isLoggedIn: Bool {
        if case .loggedIn = authState { return true }
        return false
    }

    public let connection: SteamCMConnection
    private let keychain: KeychainStore

    private var cellID: UInt32 = 0
    private var pollingTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var inFlightReconnect: Task<Void, Error>?
    private var isSigningOut: Bool = false
    private var activeClientID: UInt64 = 0
    private var activeRequestID: Data = Data()
    private var activePendingSteamID: UInt64 = 0
    private var activeGuardCodeType: SteamGuardConfirmationType = .deviceCode
    private var activeAccountNameHint: String?
    private var activeRefreshToken: String?
    private var activeGuardData: String?

    private var depotKeyCache: [UInt32: Data] = [:]
    private var contentServerCache: (fetchedAt: Date, servers: [SteamContentServer])?
    private var cdnTokenCache: [String: ContentGetCDNAuthTokenResponse] = [:]

    public init(keychain: KeychainStore = .shared, connection: SteamCMConnection = SteamCMConnection()) {
        self.keychain = keychain
        self.connection = connection
        Task { [weak self] in
            await connection.setCallbacks(
                onLicenseList: { [weak self] list in
                    Task { @MainActor [weak self] in
                        self?.handleLicenseList(list)
                    }
                },
                onDisconnect: { [weak self] error in
                    Task { @MainActor [weak self] in
                        self?.handleUnexpectedDisconnect(error)
                    }
                }
            )
        }
    }

    // MARK: - Workshop ID parsing

    /// Extracts a numeric Steam Workshop ID from either a plain ID or a Steam Workshop URL (`?id=...`).
    public static func parseWorkshopID(from input: String) -> UInt64? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let direct = UInt64(trimmed), direct > 0 {
            return direct
        }

        if let components = URLComponents(string: trimmed),
           let idItem = components.queryItems?.first(where: { $0.name.lowercased() == "id" })?.value,
           let id = UInt64(idItem), id > 0 {
            return id
        }

        if let range = trimmed.range(of: #"(?:[?&]id=|\b)(\d{6,15})(?:\b|$)"#, options: .regularExpression) {
            let match = String(trimmed[range])
            let digits = match.filter(\.isNumber)
            if let id = UInt64(digits), id > 0 {
                return id
            }
        }
        return nil
    }

    // MARK: - Session Persistence & Restore

    @discardableResult
    public func restoreSessionIfAvailable() async -> Bool {
        guard let saved = keychain.readSteamSession(), !saved.refreshToken.isEmpty else {
            authState = .signedOut
            return false
        }

        let parsedSteamID = UInt64(saved.steamID) ?? 0
        accountName = saved.accountName
        steamID = parsedSteamID > 0 ? parsedSteamID : nil
        activeAccountNameHint = saved.accountName
        activeRefreshToken = saved.refreshToken
        activeGuardData = saved.guardData
        authState = .connecting

        do {
            try await connection.connect()
            try await completeCMLogon(
                accountName: saved.accountName,
                refreshToken: saved.refreshToken,
                guardData: saved.guardData
            )
            return true
        } catch {
            if Self.isPermanentAuthError(error) {
                keychain.deleteSteamSession()
                activeRefreshToken = nil
                accountName = nil
                steamID = nil
                isReconnecting = false
                authState = .error("Saved Steam session expired. Please sign in again.")
                return false
            }
            // Keep saved session on disk and retry silently in the background on transient/offline errors.
            authState = .loggedIn(accountName: saved.accountName, steamID: parsedSteamID)
            startReconnectLoop()
            return false
        }
    }

    // MARK: - QR Login Flow

    public func startQRLogin() async {
        cancelPollingOnly()
        authState = .connecting

        do {
            try await connection.connect()
            let req = AuthBeginViaQRRequest().encode()
            let body = try await connection.callServiceMethod(
                jobName: "Authentication.BeginAuthSessionViaQR#1",
                body: req,
                authenticated: false
            )
            let resp = try AuthBeginViaQRResponse.decode(body)
            guard resp.clientID != 0, !resp.challengeURL.isEmpty, !resp.requestID.isEmpty else {
                authState = .error("Steam returned an empty QR challenge. Please retry.")
                return
            }

            activeClientID = resp.clientID
            activeRequestID = resp.requestID
            let qrImage = Self.generateQRCodeImage(from: resp.challengeURL, targetSize: 240)
            authState = .awaitingQRScan(url: resp.challengeURL, qrImage: qrImage)

            let interval = TimeInterval(max(resp.interval, 3.0))
            startPollingAuthSession(interval: interval, isQR: true)
        } catch {
            authState = .error("QR login failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Credentials + Steam Guard Login Flow

    public func beginCredentialsLogin(accountName: String, password: String) async {
        let user = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, !password.isEmpty else {
            authState = .error(SteamSessionError.emptyCredentials.localizedDescription)
            return
        }

        cancelPollingOnly()
        activeAccountNameHint = user
        authState = .connecting

        do {
            try await connection.connect()

            // 1. Fetch RSA public key for this account.
            let rsaReq = AuthGetPasswordRSAPublicKeyRequest(accountName: user).encode()
            let rsaBody = try await connection.callServiceMethod(
                jobName: "Authentication.GetPasswordRSAPublicKey#1",
                body: rsaReq,
                authenticated: false
            )
            let rsaResp = try AuthGetPasswordRSAPublicKeyResponse.decode(rsaBody)
            guard !rsaResp.publicKeyMod.isEmpty, !rsaResp.publicKeyExp.isEmpty else {
                authState = .error("Failed to fetch Steam RSA public key for this account.")
                return
            }

            // 2. Encrypt password using Security.framework PKCS#1 v1.5.
            let encryptedPassword = try SteamCrypto.rsaEncryptPassword(
                password: password,
                modulusHex: rsaResp.publicKeyMod,
                exponentHex: rsaResp.publicKeyExp
            )

            // 3. Reuse saved guardData if logging back into the same account.
            let savedSession = keychain.readSteamSession()
            let savedGuard = (savedSession?.accountName.lowercased() == user.lowercased()) ? savedSession?.guardData : nil

            let beginReq = AuthBeginViaCredentialsRequest(
                accountName: user,
                encryptedPassword: encryptedPassword,
                encryptionTimestamp: rsaResp.timestamp,
                guardData: savedGuard
            ).encode()

            let beginBody = try await connection.callServiceMethod(
                jobName: "Authentication.BeginAuthSessionViaCredentials#1",
                body: beginReq,
                authenticated: false
            )
            let beginResp = try AuthBeginViaCredentialsResponse.decode(beginBody)
            activeClientID = beginResp.clientID
            activeRequestID = beginResp.requestID
            activePendingSteamID = beginResp.steamID

            let interval = TimeInterval(max(beginResp.interval, 3.0))
            let confirmations = beginResp.allowedConfirmations

            if confirmations.isEmpty || confirmations.contains(where: { $0.confirmationType == .none }) {
                authState = .loggingIn
                startPollingAuthSession(interval: interval, isQR: false)
                return
            }

            if let mobile = confirmations.first(where: { $0.confirmationType == .deviceConfirmation }) {
                authState = .awaitingMobileConfirmation(
                    message: mobile.associatedMessage.isEmpty
                        ? "Approve the sign-in request in your Steam Mobile App."
                        : mobile.associatedMessage
                )
                startPollingAuthSession(interval: interval, isQR: false)
                return
            }

            if let totp = confirmations.first(where: { $0.confirmationType == .deviceCode }) {
                activeGuardCodeType = .deviceCode
                authState = .awaitingGuardCode(
                    type: .totp,
                    hint: totp.associatedMessage.isEmpty ? "Enter your 5-character Steam Guard authenticator code." : totp.associatedMessage
                )
                return
            }

            if let email = confirmations.first(where: { $0.confirmationType == .emailCode }) {
                activeGuardCodeType = .emailCode
                authState = .awaitingGuardCode(
                    type: .email,
                    hint: email.associatedMessage.isEmpty ? "Enter the verification code sent to your email." : email.associatedMessage
                )
                return
            }

            // Fallback: poll while waiting for confirmation.
            authState = .awaitingMobileConfirmation(message: "Complete Steam Guard verification to continue.")
            startPollingAuthSession(interval: interval, isQR: false)
        } catch {
            authState = .error(error.localizedDescription)
        }
    }

    public func submitGuardCode(_ code: String) async {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !trimmed.isEmpty else {
            authState = .error(SteamSessionError.invalidGuardCode.localizedDescription)
            return
        }
        guard activeClientID != 0, activePendingSteamID != 0 else {
            authState = .error(SteamSessionError.authSessionExpired.localizedDescription)
            return
        }

        authState = .loggingIn
        do {
            let req = AuthUpdateWithSteamGuardCodeRequest(
                clientID: activeClientID,
                steamID: activePendingSteamID,
                code: trimmed,
                codeType: activeGuardCodeType
            ).encode()
            _ = try await connection.callServiceMethod(
                jobName: "Authentication.UpdateAuthSessionWithSteamGuardCode#1",
                body: req,
                authenticated: false
            )
            startPollingAuthSession(interval: 2.0, isQR: false)
        } catch {
            let uiType: SteamGuardCodeType = activeGuardCodeType == .emailCode ? .email : .totp
            authState = .awaitingGuardCode(
                type: uiType,
                hint: "Code rejected (\(error.localizedDescription)). Please try again."
            )
        }
    }

    public func cancelAuth() {
        cancelPollingOnly()
        activeClientID = 0
        activeRequestID = Data()
        activePendingSteamID = 0
        if !isLoggedIn {
            authState = .signedOut
        }
    }

    public func signOut() async {
        isSigningOut = true
        defer { isSigningOut = false }

        cancelPollingOnly()
        cancelReconnectOnly()
        isReconnecting = false

        await connection.sendLogOff()
        await connection.disconnect(notify: false)
        keychain.deleteSteamSession()

        accountName = nil
        steamID = nil
        ownsWallpaperEngine = false
        subscriptions = []
        favorites = []
        licensePackageIDs = []
        hasReceivedLicenseList = false
        depotKeyCache.removeAll()
        cdnTokenCache.removeAll()
        contentServerCache = nil
        activeRefreshToken = nil
        activeGuardData = nil
        activeAccountNameHint = nil
        lastSyncError = nil
        authState = .signedOut
    }

    // MARK: - Workshop Sync & Details

    @discardableResult
    public func fetchSubscriptions(pageSize: UInt32 = 50) async throws -> [SteamWorkshopItem] {
        try await fetchUserFileList(type: "mysubscriptions", pageSize: pageSize)
    }

    @discardableResult
    public func fetchFavorites(pageSize: UInt32 = 50) async throws -> [SteamWorkshopItem] {
        try await fetchUserFileList(type: "myfavorites", pageSize: pageSize)
    }

    public func fetchItemDetails(workshopIDs: [UInt64]) async throws -> [SteamWorkshopItem] {
        guard isLoggedIn else { throw SteamSessionError.notLoggedIn }
        let uniqueIDs = Array(Set(workshopIDs)).filter { $0 > 0 }
        guard !uniqueIDs.isEmpty else { return [] }

        return try await withReconnectRetry {
            var results: [SteamWorkshopItem] = []
            let batchSize = 50
            var start = 0
            while start < uniqueIDs.count {
                let end = min(start + batchSize, uniqueIDs.count)
                let batch = Array(uniqueIDs[start..<end])
                let req = PublishedFileGetDetailsRequest(
                    publishedFileIDs: batch,
                    includeTags: true,
                    includeChildren: true,
                    appID: SteamConstants.wallpaperEngineAppID
                ).encode()
                let body = try await self.connection.callServiceMethod(
                    jobName: "PublishedFile.GetDetails#1",
                    body: req,
                    authenticated: true
                )
                let resp = try PublishedFileGetDetailsResponse.decode(body)
                let items = resp.items
                    .filter { $0.publishedFileID > 0 && ($0.result == 0 || $0.result == 1) }
                    .map { SteamWorkshopItem(details: $0) }
                results.append(contentsOf: items)
                start = end
            }
            return results
        }
    }

    // MARK: - Workshop Browse & Subscribe/Unsubscribe

    public func queryWorkshop(
        queryType: SteamWorkshopQueryType = .trend,
        searchText: String = "",
        requiredTags: [String] = [],
        excludedTags: [String] = [],
        days: UInt32 = 7,
        cursor: String = "*",
        pageSize: UInt32 = 30
    ) async throws -> SteamWorkshopQueryResult {
        guard isLoggedIn else { throw SteamSessionError.notLoggedIn }

        let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveQueryType: SteamWorkshopQueryType = (!trimmedSearch.isEmpty && queryType == .trend)
            ? .textSearch
            : queryType

        let req = PublishedFileQueryFilesRequest(
            queryType: effectiveQueryType.rawValue,
            page: 1,
            numPerPage: max(1, min(pageSize, 100)),
            appID: SteamConstants.wallpaperEngineAppID,
            requiredTags: requiredTags,
            excludedTags: excludedTags,
            matchAllTags: true,
            searchText: trimmedSearch,
            days: days,
            cursor: cursor.isEmpty ? "*" : cursor
        ).encode()

        return try await withReconnectRetry {
            let body = try await self.connection.callServiceMethod(
                jobName: "PublishedFile.QueryFiles#1",
                body: req,
                authenticated: true
            )
            let resp = try PublishedFileQueryFilesResponse.decode(body)
            let items = resp.items
                .filter { $0.publishedFileID > 0 && ($0.result == 0 || $0.result == 1) }
                .map { SteamWorkshopItem(details: $0) }
            return SteamWorkshopQueryResult(total: resp.total, items: items, nextCursor: resp.nextCursor)
        }
    }

    public func subscribe(workshopID: UInt64, itemHint: SteamWorkshopItem? = nil) async throws {
        guard isLoggedIn else { throw SteamSessionError.notLoggedIn }
        let req = PublishedFileSubscribeRequest(publishedFileID: workshopID).encode()
        _ = try await withReconnectRetry {
            try await self.connection.callServiceMethod(
                jobName: "PublishedFile.Subscribe#1",
                body: req,
                authenticated: true
            )
        }

        if !subscriptions.contains(where: { $0.workshopID == workshopID }) {
            if let itemHint {
                subscriptions.insert(itemHint, at: 0)
            } else if let fetched = try? await fetchItemDetails(workshopIDs: [workshopID]).first {
                subscriptions.insert(fetched, at: 0)
            } else {
                subscriptions.insert(SteamWorkshopItem(workshopID: workshopID, title: "Workshop #\(workshopID)"), at: 0)
            }
        }
    }

    public func unsubscribe(workshopID: UInt64) async throws {
        guard isLoggedIn else { throw SteamSessionError.notLoggedIn }
        let req = PublishedFileSubscribeRequest(publishedFileID: workshopID).encode()
        _ = try await withReconnectRetry {
            try await self.connection.callServiceMethod(
                jobName: "PublishedFile.Unsubscribe#1",
                body: req,
                authenticated: true
            )
        }
        subscriptions.removeAll { $0.workshopID == workshopID }
    }

    public func isSubscribed(_ workshopID: UInt64) -> Bool {
        subscriptions.contains { $0.workshopID == workshopID }
    }

    // MARK: - Content / CDN Helpers (used by WorkshopDownloadManager)

    public func verifyWallpaperEngineOwnership() async -> Bool {
        guard isLoggedIn else {
            ownsWallpaperEngine = false
            return false
        }
        do {
            _ = try await getDepotKey(
                depotID: SteamConstants.wallpaperEngineDepotID,
                appID: SteamConstants.wallpaperEngineAppID
            )
            ownsWallpaperEngine = true
            return true
        } catch {
            ownsWallpaperEngine = false
            lastSyncError = error.localizedDescription
            return false
        }
    }

    public func getDepotKey(
        depotID: UInt32 = SteamConstants.wallpaperEngineDepotID,
        appID: UInt32 = SteamConstants.wallpaperEngineAppID
    ) async throws -> Data {
        guard isLoggedIn else { throw SteamSessionError.notLoggedIn }
        if let cached = depotKeyCache[depotID], cached.count == 32 {
            return cached
        }
        do {
            let key = try await withReconnectRetry {
                try await self.connection.getDepotDecryptionKey(depotID: depotID, appID: appID)
            }
            guard !key.isEmpty else {
                throw SteamSessionError.depotKeyDenied(appID)
            }
            depotKeyCache[depotID] = key
            if appID == SteamConstants.wallpaperEngineAppID {
                ownsWallpaperEngine = true
            }
            return key
        } catch SteamCMError.eresultError(let code, _) where code == SteamEResult.accessDenied.rawValue {
            if appID == SteamConstants.wallpaperEngineAppID {
                ownsWallpaperEngine = false
            }
            throw SteamSessionError.depotKeyDenied(appID)
        }
    }

    public func getManifestRequestCode(
        appID: UInt32 = SteamConstants.wallpaperEngineAppID,
        depotID: UInt32 = SteamConstants.wallpaperEngineDepotID,
        manifestID: UInt64
    ) async throws -> UInt64 {
        guard isLoggedIn else { throw SteamSessionError.notLoggedIn }
        let req = ContentGetManifestRequestCodeRequest(
            appID: appID,
            depotID: depotID,
            manifestID: manifestID
        ).encode()
        let body = try await withReconnectRetry {
            try await self.connection.callServiceMethod(
                jobName: "ContentServerDirectory.GetManifestRequestCode#1",
                body: req,
                authenticated: true
            )
        }
        let resp = try ContentGetManifestRequestCodeResponse.decode(body)
        return resp.manifestRequestCode
    }

    public func getContentServers(cellID: UInt32? = nil, maxServers: UInt32 = 20) async throws -> [SteamContentServer] {
        guard isLoggedIn else { throw SteamSessionError.notLoggedIn }
        if let cache = contentServerCache, Date().timeIntervalSince(cache.fetchedAt) < 300, !cache.servers.isEmpty {
            return cache.servers
        }
        let req = ContentGetServersForSteamPipeRequest(
            cellID: cellID ?? self.cellID,
            maxServers: maxServers
        ).encode()
        let body = try await withReconnectRetry {
            try await self.connection.callServiceMethod(
                jobName: "ContentServerDirectory.GetServersForSteamPipe#1",
                body: req,
                authenticated: true
            )
        }
        let resp = try ContentGetServersForSteamPipeResponse.decode(body)
        let sorted = resp.servers
            .filter {
                !$0.effectiveHost.isEmpty
                    && ($0.allowedAppIDs.isEmpty || $0.allowedAppIDs.contains(SteamConstants.wallpaperEngineAppID))
                    && ($0.type == "CDN" || $0.type == "SteamCache" || $0.type.isEmpty)
            }
            .sorted { lhs, rhs in
                let lHTTPS = lhs.httpsSupport != "unavailable"
                let rHTTPS = rhs.httpsSupport != "unavailable"
                if lHTTPS != rHTTPS { return lHTTPS }
                if lhs.priorityClass != rhs.priorityClass { return lhs.priorityClass < rhs.priorityClass }
                if lhs.weightedLoad != rhs.weightedLoad { return lhs.weightedLoad < rhs.weightedLoad }
                return lhs.load < rhs.load
            }
        guard !sorted.isEmpty else {
            throw SteamSessionError.serverListEmpty
        }
        contentServerCache = (Date(), sorted)
        return sorted
    }

    public func cachedCDNAuthToken(
        depotID: UInt32 = SteamConstants.wallpaperEngineDepotID,
        hostName: String
    ) -> String? {
        let cacheKey = "\(depotID)@\(hostName)"
        let now = UInt32(Date().timeIntervalSince1970)
        if let cached = cdnTokenCache[cacheKey], cached.expirationTime > now + 60, !cached.token.isEmpty {
            return cached.token
        }
        return nil
    }

    public func getCDNAuthToken(
        depotID: UInt32 = SteamConstants.wallpaperEngineDepotID,
        hostName: String,
        appID: UInt32 = SteamConstants.wallpaperEngineAppID
    ) async throws -> ContentGetCDNAuthTokenResponse {
        guard isLoggedIn else { throw SteamSessionError.notLoggedIn }
        let cacheKey = "\(depotID)@\(hostName)"
        let now = UInt32(Date().timeIntervalSince1970)
        if let cached = cdnTokenCache[cacheKey], cached.expirationTime > now + 60 {
            return cached
        }
        let req = ContentGetCDNAuthTokenRequest(
            depotID: depotID,
            hostName: hostName,
            appID: appID
        ).encode()
        let body = try await withReconnectRetry {
            try await self.connection.callServiceMethod(
                jobName: "ContentServerDirectory.GetCDNAuthToken#1",
                body: req,
                authenticated: true
            )
        }
        let resp = try ContentGetCDNAuthTokenResponse.decode(body)
        if !resp.token.isEmpty {
            cdnTokenCache[cacheKey] = resp
        }
        return resp
    }

    // MARK: - Native QR Code Rendering

    public static func generateQRCodeImage(from string: String, targetSize: CGFloat = 240) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }

        let extent = outputImage.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scale = max(1, floor(targetSize / max(extent.width, extent.height)))
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))

        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: targetSize, height: targetSize))
    }

    // MARK: - Private helpers

    private func fetchUserFileList(type: String, pageSize: UInt32) async throws -> [SteamWorkshopItem] {
        guard isLoggedIn, let sid = steamID else {
            throw SteamSessionError.notLoggedIn
        }
        isSyncingWorkshop = true
        lastSyncError = nil
        defer { isSyncingWorkshop = false }

        do {
            return try await withReconnectRetry {
                var allItems: [SteamWorkshopItem] = []
                var page: UInt32 = 1
                let clampedSize = max(1, min(pageSize, 100))

                while true {
                    let req = PublishedFileGetUserFilesRequest(
                        steamID: sid,
                        appID: SteamConstants.wallpaperEngineAppID,
                        page: page,
                        numPerPage: clampedSize,
                        type: type
                    ).encode()
                    let body = try await self.connection.callServiceMethod(
                        jobName: "PublishedFile.GetUserFiles#1",
                        body: req,
                        authenticated: true
                    )
                    let resp = try PublishedFileGetUserFilesResponse.decode(body)
                    let pageItems = resp.items
                        .filter { $0.publishedFileID > 0 }
                        .map { SteamWorkshopItem(details: $0) }
                    allItems.append(contentsOf: pageItems)

                    if pageItems.isEmpty || UInt32(allItems.count) >= resp.total || pageItems.count < Int(clampedSize) {
                        break
                    }
                    page += 1
                    if page > 100 { break }
                }

                if type == "mysubscriptions" {
                    self.subscriptions = allItems
                } else if type == "myfavorites" {
                    self.favorites = allItems
                }
                return allItems
            }
        } catch {
            lastSyncError = error.localizedDescription
            throw error
        }
    }

    private func startPollingAuthSession(interval: TimeInterval, isQR: Bool) {
        cancelPollingOnly()
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(max(2.0, interval) * 1_000_000_000))
                guard !Task.isCancelled, let self else { break }

                let clientID = self.activeClientID
                let requestID = self.activeRequestID
                guard clientID != 0, !requestID.isEmpty else { break }

                do {
                    let req = AuthPollStatusRequest(clientID: clientID, requestID: requestID).encode()
                    let body = try await self.connection.callServiceMethod(
                        jobName: "Authentication.PollAuthSessionStatus#1",
                        body: req,
                        authenticated: false
                    )
                    let resp = try AuthPollStatusResponse.decode(body)

                    if resp.newClientID != 0 {
                        self.activeClientID = resp.newClientID
                    }
                    if isQR && !resp.newChallengeURL.isEmpty {
                        let image = Self.generateQRCodeImage(from: resp.newChallengeURL, targetSize: 240)
                        self.authState = .awaitingQRScan(url: resp.newChallengeURL, qrImage: image)
                    }
                    if !resp.newGuardData.isEmpty {
                        self.activeGuardData = resp.newGuardData
                    }
                    if isQR && resp.hadRemoteInteraction && resp.refreshToken.isEmpty {
                        self.authState = .awaitingMobileConfirmation(message: "QR scanned — confirm sign-in on your Steam Mobile App.")
                    }

                    if !resp.refreshToken.isEmpty {
                        let resolvedAccount = resp.accountName.isEmpty ? (self.activeAccountNameHint ?? "Steam User") : resp.accountName
                        self.activeRefreshToken = resp.refreshToken
                        self.activeAccountNameHint = resolvedAccount
                        try await self.completeCMLogon(
                            accountName: resolvedAccount,
                            refreshToken: resp.refreshToken,
                            guardData: self.activeGuardData
                        )
                        return
                    }
                } catch SteamCMError.eresultError(let code, _) where code == SteamEResult.pending.rawValue {
                    continue
                } catch SteamCMError.eresultError(let code, _) where code == SteamEResult.expired.rawValue {
                    self.authState = .error("Login request expired. Please start again.")
                    return
                } catch {
                    self.authState = .error("Sign-in polling failed: \(error.localizedDescription)")
                    return
                }
            }
        }
    }

    private func completeCMLogon(accountName: String, refreshToken: String, guardData: String?) async throws {
        authState = .loggingIn
        let (header, resp) = try await connection.sendLogon(accountName: accountName, accessToken: refreshToken)
        let resolvedSteamID = header.steamID ?? resp.clientSuppliedSteamID
        self.accountName = accountName
        self.steamID = resolvedSteamID
        self.cellID = resp.cellID
        self.isReconnecting = false
        cancelReconnectOnly()

        let session = KeychainStore.SteamAccountSession(
            accountName: accountName,
            steamID: String(resolvedSteamID),
            refreshToken: refreshToken,
            guardData: guardData,
            savedAt: Date()
        )
        keychain.saveSteamSession(session)

        authState = .loggedIn(accountName: accountName, steamID: resolvedSteamID)

        // Probe Wallpaper Engine ownership softly in the background without failing login.
        Task { [weak self] in
            guard let self else { return }
            _ = await self.verifyWallpaperEngineOwnership()
        }
    }

    private func withReconnectRetry<T>(_ operation: () async throws -> T) async throws -> T {
        try await ensureConnected(forceReconnect: false)
        do {
            return try await operation()
        } catch let error as SteamCMError {
            switch error {
            case .disconnected, .notConnected:
                guard !isSigningOut else { throw error }
                try await ensureConnected(forceReconnect: true)
                return try await operation()
            default:
                throw error
            }
        }
    }

    private func ensureConnected(forceReconnect: Bool = false) async throws {
        if !forceReconnect, await connection.isSocketAlive {
            return
        }
        if let existing = inFlightReconnect {
            try await existing.value
            return
        }
        guard let token = activeRefreshToken, !token.isEmpty,
              let user = accountName ?? activeAccountNameHint else {
            throw SteamSessionError.notLoggedIn
        }

        isReconnecting = true
        let task = Task<Void, Error> { [weak self] in
            guard let self else { return }
            try await self.connection.connect()
            let (header, resp) = try await self.connection.sendLogon(accountName: user, accessToken: token)
            if let sid = header.steamID ?? (resp.clientSuppliedSteamID > 0 ? resp.clientSuppliedSteamID : nil) {
                self.steamID = sid
            }
            if resp.cellID != 0 {
                self.cellID = resp.cellID
            }
            self.isReconnecting = false
            self.authState = .loggedIn(accountName: user, steamID: self.steamID ?? 0)
        }
        inFlightReconnect = task
        defer { inFlightReconnect = nil }

        do {
            try await task.value
            cancelReconnectOnly()
        } catch {
            if Self.isPermanentAuthError(error) {
                keychain.deleteSteamSession()
                activeRefreshToken = nil
                isReconnecting = false
                cancelReconnectOnly()
                authState = .error("Steam session expired. Please sign in again.")
            } else {
                startReconnectLoop()
            }
            throw error
        }
    }

    private func startReconnectLoop() {
        guard reconnectTask == nil, !isSigningOut else { return }
        guard let token = activeRefreshToken, !token.isEmpty,
              let user = accountName ?? activeAccountNameHint else { return }

        isReconnecting = true
        let currentSteamID = steamID ?? 0
        if !isLoggedIn {
            authState = .loggedIn(accountName: user, steamID: currentSteamID)
        }

        reconnectTask = Task { [weak self] in
            defer { self?.reconnectTask = nil }
            let backoffSchedule: [UInt64] = [1, 2, 4, 8, 15]
            var attempt = 0

            while !Task.isCancelled {
                guard let self, !self.isSigningOut else { break }
                if await self.connection.isSocketAlive {
                    self.isReconnecting = false
                    break
                }

                let delay = backoffSchedule[min(attempt, backoffSchedule.count - 1)]
                attempt += 1
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                guard !Task.isCancelled, !self.isSigningOut else { break }

                do {
                    try await self.ensureConnected()
                    break
                } catch {
                    if Self.isPermanentAuthError(error) {
                        break
                    }
                }
            }
        }
    }

    private static func isPermanentAuthError(_ error: Error) -> Bool {
        if case SteamCMError.eresultError(let code, _) = error {
            return code == SteamEResult.invalidPassword.rawValue || code == SteamEResult.expired.rawValue
        }
        let message = error.localizedDescription
        return message.contains("EResult 5")
            || message.contains("Invalid password")
            || message.contains("EResult 27")
            || message.lowercased().contains("session expired")
    }

    private func handleLicenseList(_ list: CMsgClientLicenseList) {
        licensePackageIDs = Set(list.licenses.map(\.packageID))
        hasReceivedLicenseList = true
    }

    private func handleUnexpectedDisconnect(_ error: Error?) {
        guard !isSigningOut else { return }
        if case .loggedIn = authState, let token = activeRefreshToken, !token.isEmpty,
           (accountName ?? activeAccountNameHint) != nil {
            startReconnectLoop()
            return
        }
        if case .loggedIn = authState {
            let reason = error?.localizedDescription ?? "Connection lost."
            authState = .error("Disconnected from Steam: \(reason)")
        }
    }

    private func cancelPollingOnly() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    private func cancelReconnectOnly() {
        reconnectTask?.cancel()
        reconnectTask = nil
        inFlightReconnect?.cancel()
        inFlightReconnect = nil
    }
}
