# AtollRPC Wiki

Welcome to the AtollRPC documentation. AtollRPC is a Swift SDK for third-party macOS apps to display **live activities**, **lock screen widgets**, and **notch experiences** in [Atoll](https://github.com/Ebullioscopic/Atoll) via JSON-RPC over a unix domain socket or WebSocket, and for provider apps to supply system data to Atoll.

## Pages

| Page | Description |
|------|-------------|
| [Getting Started](Getting-Started.md) | Installation, setup, and your first live activity |
| [Connection & Authorization](Connection-And-Authorization.md) | WebSocket lifecycle, reconnection, and authorization flow |
| [Live Activities](Live-Activities.md) | Descriptor reference, trailing content, progress indicators, sneak peek |
| [Lock Screen Widgets](Lock-Screen-Widgets.md) | Widget layouts, content elements, appearance customization |
| [Notch Experiences](Notch-Experiences.md) | Tab and minimalistic configurations, web content |
| [Providers](Providers.md) | Supplying volume, brightness, now playing and other capabilities |
| [Transports](Transports.md) | Unix socket, WebSocket, discovery, handshake and tokens |
| [Migrating from 1.x](Migration-v2.md) | Upgrading to AtollRPC 2.0 |
| [Error Handling](Error-Handling.md) | Error types, recovery patterns, debugging |
| [Architecture](Architecture.md) | Protocol details, message format, server internals |

## Quick Links

- [AtollRPC GitHub Repository](https://github.com/Ebullioscopic/AtollRPC)
- [Atoll Main App](https://github.com/Ebullioscopic/Atoll)
- [AtollExtensionKit (XPC variant)](https://github.com/Ebullioscopic/AtollExtensionKit)
- [atoll-js (JavaScript/TypeScript SDK)](https://github.com/Ebullioscopic/atoll-js)
