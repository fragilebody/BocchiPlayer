//
//  BocchiSettingsView.swift
//  BocchiPlayer
//
//  The Settings window (⌘,): one toolbar tab per area, laid out like Apple's own settings windows
//  and KitaPlayer's (KitaCore's `SettingsPage`): a right-aligned "Label:" column, controls beside
//  it, dividers between groups. Every tab is sized to its content, so the window grows and shrinks
//  to fit the tab shown and nothing scrolls; lists that can grow sit in boxes of their own height.
//

import SwiftUI
import AppKit
import KitaCore
import AetherEngine

struct BocchiSettingsView: View {
    enum Tab: String {
        case general, sources, torrents, playback, subtitles, interface, notifications, advanced
    }

    /// Opens on the tab used last, as Apple's guidelines ask.
    @AppStorage("BocchiSettingsTab") private var tab = Tab.general

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettingsTab()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(Tab.general)
            SourcesSettingsTab()
                .tabItem { Label("Sources", systemImage: "shippingbox") }
                .tag(Tab.sources)
            TorrentSettingsTab()
                .tabItem { Label("Torrents", systemImage: "arrow.up.arrow.down.circle") }
                .tag(Tab.torrents)
            PlaybackSettingsTab(showsServerOptions: false)
                .tabItem { Label("Playback", systemImage: "play.rectangle") }
                .tag(Tab.playback)
            SubtitleSettingsTab(showsServerOptions: false)
                .tabItem { Label("Subtitles", systemImage: "captions.bubble") }
                .tag(Tab.subtitles)
            InterfaceSettingsTab()
                .tabItem { Label("Interface", systemImage: "rectangle.3.group") }
                .tag(Tab.interface)
            NotificationSettingsTab()
                .tabItem { Label("Notifications", systemImage: "bell.badge") }
                .tag(Tab.notifications)
            AdvancedSettingsTab()
                .tabItem { Label("Advanced", systemImage: "gearshape.2") }
                .tag(Tab.advanced)
        }
        .frame(width: 640)
    }
}

// MARK: - General

struct GeneralSettingsTab: View {
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var bocchiSettings = BocchiSettings.shared
    @ObservedObject private var updater = AppUpdater.shared
    @State private var auth = AniListAuth()
    @State private var isWorking = false
    @State private var error: String?

    private var isGuest: Bool { _ = settings.session; return AppState.shared.isBrowsingAsGuest }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsInfoCard(title: "About", rows: [
                ("Application", AppConstants.App.clientName),
                ("Version", AppConstants.App.clientVersion),
                ("Playback Engine", "AetherEngine \(AetherEngine.version)"),
            ])

