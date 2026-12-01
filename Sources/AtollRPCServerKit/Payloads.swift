import Foundation

/// Kind of audio output device, used to pick the HUD icon.
public enum AtollAudioDeviceKind: String, Codable, Sendable {
    case speakers, headphones, airpods, bluetooth, display, other
}

/// What caused a change: a key press, or another app / the system.
public enum AtollChangeSource: String, Codable, Sendable {
    case key, external
}

/// `system.volume` → `changed`
public struct AtollVolumeChange: Codable, Sendable, Equatable {
    public struct Device: Codable, Sendable, Equatable {
        public var name: String
        public var kind: AtollAudioDeviceKind
        public init(name: String, kind: AtollAudioDeviceKind) { self.name = name; self.kind = kind }
    }
    /// 0…1
    public var level: Double
    public var muted: Bool
    public var device: Device
    public var source: AtollChangeSource

    public init(level: Double, muted: Bool, device: Device, source: AtollChangeSource) {
        self.level = level
        self.muted = muted
        self.device = device
        self.source = source
    }
}

/// `system.brightness` → `changed`
public struct AtollBrightnessChange: Codable, Sendable, Equatable {
    /// 0…1, may exceed 1 on XDR / upscaled displays.
    public var level: Double
    public var displayID: UInt32
    public var isBuiltIn: Bool
    public var source: AtollChangeSource
    /// Localized display name, e.g. "LG UltraFine". Optional; omitted from the payload when `nil`.
    public var displayName: String?

    public init(level: Double, displayID: UInt32, isBuiltIn: Bool, source: AtollChangeSource, displayName: String? = nil) {
        self.level = level
        self.displayID = displayID
        self.isBuiltIn = isBuiltIn
        self.source = source
        self.displayName = displayName
    }
}

/// `system.keyboardBacklight` → `changed`
public struct AtollKeyboardBacklightChange: Codable, Sendable, Equatable {
    public var level: Double
    public init(level: Double) { self.level = level }
}

public enum AtollRepeatMode: String, Codable, Sendable {
    case off, one, all
}

/// `media.nowPlaying` → `changed`
public struct AtollNowPlaying: Codable, Sendable, Equatable {
    public var bundleIdentifier: String
    public var title: String
    public var artist: String
    public var album: String
    /// Seconds. 0 when unknown.
    public var duration: Double
    /// Seconds at `timestamp`.
    public var elapsed: Double
    public var playbackRate: Double
    public var isPlaying: Bool
    /// PNG, at most 512 px on the long edge. Omitted when unchanged (see `artworkHash`).
    public var artworkPNGBase64: String?
    public var artworkHash: String?
    /// Seconds since 1970 when `elapsed` was sampled.
    public var timestamp: Double
    public var canShuffle: Bool
    public var canRepeat: Bool
    public var canFavorite: Bool
    public var shuffle: Bool
    public var `repeat`: AtollRepeatMode

    public init(
        bundleIdentifier: String, title: String, artist: String, album: String,
        duration: Double, elapsed: Double, playbackRate: Double, isPlaying: Bool,
        artworkPNGBase64: String? = nil, artworkHash: String? = nil,
        timestamp: Double = Date().timeIntervalSince1970,
        canShuffle: Bool = false, canRepeat: Bool = false, canFavorite: Bool = false,
        shuffle: Bool = false, repeat: AtollRepeatMode = .off
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.elapsed = elapsed
        self.playbackRate = playbackRate
        self.isPlaying = isPlaying
        self.artworkPNGBase64 = artworkPNGBase64
        self.artworkHash = artworkHash
        self.timestamp = timestamp
        self.canShuffle = canShuffle
        self.canRepeat = canRepeat
        self.canFavorite = canFavorite
        self.shuffle = shuffle
        self.repeat = `repeat`
    }

    /// Playback position now, extrapolated from the sampled position and rate.
    public func elapsed(at date: Date = Date()) -> Double {
        guard isPlaying else { return elapsed }
        let position = elapsed + (date.timeIntervalSince1970 - timestamp) * playbackRate
        return duration > 0 ? min(max(position, 0), duration) : max(position, 0)
    }
}

/// `device.bluetoothBattery` → `changed`
public struct AtollBluetoothBattery: Codable, Sendable, Equatable {
    public struct Levels: Codable, Sendable, Equatable {
        public var single: Double?
        public var left: Double?
        public var right: Double?
        public var `case`: Double?
        public init(single: Double? = nil, left: Double? = nil, right: Double? = nil, case: Double? = nil) {
            self.single = single
            self.left = left
            self.right = right
            self.case = `case`
        }
    }
    public var address: String
    public var name: String
    public var kind: AtollAudioDeviceKind
    public var battery: Levels

