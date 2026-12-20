import Foundation

public enum SteamConstants {
    public static let wallpaperEngineAppID: UInt32 = 431_960
    public static let wallpaperEngineDepotID: UInt32 = 431_960
    public static let anonymousLogonSteamID: UInt64 = 0x0110_0001_0000_0000
    public static let clientProtocolVersion: UInt32 = 65_580
    public static let clientPackageVersion: UInt32 = 1_771
    public static let macOS14OSType: Int32 = -102
}

public enum SteamEResult: Int32, Sendable, Equatable {
    case ok = 1
    case fail = 2
    case noConnection = 3
    case invalidPassword = 5
    case loggedInElsewhere = 6
    case invalidParam = 8
    case fileNotFound = 9
    case busy = 10
    case invalidState = 11
    case accessDenied = 15
    case timeout = 16
    case banned = 17
    case accountNotFound = 18
    case serviceUnavailable = 20
    case notLoggedOn = 21
    case pending = 22
    case expired = 27
    case rateLimitExceeded = 84
    case accountLoginDeniedNeedTwoFactor = 85
    case accountLogonDenied = 63
    case twoFactorCodeMismatch = 88
    case invalidLoginAuthCode = 65
    case accountLoginDeniedThrottle = 87

    public static func describe(_ raw: Int32) -> String {
        switch raw {
        case 1: return "OK"
        case 2: return "Generic failure (EResult 2)"
        case 5: return "Invalid password"
        case 6: return "Logged in elsewhere"
        case 9: return "Item or manifest not found"
        case 15: return "Access denied (check Wallpaper Engine ownership)"
        case 16: return "Request timed out"
        case 18: return "Account not found"
        case 20: return "Steam service unavailable"
        case 21: return "Not logged on"
        case 27: return "Session or request expired"
        case 63: return "Steam Guard email code required"
        case 65: return "Invalid Steam Guard email code"
        case 84: return "Rate limit exceeded — please wait and retry"
        case 85: return "Two-factor authenticator code required"
        case 87: return "Login throttled by Steam — please wait before retrying"
        case 88: return "Invalid two-factor authenticator code"
        default: return "Steam error (EResult \(raw))"
        }
    }
}

public enum SteamGuardConfirmationType: Int32, Sendable, Equatable {
    case unknown = 0
    case none = 1
    case emailCode = 2
    case deviceCode = 3
    case deviceConfirmation = 4
    case emailConfirmation = 5
    case machineToken = 6
    case legacyMachineAuth = 7
}

public struct SteamAllowedConfirmation: Sendable, Equatable {
    public var confirmationType: SteamGuardConfirmationType
    public var associatedMessage: String

    public init(confirmationType: SteamGuardConfirmationType, associatedMessage: String = "") {
        self.confirmationType = confirmationType
        self.associatedMessage = associatedMessage
    }

    static func decode(_ data: Data) throws -> SteamAllowedConfirmation {
        var typeRaw: Int32 = 0
        var message = ""
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: typeRaw = try reader.readInt32()
            case 2: message = try reader.readString()
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return SteamAllowedConfirmation(
            confirmationType: SteamGuardConfirmationType(rawValue: typeRaw) ?? .unknown,
            associatedMessage: message
        )
    }
}

// MARK: - Authentication Service Messages

public struct AuthGetPasswordRSAPublicKeyRequest: Sendable {
    public var accountName: String
    public init(accountName: String) { self.accountName = accountName }
    public func encode() -> Data {
        var w = ProtobufWriter()
        w.writeStringField(1, value: accountName)
        return w.data
    }
}

public struct AuthGetPasswordRSAPublicKeyResponse: Sendable {
    public var publicKeyMod: String = ""
    public var publicKeyExp: String = ""
    public var timestamp: UInt64 = 0

    public static func decode(_ data: Data) throws -> AuthGetPasswordRSAPublicKeyResponse {
        var resp = AuthGetPasswordRSAPublicKeyResponse()
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: resp.publicKeyMod = try reader.readString()
            case 2: resp.publicKeyExp = try reader.readString()
            case 3: resp.timestamp = try reader.readUInt64()
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return resp
    }
}

public struct AuthDeviceDetails: Sendable {
    public var deviceFriendlyName: String
    public var platformType: Int32
    public var osType: Int32
    public var gamingDeviceType: UInt32

    public init(
        deviceFriendlyName: String = "MacPaper (macOS)",
        platformType: Int32 = 1, // EAuthTokenPlatformType.SteamClient
        osType: Int32 = SteamConstants.macOS14OSType,
        gamingDeviceType: UInt32 = 1
    ) {
        self.deviceFriendlyName = deviceFriendlyName
        self.platformType = platformType
        self.osType = osType
        self.gamingDeviceType = gamingDeviceType
    }

