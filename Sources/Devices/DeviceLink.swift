//
//  DeviceLink.swift
//  BocchiPlayer
//
//  How the user's paired devices talk to each other on their own network: encrypted with a key only they have,
//  so nobody else can connect, or listen in. One question at a time on a connection; the answer may carry bytes.
//

import CryptoKit
import Foundation
import Network

/// An episode's file on another device, without its name or place.
nonisolated struct SharedFile: Codable, Hashable, Sendable {
    var id: String
    var mediaId: Int
    var episode: Int
    var size: Int64
    var added: Date
    var quality: String?
    /// "mkv", "mp4": how to open it.
    var kind: String
}

nonisolated enum DeviceLink {
    static let service = "_bocchiplayer._tcp"

    /// New fields must be optional: the user's devices are updated at different times.
    struct Request: Codable, Sendable {
        enum Kind: String, Codable, Sendable {
            /// The files there are, and again whenever that changes.
            case watch
            /// Bytes of a file.
            case read
            /// What a file is called: only asked for one the user copies.
            case name
        }

        var kind: Kind
        var file: String?
        var offset: Int64?
        var length: Int?
    }

    struct Reply: Codable, Sendable {
        var files: [SharedFile]?
        /// So many bytes follow.
        var bytes: Int?
        var problem: String?
        var name: String?
    }

    /// The file isn't shared, or can't be read: asking again is no use.
    struct Refused: Error { var problem: String }

    /// Of one question, and of one answer without the bytes after it.
    static let mostRequest = 4096, mostReply = 8 << 20
    /// Of the bytes in one answer.
    static let mostBytes = 4 << 20

    static func parameters(_ keys: DeviceKeys) -> NWParameters {
        let tls = NWProtocolTLS.Options(), options = tls.securityProtocolOptions
        func data(_ bytes: Data) -> __DispatchData { bytes.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData }
        sec_protocol_options_add_pre_shared_key(options, data(keys.link), data(Data("BocchiPlayer".utf8)))
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        // The newer one has no such keys.
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        // Says within about 15 s that the other one is gone.
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 3
        tcp.keepaliveCount = 3
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.prohibitedInterfaceTypes = [.cellular]
        return parameters
    }
}

/// A connection with `async` calls. Used by one task at a time.
nonisolated final class DeviceConnection: Sendable {
    let connection: NWConnection
    private static let queue = DispatchQueue(label: "DeviceConnection", qos: .userInitiated, attributes: .concurrent)

    init(_ connection: NWConnection) { self.connection = connection }

    convenience init(to endpoint: NWEndpoint, _ keys: DeviceKeys) {
        self.init(NWConnection(to: endpoint, using: DeviceLink.parameters(keys)))
    }

    /// Waits until it stands. One that would wait for the network to change fails instead.
    func open() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.stateUpdateHandler = { [connection] state in
                    let result: Result<Void, Error>
                    switch state {
                    case .ready: result = .success(())
                    case .failed(let error), .waiting(let error): result = .failure(error)
                    case .cancelled: result = .failure(CancellationError())
                    default: return
                    }
                    connection.stateUpdateHandler = nil
                    if case .failure = result { connection.cancel() }
                    continuation.resume(with: result)
                }
                connection.start(queue: DispatchQueue(label: "DeviceConnection.one", target: Self.queue))
            }
        } onCancel: { connection.cancel() }
    }

    func close() { connection.cancel() }

    func send(_ message: some Encodable, bytes: Data = Data()) async throws {
        let json = try JSONEncoder().encode(message)
        var out = withUnsafeBytes(of: UInt32(json.count).bigEndian) { Data($0) }
        out += json
        out += bytes
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: out, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    func receive<Message: Decodable>(_ type: Message.Type, most: Int) async throws -> Message {
        let count = try await receive(4).reduce(0) { $0 << 8 | Int($1) }
        guard count > 0, count <= most else { throw DeviceLink.Refused(problem: "too long") }
        return try JSONDecoder().decode(type, from: await receive(count))
    }

    /// Exactly `count` bytes.
    func receive(_ count: Int) async throws -> Data {
        guard count > 0 else { return Data() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                    if let data, data.count == count { continuation.resume(returning: data) } else {
                        continuation.resume(throwing: error ?? NWError.posix(.ECONNRESET))
                    }
                }
            }
        } onCancel: { connection.cancel() }
    }

    func name(of file: String) async throws -> String {
        try await send(DeviceLink.Request(kind: .name, file: file))
        let reply = try await receive(DeviceLink.Reply.self, most: DeviceLink.mostRequest)
        guard let name = reply.name else { throw DeviceLink.Refused(problem: reply.problem ?? "no name") }
        return name
    }

    /// Bytes of a file.
    func read(_ file: String, at offset: Int64, _ length: Int) async throws -> Data {
        try await send(DeviceLink.Request(kind: .read, file: file, offset: offset, length: length))
        let reply = try await receive(DeviceLink.Reply.self, most: DeviceLink.mostReply)
        if let problem = reply.problem { throw DeviceLink.Refused(problem: problem) }
        guard let count = reply.bytes, count <= length else { throw DeviceLink.Refused(problem: "no bytes") }
        return try await receive(count)
    }
}
