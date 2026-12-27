//
//  TouchLibraryView.swift
//  BocchiPlayer (iOS)
//
//  What is on the device, the torrents it comes from, and what was watched.
//

import Combine
import SwiftUI
import UniformTypeIdentifiers
import KitaCore

enum TouchLibraryPart: String, CaseIterable, Identifiable {
    case files = "Files", torrents = "Torrents", history = "History"
    var id: Self { self }
}

struct TouchLibraryView: View {
    @Bindable var navigation: TouchNavigation

    var body: some View {
        Group {
            switch navigation.library {
            case .files: LibraryFilesPart()
            case .torrents: TouchTorrentsView()
            case .history: TouchHistoryView()
            }
        }
        .safeAreaBar(edge: .top) {
            Picker("Show", selection: $navigation.library) {
                ForEach(TouchLibraryPart.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 480)
            .padding(.horizontal, TouchLayout.margin)
            .padding(.bottom, 8)
        }
        .navigationTitle("Library")
        .toolbarTitleDisplayMode(.inline)
    }
}

// MARK: - Files

private struct LibraryFilesPart: View {
    @Environment(\.titleLanguage) private var titleLanguage
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("librarySort") private var sort = LibrarySort.added
    @State private var isAdding = false
    @State private var isShowingFolders = false
    private let library = LibraryModel.shared

    var body: some View {
        let anime = sort.sorted(library.anime, language: titleLanguage)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if !anime.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: TouchLayout.columnWidth(sizeClass, typeSize)), spacing: TouchLayout.cardSpacing, alignment: .top)],
                              spacing: 20) {
                        ForEach(anime) { LibraryPoster(anime: $0) }
                    }
                }
                if !library.unidentified.isEmpty { UnidentifiedFiles(files: library.unidentified) }
            }
            .padding(.horizontal, TouchLayout.margin)
            .padding(.vertical, 8)
        }
        .overlay {
            if anime.isEmpty, library.unidentified.isEmpty {
                if library.hasScanned {
                    ContentUnavailableView("Nothing on This Device", systemImage: "square.stack",
                                           description: Text("Episodes you keep on disk show up here, and videos you add or copy into BocchiPlayer's folder in Files."))
                } else {
                    DelayedLoadingIndicator()
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Add Videos or Folders…", systemImage: "plus") { isAdding = true }
                Menu("More", systemImage: "ellipsis") {
                    Picker("Sort By", selection: $sort) { ForEach(LibrarySort.allCases) { Text($0.label).tag($0) } }
                    Button("Folders…", systemImage: "folder") { isShowingFolders = true }
                    let watched = library.watched(library.trashable(library.anime.flatMap(\.files)))
                    Button("Delete Watched Episodes…", systemImage: "trash", role: .destructive) {
                        TouchNavigation.shared.deleting = LibraryActions.question(for: watched, areWatched: true)
                    }
                    .disabled(watched.isEmpty)
                }
            }
        }
        .fileImporter(isPresented: $isAdding, allowedContentTypes: [.folder] + LibraryActions.videoTypes, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): LibraryActions.add(urls)
            case .failure(let error): AppState.shared.errorMessage = error.localizedDescription
            }
        }
        .sheet(isPresented: $isShowingFolders) { TouchLibraryFolders() }
        .refreshable {
            library.retryUnidentified()
            await library.scan()
        }
        .onAppear { library.rebuild() }
    }
}

/// Where the Library looks for videos.
private struct TouchLibraryFolders: View {
    @Environment(\.dismiss) private var dismiss
    private let library = LibraryModel.shared

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("Downloads", systemImage: "arrow.down.circle")
                    Label("BocchiPlayer in Files", systemImage: "folder")
                } footer: {
                    Text("Copy videos into the BocchiPlayer folder with the Files app or from a computer.")
                }
                if !library.folders.isEmpty {
                    Section {
                        ForEach(library.folders) { folder in
                            LabeledContent {
                                if !folder.isConnected { Text("Not connected") }
                            } label: {
                                Label((folder.path as NSString).lastPathComponent, systemImage: "folder")
                            }
                        }
                        .onDelete { offsets in offsets.map { library.folders[$0].path }.forEach(library.removeFolder) }
                    } header: {
                        Text("Added")
                    } footer: {
                        Text("Swipe a folder to take it off the list. Its files stay where they are.")
                    }
                }
            }
            .navigationTitle("Folders")
            .toolbarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", role: .close) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .modifier(ClosesForPlayer())
    }
}

private struct LibraryPoster: View {
    let anime: LibraryAnime
    @Environment(\.titleLanguage) private var titleLanguage