    public func encode() -> Data {
        var w = ProtobufWriter()
        w.writeStringField(1, value: deviceFriendlyName)
        w.writeInt32Field(2, value: platformType)
        w.writeInt32Field(3, value: osType)
        w.writeUInt32Field(4, value: gamingDeviceType)
        return w.data
    }
}

public struct AuthBeginViaQRRequest: Sendable {
    public var deviceFriendlyName: String
    public var platformType: Int32
    public var deviceDetails: AuthDeviceDetails
    public var websiteID: String

    public init(
        deviceFriendlyName: String = "MacPaper (macOS)",
        platformType: Int32 = 1,
        deviceDetails: AuthDeviceDetails = AuthDeviceDetails(),
        websiteID: String = "Unknown"
    ) {
        self.deviceFriendlyName = deviceFriendlyName
        self.platformType = platformType
        self.deviceDetails = deviceDetails
        self.websiteID = websiteID
    }

    public func encode() -> Data {
        var w = ProtobufWriter()
        w.writeStringField(1, value: deviceFriendlyName)
        w.writeInt32Field(2, value: platformType)
        w.writeBytesField(3, value: deviceDetails.encode())
        w.writeStringField(4, value: websiteID)
        return w.data
    }
}

public struct AuthBeginViaQRResponse: Sendable {
    public var clientID: UInt64 = 0
    public var challengeURL: String = ""
    public var requestID: Data = Data()
    public var interval: Float = 5.0
    public var allowedConfirmations: [SteamAllowedConfirmation] = []
    public var version: Int32 = 0

    public static func decode(_ data: Data) throws -> AuthBeginViaQRResponse {
        var resp = AuthBeginViaQRResponse()
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: resp.clientID = try reader.readUInt64()
            case 2: resp.challengeURL = try reader.readString()
            case 3: resp.requestID = try reader.readBytes()
            case 4: resp.interval = try reader.readFloat()
            case 5: resp.allowedConfirmations.append(try SteamAllowedConfirmation.decode(reader.readBytes()))
            case 6: resp.version = try reader.readInt32()
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return resp
    }
}

public struct AuthBeginViaCredentialsRequest: Sendable {
    public var deviceFriendlyName: String
    public var accountName: String
    public var encryptedPassword: String
    public var encryptionTimestamp: UInt64
    public var rememberLogin: Bool
    public var platformType: Int32
    public var persistence: Int32
    public var websiteID: String
    public var deviceDetails: AuthDeviceDetails
    public var guardData: String?

    public init(
        deviceFriendlyName: String = "MacPaper (macOS)",
        accountName: String,
        encryptedPassword: String,
        encryptionTimestamp: UInt64,
        rememberLogin: Bool = true,
        platformType: Int32 = 1,
        persistence: Int32 = 1,
        websiteID: String = "Unknown",
        deviceDetails: AuthDeviceDetails = AuthDeviceDetails(),
        guardData: String? = nil
    ) {
        self.deviceFriendlyName = deviceFriendlyName
        self.accountName = accountName
        self.encryptedPassword = encryptedPassword
        self.encryptionTimestamp = encryptionTimestamp
        self.rememberLogin = rememberLogin
        self.platformType = platformType
        self.persistence = persistence
        self.websiteID = websiteID
        self.deviceDetails = deviceDetails
        self.guardData = guardData
    }

    public func encode() -> Data {
        var w = ProtobufWriter()
        w.writeStringField(1, value: deviceFriendlyName)
        w.writeStringField(2, value: accountName)
        w.writeStringField(3, value: encryptedPassword)
        w.writeUInt64Field(4, value: encryptionTimestamp)
        w.writeBoolField(5, value: rememberLogin)
        w.writeInt32Field(6, value: platformType)
        w.writeInt32Field(7, value: persistence)
        w.writeStringField(8, value: websiteID)
        w.writeBytesField(9, value: deviceDetails.encode())
        if let guardData, !guardData.isEmpty {
            w.writeStringField(10, value: guardData)
        }
        return w.data
    }
}

public struct AuthBeginViaCredentialsResponse: Sendable {
    public var clientID: UInt64 = 0
    public var requestID: Data = Data()
    public var interval: Float = 5.0
    public var allowedConfirmations: [SteamAllowedConfirmation] = []
    public var steamID: UInt64 = 0
    public var weakToken: String = ""
    public var agreementSessionURL: String = ""
    public var extendedErrorMessage: String = ""

    public static func decode(_ data: Data) throws -> AuthBeginViaCredentialsResponse {
        var resp = AuthBeginViaCredentialsResponse()
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: resp.clientID = try reader.readUInt64()
            case 2: resp.requestID = try reader.readBytes()
            case 3: resp.interval = try reader.readFloat()
            case 4: resp.allowedConfirmations.append(try SteamAllowedConfirmation.decode(reader.readBytes()))
            case 5: resp.steamID = try reader.readUInt64()
            case 6: resp.weakToken = try reader.readString()
            case 7: resp.agreementSessionURL = try reader.readString()
            case 8: resp.extendedErrorMessage = try reader.readString()
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return resp
    }
}

