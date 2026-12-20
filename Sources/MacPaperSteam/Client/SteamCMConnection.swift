import Foundation

public enum SteamCMError: Error, LocalizedError, Sendable {
    case notConnected
    case connectionFailed(String)
    case disconnected(String)
    case timeout(String)
    case eresultError(Int32, message: String?)
    case unexpectedResponse(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected:
            return "Not connected to Steam CM server."
        case .connectionFailed(let detail):
            return "Failed to connect to Steam CM server: \(detail)."
        case .disconnected(let detail):
            return "Disconnected from Steam CM server: \(detail)."
        case .timeout(let label):
            return "Steam request timed out: \(label)."
        case .eresultError(let code, let message):
            if let message, !message.isEmpty {
                return "\(SteamEResult.describe(code)): \(message)"
            }
            return SteamEResult.describe(code)
        case .unexpectedResponse(let detail):
            return "Unexpected Steam response: \(detail)."
        }
    }
}

/// Manages a WebSocket connection (`wss://<endpoint>/cmsocket/`) to Valve's CM network,
/// honoring system proxy settings via `URLSession`.
public actor SteamCMConnection {
    public static let fallbackEndpoints: [String] = [
        "cmp1-lax1.steamserver.net:443",
        "cmp2-lax1.steamserver.net:443",
        "cmp1-iad1.steamserver.net:443",
        "cmp1-ord1.steamserver.net:443",
        "cmp1-fra1.steamserver.net:443",
        "cmp1-sgp1.steamserver.net:443"
    ]

    public var onLogonResponse: (@Sendable (SteamPacket) -> Void)?
    public var onLicenseList: (@Sendable (CMsgClientLicenseList) -> Void)?
    public var onDisconnect: (@Sendable (Error?) -> Void)?

    public private(set) var steamID: UInt64 = 0
    public private(set) var clientSessionID: Int32 = 0
    public private(set) var connectedEndpoint: String?
    public private(set) var isConnected: Bool = false

    public var isSocketAlive: Bool {
        isConnected && webSocket != nil
    }

    private let session: URLSession
    private var webSocket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var nextJobID: UInt64 = 1
    private var nextDepotReqToken: UInt64 = 1
    private var pendingJobs: [UInt64: (cont: CheckedContinuation<SteamPacket, Error>, timeoutTask: Task<Void, Never>)] = [:]
    private var pendingLogon: (cont: CheckedContinuation<SteamPacket, Error>, timeoutTask: Task<Void, Never>)?
    private var pendingDepotKeyRequests: [UInt32: [(token: UInt64, cont: CheckedContinuation<CMsgClientGetDepotDecryptionKeyResponse, Error>, timeoutTask: Task<Void, Never>)]] = [:]

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 60 * 60 * 24 * 7
            config.waitsForConnectivity = true
            config.shouldUseExtendedBackgroundIdleMode = false
            self.session = URLSession(configuration: config)
        }
    }

    public func setCallbacks(
        onLogonResponse: (@Sendable (SteamPacket) -> Void)? = nil,
        onLicenseList: (@Sendable (CMsgClientLicenseList) -> Void)? = nil,
        onDisconnect: (@Sendable (Error?) -> Void)? = nil
    ) {
        self.onLogonResponse = onLogonResponse
        self.onLicenseList = onLicenseList
        self.onDisconnect = onDisconnect
    }

    public func setSessionIdentity(steamID: UInt64, clientSessionID: Int32) {
        self.steamID = steamID
        self.clientSessionID = clientSessionID
    }

    public func fetchCMEndpoints() async -> [String] {
        guard let url = URL(string: "https://api.steampowered.com/ISteamDirectory/GetCMListForConnect/v1/?cmtype=websockets&cellid=0") else {
            return Self.fallbackEndpoints
        }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return Self.fallbackEndpoints
            }
            struct Envelope: Decodable {
                struct ResponseBody: Decodable {
                    struct Server: Decodable {
                        let endpoint: String
                        let type: String?
                    }
                    let serverlist: [Server]
                }
                let response: ResponseBody
            }
            let decoded = try JSONDecoder().decode(Envelope.self, from: data)
            let endpoints = decoded.response.serverlist
                .filter { $0.type == nil || $0.type == "websockets" }
                .map(\.endpoint)
                .filter { !$0.isEmpty }
            if !endpoints.isEmpty {
                return Array(endpoints.prefix(8)) + Self.fallbackEndpoints
            }
        } catch {
            // Fall back to Valve's built-in CM hosts.
        }
        return Self.fallbackEndpoints
    }

    public func connect(preferredEndpoints: [String]? = nil) async throws {
        disconnect(notify: false)

        let candidates: [String]
        if let preferredEndpoints, !preferredEndpoints.isEmpty {
            candidates = preferredEndpoints
        } else {
            candidates = await fetchCMEndpoints()
        }

        let helloData = SteamPacket(
            emsg: .clientHello,
            header: CMsgProtoBufHeader(),
            body: CMsgClientHello(protocolVersion: SteamConstants.clientProtocolVersion).encode()
        ).encode()

        var lastError: String = "No CM endpoints reachable."
        for endpoint in candidates {
            guard let url = URL(string: "wss://\(endpoint)/cmsocket/") else { continue }
            let task = session.webSocketTask(with: url)
            task.maximumMessageSize = 16 * 1024 * 1024
            task.resume()
            do {
                try await withTimeout(seconds: 8, label: "ClientHello(\(endpoint))") {
                    try await task.send(.data(helloData))
                }
                // Confirm the server kept the socket open after ClientHello.
                try await withTimeout(seconds: 6, label: "ClientHelloPing(\(endpoint))") {
                    try await Self.awaitPing(on: task)
                }
                self.webSocket = task
                self.connectedEndpoint = endpoint
                self.isConnected = true
                startReceiveLoop(for: task)
                return
            } catch {
                task.cancel(with: .goingAway, reason: nil)
                lastError = "\(endpoint): \(error.localizedDescription)"
            }
        }
        throw SteamCMError.connectionFailed(lastError)
    }

    public func disconnect(notify: Bool = false) {
        let wasConnected = isConnected
        isConnected = false
        connectedEndpoint = nil

        heartbeatTask?.cancel()
        heartbeatTask = nil
        receiveTask?.cancel()
        receiveTask = nil

        if let ws = webSocket {
            webSocket = nil
            ws.cancel(with: .normalClosure, reason: nil)
        }

        let err = SteamCMError.disconnected("Connection closed.")
        failAllPending(with: err)

        if notify && wasConnected {
            onDisconnect?(err)
        }
    }

    public func startHeartbeat(intervalSeconds: Int32) {
        heartbeatTask?.cancel()
        let clamped = max(5, min(Int(intervalSeconds), 30))
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(clamped) * 1_000_000_000)
                guard !Task.isCancelled, let self else { break }
                guard await self.isSocketAlive else { break }
                await self.sendHeartbeatAndPing()
            }
        }
    }

    private func sendHeartbeatAndPing() async {
        guard isConnected, let ws = webSocket else { return }
        let packet = SteamPacket(
            emsg: .clientHeartBeat,
            header: CMsgProtoBufHeader(
                steamID: steamID,
                clientSessionID: clientSessionID
            ),
            body: Data()
        )
        do {
            try await send(packet)
        } catch {
            handleReceiveFailure(error)
            return
        }
        ws.sendPing { [weak self] error in
            guard let error, let self else { return }
            Task {
                await self.handleReceiveFailure(error)
            }
        }
    }

    private static func awaitPing(on task: URLSessionWebSocketTask) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume()
                }
            }
        }
    }

    public func send(_ packet: SteamPacket) async throws {
        guard isConnected, let ws = webSocket else {
            throw SteamCMError.notConnected
        }
        let encoded = packet.encode()
        try await ws.send(.data(encoded))
    }

    public func sendLogon(accountName: String = "", accessToken: String, timeoutSeconds: TimeInterval = 20) async throws -> (header: CMsgProtoBufHeader, response: CMsgClientLogonResponse) {
        guard isConnected else { throw SteamCMError.notConnected }

        if let existing = pendingLogon {
            pendingLogon = nil
            existing.timeoutTask.cancel()
            existing.cont.resume(throwing: SteamCMError.disconnected("Superseded by new logon attempt."))
        }

        let header = CMsgProtoBufHeader(
            steamID: SteamConstants.anonymousLogonSteamID,
            clientSessionID: 0
        )
        let body = CMsgClientLogon(accountName: accountName, accessToken: accessToken).encode()
        let packet = SteamPacket(emsg: .clientLogon, header: header, body: body)

        let responsePacket: SteamPacket = try await sendLogonAndWait(packet: packet, timeoutSeconds: timeoutSeconds)

        let resp = try CMsgClientLogonResponse.decode(responsePacket.body)
        let eresult = resp.eresult != 0 ? resp.eresult : (responsePacket.header.eresult ?? 0)
        if eresult != SteamEResult.ok.rawValue {
            throw SteamCMError.eresultError(eresult, message: responsePacket.header.errorMessage)
        }

        if let sid = responsePacket.header.steamID, sid != 0 {
            self.steamID = sid
        }
        if let sess = responsePacket.header.clientSessionID {
            self.clientSessionID = sess
        }
        startHeartbeat(intervalSeconds: resp.heartbeatSeconds > 0 ? resp.heartbeatSeconds : 9)
        return (responsePacket.header, resp)
    }

    public func sendLogOff() async {
        guard isConnected else { return }
        let packet = SteamPacket(
            emsg: .clientLogOff,
            header: CMsgProtoBufHeader(steamID: steamID, clientSessionID: clientSessionID),
            body: Data()
        )
        try? await send(packet)
    }

    public func callServiceMethod(
        jobName: String,
        body: Data,
        authenticated: Bool,
        timeoutSeconds: TimeInterval = 20
    ) async throws -> Data {
        guard isConnected else { throw SteamCMError.notConnected }

        let jobID = allocateJobID()
        let emsg: EMsg = authenticated ? .serviceMethodCallFromClient : .serviceMethodCallFromClientNonAuthed
        var header = CMsgProtoBufHeader(
            jobIDSource: jobID,
            targetJobName: jobName
        )
        if authenticated {
            header.steamID = steamID
            header.clientSessionID = clientSessionID
        }
        let packet = SteamPacket(emsg: emsg, header: header, body: body)

        let response = try await sendWithJobWait(jobID: jobID, packet: packet, label: jobName, timeoutSeconds: timeoutSeconds)
        if let eresult = response.header.eresult, eresult != 0, eresult != SteamEResult.ok.rawValue {
            throw SteamCMError.eresultError(eresult, message: response.header.errorMessage)
        }
        return response.body
    }

    public func getDepotDecryptionKey(depotID: UInt32, appID: UInt32, timeoutSeconds: TimeInterval = 20) async throws -> Data {
        guard isConnected else { throw SteamCMError.notConnected }
        let packet = SteamPacket(
            emsg: .clientGetDepotDecryptionKey,
            header: CMsgProtoBufHeader(steamID: steamID, clientSessionID: clientSessionID),
            body: CMsgClientGetDepotDecryptionKey(depotID: depotID, appID: appID).encode()
        )

        let response: CMsgClientGetDepotDecryptionKeyResponse = try await sendDepotKeyAndWait(
            depotID: depotID,
            packet: packet,
            timeoutSeconds: timeoutSeconds
        )

        guard response.eresult == SteamEResult.ok.rawValue else {
            throw SteamCMError.eresultError(response.eresult, message: nil)
        }
        return response.depotEncryptionKey
    }

    // MARK: - Private helpers

    private func allocateJobID() -> UInt64 {
        let id = nextJobID
        nextJobID &+= 1
        if nextJobID == 0 || nextJobID == UInt64.max {
            nextJobID = 1
        }
        return id
    }

    private func sendLogonAndWait(packet: SteamPacket, timeoutSeconds: TimeInterval) async throws -> SteamPacket {
        let clamped = max(1, timeoutSeconds)
        return try await withCheckedThrowingContinuation { cont in
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(clamped * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                await self.resumePendingLogon(with: .failure(SteamCMError.timeout("ClientLogon")))
            }
            self.pendingLogon = (cont, timeoutTask)
            Task {
                do {
                    try await self.send(packet)
                } catch {
                    self.resumePendingLogon(with: .failure(error))
                }
            }
        }
    }

    private func sendDepotKeyAndWait(depotID: UInt32, packet: SteamPacket, timeoutSeconds: TimeInterval) async throws -> CMsgClientGetDepotDecryptionKeyResponse {
        let clamped = max(1, timeoutSeconds)
        let token = nextDepotReqToken
        nextDepotReqToken &+= 1
        return try await withCheckedThrowingContinuation { cont in
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(clamped * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                await self.failDepotKeyRequest(depotID: depotID, token: token, with: SteamCMError.timeout("GetDepotDecryptionKey(\(depotID))"))
            }
            self.pendingDepotKeyRequests[depotID, default: []].append((token, cont, timeoutTask))
            Task {
                do {
                    try await self.send(packet)
                } catch {
                    self.failDepotKeyRequest(depotID: depotID, token: token, with: error)
                }
            }
        }
    }

    private func sendJobAndWait(jobID: UInt64, packet: SteamPacket, label: String, timeoutSeconds: TimeInterval) async throws -> SteamPacket {
        let clamped = max(1, timeoutSeconds)
        return try await withCheckedThrowingContinuation { cont in
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(clamped * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                await self.failJob(jobID: jobID, with: SteamCMError.timeout(label))
            }
            self.pendingJobs[jobID] = (cont, timeoutTask)
            Task {
                do {
                    try await self.send(packet)
                } catch {
                    self.failJob(jobID: jobID, with: error)
                }
            }
        }
    }

    private func failJob(jobID: UInt64, with error: Error) {
        if let entry = pendingJobs.removeValue(forKey: jobID) {
            entry.timeoutTask.cancel()
            entry.cont.resume(throwing: error)
        }
    }

    private func sendWithJobWait(
        jobID: UInt64,
        packet: SteamPacket,
        label: String,
        timeoutSeconds: TimeInterval
    ) async throws -> SteamPacket {
        try await sendJobAndWait(jobID: jobID, packet: packet, label: label, timeoutSeconds: timeoutSeconds)
    }

    private func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        label: String,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(1, seconds) * 1_000_000_000))
                throw SteamCMError.timeout(label)
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else {
                throw SteamCMError.timeout(label)
            }
            return result
        }
    }

    private func startReceiveLoop(for task: URLSessionWebSocketTask) {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    guard let self else { break }
                    let data: Data
                    switch message {
                    case .data(let d):
                        data = d
                    case .string(let s):
                        data = Data(s.utf8)
                    @unknown default:
                        continue
                    }
                    await self.handleRawFrame(data)
                } catch {
                    guard let self else { break }
                    if !Task.isCancelled {
                        await self.handleReceiveFailure(error)
                    }
                    break
                }
            }
        }
    }

    private func handleReceiveFailure(_ error: Error) {
        guard isConnected else { return }
        isConnected = false
        heartbeatTask?.cancel()
        heartbeatTask = nil
        webSocket = nil
        let wrapped = SteamCMError.disconnected(error.localizedDescription)
        failAllPending(with: wrapped)
        onDisconnect?(wrapped)
    }

    private func handleRawFrame(_ data: Data) {
        guard let packet = try? SteamPacket.decode(data) else {
            return
        }
        handleDecodedPacket(packet)
    }

    private func handleDecodedPacket(_ packet: SteamPacket) {
        switch packet.emsg {
        case .multi:
            if let multi = try? CMsgMulti.decode(packet.body),
               let subPackets = try? multi.unpackPackets() {
                for sub in subPackets {
                    handleRawFrame(sub)
                }
            }

        case .serviceMethodResponse:
            if let target = packet.header.jobIDTarget, let entry = pendingJobs.removeValue(forKey: target) {
                entry.timeoutTask.cancel()
                entry.cont.resume(returning: packet)
            }

        case .clientLogOnResponse:
            resumePendingLogon(with: .success(packet))
            onLogonResponse?(packet)

        case .clientLicenseList:
            if let list = try? CMsgClientLicenseList.decode(packet.body) {
                onLicenseList?(list)
            }

        case .clientGetDepotDecryptionKeyResponse:
            if let resp = try? CMsgClientGetDepotDecryptionKeyResponse.decode(packet.body) {
                if let entries = pendingDepotKeyRequests.removeValue(forKey: resp.depotID) {
                    for entry in entries {
                        entry.timeoutTask.cancel()
                        entry.cont.resume(returning: resp)
                    }
                } else if pendingDepotKeyRequests.count == 1,
                          let onlyKey = pendingDepotKeyRequests.keys.first,
                          let entries = pendingDepotKeyRequests.removeValue(forKey: onlyKey) {
                    for entry in entries {
                        entry.timeoutTask.cancel()
                        entry.cont.resume(returning: resp)
                    }
                }
            }

        default:
            if let target = packet.header.jobIDTarget, let entry = pendingJobs.removeValue(forKey: target) {
                entry.timeoutTask.cancel()
                entry.cont.resume(returning: packet)
            }
        }
    }

    private func resumePendingLogon(with result: Result<SteamPacket, Error>) {
        guard let entry = pendingLogon else { return }
        pendingLogon = nil
        entry.timeoutTask.cancel()
        switch result {
        case .success(let value): entry.cont.resume(returning: value)
        case .failure(let error): entry.cont.resume(throwing: error)
        }
    }

    private func failDepotKeyRequest(depotID: UInt32, token: UInt64, with error: Error) {
        guard var entries = pendingDepotKeyRequests[depotID],
              let idx = entries.firstIndex(where: { $0.token == token }) else { return }
        let entry = entries.remove(at: idx)
        if entries.isEmpty {
            pendingDepotKeyRequests.removeValue(forKey: depotID)
        } else {
            pendingDepotKeyRequests[depotID] = entries
        }
        entry.timeoutTask.cancel()
        entry.cont.resume(throwing: error)
    }

    private func failAllPending(with error: Error) {
        resumePendingLogon(with: .failure(error))
        let jobs = pendingJobs
        pendingJobs.removeAll()
        for (_, entry) in jobs {
            entry.timeoutTask.cancel()
            entry.cont.resume(throwing: error)
        }
        let depotReqs = pendingDepotKeyRequests
        pendingDepotKeyRequests.removeAll()
        for (_, entries) in depotReqs {
            for entry in entries {
                entry.timeoutTask.cancel()
                entry.cont.resume(throwing: error)
            }
        }
    }
}
