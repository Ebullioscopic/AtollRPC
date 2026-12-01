//
//  AtollRPC.swift
//  AtollRPC
//
//  A Swift SDK for third-party apps to display live activities, lock screen widgets,
//  and notch experiences in Atoll, and for provider apps to supply system data,
//  via JSON-RPC over a unix domain socket or WebSocket.
//

import Foundation
@_exported import AtollRPCServerKit

/// AtollRPC version
public let AtollRPCVersion: String = "2.0.0"

/// WebSocket port of the open-source edition of Atoll.
public let AtollRPCDefaultPort: Int = 9020

/// WebSocket port of the Mac App Store edition of Atoll.
public let AtollRPCAppStorePort: Int = 9021

/// Loopback WebSocket ports the Mac App Store edition of Atoll may listen on (first free one wins).
public let AtollRPCAppStorePorts: ClosedRange<Int> = 9021...9029

/// Default WebSocket server host for Atoll RPC
public let AtollRPCDefaultHost: String = "localhost"