public struct AuthUpdateWithSteamGuardCodeRequest: Sendable {
    public var clientID: UInt64
    public var steamID: UInt64
    public var code: String
    public var codeType: SteamGuardConfirmationType

    public init(clientID: UInt64, steamID: UInt64, code: String, codeType: SteamGuardConfirmationType) {
        self.clientID = clientID
        self.steamID = steamID
        self.code = code
        self.codeType = codeType
    }

    public func encode() -> Data {
        var w = ProtobufWriter()
        w.writeUInt64Field(1, value: clientID)
        w.writeFixed64Field(2, value: steamID)
        w.writeStringField(3, value: code)
        w.writeInt32Field(4, value: codeType.rawValue)
        return w.data
    }
}

public struct AuthPollStatusRequest: Sendable {
    public var clientID: UInt64
    public var requestID: Data
    public var tokenToRevoke: UInt64?

    public init(clientID: UInt64, requestID: Data, tokenToRevoke: UInt64? = nil) {
        self.clientID = clientID
        self.requestID = requestID
        self.tokenToRevoke = tokenToRevoke
    }

    public func encode() -> Data {
        var w = ProtobufWriter()
        w.writeUInt64Field(1, value: clientID)
        w.writeBytesField(2, value: requestID)
        if let tokenToRevoke {
            w.writeFixed64Field(3, value: tokenToRevoke)
        }
        return w.data
    }
}

public struct AuthPollStatusResponse: Sendable {
    public var newClientID: UInt64 = 0
    public var newChallengeURL: String = ""
    public var refreshToken: String = ""
    public var accessToken: String = ""
    public var hadRemoteInteraction: Bool = false
    public var accountName: String = ""
    public var newGuardData: String = ""
    public var agreementSessionURL: String = ""

    public static func decode(_ data: Data) throws -> AuthPollStatusResponse {
        var resp = AuthPollStatusResponse()
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: resp.newClientID = try reader.readUInt64()
            case 2: resp.newChallengeURL = try reader.readString()
            case 3: resp.refreshToken = try reader.readString()
            case 4: resp.accessToken = try reader.readString()
            case 5: resp.hadRemoteInteraction = try reader.readBool()
            case 6: resp.accountName = try reader.readString()
            case 7: resp.newGuardData = try reader.readString()
            case 8: resp.agreementSessionURL = try reader.readString()
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return resp
    }
}

// MARK: - Client Logon & Licenses

public struct CMsgClientHello: Sendable {
    public var protocolVersion: UInt32

    public init(protocolVersion: UInt32 = SteamConstants.clientProtocolVersion) {
        self.protocolVersion = protocolVersion
    }

    public func encode() -> Data {
        var w = ProtobufWriter()
        w.writeUInt32Field(1, value: protocolVersion)
        return w.data
    }
}

public struct CMsgClientLogon: Sendable {
    public var protocolVersion: UInt32
    public var cellID: UInt32
    public var clientPackageVersion: UInt32
    public var clientLanguage: String
    public var clientOSType: UInt32
    public var shouldRememberPassword: Bool
    public var accountName: String
    public var machineName: String
    public var supportsRateLimitResponse: Bool
    public var accessToken: String

    public init(
        protocolVersion: UInt32 = SteamConstants.clientProtocolVersion,
        cellID: UInt32 = 0,
        clientPackageVersion: UInt32 = SteamConstants.clientPackageVersion,
        clientLanguage: String = "english",
        clientOSType: UInt32 = UInt32(bitPattern: SteamConstants.macOS14OSType),
        shouldRememberPassword: Bool = true,
        accountName: String = "",
        machineName: String = "MacPaper",
        supportsRateLimitResponse: Bool = true,
        accessToken: String
    ) {
        self.protocolVersion = protocolVersion
        self.cellID = cellID
        self.clientPackageVersion = clientPackageVersion
        self.clientLanguage = clientLanguage
        self.clientOSType = clientOSType
        self.shouldRememberPassword = shouldRememberPassword
        self.accountName = accountName
        self.machineName = machineName
        self.supportsRateLimitResponse = supportsRateLimitResponse
        self.accessToken = accessToken
    }

    public func encode() -> Data {
        var w = ProtobufWriter()
        w.writeUInt32Field(1, value: protocolVersion)
        w.writeUInt32Field(3, value: cellID)
        w.writeUInt32Field(5, value: clientPackageVersion)
        w.writeStringField(6, value: clientLanguage)
        w.writeUInt32Field(7, value: clientOSType)
        w.writeBoolField(8, value: shouldRememberPassword)
        if !accountName.isEmpty {
            w.writeStringField(50, value: accountName)
        }
        w.writeStringField(96, value: machineName)
        w.writeBoolField(102, value: supportsRateLimitResponse)
        w.writeStringField(108, value: accessToken)
        return w.data
    }
}

