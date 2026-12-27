//
//  TouchSettings.swift
//  BocchiPlayer (iOS)
//
//  The account and the settings, behind the user's picture on Home. The same settings as the Mac's, those that
//  matter here.
//

import AetherEngine
import SwiftUI
import KitaCore

struct AccountSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.listService) private var service

    var body: some View {
        NavigationStack {
            Form {
                AccountSection()
                Section {
                    NavigationLink { TouchSourcesSettings() } label: { Label("Sources", systemImage: "shippingbox") }
                    NavigationLink { TouchTorrentSettings() } label: { Label("Torrents", systemImage: "arrow.up.arrow.down.circle") }
                    NavigationLink { TouchPlaybackSettings() } label: { Label("Playback", systemImage: "play.rectangle") }
                    NavigationLink { TouchDisplaySettings() } label: { Label("Home and Display", systemImage: "rectangle.3.group") }
                    NavigationLink { TouchStorageSettings() } label: { Label("Storage", systemImage: "internaldrive") }
                }
                DiagnosticsSection()
                Section {
                    LabeledContent("Version", value: AppConstants.App.clientVersion)
                    LabeledContent("Playback Engine", value: "AetherEngine \(AetherEngine.version)")
                } footer: {
                    Text("\(service == .myAnimeList ? "Titles" : "Lists, titles") and descriptions come from AniList. Backdrops come from Crunchyroll, Netflix or Kitsu, found by BocchiPlayer's own server, which is told the anime. Episode titles, pictures, logos, cast and other backdrops come from TMDB. This product uses the TMDB API but is not endorsed or certified by TMDB.")
                }
            }
            .navigationTitle("Settings")
            .toolbarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", role: .close) { dismiss() } } }
        }
        .modifier(ErrorAlert())
        .modifier(ClosesForPlayer())
    }
}

private struct AccountSection: View {
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.isBrowsingAsGuest) private var isGuest
    @Environment(\.listService) private var service
    @State private var auth = AccountSignIn()

    private var ended: ServerSession? { AccountSignIn.ended }

    var body: some View {
        Section {
            HStack(spacing: 14) {
                AccountPicture(size: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isGuest ? "Guest" : settings.session?.userName ?? service.displayName).font(.headline)
                    Text(isGuest ? ended.map { "\($0.kind.displayName) sign-in ended" } ?? "Not signed in" : service.displayName).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if isGuest {
                SignInButtons(auth: auth) { "Sign In to \($0)…" }
                EndedSignOutButton(auth: auth)
            } else {
                Button("Sign Out", role: .destructive) { auth.requestSignOut() }
            }
        } footer: {
            Text(isGuest ? ended.map(AccountSignIn.endedNote) ?? "Sign in to see your lists, and to keep your progress up to date as you watch."
                         : "Your lists and progress are kept on \(service.displayName) and updated as you watch.")
        }
        .signOutQuestion(auth)
    }
}

private struct DiagnosticsSection: View {
    @ObservedObject private var export = DiagnosticsExportModel.shared

    var body: some View {
        Section {
            if let file = export.exported {
                ShareLink("Share Diagnostics…", item: file)
            } else {
                Button(export.isExporting ? "Collecting Diagnostics…" : "Collect Diagnostics…") { export.export(settings: .shared) }
                    .disabled(export.isExporting)
            }
        } footer: {
            Text("This run's logs, your player settings and recent crash reports, for a bug report. Sign-in tokens, server addresses and your user name are removed.")
        }
        // Logs of this moment the next time.
        .onDisappear { export.exported = nil }
    }
}

/// How the player behaves on iOS alone.
enum TouchPlayback {
    static let pictureInPictureKey = "StartsPictureInPictureWhenLeaving"

    static func applySettings() {
        PIPManager.shared.startsWhenLeaving = UserDefaults.standard.object(forKey: pictureInPictureKey) as? Bool ?? true
    }
}

