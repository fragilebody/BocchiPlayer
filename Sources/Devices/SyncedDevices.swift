//
//  SyncedDevices.swift
//  BocchiPlayer
//
//  Which devices are paired, for the list in Settings. Each says so of itself.
//

import Foundation

@MainActor
final class SyncedDevices: SyncedData {
    /// New fields must be optional: the user's devices are updated at different times.
    nonisolated struct Device: Codable, Equatable, Identifiable {
        nonisolated enum Kind: String, Codable { case mac, iPhone, iPad }

        var id: String
        var name: String
        var kind: Kind
        var seen: Date
        /// The user turned it off there.
        var hasLeft = false
        /// Its Library can be played by the others.
        var sharesLibrary: Bool?
    }

    private static let prefix = "device/"
    /// How often this device says that it is still there, at most.
    private nonisolated static let interval: TimeInterval = 3600

    /// One that wasn't seen for this long isn't listed: it may have left without a network to say so. It is again as
    /// soon as it syncs.
    nonisolated static let listedFor: TimeInterval = 60 * 86_400

    private(set) var own: Device
    private(set) var others: [String: Device]
    private let changed: () -> Void

    init(own: Device, others: [String: Device], changed: @escaping () -> Void) {
        self.own = own
        self.others = others
        self.changed = changed
    }

    func seen(now: Date = Date()) {
        if now.timeIntervalSince(own.seen) > Self.interval { own.seen = now }
    }

    func leave() { own.hasLeft = true }

    func share(_ shares: Bool) { own.sharesLibrary = shares ? true : nil }

    func listed(now: Date = Date()) -> [Device] {
        others.values.filter { now.timeIntervalSince($0.seen) < Self.listedFor }.sorted { $0.name < $1.name }
    }

    var prefixes: [String] { [Self.prefix] }

    func contents() -> [String: Data] { [Self.prefix + own.id: SyncCoding.encode(own)] }

    func merge(_ incoming: [String: Data], isFirst: Bool) -> [String: Data] {
        let read = incoming.compactMapValues { SyncCoding.decode($0, as: Device.self) }
        let before = others
        for device in read.values where device.id != own.id { others[device.id] = device.hasLeft ? nil : device }
        if others != before { changed() }
        return read.mapValues(SyncCoding.encode)
    }
}