public struct CMsgClientLogonResponse: Sendable {
    public var eresult: Int32 = 0
    public var legacyOutOfGameHeartbeatSeconds: Int32 = 0
    public var heartbeatSeconds: Int32 = 9
    public var cellID: UInt32 = 0
    public var ipCountryCode: String = ""
    public var clientSuppliedSteamID: UInt64 = 0

    public static func decode(_ data: Data) throws -> CMsgClientLogonResponse {
        var resp = CMsgClientLogonResponse()
        var hasModernHeartbeat = false
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: resp.eresult = try reader.readInt32()
            case 2:
                let legacy = try reader.readInt32()
                resp.legacyOutOfGameHeartbeatSeconds = legacy
                if !hasModernHeartbeat && legacy > 0 {
                    resp.heartbeatSeconds = legacy
                }
            case 3:
                let modern = try reader.readInt32()
                if modern > 0 {
                    resp.heartbeatSeconds = modern
                    hasModernHeartbeat = true
                }
            case 7: resp.cellID = try reader.readUInt32()
            case 20:
                if field.wireType == 1 {
                    resp.clientSuppliedSteamID = try reader.readFixed64()
                } else {
                    try reader.skipField(wireType: field.wireType)
                }
            case 21: resp.ipCountryCode = try reader.readString()
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return resp
    }
}

public struct SteamLicense: Sendable, Equatable {
    public var packageID: UInt32 = 0
    public var flags: UInt32 = 0
    public var licenseType: UInt32 = 0
    public var changeNumber: Int32 = 0
    public var ownerID: UInt32 = 0

    static func decode(_ data: Data) throws -> SteamLicense {
        var license = SteamLicense()
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: license.packageID = try reader.readUInt32()
            case 7: license.flags = try reader.readUInt32()
            case 9: license.licenseType = try reader.readUInt32()
            case 11: license.changeNumber = try reader.readInt32()
            case 12: license.ownerID = try reader.readUInt32()
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return license
    }
}

public struct CMsgClientLicenseList: Sendable {
    public var eresult: Int32 = 1
    public var licenses: [SteamLicense] = []

    public static func decode(_ data: Data) throws -> CMsgClientLicenseList {
        var list = CMsgClientLicenseList()
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: list.eresult = try reader.readInt32()
            case 2: list.licenses.append(try SteamLicense.decode(reader.readBytes()))
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return list
    }
}

// MARK: - PublishedFile (Workshop)

public struct PublishedFileGetUserFilesRequest: Sendable {
    public var steamID: UInt64
    public var appID: UInt32
    public var page: UInt32
    public var numPerPage: UInt32
    public var type: String
    public var returnVoteData: Bool
    public var returnTags: Bool
    public var returnKVTags: Bool
    public var returnPreviews: Bool
    public var returnChildren: Bool
    public var returnShortDescription: Bool

    public init(
        steamID: UInt64,
        appID: UInt32 = SteamConstants.wallpaperEngineAppID,
        page: UInt32 = 1,
        numPerPage: UInt32 = 50,
        type: String = "mysubscriptions",
        returnVoteData: Bool = false,
        returnTags: Bool = true,
        returnKVTags: Bool = false,
        returnPreviews: Bool = false,
        returnChildren: Bool = true,
        returnShortDescription: Bool = true
    ) {
        self.steamID = steamID
        self.appID = appID
        self.page = page
        self.numPerPage = numPerPage
        self.type = type
        self.returnVoteData = returnVoteData
        self.returnTags = returnTags
        self.returnKVTags = returnKVTags
        self.returnPreviews = returnPreviews
        self.returnChildren = returnChildren
        self.returnShortDescription = returnShortDescription
    }

    public func encode() -> Data {
        var w = ProtobufWriter()
        w.writeFixed64Field(1, value: steamID)
        w.writeUInt32Field(2, value: appID)
        w.writeUInt32Field(4, value: page)
        w.writeUInt32Field(5, value: numPerPage)
        w.writeStringField(6, value: type)
        w.writeBoolField(19, value: returnVoteData)
        w.writeBoolField(20, value: returnTags)
        w.writeBoolField(21, value: returnKVTags)
        w.writeBoolField(22, value: returnPreviews)
        w.writeBoolField(23, value: returnChildren)
        w.writeBoolField(24, value: returnShortDescription)
        return w.data
    }
}

public struct PublishedFileGetDetailsRequest: Sendable {
    public var publishedFileIDs: [UInt64]
    public var includeTags: Bool
    public var includeChildren: Bool
    public var appID: UInt32

