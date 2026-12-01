# Capability Providers

A capability provider is an app that supplies system data and control to Atoll. Atoll uses providers for the information it cannot, or prefers not to, gather itself: volume and brightness changes, now playing metadata, media control, Bluetooth battery levels and Focus state.

Providers are written with `AtollProvider`. The class is `@MainActor`, prefers the unix domain socket, falls back to the App Store edition's loopback WebSocket when the socket can't be reached (see [Transports](Transports.md) and [Connecting](#connecting-socket-first-websocket-with-approval)), and speaks protocol v2.

## Lifecycle

1. Create an `AtollProvider` and install command handlers.
2. Call `register(_:)` with the capabilities you can offer. This connects, performs the `atoll.hello` handshake, asks the user's approval when connected over WebSocket and Atoll doesn't know the app yet, and sends `atoll.provider.register`.
3. Watch `wantedCapabilityUpdates()` and run a monitor only while its capability is wanted.
4. Send events with the `send…` methods; answer commands in your handlers.
5. Call `unregister()` and `disconnect()` when you stop.

```swift
import AtollRPC

@MainActor
final class MediaBridge {
    let provider = AtollProvider(displayName: "Media Bridge", version: "1.2.0")

    func start() async {
        provider.onConnectionChange { connected in
            print(connected ? "Registered with Atoll" : "Atoll went away")
        }

        provider.onMediaCommand { command in
            switch command {
            case .play, .pause, .toggle: break      // forward to the player
            case .next, .previous: break
            case .seek(let position): print(position)
            case .setShuffle(let on): print(on)
            case .setRepeat(let mode): print(mode)
            case .favorite(let on): print(on)
            }
        }

        do {
            let result = try await provider.register([.mediaNowPlaying, .mediaCommand])
            for rejection in result.rejected {
                print("Rejected \(rejection.capability.rawValue): \(rejection.reason)")
            }
        } catch AtollRPCError.rpcError(let code, let message, _) where code == AtollRPCErrorCode.providerRejected.rawValue {
            print("Nothing accepted: \(message)")
        } catch {
            print("Atoll is not reachable: \(error)")
        }
    }

    func stop() async {
        await provider.unregister()
        provider.disconnect()
    }
}
```

### Initialiser

```swift
AtollProvider(
    displayName: String,
    version: String = <CFBundleShortVersionString or "1.0">,
    bundleIdentifier: String? = nil,              // defaults to Bundle.main.bundleIdentifier
    discoveryDirectory: URL = AtollDiscovery.defaultDirectory,
    tokenStore: AtollTokenStore = AtollKeychainTokenStore(),
    webSocketPorts: [Int] = Array(AtollRPCAppStorePorts)   // 9021…9029; [] turns the fallback off
)
```

`displayName` and `version` are shown to the user in Atoll. `discoveryDirectory` and `webSocketPorts` exist for tests and custom hosts; production providers keep the defaults.

## Connecting: socket first, WebSocket with approval

`AtollProvider` tries these endpoints in order and keeps the first that answers:

1. The unix socket named in `rpc.json` in Atoll's app group container. Atoll checks the peer's code signature: a provider signed by Atoll's team is trusted without asking; any other provider gets `-32006 notPaired`, exactly as before.
2. When `rpc.json` or the socket can't be read or connected to, `ws://127.0.0.1` on ports 9021 to 9029 (the advertised port first, when the discovery file is readable). The provider keeps a port only if `atoll.hello` reports `edition: "appstore"`; anything else listening there is skipped.

The fallback exists because macOS 15 and later deny non-sandboxed apps without a provisioning profile access to another app's group container (`kTCCServiceSystemPolicyAppData`), so a Developer ID provider may never see the socket.

Over WebSocket Atoll can't verify which app is calling, so it only takes providers the user approved:

- If `atoll.hello` reports `authorized: false`, `register(_:)` sends `atoll.requestAuthorization` with the bundle identifier and the capabilities it is about to register. Atoll shows its approval panel listing those capabilities in plain words, and `register(_:)` waits for the answer (up to 150 seconds).
- On approval, Atoll returns a `clientToken`. It is kept in the token store (the app's keychain by default) and presented in every later handshake, so the user is asked once.
- A refusal throws `AtollRPCError.rpcError` with code `-32006` (`notPaired`). Atoll ignores repeat requests from the same app for 30 seconds after a refusal.
- If the user revokes the provider in Atoll's Settings › Extensions, Atoll sends `atoll.authorizationDidChange` (`isAuthorized: false`) and closes the connection. The provider deletes its token. Automatic reconnections never prompt; only an explicit `register(_:)` asks again, and Atoll answers `false` without a prompt for 30 seconds after a revocation.

`transport` reports which path the current connection uses (`.unixSocket` or `.webSocket`).

### Registration

`register(_:)` returns an `AtollProviderRegistrationResult` with the `accepted` capabilities and the `rejected` ones, each with a reason. Partial acceptance is not an error. If Atoll accepts none of them, `register(_:)` throws `AtollRPCError.rpcError` with code `-32007` (`providerRejected`).

After registration:

| Property | Meaning |
|----------|---------|
| `acceptedCapabilities` | What Atoll accepted. |
| `wantedCapabilities` | What Atoll currently wants events for. |
| `serverInfo` | The `AtollHelloResult` from the handshake: edition, app version, authorization state. |
| `transport` | `.unixSocket` or `.webSocket`; `nil` while disconnected. |
| `isConnected` | Whether the connection is open. |

If Atoll returns a `clientToken` with the registration result, it is stored in the token store and presented in later handshakes.

### Connection changes and reconnection

`onConnectionChange(_:)` reports `true` once a connection is established and registered, and `false` when it drops. It returns a `UUID`; pass it to `removeConnectionHandler(_:)` to stop observing.

When the connection drops, the accepted and wanted sets become empty and the SDK reconnects with exponential backoff (five attempts, starting at one second). On every reconnection the capabilities last passed to `register(_:)` are registered again, so callers do not need to repeat the call. After the attempts are exhausted, call `connectOnce()` or `register(_:)` again, for example when Atoll's lifecycle notification reports that it is active. `connectOnce()` is single-flight: concurrent callers share one attempt.

## Wanted capabilities

Atoll sends `atoll.provider.status` whenever the set of capabilities it needs changes, for example when the user turns a feature on or off. Providers must run the monitors behind a capability only while it is wanted. This keeps an idle provider at zero energy cost.

```swift
Task {
    for await wanted in provider.wantedCapabilityUpdates() {
        volumeMonitor.isRunning = wanted.contains(.systemVolume)
        nowPlayingMonitor.isRunning = wanted.contains(.mediaNowPlaying)
    }
}
```

The stream yields the current set immediately and every change after that. `isWanted(_:)` answers the same question synchronously. The `send…` methods drop events for capabilities that are not wanted and return `false`; they throw only when the provider is not connected.

## Capabilities

| Capability | `AtollCapability` | Events (provider to Atoll) | Commands (Atoll to provider) |
|------------|-------------------|----------------------------|------------------------------|
| `system.volume` | `.systemVolume` | `changed` | `set`, `setMuted`, `step` |
| `system.brightness` | `.systemBrightness` | `changed` | `set` |
| `system.keyboardBacklight` | `.systemKeyboardBacklight` | `changed` | `set` |
| `system.hud` | `.systemHUD` | none | `suppressNative` |
| `system.focus` | `.systemFocus` | `changed` | none |
| `media.nowPlaying` | `.mediaNowPlaying` | `changed`, `cleared` | none |
| `media.command` | `.mediaCommand` | none | `play`, `pause`, `toggle`, `next`, `previous`, `seek`, `setShuffle`, `setRepeat`, `favorite` |
| `device.bluetoothBattery` | `.deviceBluetoothBattery` | `changed` | none |

All levels are fractions from 0 to 1. The only exception is brightness, which may exceed 1 on XDR and upscaled displays.

## Sending events

Each event is wrapped in an `atoll.provider.event` notification carrying the capability, event name, payload and a timestamp.

| Method | Payload type |
|--------|--------------|
| `sendVolumeChanged(_:)` | `AtollVolumeChange` (`level`, `muted`, `device` with `name` and `kind`, `source`) |
| `sendBrightnessChanged(_:)` | `AtollBrightnessChange` (`level`, `displayID`, `isBuiltIn`, `source`, optional `displayName`) |
| `sendKeyboardBacklightChanged(_:)` | `AtollKeyboardBacklightChange` (`level`) |
| `sendNowPlaying(_:)` | `AtollNowPlaying` |
| `clearNowPlaying()` | empty payload, event `cleared` |
| `sendBluetoothBattery(_:)` | `AtollBluetoothBattery` (`address`, `name`, `kind`, `battery` with `single`, `left`, `right`, `case`) |
| `sendFocusChanged(_:)` | `AtollFocusChange` (`active`, `modeName`, `symbol`) |
| `send(_:event:payload:)` | any `Encodable` |

`source` is `.key` when the change came from a key press and `.external` when another app or the system made it. It lets Atoll tell user-initiated changes from background ones. `AtollAudioDeviceKind` (`speakers`, `headphones`, `airpods`, `bluetooth`, `display`, `other`) selects the icon.

### Now playing

```swift
let nowPlaying = AtollNowPlaying(
    bundleIdentifier: "com.apple.Music",
    title: "So What",
    artist: "Miles Davis",
    album: "Kind of Blue",
    duration: 562,
    elapsed: 12,
    playbackRate: 1,
    isPlaying: true,
    canShuffle: true,
    canRepeat: true
)
try await provider.sendNowPlaying(nowPlaying)
```

- `elapsed` is the position sampled at `timestamp` (seconds since 1970, defaulting to now). The position is extrapolated from `playbackRate`, so send a new event only when playback state, rate or position changes, not on a timer. `elapsed(at:)` performs the same calculation.
- `artworkPNGBase64` is a PNG of at most 512 pixels on the long edge. Send it with an `artworkHash`, and omit the image in later updates while the hash is unchanged.
- `canShuffle`, `canRepeat` and `canFavorite` decide which controls Atoll shows; `shuffle` and `repeat` (`AtollRepeatMode`: `off`, `one`, `all`) carry their state.
- Send `clearNowPlaying()` when playback ends and no player remains.

## Handling commands

Atoll sends `atoll.provider.command` requests and waits for a reply. Install one handler per capability; installing another replaces it.

| Method | Covers |
|--------|--------|
| `onMediaCommand(_:)` | `media.command`, decoded to `AtollMediaCommand` |
| `onSystemCommand(_:)` | `system.volume`, `system.brightness`, `system.keyboardBacklight` and `system.hud`, decoded to `AtollSystemCommand` |
| `onCommand(_:_:)` | one capability, raw `AtollProviderCommand`; returns an `AtollJSONValue` result |

`AtollSystemCommand` cases are `setVolume`, `setMuted`, `stepVolume`, `setBrightness(level:displayID:)`, `setKeyboardBacklight` and `suppressNativeHUD`. `displayID` is `nil` when Atoll does not name a display.

Replies are produced as follows:

- A typed handler that returns normally replies with `null`; `onCommand` replies with the value you return.
- Throw `AtollRPCError.rpcError(code:message:data:)` to reply with a specific JSON-RPC error. Any other error becomes `-32603` (internal error) with its localized description.
- A command for a capability without a handler is answered with `-32005` (unsupported); an unrecognised command name is answered with `-32602` (invalid params).

Handlers are `@Sendable` closures and may run off the main actor. Hop to the main actor before touching main-actor state.

### Native HUD suppression

`system.hud` lets Atoll replace the system volume and brightness overlays. When Atoll sends `suppressNative` with `on: true`, the provider suppresses the native on-screen display and handles the media keys; when it sends `on: false`, the provider must hand both back to the system. Providers take over only while Atoll asks.

## Errors

| Code | Name | When |
|------|------|------|
| `-32006` | `notPaired` | Atoll does not recognise the app as approved, or the user declined it. |
| `-32007` | `providerRejected` | Atoll accepted none of the requested capabilities. |
| `-32008` | `transportNotAllowed` | Sent by Atoll builds from before the WebSocket fallback, which take providers only on the unix socket. |

These arrive as `AtollRPCError.rpcError`; compare the code with `AtollRPCErrorCode`.