    var body: some View {
        Button { LibraryActions.showFiles(of: anime.id) } label: {
            VStack(alignment: .leading, spacing: 7) {
                CoverPicture(media: anime.shownMedia)
                    .overlay(alignment: .topTrailing) {
                        if anime.unwatched > 0 {
                            PictureLabel(text: anime.unwatched.formatted()).monospacedDigit().padding(6)
                                .accessibilityLabel("\(anime.unwatched) not watched")
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(anime.title(titleLanguage)).font(.footnote.weight(.medium)).lineLimit(2)
                    Text(anime.summary).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                .multilineTextAlignment(.leading)
            }
            .contentShape(.rect)
            .opacity(anime.isConnected ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .contextMenu {
            Button("Show Anime", systemImage: "info.circle") { BocchiNavigation.shared.show(mediaId: anime.id) }
            LibraryFileItems(files: anime.files, anime: anime)
        }
    }
}

private struct UnidentifiedFiles: View {
    let files: [LibraryFile]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Unidentified").font(.title3.bold())
            Text("No anime was found for these. They play, but nothing about them is kept.")
                .font(.footnote).foregroundStyle(.secondary)
                .padding(.bottom, 6)
            ForEach(files) { file in
                Divider()
                Button { LibraryActions.play(file) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "play.circle").font(.title2).foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.name).font(.subheadline).lineLimit(2).truncationMode(.middle)
                            Text(LibraryFileLine.facts(file)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .multilineTextAlignment(.leading)
                    .padding(.vertical, 8)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(!file.isConnected)
                .contextMenu { LibraryFileItems(files: [file]) }
            }
        }
    }
}

/// What can be done with files: whose they are, and getting rid of them. Downloads are deleted, the user's own
/// only taken off the list.
struct LibraryFileItems: View {
    let files: [LibraryFile]
    var anime: LibraryAnime?

    var body: some View {
        if let file = files.first {
            Button(file.mediaId == nil ? "Choose Anime…" : "Choose Another Anime…", systemImage: "questionmark.square") {
                BocchiRouter.shared.choosingAnime = file
            }
        }
        if files.contains(where: { !$0.isDownload }) {
            Button("Remove from Library", systemImage: "minus.circle") { LibraryModel.shared.removeFromLibrary(files) }
        }
        if files.contains(where: \.isDownload) {
            Button("Delete…", systemImage: "trash", role: .destructive) { Self.askToDelete(files, of: anime) }
                .disabled(LibraryModel.shared.trashable(files).isEmpty)
        }
    }

    static func askToDelete(_ files: [LibraryFile], of anime: LibraryAnime?) {
        TouchNavigation.shared.deleting = LibraryActions.question(for: files, of: anime?.title(BocchiSettings.titleLanguage))
    }
}

/// The files of one anime.
struct TouchFilesView: View {
    let mediaId: Int
    @Environment(\.titleLanguage) private var titleLanguage
    @Environment(\.dismiss) private var dismiss
    @State private var details = LibraryDetails()
    private let library = LibraryModel.shared

    var body: some View {
        let anime = library.anime.first { $0.id == mediaId }
        List {
            if let anime {
                FilesHeader(anime: anime, next: anime.nextFile(details.episodes), episodes: details.episodes)
                    .listRowSeparator(.hidden)
                ForEach(anime.files) { file in
                    LibraryFileLine(file: file, episode: LibraryEpisode(file, in: details, of: anime.shownMedia), media: anime.shownMedia)
                        .contextMenu { LibraryFileItems(files: [file], anime: anime) }
                        .swipeActions(allowsFullSwipe: false) {
                            if file.isDownload {
                                Button("Delete", systemImage: "trash") { LibraryFileItems.askToDelete([file], of: anime) }.tint(.red)
                            }
                        }
                }
                .loadsDetails(of: anime, into: $details)
            }
        }
        .listStyle(.plain)
        .navigationTitle(anime?.title(titleLanguage) ?? "Library")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Show Anime", systemImage: "info.circle") { BocchiNavigation.shared.show(mediaId: mediaId) }
            }
        }
        // Its last file is gone, or belongs to another anime now.
        .onChange(of: anime == nil) { _, isGone in if isGone { dismiss() } }
    }
}

private struct FilesHeader: View {
    let anime: LibraryAnime
    let next: LibraryFile?
    let episodes: [Int: MediaItem]
    @Environment(\.titleLanguage) private var titleLanguage

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                AnimeCover(media: anime.shownMedia).frame(width: 96, height: 144).clipShape(.rect(cornerRadius: TouchLayout.radius))
                VStack(alignment: .leading, spacing: 4) {
                    Text(anime.title(titleLanguage)).font(.title3.bold()).lineLimit(3)
                    Text(anime.facts).font(.footnote).foregroundStyle(.secondary)
                    Text(anime.longSummary).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            if let next {
                Button { LibraryActions.play(next, media: anime.shownMedia) } label: {
                    Label(anime.playTitle(next, episodes), systemImage: "play.fill").frame(maxWidth: .infinity)
                        // In a list the icon takes the accent colour, which is the button's.
                        .foregroundStyle(.white)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .frame(maxWidth: 480)
            }
        }
        .padding(.bottom, 8)
    }
}

