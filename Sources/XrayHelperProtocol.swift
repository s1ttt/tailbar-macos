import Foundation

// Shared IPC contract between Tailbar.app and the root TailbarHelper daemon.
// Requests and responses are single-line JSON objects over a Unix-domain
// socket (see docs/XRAY.md). The helper never accepts shell commands or file
// paths from clients: Xray configuration is passed inline as JSON data.

enum XrayHelperConstants {
    static let protocolVersion = 1
    static let socketPath = "/var/run/tailbar-helper.sock"
    static let configDirectoryPath = "/Library/Application Support/Tailbar/xray"
    static let configFilePath = configDirectoryPath + "/config.json"
    static let stateFilePath = configDirectoryPath + "/state.json"
    static let routesMarkerPath = configDirectoryPath + "/routes-ready.json"
    static let firewallRulesPath = configDirectoryPath + "/pf-rules.conf"
    static let firewallTokenPath = configDirectoryPath + "/pf.token"
    static let firewallAnchorName = "com.apple/tailbar-xray-failclosed"
    static let logPath = "/var/log/tailbar-xray.log"
    static let maxLineBytes = 4 * 1024 * 1024
    static let maxConfigIDLength = 128
    static let helperErrorDomainName = "Tailbar helper"
}

enum XrayHelperAction: String, Codable, Equatable {
    case start
    case stop
    case status
    case installUpdate = "installUpdate"
    case updateStatus = "updateStatus"
}

enum XrayState: String, Codable, Equatable {
    case disabled
    case starting
    case running
    case failed
}

enum XrayHelperErrorCode: String, Codable, Equatable {
    case invalidRequest
    case unsupportedVersion
    case unauthorized
    case validationFailed
    case startFailed
    case stopFailed
    case internalError
}

/// Minimal JSON value used to embed the Xray configuration object in IPC
/// requests without duplicating PR1's full config models. It also lets the
/// helper validate the structure and rewrite the `log` section generically.
enum JSONValue: Codable, Equatable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
            return
        }
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
            return
        }
        if let value = try? container.decode(Int.self) {
            self = .int(value)
            return
        }
        if let value = try? container.decode(Double.self) {
            self = .double(value)
            return
        }
        if let value = try? container.decode(String.self) {
            self = .string(value)
            return
        }
        if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
            return
        }
        if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
            return
        }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }
}

struct XrayHelperRequest: Codable, Equatable {
    var version: Int
    var id: String?
    var action: XrayHelperAction
    var configId: String?
    var config: JSONValue?

    init(
        action: XrayHelperAction,
        configId: String? = nil,
        config: JSONValue? = nil,
        id: String? = UUID().uuidString,
        version: Int = XrayHelperConstants.protocolVersion
    ) {
        self.version = version
        self.id = id
        self.action = action
        self.configId = configId
        self.config = config
    }
}

struct XrayStatus: Codable, Equatable {
    var state: XrayState
    var pid: Int?
    var lastError: String?
    var uptimeSeconds: Int?
    var configId: String?
    // Optional network-guard reporting (PR7). Older helpers/clients simply
    // omit or ignore these fields; existing protocolVersion 1 stays unchanged.
    var failClosed: Bool?
    var tunInterface: String?
    var routesReady: Bool?

    init(
        state: XrayState = .disabled,
        pid: Int? = nil,
        lastError: String? = nil,
        uptimeSeconds: Int? = nil,
        configId: String? = nil,
        failClosed: Bool? = nil,
        tunInterface: String? = nil,
        routesReady: Bool? = nil
    ) {
        self.state = state
        self.pid = pid
        self.lastError = lastError
        self.uptimeSeconds = uptimeSeconds
        self.configId = configId
        self.failClosed = failClosed
        self.tunInterface = tunInterface
        self.routesReady = routesReady
    }
}

struct XrayHelperResponse: Codable, Equatable {
    var version: Int
    var id: String?
    var ok: Bool
    var status: XrayStatus?
    var errorCode: XrayHelperErrorCode?
    var error: String?
    // Optional app-update reporting for installUpdate/updateStatus requests;
    // older helpers/clients omit or ignore this field.
    var updateStatus: AppUpdateStatus?

