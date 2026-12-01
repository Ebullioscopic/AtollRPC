# Changelog

All notable changes to AtollRPC are documented in this file. The project follows [Semantic Versioning](https://semver.org).

## 2.0.0 - 2026-12-01

Protocol v2. Clients remain compatible with Atoll builds that speak protocol v1, and v2 servers continue to accept 1.x clients. See [Migrating from 1.x](docs/Migration-v2.md).

### Added

- `AtollProvider` for capability providers: registration, wanted-capability updates, typed events (`system.volume`, `system.brightness`, `system.keyboardBacklight`, `system.focus`, `media.nowPlaying`, `device.bluetoothBattery`) and typed commands (`media.command`, volume, brightness, keyboard backlight, `system.hud`). Connection-state callbacks and single-flight connection.
- Provider WebSocket fallback: when the app group container or its socket can't be reached (macOS 15+ denies it to non-sandboxed apps without a provisioning profile), `AtollProvider` connects to the App Store edition on `ws://127.0.0.1:9021…9029`, checks the edition in `atoll.hello`, and asks the user's approval (`atoll.requestAuthorization` with the capabilities) before registering. `transport`, `AtollRPCAppStorePorts` and the `webSocketPorts:` initialiser parameter.
- Unix domain socket transport with 4-byte big-endian length framing.
- `rpc.json` discovery file in the Atoll app group container, modelled by `AtollDiscovery`.
- Automatic endpoint selection: discovered socket, advertised port, 9021, then 9020.
- `AtollRPCAppStorePort` (9021) for the Mac App Store edition.
- `atoll.hello` handshake; `AtollRPCClient.serverInfo` and `protocolVersion`.
- Client tokens issued on approval, stored through `AtollTokenStore` (`AtollKeychainTokenStore` by default, `AtollMemoryTokenStore` for tests); `forgetClientToken()`.
- `AtollRPCServerKit` library product with the wire types, frame codec, discovery and token helpers for host implementations.
- Error codes `-32006` (`notPaired`), `-32007` (`providerRejected`) and `-32008` (`transportNotAllowed`) in `AtollRPCErrorCode`.
- `TabConfiguration.contentLayout` (`.standard`, `.contentOnly`) for notch experience tabs.
- Optional `displayName` on `AtollBrightnessChange`, so hosts can label external display brightness changes. Omitted from the payload when `nil`.

### Changed

- `AtollRPCClient.init(host:port:bundleIdentifier:tokenStore:)`: `host` and `port` are optional. Without a `port` the client discovers Atoll instead of connecting to `localhost:9020`. Passing a `port` keeps the 1.x behaviour.
- `AtollRPCVersion` is `2.0.0`.
