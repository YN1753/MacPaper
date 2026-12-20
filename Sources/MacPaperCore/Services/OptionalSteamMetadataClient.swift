import Foundation

public struct SteamWorkshopMetadata: Codable, Equatable, Sendable {
    public let publishedFileID: String
    public let title: String?
    public let descriptionText: String?
    public let previewURL: URL?
    public let creatorAppID: String?
    public let tags: [String]
    public let timeUpdated: Date?

    public init(
        publishedFileID: String,
        title: String? = nil,
        descriptionText: String? = nil,
        previewURL: URL? = nil,
        creatorAppID: String? = nil,
        tags: [String] = [],
        timeUpdated: Date? = nil
    ) {
        self.publishedFileID = publishedFileID
        self.title = title
        self.descriptionText = descriptionText
        self.previewURL = previewURL
        self.creatorAppID = creatorAppID
        self.tags = tags
        self.timeUpdated = timeUpdated
    }
}

public enum SteamMetadataError: Error, LocalizedError, Sendable {
    case missingAPIKey
    case invalidResponse
    case httpError(statusCode: Int)
    case decodingFailed
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "No personal Steam Web API key configured in Keychain. MacPaper does not bundle or share any API key."
        case .invalidResponse:
            return "Steam Web API returned an unexpected response."
        case .httpError(let statusCode):
            return "Steam Web API returned HTTP status \(statusCode)."
        case .decodingFailed:
            return "Failed to parse Steam Workshop metadata response."
        case .networkError(let message):
            return "Network error while querying Steam Web API: \(message)"
        }
    }
}

/// Optional Steam Workshop metadata client.
/// MacPaper NEVER bundles, embeds, or shares any Steam Web API key.
/// Requests are sent ONLY when the user explicitly stores their own personal key in macOS Keychain.
public final class OptionalSteamMetadataClient: Sendable {
    public static let shared = OptionalSteamMetadataClient()
    public static let endpointURL = URL(string: "https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/")!
    private static let maxBatchSize = 50

    private let keychain: KeychainStore
    private let session: URLSession

    public init(keychain: KeychainStore = .shared, session: URLSession = .shared) {
        self.keychain = keychain
        self.session = session
    }

    public var hasConfiguredAPIKey: Bool {
        keychain.readAPIKey() != nil
    }

    public func fetchMetadata(workshopID: String) async throws -> SteamWorkshopMetadata? {
        let map = try await fetchMetadata(workshopIDs: [workshopID])
        return map[workshopID.trimmingCharacters(in: .whitespacesAndNewlines)]
    }

    public func fetchMetadata(workshopIDs: [String]) async throws -> [String: SteamWorkshopMetadata] {
        guard let apiKey = keychain.readAPIKey(), !apiKey.isEmpty else {
            throw SteamMetadataError.missingAPIKey
        }

        let cleanedIDs = Self.normalizeWorkshopIDs(workshopIDs)
        guard !cleanedIDs.isEmpty else {
            return [:]
        }

        var results: [String: SteamWorkshopMetadata] = [:]
        var index = 0
        while index < cleanedIDs.count {
            let end = min(index + Self.maxBatchSize, cleanedIDs.count)
            let batch = Array(cleanedIDs[index..<end])
            let batchResults = try await fetchBatch(batch, apiKey: apiKey)
            for (id, metadata) in batchResults {
                results[id] = metadata
            }
            index = end
        }
        return results
    }

    private func fetchBatch(_ ids: [String], apiKey: String) async throws -> [String: SteamWorkshopMetadata] {
        var request = URLRequest(url: Self.endpointURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 15

        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "key", value: apiKey),
            URLQueryItem(name: "itemcount", value: String(ids.count))
        ]
        for (idx, id) in ids.enumerated() {
            queryItems.append(URLQueryItem(name: "publishedfileids[\(idx)]", value: id))
        }

        var components = URLComponents()
        components.queryItems = queryItems
        guard let encodedBody = components.percentEncodedQuery else {
            throw SteamMetadataError.invalidResponse
        }
        request.httpBody = Data(encodedBody.utf8)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw SteamMetadataError.networkError(error.localizedDescription)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw SteamMetadataError.invalidResponse
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            throw SteamMetadataError.httpError(statusCode: httpResponse.statusCode)
        }

        return try Self.decodeResponse(data)
    }

    private static func normalizeWorkshopIDs(_ rawIDs: [String]) -> [String] {
        var seen = Set<String>()
        var normalized: [String] = []
        for raw in rawIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else { continue }
            if seen.insert(trimmed).inserted {
                normalized.append(trimmed)
            }
        }
        return normalized
    }

    static func decodeResponse(_ data: Data) throws -> [String: SteamWorkshopMetadata] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let details = response["publishedfiledetails"] as? [[String: Any]] else {
            throw SteamMetadataError.decodingFailed
        }

        var parsed: [String: SteamWorkshopMetadata] = [:]
        for item in details {
            let id: String
            if let str = item["publishedfileid"] as? String, !str.isEmpty {
                id = str
            } else if let num = item["publishedfileid"] as? NSNumber {
                id = num.stringValue
            } else {
                continue
            }
            let resultCode = (item["result"] as? NSNumber)?.intValue ?? 0
            guard resultCode == 1 else { continue }

            let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let descriptionText = item["description"] as? String
            let previewURLString = (item["preview_url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let previewURL = (previewURLString?.isEmpty == false) ? URL(string: previewURLString!) : nil

            let creatorAppID: String?
            if let num = item["creator_app_id"] as? NSNumber {
                creatorAppID = num.stringValue
            } else if let str = item["creator_app_id"] as? String {
                creatorAppID = str
            } else {
                creatorAppID = nil
            }

            var tags: [String] = []
            if let rawTags = item["tags"] as? [[String: Any]] {
                tags = rawTags.compactMap { entry in
                    guard let tag = entry["tag"] as? String, !tag.isEmpty else { return nil }
                    return tag
                }
            }

            let timeUpdated: Date?
            if let epoch = (item["time_updated"] as? NSNumber)?.doubleValue, epoch > 0 {
                timeUpdated = Date(timeIntervalSince1970: epoch)
            } else {
                timeUpdated = nil
            }

            parsed[id] = SteamWorkshopMetadata(
                publishedFileID: id,
                title: (title?.isEmpty == false) ? title : nil,
                descriptionText: descriptionText,
                previewURL: previewURL,
                creatorAppID: creatorAppID,
                tags: tags,
                timeUpdated: timeUpdated
            )
        }
        return parsed
    }
}