    init(
        ok: Bool,
        id: String? = nil,
        status: XrayStatus? = nil,
        errorCode: XrayHelperErrorCode? = nil,
        error: String? = nil,
        updateStatus: AppUpdateStatus? = nil,
        version: Int = XrayHelperConstants.protocolVersion
    ) {
        self.version = version
        self.id = id
        self.ok = ok
        self.status = status
        self.errorCode = errorCode
        self.error = error
        self.updateStatus = updateStatus
    }

    static func success(id: String?, status: XrayStatus) -> XrayHelperResponse {
        XrayHelperResponse(ok: true, id: id, status: status)
    }

    static func updateSuccess(id: String?, updateStatus: AppUpdateStatus) -> XrayHelperResponse {
        XrayHelperResponse(ok: true, id: id, updateStatus: updateStatus)
    }

    static func failure(id: String?, code: XrayHelperErrorCode, message: String) -> XrayHelperResponse {
        XrayHelperResponse(ok: false, id: id, errorCode: code, error: message)
    }
}

enum XrayLineCodec {
    static func encodeLine<T: Encodable>(_ value: T) throws -> Data {
        var data = try JSONEncoder().encode(value)
        data.append(0x0A)
        return data
    }

    static func decodeLine<T: Decodable>(_ type: T.Type, from line: Data) throws -> T {
        var trimmed = line
        while let last = trimmed.last, last == 0x0A || last == 0x0D {
            trimmed.removeLast()
        }
        return try JSONDecoder().decode(type, from: trimmed)
    }
}

enum XrayConfigSanitizer {
    /// Structural validation only (not a substitute for Xray's own parser)
    /// plus a minimal trust boundary: the helper forces Xray logging to
    /// stderr/stdout (captured in the helper-owned log file) with access
    /// logging disabled so credentials/URLs are never recorded.
    static func sanitized(_ value: JSONValue) throws -> JSONValue {
        guard case .object(var root) = value else {
            throw XrayConfigSanitizerError.invalid("config must be a JSON object")
        }

        guard let inboundsValue = root["inbounds"] else {
            throw XrayConfigSanitizerError.invalid("config is missing required non-empty \"inbounds\" array")
        }
        guard case .array(let inbounds) = inboundsValue, !inbounds.isEmpty else {
            throw XrayConfigSanitizerError.invalid("\"inbounds\" must be a non-empty array")
        }
        try validateEntries(inbounds, field: "inbounds")

        guard let outboundsValue = root["outbounds"] else {
            throw XrayConfigSanitizerError.invalid("config is missing required non-empty \"outbounds\" array")
        }
        guard case .array(let outbounds) = outboundsValue, !outbounds.isEmpty else {
            throw XrayConfigSanitizerError.invalid("\"outbounds\" must be a non-empty array")
        }
        try validateEntries(outbounds, field: "outbounds")

        for optionalObject in ["routing", "dns", "policy"] {
            if let entry = root[optionalObject], entry.objectValue == nil {
                throw XrayConfigSanitizerError.invalid("\"\(optionalObject)\" must be a JSON object")
            }
        }

        var log: [String: JSONValue]
        if let logValue = root["log"] {
            guard let existing = logValue.objectValue else {
                throw XrayConfigSanitizerError.invalid("\"log\" must be a JSON object")
            }
            if let level = existing["loglevel"], level.stringValue == nil {
                throw XrayConfigSanitizerError.invalid("\"log.loglevel\" must be a string")
            }
            log = existing
        } else {
            log = [:]
        }
        log["access"] = .string("none")
        log["error"] = .string("")
        if log["loglevel"] == nil {
            log["loglevel"] = .string("warning")
        }
        root["log"] = .object(log)

        return .object(root)
    }

    private static func validateEntries(_ entries: [JSONValue], field: String) throws {
        for (index, entry) in entries.enumerated() {
            guard let object = entry.objectValue else {
                throw XrayConfigSanitizerError.invalid("\"\(field)[\(index)]\" must be a JSON object")
            }
            guard let protocolValue = object["protocol"], let name = protocolValue.stringValue, !name.isEmpty else {
                throw XrayConfigSanitizerError.invalid("\"\(field)[\(index)].protocol\" must be a non-empty string")
            }
        }
    }

    static func encode(_ value: JSONValue) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
}

enum XrayConfigSanitizerError: Error, LocalizedError, Equatable {
    case invalid(String)
    case serializationFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let message): return "Invalid Xray config: \(message)"
        case .serializationFailed(let message): return "Could not encode Xray config: \(message)"
        }
    }
}
