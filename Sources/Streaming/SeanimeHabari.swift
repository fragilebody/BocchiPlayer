//
//  SeanimeHabari.swift
//  BocchiPlayer
//
//  Seanime's `$habari.parse(name)` (github.com/5rahim/habari, its anitomy port), which torrent
//  providers call to read release names. It must answer at once, and a page's only synchronous way
//  to native code is `prompt()`: the prelude calls `prompt("bocchi:habari", name)` and the hidden
//  page's UI delegate answers with the parse as JSON, in habari's `Metadata` shape.
//

import Foundation
import WebKit
import Anitomy

@MainActor
final class SeanimeHabari: NSObject, WKUIDelegate {
    static let shared = SeanimeHabari()
    static let promptName = "bocchi:habari"

    /// habari's `Metadata`: snake_case keys, list fields as string arrays, empty ones left out.
    nonisolated static func metadata(_ name: String) -> [String: Any] {
        let result = Anitomy.parse(name)
        let lists: [String: String] = [
            "season": "season_number", "part": "part_number", "volume": "volume_number", "episode": "episode_number",
            "type": "anime_type", "audio_term": "audio_term", "device": "device_compatibility", "language": "language",
            "release_information": "release_information", "release_version": "release_version", "source": "source",
            "subtitles": "subtitles", "video_term": "video_term",
        ]
        let strings: [String: String] = [
            "title": "title", "year": "year", "episode_title": "episode_title", "file_checksum": "file_checksum",
            "file_extension": "file_extension", "release_group": "release_group", "video_resolution": "video_resolution",
        ]
        var out: [String: Any] = ["file_name": name]
        for element in result.elements {
            if let key = lists[element.kind] {
                out[key] = ((out[key] as? [String]) ?? []) + [element.value]
            } else if let key = strings[element.kind], out[key] == nil {
                out[key] = element.value
            }
        }
        if let title = out["title"] as? String { out["formatted_title"] = title }
        return out
    }

    nonisolated static func metadataJSON(_ name: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: metadata(name))) ?? Data("{}".utf8)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
        guard prompt == Self.promptName else { return completionHandler(nil) }
        completionHandler(Self.metadataJSON(defaultText ?? ""))
    }
}