            SettingsCard(title: "Updates") {
                HStack(alignment: .center) {
                    Text("Automatically check for updates")
                    Spacer(minLength: 16)
                    Toggle("Automatically check for updates", isOn: $bocchiSettings.autoCheckForUpdates)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .padding(.vertical, 8)
                Divider()
                SettingsInfoRow("Status", updateStatusText)
            } footer: {
                HStack(spacing: 8) {
                    if let update = updater.availableUpdate, !updater.state.isBusy {
                        Button(updater.installCapability.canInstall && update.hasInstallableAsset
                               ? "Install Update…" : "View Update…") {
                            updater.showAvailableUpdate()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Button("Check for Updates…") {
                        updater.checkForUpdates(userInitiated: true)
                    }
                    .disabled(updater.state.isBusy)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                SettingsInfoCard(title: "AniList", rows: aniListRows) {
                    HStack(alignment: .center, spacing: 16) {
                        Text(isGuest
                             ? "Sign in to see your lists on Home and Watchlist, and to keep your progress up to date as you watch."
                             : "Your lists and progress are kept on AniList and updated as you watch.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 4)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 16)
                        if isGuest {
                            Button("Sign In with AniList…") {
                                isWorking = true
                                error = nil
                                Task {
                                    defer { isWorking = false }
                                    do { try await auth.signIn() } catch { self.error = error.localizedDescription }
                                }
                            }
                            .disabled(isWorking)
                        } else {
                            Button("Sign Out") { auth.signOut() }
                        }
                    }
                }
                if let error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.leading, 4)
                }
            }
        }
        .padding(20)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var aniListRows: [(String, String)] {
        guard !isGuest, let session = settings.session else {
            return [("Status", "Not signed in")]
        }
        return [
            ("Service", "AniList"),
            ("User", session.userName),
            ("User ID", session.userId),
        ]
    }

    private var updateStatusText: String {
        switch updater.state {
        case .checking:
            return "Checking for updates…"
        case .downloading(let update, let progress, _, _):
            return "Downloading \(update.version.description) (\(Int((progress * 100).rounded()))%)"
        case .verifying(let update):
            return "Verifying \(update.version.description)…"
        case .installing(let update):
            return "Installing \(update.version.description)…"
        case .available(let update):
            return "Version \(update.version.description) available"
        case .upToDate(let date):
            return "Up to date · checked \(date.formatted(date: .abbreviated, time: .shortened))"
        case .failed:
            return "Last check failed"
        case .idle:
            if let update = updater.availableUpdate {
                return "Version \(update.version.description) available"
            }
            if let last = bocchiSettings.lastUpdateCheck {
                return "Last checked \(last.formatted(date: .abbreviated, time: .shortened))"
            }
            return "Not checked yet"
        }
    }
}

// MARK: - Interface

struct InterfaceSettingsTab: View {
    @ObservedObject private var settings = BocchiSettings.shared

    var body: some View {
        SettingsPage {
            GridRow {
                RowLabel("Appearance")
                AppearancePicker()
            }

            GroupDivider()

            GridRow {
                RowLabel("Title language")
                Picker("Title language", selection: $settings.titleLanguage) {
                    ForEach(TitleLanguage.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            GridRow {
                RowLabel("Show")
                Toggle("Adult entries", isOn: $settings.showAdult)
            }
            GridRow {
                RowLabel()
                Toggle("Spoiler tags", isOn: Binding(get: { !settings.hideSpoilerTags }, set: { settings.hideSpoilerTags = !$0 }))
            }

            GroupDivider()

            GridRow(alignment: .top) {
                RowLabel("Home rows")
                // Two columns: ten checkboxes in one would make the tab twice as tall.
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 6) {
                    let sections = HomeSection.allCases
                    ForEach(Array(stride(from: 0, to: sections.count, by: 2)), id: \.self) { i in
                        GridRow {
                            toggle(sections[i])
                            if i + 1 < sections.count { toggle(sections[i + 1]) }
                        }
                    }
                }
                .fixedSize()
            }

            GroupDivider()

            GridRow {
                RowLabel("Metadata")
                Text(TMDBClient.shared.isEnabled ? "TMDB, then AniList" : "AniList (no TMDB token set)")
            }
            GridRow {
                RowLabel()
                Note("Episode titles, pictures and descriptions, backdrops, logos and cast come from TMDB where it has the anime, otherwise from AniList and ani.zip. Titles of shows always come from AniList. This product uses the TMDB API but is not endorsed or certified by TMDB.")
            }

            GroupDivider()

            GridRow {
                RowLabel("Cached details")
                Text(sizeText(metadataBytes))
                    .monospacedDigit()
                    .controlColumn()
            }
            GridRow {
                RowLabel("Cached artwork")
                Text(sizeText(artworkBytes))
                    .monospacedDigit()
                    .controlColumn()
            }
            GridRow {
                RowLabel()
                VStack(alignment: .leading, spacing: 6) {
                    Button("Clear Cache") { clearCache() }
                        .disabled(isClearing)
                    Note("Show and episode details and artwork are kept as you browse, so pages open at once and AniList, ani.zip and TMDB are asked less often. Clearing asks them all again. Your watch history, sign-in and torrents stay.")
                }
            }
        }
        .task { await measure() }
    }

    /// Sizes on disk, measured when the tab opens and after clearing.
    @State private var metadataBytes: Int?
    @State private var artworkBytes: Int?
    @State private var isClearing = false

    private func sizeText(_ bytes: Int?) -> String {
        guard let bytes else { return "…" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private func measure() async {
        let sizes = await Task.detached(priority: .utility) { BocchiCache.sizes() }.value
        metadataBytes = sizes.metadata
        artworkBytes = sizes.artwork
    }

    private func clearCache() {
        isClearing = true
        Task {
            await Task.detached(priority: .utility) { await BocchiCache.clear() }.value
            await measure()
            isClearing = false
        }
    }

    private func toggle(_ section: HomeSection) -> some View {
        Toggle(section.title, isOn: Binding(
            get: { settings.homeSections.contains(section) },
            set: { on in
                if on {
                    settings.homeSections = HomeSection.allCases.filter { settings.homeSections.contains($0) || $0 == section }
                } else {
                    settings.homeSections.removeAll { $0 == section }
                }
            }))
    }
}

// MARK: - Notifications

struct NotificationSettingsTab: View {
    @ObservedObject private var settings = BocchiSettings.shared
    @ObservedObject private var watcher = ReleaseWatcher.shared
    @State private var newFeed = ""
    @State private var selectedFeed: String?

    var body: some View {
        SettingsPage {
            GridRow {
                RowLabel("New episodes")
                Toggle("Notify when new episodes come out", isOn: $settings.notifyNewEpisodes)
            }
            GridRow {
                RowLabel()
                Toggle("Include English dubs", isOn: $settings.notifyDubs).disabled(!settings.notifyNewEpisodes)
            }
            GridRow {
                RowLabel()
                Toggle("Include anime on the Planning list", isOn: $settings.notifyPlanning).disabled(!settings.notifyNewEpisodes)
            }
            GridRow {
                RowLabel()
                Note("For anime you're watching on AniList, or have watched here when not signed in. From AniList and AniSchedule, checked every 5 minutes.")
            }

            GroupDivider()

            GridRow(alignment: .top) {
                RowLabel("RSS feeds")
                VStack(alignment: .leading, spacing: 0) {
                    List(settings.rssFeeds, id: \.self, selection: $selectedFeed) { feed in
                        Text(feed).lineLimit(1).truncationMode(.middle).tag(feed)
                    }
                    .listStyle(.bordered)
                    .alternatingRowBackgrounds()
                    .frame(height: 96)
                    .overlay {
                        if settings.rssFeeds.isEmpty {
                            Text("No feeds").foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 6) {
                        TextField("Feed URL", text: $newFeed, prompt: Text("https://nyaa.si/?page=rss&q=…"))
                            .labelsHidden()
                            .onSubmit(addFeed)
                        Button("Add", action: addFeed).disabled(!Self.isFeed(newFeed))
                        Button("Remove") {
                            settings.rssFeeds.removeAll { $0 == selectedFeed }
                            selectedFeed = nil
                        }
                        .disabled(selectedFeed == nil)
                    }
                    .padding(.top, 8)
                }
                .frame(width: 400)
            }
            GridRow {
                RowLabel()
                Note("Every new item in these feeds is announced, with a Play button for its torrent.")
            }

            GroupDivider()

            GridRow {
                RowLabel("Last checked")
                HStack(spacing: 12) {
                    Text(watcher.lastChecked.map { $0.formatted(date: .omitted, time: .shortened) } ?? "Not yet")
                    Button("Check Now") { Task { await watcher.check() } }
                }
            }
        }
    }

    private static func isFeed(_ text: String) -> Bool {
        URL(string: text.trimmingCharacters(in: .whitespaces))?.scheme?.hasPrefix("http") == true
    }

    private func addFeed() {
        let feed = newFeed.trimmingCharacters(in: .whitespaces)
        guard Self.isFeed(feed), !settings.rssFeeds.contains(feed) else { return }
        settings.rssFeeds.append(feed)
        newFeed = ""
    }
}

// MARK: - Torrents

/// Two inner tabs, as Playback has, so the window stays short.
struct TorrentSettingsTab: View {
    private enum Pane: String { case files, connection }
    @AppStorage("BocchiSettingsTorrentsInnerTab") private var pane = Pane.files

    var body: some View {
        TabView(selection: $pane) {
            TorrentFilesPane()
                .tabItem { Text("Files") }
                .tag(Pane.files)
            TorrentConnectionPane()
                .tabItem { Text("Connection") }
                .tag(Pane.connection)
        }
        .settingsInnerTabs()
    }
}

private struct TorrentFilesPane: View {
    @ObservedObject private var settings = BocchiSettings.shared

    var body: some View {
        SettingsPane {
            GridRow {
                RowLabel("Download folder")
                HStack(spacing: 6) {
                    Text(BocchiSettings.downloadFolder.path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                        .help(BocchiSettings.downloadFolder.path)
                        .frame(maxWidth: 200, alignment: .leading)
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        if panel.runModal() == .OK, let url = panel.url { settings.downloadFolderPath = url.path }
                    }
                    if !settings.downloadFolderPath.isEmpty { Button("Default") { settings.downloadFolderPath = "" } }
                }
            }
            GridRow {
                RowLabel()
                Note("The default folder is in Caches, which macOS may empty when the disk is nearly full. Choose another to be sure downloads you keep stay.")
            }

            GroupDivider()

            GridRow {
                RowLabel("Streaming")
                DescribedToggle(title: "Keep files of streamed torrents",
                                note: "Otherwise they're deleted at the next launch, unless kept on disk from the anime's page.",
                                isOn: $settings.keepFiles)
            }
            GridRow {
                RowLabel()
                DescribedToggle(title: "Download whole torrents while streaming",
                                note: "Gets the rest of a batch too, not only the episode playing.",
                                isOn: $settings.streamedDownload)
            }

            GroupDivider()

            GridRow {
                RowLabel("Seeding")
                Stepper("Up to \(settings.seedingLimit) finished torrents", value: $settings.seedingLimit, in: 0...50)
            }
            GridRow {
                RowLabel("Ratio limit")
                HStack {
                    TextField("Ratio limit", value: $settings.seedingRatioLimit,
                              format: .number.precision(.fractionLength(0...2)))
                        .labelsHidden()
                        .frame(width: 70)
                    Text("0 for no limit (e.g. 2.0)").foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct TorrentConnectionPane: View {
    @ObservedObject private var settings = BocchiSettings.shared

    var body: some View {
        SettingsPane {
            GridRow {
                RowLabel("Download limit")
                HStack {
                    TextField("Download limit", value: $settings.downloadLimitMBps, format: .number)
                        .labelsHidden()
                        .frame(width: 70)
                    Text("MB/s, 0 for no limit").foregroundStyle(.secondary)
                }
            }
            GridRow {
                RowLabel("Upload limit")
                HStack {
                    TextField("Upload limit", value: $settings.uploadLimitMBps, format: .number)
                        .labelsHidden()
                        .frame(width: 70)
                    Text("MB/s, 0 for no limit").foregroundStyle(.secondary)
                }
            }
            GridRow {
                RowLabel("Connections")
                Stepper("At most \(settings.maxConnections)", value: $settings.maxConnections, in: 20...1000, step: 20)
            }
            GridRow {
                RowLabel("Port")
                HStack {
                    TextField("Port", value: $settings.listenPort, format: .number.grouping(.never))
                        .labelsHidden()
                        .frame(width: 70)
                    Text("0 picks one").foregroundStyle(.secondary)
                }
            }

            GroupDivider()

            GridRow {
                RowLabel("Find peers with")
                Toggle("DHT", isOn: $settings.enableDHT)
            }
            GridRow {
                RowLabel()
                Toggle("Peer exchange (PEX)", isOn: $settings.enablePEX)
            }
            GridRow {
                RowLabel()
                Toggle("µTP", isOn: $settings.enableUTP)
            }

            GroupDivider()

            GridRow(alignment: .top) {
                RowLabel("Extra trackers")
                CommittingText(settings.extraTrackers, commit: { settings.extraTrackers = $0 }) { text in
                    TextEditor(text: text)
                        .font(.body.monospaced())
                        .scrollContentBackground(.hidden)
                        .padding(4)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
                }
                .frame(width: controlWidth, height: 64)
            }
            GridRow {
                RowLabel()
                Note("One tracker address per line, added to every torrent.")
            }
        }
    }

    private var controlWidth: CGFloat { 320 }
}

// MARK: - Text that saves when editing ends

/// A text control that edits a draft and saves it when editing ends (Return, leaving the field, or
/// the tab going away), not on every keystroke. What these fields save is observed by every card
/// in the library window or applied to the torrent session, so a save per keystroke redrew the
/// library and re-sent libtorrent's settings for each letter typed.
struct CommittingText<Field: View>: View {
    let value: String
    let commit: (String) -> Void
    @ViewBuilder let field: (Binding<String>) -> Field
    /// What is typed, until it is saved; nil shows `value`.
    @State private var draft: String?
    @FocusState private var isFocused: Bool

    init(_ value: String, commit: @escaping (String) -> Void, @ViewBuilder field: @escaping (Binding<String>) -> Field) {
        self.value = value
        self.commit = commit
        self.field = field
    }

    var body: some View {
        field(Binding(get: { draft ?? value }, set: { draft = $0 }))
            .focused($isFocused)
            .onSubmit(save)
            .onChange(of: isFocused) { if !isFocused { save() } }
            .onDisappear(perform: save)
    }

    private func save() {
        guard let typed = draft else { return }
        draft = nil
        if typed != value { commit(typed) }
    }
}
