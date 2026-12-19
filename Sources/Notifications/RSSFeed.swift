//
//  RSSFeed.swift
//  BocchiPlayer
//
//  Torrent RSS feeds (nyaa and the like): each item's title, its torrent as a magnet link, and when
//  it was published. The torrent comes from a magnet link, nyaa's `infoHash`, or a `btih` in the
//  link; items naming only a .torrent file are kept with that link.
//

import Foundation

nonisolated struct RSSItem: Hashable, Sendable {
    var title: String
    var guid: String
    var link: String?
    var published: Date?
    var infoHash: String?

    /// A magnet link for the item's torrent, when it names one.
    var magnet: String? {
        if let link, link.lowercased().hasPrefix("magnet:") { return link }
        guard let infoHash else { return nil }
        var components = URLComponents()
        components.scheme = "magnet"
        components.queryItems = [URLQueryItem(name: "xt", value: "urn:btih:\(infoHash)"), URLQueryItem(name: "dn", value: title)]
        return components.string
    }
}

nonisolated enum RSSFeed {
    static func parse(_ data: Data) -> [RSSItem] {
        let delegate = Parser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        parser.parse()
        return delegate.items
    }

    private final class Parser: NSObject, XMLParserDelegate {
        var items: [RSSItem] = []
        private var fields: [String: String]?
        private var enclosure: String?
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            switch name {
            case "item", "entry":
                fields = [:]
                enclosure = nil
            case "enclosure":
                enclosure = attributes["url"]
            case "link" where fields != nil:
                // Atom puts the link in an attribute.
                if let href = attributes["href"] { fields?["link"] = href }
            default:
                break
            }
            text = ""
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, foundCDATA block: Data) {
            text += String(decoding: block, as: UTF8.self)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            text = ""
            guard fields != nil else { return }
            switch name {
            case "item", "entry":
                if let item = makeItem() { items.append(item) }
                fields = nil
            default:
                if !value.isEmpty, fields?[name] == nil { fields?[name] = value }
            }
        }

        private func makeItem() -> RSSItem? {
            guard let fields, let title = fields["title"], !title.isEmpty else { return nil }
            let link = fields["link"] ?? enclosure
            let hash = fields["nyaa:infoHash"] ?? fields["infoHash"] ?? fields["torrent:infoHash"]
                ?? [link, enclosure, fields["guid"]].compactMap { $0 }.lazy.compactMap(Self.btih).first
            let published = (fields["pubDate"] ?? fields["published"] ?? fields["updated"]).flatMap(Self.date)
            return RSSItem(title: title, guid: fields["guid"] ?? fields["id"] ?? link ?? title, link: link,
                           published: published, infoHash: hash?.lowercased())
        }

        /// The info hash in a magnet link (`xt=urn:btih:<hash>`).
        static func btih(_ string: String) -> String? {
            guard let range = string.range(of: "urn:btih:", options: .caseInsensitive) else { return nil }
            let rest = string[range.upperBound...].prefix { $0.isLetter || $0.isNumber }
            return rest.count == 40 || rest.count == 32 ? String(rest) : nil
        }

        static func date(_ string: String) -> Date? {
            let rfc822 = DateFormatter()
            rfc822.locale = Locale(identifier: "en_US_POSIX")
            for format in ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "dd MMM yyyy HH:mm:ss Z"] {
                rfc822.dateFormat = format
                if let date = rfc822.date(from: string) { return date }
            }
            return ISO8601DateFormatter().date(from: string)
        }
    }
}
