import Foundation

/// The current wire protocol version.
public let AtollProtocolVersion = 2

/// Data or control a provider app can offer to Atoll.
public enum AtollCapability: String, Codable, Sendable, CaseIterable, Hashable {
    case systemVolume = "system.volume"
    case systemBrightness = "system.brightness"
    case systemKeyboardBacklight = "system.keyboardBacklight"
    case systemHUD = "system.hud"
    case systemFocus = "system.focus"
    case mediaNowPlaying = "media.nowPlaying"
    case mediaCommand = "media.command"
    case deviceBluetoothBattery = "device.bluetoothBattery"
}

public enum AtollClientRole: String, Codable, Sendable {
    case `extension`
    case provider
}

public enum AtollEdition: String, Codable, Sendable {
    case openSource = "opensource"
    case appStore = "appstore"
}

/// JSON-RPC method names.
public enum AtollMethod {
    public static let hello = "atoll.hello"
    public static let getVersion = "atoll.getVersion"
    public static let requestAuthorization = "atoll.requestAuthorization"
    public static let checkAuthorization = "atoll.checkAuthorization"
    public static let providerRegister = "atoll.provider.register"
    public static let providerUnregister = "atoll.provider.unregister"
    public static let providerEvent = "atoll.provider.event"
    public static let providerCommand = "atoll.provider.command"
    public static let providerStatus = "atoll.provider.status"
    public static let authorizationDidChange = "atoll.authorizationDidChange"
}

/// JSON-RPC error codes. Codes -32000 … -32005 exist since v1.
public enum AtollRPCErrorCode: Int, Sendable {
    case parseError = -32700
    case invalidRequest = -32600
    case methodNotFound = -32601
    case invalidParams = -32602
    case internalError = -32603
    case unauthorized = -32001
    case featureDisabled = -32002
    case capacityExceeded = -32003
    case descriptorInvalid = -32004
    case unsupported = -32005
    case notPaired = -32006
    case providerRejected = -32007
    case transportNotAllowed = -32008
}