private struct TouchPlaybackSettings: View {
    @ObservedObject private var settings = SettingsStore.shared
    @AppStorage(TouchPlayback.pictureInPictureKey) private var pictureInPicture = true

    var body: some View {
        let range = PlayerPreferences.Range.self
        Form {
            Section("Languages") {
                LanguagePicker(title: "Audio", none: ("auto", "Automatic"), selection: $settings.preferredAudioLang)
                LanguagePicker(title: "Subtitles", none: ("off", "Off"), selection: $settings.preferredSubLang)
            }
            Section("Controls") {
                Stepper("Seek back \(Int(settings.player.seekBackwardSeconds)) s", value: $settings.player.seekBackwardSeconds, in: range.seek, step: 5)
                Stepper("Seek forward \(Int(settings.player.seekForwardSeconds)) s", value: $settings.player.seekForwardSeconds, in: range.seek, step: 5)
                Stepper("Hide controls after \(settings.player.controlsAutoHideDelay.formatted()) s",
                        value: $settings.player.controlsAutoHideDelay, in: range.autoHide, step: 0.5)
            }
            Section {
                Toggle("Picture in Picture When Leaving", isOn: $pictureInPicture)
            } footer: {
                Text("The video goes on in a small window when you leave the app while it plays.")
            }
            Section {
                skip("Intros", $settings.player.introSkipAction)
                skip("Recaps", $settings.player.recapSkipAction)
                skip("Credits", $settings.player.outroSkipAction)
                skip("Previews", $settings.player.previewSkipAction)
            } header: { Text("Skipping") }
            Section {
                Toggle("Chapter titles", isOn: $settings.player.useChapterSegments)
                Toggle("AniSkip", isOn: $settings.player.useAniSkip)
                Toggle("TheIntroDB", isOn: $settings.player.useTheIntroDB)
            } header: { Text("Find Skippable Parts With") } footer: {
                Text("AniSkip is sent the show's MyAnimeList id, TheIntroDB its TVDB or TMDB id, both with the episode and the video's length.")
            }
            Section {
                VStack(alignment: .leading) {
                    Text("Mark as watched at \(Int((settings.player.markPlayedThreshold * 100).rounded()))%")
                    Slider(value: $settings.player.markPlayedThreshold, in: range.markPlayed, step: 0.01).accessibilityLabel("Mark as watched at")
                }
                Toggle("Hardware decoding", isOn: $settings.hwDecoding)
                Button("Reset to Defaults") { settings.resetPlayerPreferences() }.disabled(settings.player == .default)
            }
        }
        .navigationTitle("Playback")
        .onChange(of: pictureInPicture) { TouchPlayback.applySettings() }
    }

    private func skip(_ title: String, _ action: Binding<SegmentSkipAction>) -> some View {
        Picker(title, selection: action) {
            Text("Off").tag(SegmentSkipAction.off)
            Text("Show Button").tag(SegmentSkipAction.showButton)
            Text("Automatically").tag(SegmentSkipAction.skipAutomatically)
        }
    }
}

private struct LanguagePicker: View {
    let title: String
    let none: (code: String, name: String)
    @Binding var selection: String

    var body: some View {
        Picker(title, selection: $selection) {
            Text(none.name).tag(none.code)
            // One typed on the Mac, or of an older version, may be another.
            ForEach(TouchLanguages.codes.contains(selection) || selection == none.code ? TouchLanguages.codes : TouchLanguages.codes + [selection],
                    id: \.self) { Text(TorrentRanker.languageName($0)).tag($0) }
        }
    }
}

enum TouchLanguages {
    static let codes = ["jpn", "eng", "spa", "por", "fre", "ger", "ita", "rus", "chi", "kor"]
}

