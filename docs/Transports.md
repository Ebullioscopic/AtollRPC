# Transports

AtollRPC carries JSON-RPC 2.0 messages over one of two transports. The messages are identical on both; only the framing and the way a client finds Atoll differ.

| | Unix domain socket | WebSocket |
|---|---|---|
| Introduced | 2.0 | 1.0 |
| Address | `rpc.sock`, named in the discovery file | `ws://127.0.0.1:9021` (App Store) or `ws://localhost:9020` (open source) |
| Framing | 4-byte big-endian length prefix | one message per WebSocket frame |
| Client apps | yes | yes |
| Providers | yes; Atoll's team is trusted by signature | App Store edition only, after the user approves (fallback) |

## Editions and ports

| Edition | `AtollEdition` raw value | Port | Constant |
|---------|--------------------------|------|----------|
| Open source | `opensource` | 9020 | `AtollRPCDefaultPort` |
| Mac App Store | `appstore` | 9021 (first free of 9021–9029) | `AtollRPCAppStorePort`, `AtollRPCAppStorePorts` |

The editions use different ports so that a client can tell them apart. The running edition is recorded in the discovery file and reported in the handshake, where it is available as `serverInfo?.edition`.

## Discovery file

Atoll writes `rpc.json` to its app group container:

```
~/Library/Group Containers/9Y64TRM77N.com.ebullioscopic.atoll/rpc.json
```

```json
{"app":"Atoll","edition":"appstore","pid":4211,"port":9021,"socket":"rpc.sock","version":2}
```

| Field | Meaning |
|-------|---------|
| `version` | Protocol version the server speaks. |
| `app` | Always `Atoll`. |
| `edition` | `opensource` or `appstore`. |
| `port` | WebSocket port, when the WebSocket server is enabled. |
| `socket` | Unix socket file name, relative to the directory holding `rpc.json`. |
| `pid` | Process identifier of the running Atoll. |

The file is written atomically, so readers never see a partial file. `AtollDiscovery` models it:

```swift
if let discovery = AtollDiscovery.read() {
    print(discovery.edition, discovery.port as Any, discovery.socketURL()?.path as Any)
}
```

`AtollDiscovery.defaultDirectory` resolves the real home directory rather than the sandbox container, so sandboxed and non-sandboxed processes look in the same place.

## How a client chooses an endpoint

`AtollRPCClient()` with no `port` tries these endpoints in order and keeps the first that opens:

1. The unix socket named in the discovery file.
2. The WebSocket port advertised in the discovery file, on `127.0.0.1`.
3. `ws://127.0.0.1:9021`.
4. `ws://localhost:9020`.

Without a discovery file, only steps 3 and 4 are tried. A client created with a `port` uses exactly that WebSocket endpoint, which is the 1.x behaviour; `host` is honoured only together with `port` and defaults to `127.0.0.1`.

```swift
let automatic = AtollRPCClient()                                   // discovery, then 9021, then 9020
let openSourceOnly = AtollRPCClient(port: AtollRPCDefaultPort)     // ws://127.0.0.1:9020 only
let appStoreOnly = AtollRPCClient(host: "127.0.0.1", port: AtollRPCAppStorePort)
```

`AtollProvider` tries step 1, then `ws://127.0.0.1` on 9021 to 9029 (the advertised port first when the discovery file is readable). It never tries the open-source port, and it drops any WebSocket endpoint whose `atoll.hello` doesn't report `edition: "appstore"`. Over WebSocket, `register(_:)` asks the user's approval before registering when Atoll doesn't know the app; see [Providers](Providers.md#connecting-socket-first-websocket-with-approval). When nothing answers, `register(_:)` throws `AtollRPCError.atollNotReachable`.

### Sandboxing

A sandboxed app needs the `com.apple.security.network.client` entitlement to reach Atoll over WebSocket. The unix socket lives in Atoll's app group container, which a sandboxed app outside that group generally cannot open; such apps fall back to WebSocket automatically.