private struct LibraryFileLine: View {
    let file: LibraryFile
    let episode: LibraryEpisode
    let media: ALMedia
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button { LibraryActions.play(file, media: media) } label: {
            AdaptiveLine {
                CachedImage(episode.picture) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() } else { Rectangle().fill(.quaternary) }
                }
                .frame(width: 112, height: 63)
                .overlay(alignment: .bottom) { if let progress = episode.progress { WatchedBar(progress: progress).padding(6) } }
                .clipShape(.rect(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 3) {
                    Text(episode.title).font(.subheadline.weight(.medium)).lineLimit(2)
                    Text(Self.facts(file, episode)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                if episode.isPlayed { Image(systemName: "checkmark").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Watched") }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .opacity(file.isConnected ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .disabled(!file.isConnected)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Plays the episode")
    }

    /// "12m left · 1080p · 361 MB"
    static func facts(_ file: LibraryFile, _ episode: LibraryEpisode? = nil) -> String {
        let state: String?
        if file.isDownloading {
            state = "Downloading \(Int((LibraryModel.shared.progress[file.path] ?? 0) * 100))%"
        } else {
            state = file.isIncomplete ? "Incomplete" : episode?.timeLeft
        }
        return [state, file.quality, file.size.formatted(.byteCount(style: .file))].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - History

private struct TouchHistoryView: View {
    @ObservedObject private var appState = AppState.shared
    @State private var model = HistoryModel()
    @State private var filter = ""
    @State private var position = ScrollPosition()
    @State private var isConfirmingClear = false

    var body: some View {
        let days = HistoryDay.grouped(model.rows, matching: filter)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(days) { day in
                    if let month = day.monthTitle { Text(month).font(.title3.bold()).padding(.top, 20).padding(.leading, 8) }
                    DayRow(day: day.day, name: day.name, isLast: day.id == days.last?.id) {
                        TouchDayCards(items: day.rows) { HistoryCard(row: $0, onRemove: model.remove) }
                    }
                }
            }
            .padding(.leading, TouchLayout.margin - 8)
            .padding(.trailing, TouchLayout.margin)
            .padding(.bottom, 24)
        }
        .overlay {
            if days.isEmpty {
                if !model.rows.isEmpty {
                    ContentUnavailableView.search(text: filter)
                } else if model.isLoading {
                    DelayedLoadingIndicator()
                } else if let error = model.error {
                    ContentUnavailableView("Couldn't load your history", systemImage: "exclamationmark.triangle", description: Text(error))
                } else {
                    ContentUnavailableView("No History", systemImage: BocchiSection.history.systemImage,
                                           description: Text("Episodes you play on this device show up here."))
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        // What is found is shown from its start.
        .scrollPosition($position)
        .onChange(of: filter) { position.scrollTo(edge: .top) }
        .scrollAwayBar { BarSearchField(prompt: "Filter by title", text: $filter) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Clear History…", systemImage: "trash") { isConfirmingClear = true }.disabled(model.rows.isEmpty)
            }
        }
        .alert("Clear your history?", isPresented: $isConfirmingClear) {
            Button("Clear History", role: .destructive) { model.clear() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Episodes stay watched, and you can still resume the ones you started. \(AppState.shared.listService.displayName) isn't changed. This can't be undone.")
        }
        // Again after something was played, marked or refreshed.
        .task(id: "\(String(describing: appState.serverID))-\(appState.watchStateRevision)") { await model.load() }
        .onReceive(NotificationCenter.default.publisher(for: .animeChanged).debounce(for: .seconds(1), scheduler: RunLoop.main)) { _ in
            Task { await model.load() }
        }
    }
}

private struct HistoryCard: View {
    let row: HistoryRow
    let onRemove: (HistoryRow) -> Void

    var body: some View {
        TouchDayCard(media: row.media, detail: row.detail, progress: row.progress) {
            BocchiNavigation.shared.show(row.media, episode: row.episode)
        } menu: {
            Button(row.canResume ? "Resume" : "Play", systemImage: "play") { BocchiRouter.shared.play(episodeId: row.id) }
            Button("Remove from History", systemImage: "minus.circle", role: .destructive) { onRemove(row) }
        }
    }
}
