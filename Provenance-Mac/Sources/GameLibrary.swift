import SwiftUI
import UniformTypeIdentifiers

/// Read the user's ROM tree in place, including Provenance's per-system subdirectories.
enum GameLibrary {
    static let cartridgeExtensions = MacCartridge.allCases.map(\.rawValue)
    static let filesKey = "MacGameLibraryAppFiles"
    static let romKey = "MacGameLibraryROMRoot"
    static let folderKey = "MacGameLibraryFolder"

    static func games(in folder: URL) async throws -> [URL] {
        guard (try folder.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true else {
            throw CocoaError(.fileReadUnknown)
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        var failure: Error?
        guard let files = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { url, error in
                if url.resolvingSymlinksInPath() == folder.resolvingSymlinksInPath() {
                    failure = error
                    return false
                }
                return true
            }
        ) else { throw CocoaError(.fileReadNoPermission) }
        var games = [URL]()
        while let file = files.nextObject() as? URL {
            try Task.checkCancellation()
            guard cartridgeExtensions.contains(file.pathExtension.lowercased()),
                  let values = try? file.resourceValues(forKeys: keys),
                  values.isSymbolicLink != true, values.isRegularFile == true,
                  FileManager.default.isReadableFile(atPath: file.path) else { continue }
            games.append(file)
        }
        if let failure { throw failure }
        return games.sorted {
            let order = $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
            return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
        }
    }
}

struct GameLibraryView: View {
    let play: (URL, StateSlot?) -> Void
    @State private var resume: StateSlot?
    @AppStorage(GameLibrary.folderKey) private var folder: URL?
    @AppStorage(GameLibrary.filesKey) private var filesRoot: URL?
    @AppStorage(GameLibrary.romKey) private var romRoot: URL?
    @State private var games = [LibraryGame]()
    @State private var selection: Selection = .folder
    private enum Selection { case folder, database, linkROMs, linkFiles }

    private var isDatabase: Bool {
        folder?.pathExtension.lowercased() == "realm" && folder?.hasDirectoryPath == false
    }

    private func choose(_ kind: Selection) {
        selection = kind
        choosing = true
    }
    @State private var query = ""
    @State private var choosing = false
    @State private var scanning = false
    @State private var error: String?
    @State private var refresh = UUID()

    private var matches: [LibraryGame] {
        query.isEmpty ? games : games.filter {
            $0.title.localizedStandardContains(query) || $0.filename.localizedStandardContains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Menu("Library", systemImage: "books.vertical") {
                    Button("Open Provenance Realm…") { choose(.database) }
                    Button("Browse ROM Folder…") { choose(.folder) }
                    if isDatabase {
                        Divider()
                        Button("Locate ROMs Folder…") { choose(.linkROMs) }
                        Button("Locate App Files Folder…") { choose(.linkFiles) }
                        if filesRoot != nil {
                            Button("Use Default App Files Location") { filesRoot = nil }
                        }
                        if romRoot != nil {
                            Button("Use Default ROMs Location") {
                                romRoot = nil
                                refresh = UUID()
                            }
                        }
                    }
                }.fixedSize()
                Button("Refresh", systemImage: "arrow.clockwise") { refresh = UUID() }
                    .disabled(folder == nil || scanning)
                Spacer()
                TextField("Search games", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
            }
            .padding()
            Divider()
            if let folder {
                HStack {
                    Label(folder.lastPathComponent, systemImage: isDatabase ? "externaldrive" : "folder")
                        .help(folder.path)
                    Spacer()
                    if isDatabase && games.contains(where: { $0.rom == nil }) {
                        Button("Locate ROMs Folder…") { choose(.linkROMs) }
                    }
                    Text("\(matches.count) games")
                }
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal).padding(.vertical, 6)
            }
            if scanning {
                ProgressView("Finding cartridges…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                ContentUnavailableView("Cannot Read Library", systemImage: "folder.badge.questionmark", description: Text(error))
            } else if folder == nil {
                ContentUnavailableView("Open a Library", systemImage: "gamecontroller",
                                       description: Text("Use the Library menu to open a Provenance Realm database or browse a Game Boy ROM folder. Files stay in place."))
            } else if matches.isEmpty {
                ContentUnavailableView("No Games Found", systemImage: "magnifyingglass",
                                       description: Text("Check your search or choose a folder with .gb, .gbc, .gba or .a78 files."))
            } else {
                List(matches) { game in
                    LibraryGameRow(game: game) { play($0, resume) }
                }
            }
            Divider()
            HStack {
                Picker("On Play", selection: $resume) {
                    Text("Start normally").tag(StateSlot?.none)
                    ForEach(StateSlot.allCases, id: \.self) { slot in
                        Text(slot.name).tag(Optional(slot))
                    }
                }.fixedSize()
                if resume != nil {
                    Text("Starts normally if empty").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }.padding()
        }
        .frame(minWidth: 500, idealWidth: 660, minHeight: 320, idealHeight: 460)
        .fileImporter(isPresented: $choosing, allowedContentTypes: selection == .database ? [UTType(filenameExtension: "realm") ?? .data] : [.folder]) { result in
            do {
                let picked = try result.get()
                if selection == .linkFiles {
                    filesRoot = picked
                    return
                }
                if selection == .linkROMs {
                    romRoot = picked
                } else {
                    filesRoot = nil
                    folder = picked
                    romRoot = nil
                }
                query = ""
                refresh = UUID()
            } catch is CancellationError {
                return
            } catch CocoaError.userCancelled {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
        .task(id: refresh) {
            guard let folder else { return }
            games = []
            scanning = true
            error = nil
            do {
                let found = try await GameLibrary.entries(at: folder, romFolder: romRoot)
                try Task.checkCancellation()
                games = found
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            scanning = false
        }
    }
}

private struct LibraryGameRow: View {
    let game: LibraryGame
    let play: (URL) -> Void
    @State private var cover: CGImage?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(.quaternary)
                if let cover {
                    Image(decorative: cover, scale: 2).resizable().scaledToFit()
                } else {
                    Image(systemName: "gamecontroller").foregroundStyle(.secondary)
                }
            }
            .frame(width: 54, height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .task(id: game.artwork) {
                cover = nil
                let loaded = await game.cover()
                if !Task.isCancelled { cover = loaded }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    if game.favorite {
                        Image(systemName: "star.fill").foregroundStyle(.yellow).accessibilityLabel("Favorite")
                    }
                    Text(game.title).font(.headline).lineLimit(1)
                }
                Text(game.rom?.path ?? game.filename).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.head)
            }
            Spacer()
            Text((game.filename as NSString).pathExtension.uppercased()).font(.caption.monospaced()).foregroundStyle(.secondary)
            if let rom = game.rom {
                Button("Play") { play(rom) }.buttonStyle(.bordered)
            } else {
                Text("ROM missing").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