On macOS 15 and later, a non-sandboxed app without a provisioning profile that authorizes the group is also denied the container (`kTCCServiceSystemPolicyAppData`), even when it is signed by Atoll's team. Providers in that situation use the WebSocket fallback, where the user approves them once.

## Unix socket framing

Each message is preceded by its length in bytes as an unsigned 32-bit big-endian integer:

```
+----------------+---------------------------+
| length (UInt32)| UTF-8 JSON-RPC message    |
| big-endian     | `length` bytes            |
+----------------+---------------------------+
```

Frames larger than 4 MiB (`AtollFrameCodec.maximumFrameLength`) are rejected and the connection is closed. `AtollFrameCodec.encode(_:)` produces a frame; `AtollFrameDecoder` accepts bytes as they arrive, in any split, and returns complete messages:

```swift
var decoder = AtollFrameDecoder()
let messages = try decoder.append(receivedBytes)   // [Data], possibly empty
```

## Handshake

Immediately after connecting, the SDK sends `atoll.hello`:

```json
{"jsonrpc":"2.0","id":"1","method":"atoll.hello","params":{
  "protocolVersion":2,"bundleIdentifier":"com.example.app","clientToken":"…",
  "role":"extension","sdk":"AtollRPC-swift/2.0.0"}}
```

```json
{"jsonrpc":"2.0","id":"1","result":{
  "protocolVersion":2,"edition":"appstore","appVersion":"2.1.0",
  "authorized":true,"capabilitiesWanted":[]}}
```

`role` is `extension` for `AtollRPCClient` and `provider` for `AtollProvider`. The result is exposed as `serverInfo` (`AtollHelloResult`). An Atoll that predates protocol v2 answers "method not found"; the client then leaves `serverInfo` as `nil`, reports `protocolVersion == 1` and continues with v1 semantics. No call site needs to change.

## Client tokens

When the user approves an app, `atoll.requestAuthorization` returns a `clientToken` to v2 clients. The SDK stores it and presents it in every later `atoll.hello`, so approval survives reconnections and relaunches.

- The default store, `AtollKeychainTokenStore`, keeps tokens as generic passwords in the app's own keychain under the service `AtollRPC`, one item per bundle identifier and edition (`com.example.app@appstore`). Items are accessible after first unlock and never leave the device.
- `AtollMemoryTokenStore` keeps tokens in memory, for tests and short-lived tools.
- Any type conforming to `AtollTokenStore` can be passed as `tokenStore:` to `AtollRPCClient` or `AtollProvider`.
- `forgetClientToken()` deletes the stored token so that the user is asked again.

Hosts store only a hash of each token. `AtollToken.generate()` creates 256 random bits encoded as unpadded base64url, `AtollToken.hash(_:)` returns the hex SHA-256, and `AtollToken.matches(_:hash:)` compares in constant time.

## Timeouts and reconnection

| Setting | Value |
|---------|-------|
| Unix socket and WebSocket connect timeout | 3 seconds |
| Provider approval (`atoll.requestAuthorization`) | 150 seconds |
| Request timeout | 15 seconds (`AtollRPCError.timeout`) |
| Reconnect attempts after a drop | 5, with delays of 1, 2, 4, 8 and 16 seconds |

Pending requests fail with `AtollRPCError.connectionFailed` when the connection drops. `disconnect()` stops reconnection.

## Implementing a host

`AtollRPCServerKit` contains everything a host needs to speak the protocol, with no dependency on the client: `AtollDiscovery` (`write(to:)`, `remove(from:)`), the frame codec, the handshake and provider message types, the capability payloads, `AtollRPCErrorCode`, `AtollMethod` and `AtollToken`. A host should:

1. Listen on a unix socket in its group container and, optionally, on its edition's WebSocket port.
2. Write `rpc.json` once listening, and remove it on exit.
3. Answer `atoll.hello`, and keep serving v1 clients that skip it.
4. Take `role: "provider"` connections on WebSocket only from clients the user approved (a valid `clientToken`); answer others' `atoll.provider.register` with `-32006`. Hosts that don't support providers on WebSocket answer with `-32008`.
5. Send `atoll.provider.status` whenever the set of wanted capabilities changes.
