//
//  SyncServer.swift
//  BocchiPlayer
//
//  Our server's part in sync: it keeps sealed records and counts their changes. What a record is, and which of
//  two versions counts, only the devices know.
//

import Foundation

nonisolated enum SyncError: LocalizedError, Equatable {
    /// The pairing was reset, or not used for half a year.
    case noGroup
    case full
    case server(Int)
    case codeUsed
    case notACode

    var errorDescription: String? {
        switch self {
        case .noGroup: "These devices are no longer paired."
        case .full: "The server has no room at the moment."
        case .server(let status): "The server couldn't answer (\(status))."
        case .codeUsed: "This code was already used, or is older than 10 minutes. Show a new one and try again."
        case .notACode: "This isn't a code from BocchiPlayer's Devices settings."
        }
    }
}

nonisolated protocol SyncServer: Sendable {
    /// Starts the devices' group, or does nothing when it is there.
    func start() async throws
    func changes(since seq: Int) async throws -> SyncPage
    func save(_ changes: [SyncChange]) async throws -> SyncSaved
    /// Deletes the group and all it has.
    func deleteAll() async throws
    /// Leaves the devices' sealed key for a new device.
    func offer(_ sealed: String, at address: String) async throws
}

nonisolated struct SyncRecord: Codable, Equatable, Sendable {
    var id: String
    /// Counts up with every change in the group.
    var seq: Int
    var data: String
}

nonisolated struct SyncPage: Codable, Sendable {
    var records: [SyncRecord]
    var seq: Int
    var more: Bool
}

nonisolated struct SyncChange: Codable, Sendable {
    var id: String
    /// The `seq` this device last saw of it (0: none). The server refuses the change when it has moved on since.
    var base: Int
    var data: String
}

nonisolated struct SyncSaved: Codable, Sendable {
    var saved: [String: Int]
    /// Those refused, as they are now.
    var newer: [SyncRecord]
}

nonisolated struct SyncClient: SyncServer {
    let token: String
    private let base: URL
    private let session: URLSession

    init?(token: String, base: URL? = SyncClient.address, session: URLSession = .uncached) {
        guard let base else { return nil }
        self.token = token
        self.base = base
        self.session = session
    }

    /// Next to the backdrops. Nil in a build without our server, which has no sync then.
    static var address: URL? {
        #if DEBUG
        // `BOCCHI_SYNC_SERVER=http://localhost:5173/bocchi`: a server of one's own, for development.
        if let own = ProcessInfo.processInfo.environment["BOCCHI_SYNC_SERVER"], !own.isEmpty { return URL(string: own) }
        #endif
        return Secrets.backdropServer.flatMap { URL(string: $0)?.deletingLastPathComponent() }
    }

    func start() async throws { _ = try await send("sync", "PUT") }

    func changes(since seq: Int) async throws -> SyncPage {
        try JSONDecoder().decode(SyncPage.self, from: await send("sync", "GET", query: "since=\(seq)"))
    }

    func save(_ changes: [SyncChange]) async throws -> SyncSaved {
        try JSONDecoder().decode(SyncSaved.self, from: await send("sync", "POST", body: JSONEncoder().encode(["changes": changes])))
    }

    func deleteAll() async throws { _ = try await send("sync", "DELETE") }

    func offer(_ sealed: String, at address: String) async throws {
        _ = try await send("pair", "POST", body: JSONEncoder().encode(["code": address, "data": sealed]))
    }

    /// Fetches what a scanned code stands for. It works once.
    static func take(_ code: PairingCode, session: URLSession = .uncached) async throws -> PairingCode.Offer {
        guard let client = SyncClient(token: "", session: session) else { throw SyncError.server(0) }
        let data = try await client.send("pair/take", "POST", body: JSONEncoder().encode(["code": code.address]))
        guard let sealed = try JSONDecoder().decode([String: String].self, from: data)["data"] else { throw SyncError.codeUsed }
        return try code.open(sealed)
    }

    @concurrent private func send(_ path: String, _ method: String, query: String? = nil, body: Data? = nil) async throws -> Data {
        var parts = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        parts.query = query
        var request = URLRequest(url: parts.url!)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard 200..<300 ~= status else { throw Self.error(status, data) }
        return data
    }

    /// A device unpairs itself when its group is gone, so that has to be what the server said, in its own words
    /// (`server/src/sync.ts`): an address it doesn't know, or a page of someone in between, is a 404 too.
    static func error(_ status: Int, _ answer: Data) -> SyncError {
        switch (status, try? JSONDecoder().decode([String: String].self, from: answer)["error"]) {
        case (404, "no such group"): .noGroup
        case (404, "this code is used or too old"): .codeUsed
        case (507, _): .full
        default: .server(status)
        }
    }
}
