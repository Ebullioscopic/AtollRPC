# Migrating from 1.x to 2.0

AtollRPC 2.0 is source compatible for most client apps. Presentation APIs, descriptors and dismissal callbacks are unchanged, and a 2.0 client still works against an Atoll that only speaks protocol v1. Most apps only need to update the version requirement and review the connection change described below.

## 1. Update the dependency

```swift
.package(url: "https://github.com/Ebullioscopic/AtollRPC.git", from: "2.0.0")
```

## 2. Review how the client connects

In 1.x, `AtollRPCClient` always connected to `ws://localhost:9020`. In 2.0 the `host` and `port` parameters are optional, and a client created without a `port` discovers Atoll on its own: the unix socket from the discovery file, then the advertised port, then 9021 (App Store edition), then 9020 (open-source edition). See [Transports](Transports.md).

| 1.x code | 2.0 behaviour | Action |
|----------|---------------|--------|
| `AtollRPCClient.shared` or `AtollRPCClient()` | Automatic discovery | None. Works with both editions. |
| `AtollRPCClient(port: 9020)` | Pinned to that port | Remove the port to reach the App Store edition as well. |
| `AtollRPCClient(host: "localhost")` | `host` is ignored without `port`; automatic discovery | Remove the argument, or add a `port` to pin. |
| `AtollRPCClient(host: h, port: p)` | Unchanged | None. |

To keep exact 1.x behaviour, pin the port:

```swift
let client = AtollRPCClient(port: AtollRPCDefaultPort)
```

`AtollRPCDefaultPort` (9020) now denotes the open-source edition's port; `AtollRPCAppStorePort` (9021) is new.

## 3. Authorization and tokens

Authorization calls are unchanged. When the user approves an app, a v2 Atoll also returns a client token, which the SDK stores in the app's keychain and presents on every connection. Nothing needs to be written to adopt this.

- To store tokens elsewhere, pass `tokenStore:` to the initialiser (`AtollMemoryTokenStore` or your own `AtollTokenStore`).
- To make Atoll ask the user again, call `forgetClientToken()`.
- Tokens are kept per edition, so an app approved in one edition is asked again in the other.

## 4. Optional: inspect the server

```swift
if let info = client.serverInfo {
    print(info.edition, info.appVersion, info.authorized)
}
let version = client.protocolVersion   // 2, or 1 against an older Atoll
```

`serverInfo` is `nil` until connected and against servers that predate v2.

## 5. Error codes

Three JSON-RPC error codes are new. They are delivered as `AtollRPCError.rpcError`, like every other server error, and are listed in `AtollRPCErrorCode`:

```swift
if case AtollRPCError.rpcError(let code, _, _) = error {
    switch AtollRPCErrorCode(rawValue: code) {
    case .notPaired?: break              // -32006
    case .providerRejected?: break       // -32007
    case .transportNotAllowed?: break    // -32008
    default: break
    }
}
```

Existing `switch` statements over `AtollRPCError` need no changes; the enum has no new cases.

## 6. Module layout

The wire types now live in `AtollRPCServerKit`, which `AtollRPC` re-exports. `import AtollRPC` continues to provide everything. Hosts and tools that only need the protocol types can depend on the `AtollRPCServerKit` product.

## New in 2.0

- `AtollProvider`, for apps that supply system data and control to Atoll. See [Providers](Providers.md).
- Unix domain socket transport and the `rpc.json` discovery file.
- The `atoll.hello` handshake, with v1 fallback.
- `AtollNotchExperienceDescriptor.TabConfiguration.contentLayout` (`.standard` or `.contentOnly`), ignored by older hosts.

## Checklist

- [ ] Dependency requires `2.0.0`.
- [ ] Any explicit `host`/`port` arguments reviewed.
- [ ] Sandboxed apps keep the `com.apple.security.network.client` entitlement for the WebSocket fallback.
- [ ] Error handling recognises `-32006` to `-32008` where relevant.