    public init(address: String, name: String, kind: AtollAudioDeviceKind, battery: Levels) {
        self.address = address
        self.name = name
        self.kind = kind
        self.battery = battery
    }
}

/// `system.focus` → `changed`
public struct AtollFocusChange: Codable, Sendable, Equatable {
    public var active: Bool
    public var modeName: String?
    public var symbol: String?
    public init(active: Bool, modeName: String? = nil, symbol: String? = nil) {
        self.active = active
        self.modeName = modeName
        self.symbol = symbol
    }
}

/// Commands Atoll sends for `media.command`.
public enum AtollMediaCommand: Sendable, Equatable {
    case play, pause, toggle, next, previous
    case seek(position: Double)
    case setShuffle(Bool)
    case setRepeat(AtollRepeatMode)
    case favorite(Bool)

    public init?(command: String, args: AtollJSONValue) {
        switch command {
        case "play": self = .play
        case "pause": self = .pause
        case "toggle": self = .toggle
        case "next": self = .next
        case "previous": self = .previous
        case "seek": guard let p = args["position"]?.doubleValue else { return nil }; self = .seek(position: p)
        case "setShuffle": guard let on = args["on"]?.boolValue else { return nil }; self = .setShuffle(on)
        case "setRepeat": guard let m = args["mode"]?.stringValue.flatMap(AtollRepeatMode.init) else { return nil }; self = .setRepeat(m)
        case "favorite": guard let on = args["on"]?.boolValue else { return nil }; self = .favorite(on)
        default: return nil
        }
    }

    public var wire: (command: String, args: AtollJSONValue) {
        switch self {
        case .play: ("play", .object([:]))
        case .pause: ("pause", .object([:]))
        case .toggle: ("toggle", .object([:]))
        case .next: ("next", .object([:]))
        case .previous: ("previous", .object([:]))
        case .seek(let p): ("seek", .object(["position": .number(p)]))
        case .setShuffle(let on): ("setShuffle", .object(["on": .bool(on)]))
        case .setRepeat(let m): ("setRepeat", .object(["mode": .string(m.rawValue)]))
        case .favorite(let on): ("favorite", .object(["on": .bool(on)]))
        }
    }
}

/// Commands Atoll sends for `system.volume`, `system.brightness`, `system.keyboardBacklight` and `system.hud`.
public enum AtollSystemCommand: Sendable, Equatable {
    case setVolume(Double)
    case setMuted(Bool)
    case stepVolume(Double)
    case setBrightness(level: Double, displayID: UInt32?)
    case setKeyboardBacklight(Double)
    case suppressNativeHUD(Bool)

    public init?(capability: AtollCapability, command: String, args: AtollJSONValue) {
        switch (capability, command) {
        case (.systemVolume, "set"): guard let v = args["level"]?.doubleValue else { return nil }; self = .setVolume(v)
        case (.systemVolume, "setMuted"): guard let m = args["muted"]?.boolValue else { return nil }; self = .setMuted(m)
        case (.systemVolume, "step"): guard let d = args["delta"]?.doubleValue else { return nil }; self = .stepVolume(d)
        case (.systemBrightness, "set"):
            guard let v = args["level"]?.doubleValue else { return nil }
            self = .setBrightness(level: v, displayID: args["displayID"]?.doubleValue.map { UInt32($0) })
        case (.systemKeyboardBacklight, "set"): guard let v = args["level"]?.doubleValue else { return nil }; self = .setKeyboardBacklight(v)
        case (.systemHUD, "suppressNative"): guard let on = args["on"]?.boolValue else { return nil }; self = .suppressNativeHUD(on)
        default: return nil
        }
    }

    public var wire: (capability: AtollCapability, command: String, args: AtollJSONValue) {
        switch self {
        case .setVolume(let v): (.systemVolume, "set", .object(["level": .number(v)]))
        case .setMuted(let m): (.systemVolume, "setMuted", .object(["muted": .bool(m)]))
        case .stepVolume(let d): (.systemVolume, "step", .object(["delta": .number(d)]))
        case .setBrightness(let v, let id):
            (.systemBrightness, "set", .object(["level": .number(v)].merging(id.map { ["displayID": .number(Double($0))] } ?? [:]) { a, _ in a }))
        case .setKeyboardBacklight(let v): (.systemKeyboardBacklight, "set", .object(["level": .number(v)]))
        case .suppressNativeHUD(let on): (.systemHUD, "suppressNative", .object(["on": .bool(on)]))
        }
    }
}