    public init(
        publishedFileIDs: [UInt64],
        includeTags: Bool = true,
        includeChildren: Bool = true,
        appID: UInt32 = SteamConstants.wallpaperEngineAppID
    ) {
        self.publishedFileIDs = publishedFileIDs
        self.includeTags = includeTags
        self.includeChildren = includeChildren
        self.appID = appID
    }

    public func encode() -> Data {
        var w = ProtobufWriter()
        for id in publishedFileIDs {
            w.writeFixed64Field(1, value: id)
        }
        w.writeBoolField(2, value: includeTags)
        w.writeBoolField(4, value: includeChildren)
        w.writeUInt32Field(14, value: appID)
        return w.data
    }
}

public struct PublishedFileDetails: Sendable, Equatable {
    public var result: UInt32 = 0
    public var publishedFileID: UInt64 = 0
    public var creatorAppID: UInt32 = 0
    public var consumerAppID: UInt32 = 0
    public var fileSize: UInt64 = 0
    public var fileURL: String = ""
    public var previewURL: String = ""
    public var hcontentFile: UInt64 = 0
    public var hcontentPreview: UInt64 = 0
    public var title: String = ""
    public var fileDescription: String = ""
    public var shortDescription: String = ""
    public var timeUpdated: UInt32 = 0
    public var fileType: UInt32 = 0
    public var tags: [String] = []
    public var children: [UInt64] = []
    public var timeSubscribed: UInt32 = 0

    public static func decode(_ data: Data) throws -> PublishedFileDetails {
        var details = PublishedFileDetails()
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: details.result = try reader.readUInt32()
            case 2:
                details.publishedFileID = field.wireType == 1 ? try reader.readFixed64() : try reader.readUInt64()
            case 4: details.creatorAppID = try reader.readUInt32()
            case 5: details.consumerAppID = try reader.readUInt32()
            case 8:
                details.fileSize = field.wireType == 1 ? try reader.readFixed64() : try reader.readUInt64()
            case 10: details.fileURL = try reader.readString()
            case 11: details.previewURL = try reader.readString()
            case 14:
                details.hcontentFile = field.wireType == 1 ? try reader.readFixed64() : try reader.readUInt64()
            case 15:
                details.hcontentPreview = field.wireType == 1 ? try reader.readFixed64() : try reader.readUInt64()
            case 16: details.title = try reader.readString()
            case 17: details.fileDescription = try reader.readString()
            case 18: details.shortDescription = try reader.readString()
            case 20: details.timeUpdated = try reader.readUInt32()
            case 34: details.fileType = try reader.readUInt32()
            case 52:
                let tagData = try reader.readBytes()
                if let tag = try decodeTag(tagData), !tag.isEmpty {
                    details.tags.append(tag)
                }
            case 53:
                let childData = try reader.readBytes()
                if let childID = try decodeChildID(childData) {
                    details.children.append(childID)
                }
            case 56: details.timeSubscribed = try reader.readUInt32()
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return details
    }

    private static func decodeTag(_ data: Data) throws -> String? {
        var tag: String?
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: tag = try reader.readString()
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return tag
    }

    private static func decodeChildID(_ data: Data) throws -> UInt64? {
        var id: UInt64?
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1:
                id = field.wireType == 1 ? try reader.readFixed64() : try reader.readUInt64()
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return id
    }
}

public struct PublishedFileGetUserFilesResponse: Sendable {
    public var total: UInt32 = 0
    public var startIndex: UInt32 = 0
    public var items: [PublishedFileDetails] = []

    public static func decode(_ data: Data) throws -> PublishedFileGetUserFilesResponse {
        var resp = PublishedFileGetUserFilesResponse()
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: resp.total = try reader.readUInt32()
            case 2: resp.startIndex = try reader.readUInt32()
            case 3: resp.items.append(try PublishedFileDetails.decode(reader.readBytes()))
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return resp
    }
}

public struct PublishedFileGetDetailsResponse: Sendable {
    public var items: [PublishedFileDetails] = []

    public static func decode(_ data: Data) throws -> PublishedFileGetDetailsResponse {
        var resp = PublishedFileGetDetailsResponse()
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: resp.items.append(try PublishedFileDetails.decode(reader.readBytes()))
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return resp
    }
}

// MARK: - Workshop Browse & Subscribe

public enum SteamWorkshopQueryType: UInt32, Sendable, CaseIterable, Identifiable {
    case trend = 3
    case mostSubscribed = 9
    case topRated = 0
    case latest = 1
    case recentlyUpdated = 21
    case textSearch = 12

    public var id: UInt32 { rawValue }

    public var displayName: String {
        switch self {
        case .trend: return "热门趋势"
        case .mostSubscribed: return "最多订阅"
        case .topRated: return "评分最高"
        case .latest: return "最新发布"
        case .recentlyUpdated: return "最近更新"
        case .textSearch: return "搜索结果"
        }
    }
}

