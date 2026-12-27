//
//  DeviceKeys.swift
//  BocchiPlayer
//
//  The user's paired devices share one key. Everything they send each other through our server is encrypted
//  with it, and the server only ever sees what is made from it here: a token, scrambled names, sealed records.
//

import CryptoKit
import Foundation

nonisolated struct DeviceKeys: Sendable, Equatable {
    /// 32 random bytes, in the Keychain.
    let secret: Data

    /// What the devices sign in to the server with.
    let token: String
    private let records: SymmetricKey
    private let names: SymmetricKey
    /// For connections between the devices themselves (`DeviceLink`).
    let link: Data

    init?(secret: Data) {
        guard secret.count == 32 else { return nil }
        self.secret = secret
        let key = SymmetricKey(data: secret)
        token = Self.derive(key, "server token").hex
        records = Self.derive(key, "records")
        names = Self.derive(key, "record names")
        link = Self.derive(key, "local network").bytes
    }

    static func random() -> DeviceKeys { DeviceKeys(secret: SymmetricKey(size: .bits256).bytes)! }

    /// Another key for each purpose, so that one of them gives nothing away about the others.
    static func derive(_ key: SymmetricKey, _ purpose: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: key, info: Data("BocchiPlayer devices: \(purpose)".utf8), outputByteCount: 32)
    }

    /// What a record is called on the server.
    func id(of name: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(name.utf8), using: names).map { String(format: "%02x", $0) }.joined()
    }

    /// A record for the server. Its id is sealed in, so the server can't pass one off as another.
    func seal(_ content: Data, name: String) throws -> String {
        try Self.seal(Data(name.utf8) + [0] + content, with: records, for: id(of: name))
    }

    func open(_ sealed: String, id: String) throws -> (name: String, content: Data) {
        let plain = try Self.open(sealed, with: records, for: id)
        guard let end = plain.firstIndex(of: 0), let name = String(data: plain[..<end], encoding: .utf8), self.id(of: name) == id else {
            throw CryptoKitError.authenticationFailure
        }
        return (name, Data(plain[plain.index(after: end)...]))
    }

    static func seal(_ data: Data, with key: SymmetricKey, for id: String) throws -> String {
        try ChaChaPoly.seal(data, using: key, authenticating: Data(id.utf8)).combined.base64EncodedString()
    }

    static func open(_ sealed: String, with key: SymmetricKey, for id: String) throws -> Data {
        guard let data = Data(base64Encoded: sealed) else { throw CryptoKitError.authenticationFailure }
        return try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: data), using: key, authenticating: Data(id.utf8))
    }
}

/// What a new device scans. It isn't the devices' key: that waits on the server, sealed with this, until it is
/// fetched once or ten minutes have gone. An old photo of a code is worth nothing.
nonisolated struct PairingCode: Sendable, Equatable {
    /// No link: a web page could open one, and put the user's device among a stranger's.
    private static let start = "BocchiPlayer-devices-1-"

    private let secret: Data

    init() { secret = SymmetricKey(size: .bits128).bytes }

    init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(Self.start), let data = Data(hexText: text.dropFirst(Self.start.count)), data.count == 16 else { return nil }
        secret = data
    }

    var text: String { Self.start + secret.map { String(format: "%02x", $0) }.joined() }

    /// What the server knows the offer by.
    var address: String { DeviceKeys.derive(SymmetricKey(data: secret), "pairing address").hex }

    /// The devices' key on its way to a new one, with the name of the device that shows the code.
    struct Offer: Codable, Equatable, Sendable {
        var secret: Data
        var from: String
    }

    func seal(_ offer: Offer) throws -> String {
        try DeviceKeys.seal(JSONEncoder().encode(offer), with: key, for: address)
    }

    func open(_ sealed: String) throws -> Offer {
        try JSONDecoder().decode(Offer.self, from: DeviceKeys.open(sealed, with: key, for: address))
    }

    private var key: SymmetricKey { DeviceKeys.derive(SymmetricKey(data: secret), "pairing key") }
}

nonisolated extension SymmetricKey {
    var bytes: Data { withUnsafeBytes { Data($0) } }
    var hex: String { bytes.map { String(format: "%02x", $0) }.joined() }
}

nonisolated private extension Data {
    init?(hexText text: Substring) {
        guard text.count.isMultiple(of: 2), text.allSatisfy(\.isHexDigit) else { return nil }
        var bytes: [UInt8] = [], rest = text
        while !rest.isEmpty {
            guard let byte = UInt8(rest.prefix(2), radix: 16) else { return nil }
            bytes.append(byte)
            rest = rest.dropFirst(2)
        }
        self.init(bytes)
    }
}
