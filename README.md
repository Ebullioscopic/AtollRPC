# AtollRPC

[![Swift](https://img.shields.io/badge/Swift-6.2-orange.svg)](https://swift.org)
[![Platform](https://img.shields.io/badge/Platform-macOS%2013.0+-lightgrey.svg)](https://www.apple.com/macos/)
[![License](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

<p align="center">
    <img src=".github/assets/AtollRPC.png" alt="AtollRPC" width="180">
</p>

AtollRPC is the Swift SDK for talking to [Atoll](https://github.com/Ebullioscopic/Atoll) over JSON-RPC 2.0. It serves two kinds of apps:

- **Client apps** present live activities, lock screen widgets and notch experiences.
- **Capability providers** supply system data and control to Atoll: volume and brightness changes, now playing information, media commands, Bluetooth battery levels and Focus state.

Any app can connect; no shared bundle identifier or XPC service is needed. Version 2.0 adds a unix domain socket transport with automatic discovery, a `hello` handshake, persistent client tokens and the provider role, while remaining compatible with Atoll builds that speak protocol v1.

## Requirements

- macOS 13.0 or later
- Swift 6.0 or later
- Atoll with its RPC server enabled. Providers require an Atoll build that speaks protocol v2.

## Installation

Add the package with Swift Package Manager:

```swift
dependencies: [
    .package(url: "https://github.com/Ebullioscopic/AtollRPC.git", from: "2.0.0")
]
```

Then add the `AtollRPC` product to your target. `AtollRPC` re-exports `AtollRPCServerKit`, the dependency-free module holding the wire types; host implementations can depend on `AtollRPCServerKit` alone.

## Quick start: show a live activity

```swift
import AtollRPC

@MainActor
func showFocusTimer() async throws {
    let client = AtollRPCClient.shared
    try await client.connect()

    // Atoll asks the user once; approval is remembered with a client token.
    guard try await client.requestAuthorization() else { return }

    let activity = AtollLiveActivityDescriptor(
        id: "focus-timer",
        title: "Focus",
        subtitle: "Deep work",
        leadingIcon: .symbol(name: "timer"),
        trailingContent: .countdownText(targetDate: Date().addingTimeInterval(25 * 60)),
        accentColor: .orange,
        sneakPeekConfig: .standard(duration: 3)
    )
    try await client.presentLiveActivity(activity)

    client.onActivityDismiss(activityID: activity.id) {
        print("Dismissed by the user")
    }
}
```

Update with `updateLiveActivity(_:)` and remove with `dismissLiveActivity(activityID:)`. Lock screen widgets and notch experiences follow the same present, update and dismiss pattern.

## Quick start: provide a capability

```swift
import AtollRPC

@MainActor
func startProvider() async throws {
    let provider = AtollProvider(displayName: "Volume Helper")

    provider.onSystemCommand { command in
        switch command {
        case .setVolume(let level): print("set volume", level)
        case .setMuted(let muted): print("mute", muted)
        default: break
        }
    }

    try await provider.register([.systemVolume])

    // Run monitors only while Atoll wants their events.
    for await wanted in provider.wantedCapabilityUpdates() {
        if wanted.contains(.systemVolume) {
            try await provider.sendVolumeChanged(AtollVolumeChange(
                level: 0.5,
                muted: false,
                device: .init(name: "MacBook Pro Speakers", kind: .speakers),
                source: .key
            ))
        }
    }
}
```

Providers prefer the unix socket and fall back to the App Store edition's loopback WebSocket, where the user approves them once. See [Providers](docs/Providers.md) for every capability, event and command.

## Editions, ports and discovery

Atoll ships in two editions, each with its own WebSocket port:

| Edition | `AtollEdition` | WebSocket port | Constant |
|---------|----------------|----------------|----------|
| Open source | `.openSource` | 9020 | `AtollRPCDefaultPort` |
| Mac App Store | `.appStore` | 9021 | `AtollRPCAppStorePort` |

Both editions also listen on a unix domain socket and advertise it in a discovery file, `rpc.json`, in `~/Library/Group Containers/9Y64TRM77N.com.ebullioscopic.atoll/`. Created without a port, `AtollRPCClient` tries, in order: the socket named in the discovery file, the port the file advertises, 9021, then 9020. Passing a `port` pins the client to that WebSocket endpoint, as in 1.x. Details are in [Transports](docs/Transports.md).

## Documentation

- [Getting Started](docs/Getting-Started.md)
- [Connection and Authorization](docs/Connection-And-Authorization.md)
- [Live Activities](docs/Live-Activities.md), [Lock Screen Widgets](docs/Lock-Screen-Widgets.md), [Notch Experiences](docs/Notch-Experiences.md)
- [Providers](docs/Providers.md)
- [Transports](docs/Transports.md)
- [Migrating from 1.x](docs/Migration-v2.md)
- [Error Handling](docs/Error-Handling.md)
- [Changelog](CHANGELOG.md)

## License

MIT. See [LICENSE](LICENSE).