public struct PublishedFileQueryFilesRequest: Sendable {
    public var queryType: UInt32
    public var page: UInt32
    public var numPerPage: UInt32
    public var appID: UInt32
    public var requiredTags: [String]
    public var excludedTags: [String]
    public var matchAllTags: Bool
    public var searchText: String
    public var days: UInt32
    public var returnVoteData: Bool
    public var returnTags: Bool
    public var returnPreviews: Bool
    public var returnChildren: Bool
    public var returnShortDescription: Bool
    public var returnDetails: Bool
    public var cursor: String

    public init(
        queryType: UInt32 = SteamWorkshopQueryType.trend.rawValue,
        page: UInt32 = 1,
        numPerPage: UInt32 = 30,
        appID: UInt32 = SteamConstants.wallpaperEngineAppID,
        requiredTags: [String] = [],
        excludedTags: [String] = [],
        matchAllTags: Bool = true,
        searchText: String = "",
        days: UInt32 = 7,
        returnVoteData: Bool = true,
        returnTags: Bool = true,
        returnPreviews: Bool = true,
        returnChildren: Bool = true,
        returnShortDescription: Bool = true,
        returnDetails: Bool = true,
        cursor: String = "*"
    ) {
        self.queryType = queryType
        self.page = page
        self.numPerPage = numPerPage
        self.appID = appID
        self.requiredTags = requiredTags
        self.excludedTags = excludedTags
        self.matchAllTags = matchAllTags
        self.searchText = searchText
        self.days = days
        self.returnVoteData = returnVoteData
        self.returnTags = returnTags
        self.returnPreviews = returnPreviews
        self.returnChildren = returnChildren
        self.returnShortDescription = returnShortDescription
        self.returnDetails = returnDetails
        self.cursor = cursor
    }

    public func encode() -> Data {
        var w = ProtobufWriter()
        w.writeUInt32Field(1, value: queryType)
        w.writeUInt32Field(2, value: page)
        w.writeUInt32Field(3, value: numPerPage)
        w.writeUInt32Field(5, value: appID)
        for tag in requiredTags where !tag.isEmpty {
            w.writeStringField(6, value: tag)
        }
        for tag in excludedTags where !tag.isEmpty {
            w.writeStringField(7, value: tag)
        }
        w.writeBoolField(8, value: matchAllTags)
        let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSearch.isEmpty {
            w.writeStringField(11, value: trimmedSearch)
        }
        w.writeUInt32Field(14, value: days)
        w.writeBoolField(17, value: returnVoteData)
        w.writeBoolField(18, value: returnTags)
        w.writeBoolField(20, value: returnPreviews)
        w.writeBoolField(21, value: returnChildren)
        w.writeBoolField(22, value: returnShortDescription)
        w.writeBoolField(37, value: returnDetails)
        w.writeStringField(39, value: cursor)
        return w.data
    }
}

public struct PublishedFileQueryFilesResponse: Sendable {
    public var total: UInt32 = 0
    public var items: [PublishedFileDetails] = []
    public var nextCursor: String = ""

    public init(total: UInt32 = 0, items: [PublishedFileDetails] = [], nextCursor: String = "") {
        self.total = total
        self.items = items
        self.nextCursor = nextCursor
    }

    public static func decode(_ data: Data) throws -> PublishedFileQueryFilesResponse {
        var resp = PublishedFileQueryFilesResponse()
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: resp.total = try reader.readUInt32()
            case 2: resp.items.append(try PublishedFileDetails.decode(reader.readBytes()))
            case 3: resp.nextCursor = try reader.readString()
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return resp
    }
}

public struct PublishedFileSubscribeRequest: Sendable {
    public var publishedFileID: UInt64
    public var listType: UInt32
    public var appID: Int32
    public var notifyClient: Bool

    public init(
        publishedFileID: UInt64,
        listType: UInt32 = 1,
        appID: Int32 = Int32(SteamConstants.wallpaperEngineAppID),
        notifyClient: Bool = false
    ) {
        self.publishedFileID = publishedFileID
        self.listType = listType
        self.appID = appID
        self.notifyClient = notifyClient
    }

    public func encode() -> Data {
        var w = ProtobufWriter()
        w.writeUInt64Field(1, value: publishedFileID)
        w.writeUInt32Field(2, value: listType)
        w.writeInt32Field(3, value: appID)
        w.writeBoolField(4, value: notifyClient)
        return w.data
    }
}

public struct SteamWorkshopQueryResult: Sendable {
    public var total: UInt32
    public var items: [SteamWorkshopItem]
    public var nextCursor: String

    public init(total: UInt32, items: [SteamWorkshopItem], nextCursor: String) {
        self.total = total
        self.items = items
        self.nextCursor = nextCursor
    }
}

// MARK: - Content & Depot Messages

public struct CMsgClientGetDepotDecryptionKey: Sendable {
    public var depotID: UInt32
    public var appID: UInt32