private struct TouchDisplaySettings: View {
    @ObservedObject private var settings = BocchiSettings.shared
    @ObservedObject private var store = SettingsStore.shared

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $store.appearance) {
                    ForEach(AppAppearance.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                Picker("Titles", selection: $settings.titleLanguage) {
                    ForEach(TitleLanguage.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Toggle("Adult entries", isOn: $settings.showAdult)
                Toggle("Spoiler tags", isOn: Binding(get: { !settings.hideSpoilerTags }, set: { settings.hideSpoilerTags = !$0 }))
            }
            Section("Rows on Home") {
                ForEach(HomeSection.allCases) { section in
                    Toggle(section.title, isOn: Binding(
                        get: { settings.homeSections.contains(section) },
                        set: { on in
                            settings.homeSections = HomeSection.allCases.filter { $0 == section ? on : settings.homeSections.contains($0) }
                        }))
                }
            }
        }
        .navigationTitle("Home and Display")
    }
}

private struct TouchTorrentSettings: View {
    @ObservedObject private var settings = BocchiSettings.shared
    @AppStorage(MobileData.alwaysKey) private var usesMobileData = false

    var body: some View {
        Form {
            Section {
                Toggle("Keep streamed files", isOn: $settings.keepFiles)
                Toggle("Download whole torrents", isOn: $settings.streamedDownload)
            } footer: {
                Text("Streamed files are otherwise deleted the next time the app opens. Whole torrents include the rest of a batch, not only the episode playing.")
            }
            Section {
                Toggle("Use mobile data without asking", isOn: $usesMobileData)
            } footer: {
                Text("For the episode you play. What you keep on disk, the rest of a torrent and seeding wait for Wi-Fi.")
            }
            Section("Seeding") {
                Stepper("Up to \(settings.seedingLimit) torrents", value: $settings.seedingLimit, in: 0...50)
                NumberField(title: "Ratio limit", value: $settings.seedingRatioLimit)
            }
            Section {
                NumberField(title: "Download MB/s", value: $settings.downloadLimitMBps)
                NumberField(title: "Upload MB/s", value: $settings.uploadLimitMBps)
                Stepper("At most \(settings.maxConnections) connections", value: $settings.maxConnections, in: 20...1000, step: 20)
            } header: { Text("Limits") } footer: { Text("0 is no limit.") }
            Section("Find Peers With") {
                Toggle("DHT", isOn: $settings.enableDHT)
                Toggle("Peer exchange", isOn: $settings.enablePEX)
                Toggle("µTP", isOn: $settings.enableUTP)
            }
            Section {
                CommittingText(settings.extraTrackers, commit: { settings.extraTrackers = $0 }) { text in
                    TextField("Trackers", text: text, axis: .vertical)
                        .lineLimit(2...6)
                        .font(.footnote.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            } header: { Text("Extra Trackers") } footer: { Text("One address per line, added to every torrent.") }
        }
        .navigationTitle("Torrents")
        .scrollDismissesKeyboard(.interactively)
    }
}

private struct NumberField: View {
    let title: String
    @Binding var value: Double

    var body: some View {
        LabeledContent(title) {
            TextField(title, value: $value, format: .number.precision(.fractionLength(0...2)))
                .multilineTextAlignment(.trailing)
                .keyboardType(.decimalPad)
        }
    }
}

private struct TouchStorageSettings: View {
    /// Nil until measured.
    @State private var sizes: (metadata: Int, artwork: Int)?
    @State private var isClearing = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Details", value: text(sizes?.metadata))
                LabeledContent("Artwork", value: text(sizes?.artwork))
                Button("Clear Cache") { clear() }.disabled(isClearing)
            } footer: {
                Text("Kept as you browse, so pages open at once. Your watch history, sign-in and downloads stay.")
            }
        }
        .navigationTitle("Storage")
        .task { await measure() }
    }

    private func text(_ bytes: Int?) -> String { bytes.map { $0.formatted(.byteCount(style: .file)) } ?? "…" }

    private func measure() async {
        let found = await Task.detached(priority: .utility) { BocchiCache.sizes() }.value
        sizes = (found.metadata, found.artwork)
    }

    private func clear() {
        isClearing = true
        Task {
            await Task.detached(priority: .utility) { await BocchiCache.clear() }.value
            await measure()
            isClearing = false
        }
    }
}
