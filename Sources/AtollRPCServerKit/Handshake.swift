import Foundation

public struct AtollHelloParams: Codable, Sendable, Equatable {
    public var protocolVersion: Int
    public var bundleIdentifier: String
    public var clientToken: String?
    public var role: AtollClientRole
    public var sdk: String

    public init(protocolVersion: Int = AtollProtocolVersion, bundleIdentifier: String, clientToken: String?, role: AtollClientRole, sdk: String) {
        self.protocolVersion = protocolVersion
        self.bundleIdentifier = bundleIdentifier
        self.clientToken = clientToken
        self.role = role
        self.sdk = sdk
    }
}

public struct AtollHelloResult: Codable, Sendable, Equatable {
    public var protocolVersion: Int
    public var edition: AtollEdition
    public var appVersion: String
    public var authorized: Bool
    public var capabilitiesWanted: [AtollCapability]

    public init(protocolVersion: Int = AtollProtocolVersion, edition: AtollEdition, appVersion: String, authorized: Bool, capabilitiesWanted: [AtollCapability] = []) {
        self.protocolVersion = protocolVersion
        self.edition = edition
        self.appVersion = appVersion
        self.authorized = authorized
        self.capabilitiesWanted = capabilitiesWanted
    }
}

public struct AtollAuthorizationResult: Codable, Sendable, Equatable {
    public var authorized: Bool
    /// Issued to v2 clients when the user approves. Present it in later `atoll.hello` calls.
    public var clientToken: String?

    public init(authorized: Bool, clientToken: String? = nil) {
        self.authorized = authorized
        self.clientToken = clientToken
    }
}

public struct AtollProviderRegistration: Codable, Sendable, Equatable {
    public var capabilities: [AtollCapability]
    public var displayName: String
    public var version: String

    public init(capabilities: [AtollCapability], displayName: String, version: String) {
        self.capabilities = capabilities
        self.displayName = displayName
        self.version = version
    }
}

public struct AtollProviderRegistrationResult: Codable, Sendable, Equatable {
    public struct Rejection: Codable, Sendable, Equatable {
        public var capability: AtollCapability
        public var reason: String
        public init(capability: AtollCapability, reason: String) {
            self.capability = capability
            self.reason = reason
        }
    }
    public var accepted: [AtollCapability]
    public var rejected: [Rejection]

    public init(accepted: [AtollCapability], rejected: [Rejection] = []) {
        self.accepted = accepted
        self.rejected = rejected
    }
}

/// Sent by Atoll whenever the set of capabilities it needs changes.
/// Providers should only run the monitors behind these capabilities.
public struct AtollProviderStatus: Codable, Sendable, Equatable {
    public var wantsEvents: [AtollCapability]
    public init(wantsEvents: [AtollCapability]) { self.wantsEvents = wantsEvents }
}

/// Envelope of `atoll.provider.event` notifications.
public struct AtollProviderEvent: Codable, Sendable, Equatable {
    public var capability: AtollCapability
    public var event: String
    public var payload: AtollJSONValue
    /// Seconds since 1970.
    public var timestamp: Double

    public init(capability: AtollCapability, event: String, payload: AtollJSONValue, timestamp: Double = Date().timeIntervalSince1970) {
        self.capability = capability
        self.event = event
        self.payload = payload
        self.timestamp = timestamp
    }
}

/// Params of `atoll.provider.command` requests sent from Atoll to a provider.
public struct AtollProviderCommand: Codable, Sendable, Equatable {
    public var capability: AtollCapability
    public var command: String
    public var args: AtollJSONValue

    public init(capability: AtollCapability, command: String, args: AtollJSONValue = .object([:])) {
        self.capability = capability
        self.command = command
        self.args = args
    }
}