    public init(depotID: UInt32, appID: UInt32) {
        self.depotID = depotID
        self.appID = appID
    }

    public func encode() -> Data {
        var w = ProtobufWriter()
        w.writeUInt32Field(1, value: depotID)
        w.writeUInt32Field(2, value: appID)
        return w.data
    }
}

public struct CMsgClientGetDepotDecryptionKeyResponse: Sendable {
    public var eresult: Int32 = 0
    public var depotID: UInt32 = 0
    public var depotEncryptionKey: Data = Data()

    public static func decode(_ data: Data) throws -> CMsgClientGetDepotDecryptionKeyResponse {
        var resp = CMsgClientGetDepotDecryptionKeyResponse()
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: resp.eresult = try reader.readInt32()
            case 2: resp.depotID = try reader.readUInt32()
            case 3: resp.depotEncryptionKey = try reader.readBytes()
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return resp
    }
}

public struct ContentGetManifestRequestCodeRequest: Sendable {
    public var appID: UInt32
    public var depotID: UInt32
    public var manifestID: UInt64
    public var appBranch: String

    public init(appID: UInt32, depotID: UInt32, manifestID: UInt64, appBranch: String = "public") {
        self.appID = appID
        self.depotID = depotID
        self.manifestID = manifestID
        self.appBranch = appBranch
    }

    public func encode() -> Data {
        var w = ProtobufWriter()
        w.writeUInt32Field(1, value: appID)
        w.writeUInt32Field(2, value: depotID)
        w.writeUInt64Field(3, value: manifestID)
        w.writeStringField(4, value: appBranch)
        return w.data
    }
}

public struct ContentGetManifestRequestCodeResponse: Sendable {
    public var manifestRequestCode: UInt64 = 0

    public static func decode(_ data: Data) throws -> ContentGetManifestRequestCodeResponse {
        var resp = ContentGetManifestRequestCodeResponse()
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1:
                resp.manifestRequestCode = field.wireType == 1 ? try reader.readFixed64() : try reader.readUInt64()
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return resp
    }
}

public struct ContentGetServersForSteamPipeRequest: Sendable {
    public var cellID: UInt32
    public var maxServers: UInt32

    public init(cellID: UInt32 = 0, maxServers: UInt32 = 20) {
        self.cellID = cellID
        self.maxServers = maxServers
    }

    public func encode() -> Data {
        var w = ProtobufWriter()
        w.writeUInt32Field(1, value: cellID)
        w.writeUInt32Field(2, value: maxServers)
        return w.data
    }
}

public struct SteamContentServer: Sendable, Equatable, Hashable {
    public var type: String = ""
    public var cellID: Int32 = 0
    public var load: Int32 = 0
    public var weightedLoad: Float = 0
    public var host: String = ""
    public var vhost: String = ""
    public var useAsProxy: Bool = false
    public var proxyRequestPathTemplate: String = ""
    public var httpsSupport: String = "optional"
    public var allowedAppIDs: [UInt32] = []
    public var priorityClass: UInt32 = 0

    public var scheme: String {
        httpsSupport == "unavailable" ? "http" : "https"
    }

    public var effectiveHost: String {
        host.isEmpty ? vhost : host
    }

    public init(
        type: String = "SteamCache",
        cellID: Int32 = 0,
        load: Int32 = 0,
        weightedLoad: Float = 0,
        host: String,
        vhost: String = "",
        useAsProxy: Bool = false,
        proxyRequestPathTemplate: String = "",
        httpsSupport: String = "mandatory",
        allowedAppIDs: [UInt32] = [],
        priorityClass: UInt32 = 0
    ) {
        self.type = type
        self.cellID = cellID
        self.load = load
        self.weightedLoad = weightedLoad
        self.host = host
        self.vhost = vhost.isEmpty ? host : vhost
        self.useAsProxy = useAsProxy
        self.proxyRequestPathTemplate = proxyRequestPathTemplate
        self.httpsSupport = httpsSupport
        self.allowedAppIDs = allowedAppIDs
        self.priorityClass = priorityClass
    }

    static func decode(_ data: Data) throws -> SteamContentServer {
        var server = SteamContentServer(host: "")
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: server.type = try reader.readString()
            case 3: server.cellID = try reader.readInt32()
            case 4: server.load = try reader.readInt32()
            case 5: server.weightedLoad = try reader.readFloat()
            case 8: server.host = try reader.readString()
            case 9: server.vhost = try reader.readString()
            case 10: server.useAsProxy = try reader.readBool()
            case 11: server.proxyRequestPathTemplate = try reader.readString()
            case 12: server.httpsSupport = try reader.readString()
            case 13:
                let values = try reader.readPackedVarints(wireType: field.wireType)
                server.allowedAppIDs.append(contentsOf: values.map { UInt32(truncatingIfNeeded: $0) })
            case 15: server.priorityClass = try reader.readUInt32()
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return server
    }
}

