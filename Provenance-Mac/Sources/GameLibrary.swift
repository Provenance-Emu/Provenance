import SwiftUI
import UniformTypeIdentifiers

/// Read the user's ROM tree in place, including Provenance's per-system subdirectories.
enum GameLibrary {
    static let cartridgeExtensions = ["gb", "gbc"]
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
    let play: (URL, Bool) -> Void
    @State private var resume = false
    @AppStorage(GameLibrary.folderKey) private var folder: URL?
    @State private var games = [URL]()
    @State private var query = ""
    @State private var choosing = false
    @State private var scanning = false
    @State private var error: String?
    @State private var refresh = UUID()

    private var matches: [URL] {
        query.isEmpty ? games : games.filter { $0.lastPathComponent.localizedStandardContains(query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Choose Folder…", systemImage: "folder") { choosing = true }
                Button("Refresh", systemImage: "arrow.clockwise") { refresh = UUID() }
                    .disabled(folder == nil || scanning)
                Spacer()
                TextField("Search games", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
            }
            .padding()
            Divider()
            if scanning {
                ProgressView("Finding cartridges…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                ContentUnavailableView("Cannot Read Library", systemImage: "folder.badge.questionmark", description: Text(error))
            } else if folder == nil {
                ContentUnavailableView("Choose a ROM Folder", systemImage: "gamecontroller",
                                       description: Text("Select a Provenance ROMs folder or a folder containing Game Boy cartridges. Files stay in place."))
            } else if matches.isEmpty {
                ContentUnavailableView("No Games Found", systemImage: "magnifyingglass",
                                       description: Text("Check your search or choose a folder with .gb or .gbc files."))
            } else {
                List(matches, id: \.self) { game in
                    HStack {
                        Image(systemName: "gamecontroller").foregroundStyle(.secondary)
                        VStack(alignment: .leading) {
                            Text(game.deletingPathExtension().lastPathComponent).font(.headline)
                            Text(game.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.head)
                        }
                        Spacer()
                        Text(game.pathExtension.uppercased()).font(.caption.monospaced()).foregroundStyle(.secondary)
                        Button("Play") { play(game, resume) }.buttonStyle(.bordered)
                    }
                    .padding(.vertical, 4)
                }
            }
            Divider()
            Toggle("Load quick save when available", isOn: $resume)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .frame(minWidth: 500, idealWidth: 660, minHeight: 320, idealHeight: 460)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            do {
                folder = try result.get()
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
            scanning = true
            error = nil
            do {
                let found = try await GameLibrary.games(in: folder)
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