public struct ContentGetServersForSteamPipeResponse: Sendable {
    public var servers: [SteamContentServer] = []

    public static func decode(_ data: Data) throws -> ContentGetServersForSteamPipeResponse {
        var resp = ContentGetServersForSteamPipeResponse()
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: resp.servers.append(try SteamContentServer.decode(reader.readBytes()))
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return resp
    }
}

public struct ContentGetCDNAuthTokenRequest: Sendable {
    public var depotID: UInt32
    public var hostName: String
    public var appID: UInt32

    public init(depotID: UInt32, hostName: String, appID: UInt32) {
        self.depotID = depotID
        self.hostName = hostName
        self.appID = appID
    }

    public func encode() -> Data {
        var w = ProtobufWriter()
        w.writeUInt32Field(1, value: depotID)
        w.writeStringField(2, value: hostName)
        w.writeUInt32Field(3, value: appID)
        return w.data
    }
}

public struct ContentGetCDNAuthTokenResponse: Sendable {
    public var token: String = ""
    public var expirationTime: UInt32 = 0

    public static func decode(_ data: Data) throws -> ContentGetCDNAuthTokenResponse {
        var resp = ContentGetCDNAuthTokenResponse()
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: resp.token = try reader.readString()
            case 2: resp.expirationTime = try reader.readUInt32()
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return resp
    }
}

// MARK: - Public Workshop Item Model

public struct SteamWorkshopItem: Identifiable, Sendable, Equatable, Hashable {
    public var id: UInt64 { workshopID }
    public let workshopID: UInt64
    public let title: String
    public let shortDescription: String
    public let previewURL: URL?
    public let fileSize: UInt64
    public let hcontentFile: UInt64
    public let fileURL: URL?
    public let tags: [String]
    public let timeUpdated: Date?
    public let timeSubscribed: Date?
    public let consumerAppID: UInt32

    public init(
        workshopID: UInt64,
        title: String,
        shortDescription: String = "",
        previewURL: URL? = nil,
        fileSize: UInt64 = 0,
        hcontentFile: UInt64 = 0,
        fileURL: URL? = nil,
        tags: [String] = [],
        timeUpdated: Date? = nil,
        timeSubscribed: Date? = nil,
        consumerAppID: UInt32 = SteamConstants.wallpaperEngineAppID
    ) {
        self.workshopID = workshopID
        self.title = title
        self.shortDescription = shortDescription
        self.previewURL = previewURL
        self.fileSize = fileSize
        self.hcontentFile = hcontentFile
        self.fileURL = fileURL
        self.tags = tags
        self.timeUpdated = timeUpdated
        self.timeSubscribed = timeSubscribed
        self.consumerAppID = consumerAppID
    }

    public init(details: PublishedFileDetails) {
        self.workshopID = details.publishedFileID
        self.title = details.title.isEmpty ? "Workshop #\(details.publishedFileID)" : details.title
        self.shortDescription = details.shortDescription.isEmpty ? details.fileDescription : details.shortDescription
        self.previewURL = details.previewURL.isEmpty ? nil : URL(string: details.previewURL)
        self.fileSize = details.fileSize
        self.hcontentFile = details.hcontentFile
        self.fileURL = details.fileURL.isEmpty ? nil : URL(string: details.fileURL)
        self.tags = details.tags
        self.timeUpdated = details.timeUpdated > 0 ? Date(timeIntervalSince1970: TimeInterval(details.timeUpdated)) : nil
        self.timeSubscribed = details.timeSubscribed > 0 ? Date(timeIntervalSince1970: TimeInterval(details.timeSubscribed)) : nil
        self.consumerAppID = details.consumerAppID
    }

    /// Returns a fast resized thumbnail URL for Steam CDN hosts; leaves other URLs untouched.
    public static func resizedPreviewURL(_ url: URL?, width: Int = 512, height: Int = 288) -> URL? {
        guard let url,
              let host = url.host?.lowercased(),
              (host.contains("steamusercontent.com") || host.contains("steamuserimages") || host.contains("akamaihd.net")),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        let existing = components.percentEncodedQueryItems ?? []
        if existing.contains(where: { $0.name.lowercased() == "imw" }) {
            return url
        }
        let extra: [URLQueryItem] = [
            URLQueryItem(name: "imw", value: String(width)),
            URLQueryItem(name: "imh", value: String(height)),
            URLQueryItem(name: "ima", value: "fit"),
            URLQueryItem(name: "impolicy", value: "Letterbox"),
            URLQueryItem(name: "imcolor", value: "%23000000"),
            URLQueryItem(name: "letterbox", value: "false")
        ]
        components.percentEncodedQueryItems = existing + extra
        return components.url ?? url
    }

    public func thumbnailURL(width: Int = 512, height: Int = 288) -> URL? {
        Self.resizedPreviewURL(previewURL, width: width, height: height)
    }
}
