import SwiftUI
import PVLookup
import PVLookupTypes
import PVSystems
import TheGamesDB
import PVLogging

public struct ArtworkSearchView: View {
    @State private var searchText: String
    @State private var selectedSystem: SystemIdentifier?
    @State private var artworkResults: [ArtworkMetadata] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var hasSearched = false
    #if DEBUG
    @Environment(\.sampleArtworkResults) private var sampleResults
    #endif
    @State private var collapsedGroups: Set<String> = Set()
    @State private var selectedTypes: ArtworkType = .defaults
    @State private var lastViewedArtwork: ArtworkMetadata?
    @State private var loadingStates: [URL: LoadingState] = [:]
    @State private var searchHistory: [String] = UserDefaults.standard.stringArray(forKey: "artworkSearchHistory") ?? []
    @State private var previewImages: [URL: Image] = [:]
    @State private var showDetail = false
    @State private var selectedArtwork: ArtworkMetadata?
    @Environment(\.dismiss) private var dismiss

    let onSelect: (ArtworkSelectionData) -> Void

    // Use sample results in preview
    private var displayResults: [ArtworkMetadata] {
        #if DEBUG
        return !sampleResults.isEmpty ? sampleResults : artworkResults
        #else
        return artworkResults
        #endif
    }

    // Group results by source domain
    private var groupedResults: [(String, [ArtworkMetadata])] {
        Dictionary(grouping: displayResults) { artwork in
            artwork.url.host ?? "Unknown Source"
        }
        .sorted { $0.key < $1.key }
    }

    /// Creates a new ArtworkSearchView
    /// - Parameters:
    ///   - initialSearch: Optional initial search term to populate the search field
    ///   - initialSystem: Optional system to pre-filter the results
    ///   - onSelect: Callback when an artwork is selected
    public init(
        initialSearch: String = "",
        initialSystem: SystemIdentifier? = nil,
        onSelect: @escaping (ArtworkSelectionData) -> Void
    ) {
        let cleanedSearch = initialSearch.cleanedForSearch()
        DLOG("Initializing ArtworkSearchView with initial search: \(cleanedSearch), initialSystem: \(initialSystem)")
        self._searchText = State(wrappedValue: cleanedSearch)
        self._selectedSystem = State(wrappedValue: initialSystem)
        self.onSelect = onSelect
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Search controls - always at top
            searchControls
                .padding()

            // Results area with fixed spacing
            VStack {
                if isLoading {
                    Spacer()
                    loadingView
                    Spacer()
                } else if let error = errorMessage {
                    Spacer()
                    errorView
                    Spacer()
                } else if hasSearched && displayResults.isEmpty {
                    Spacer()
                    NoResultsView(searchText: searchText)
                    Spacer()
                } else if !hasSearched {
                    Spacer()
                    Text("Search for artwork above")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Spacer()
                } else {
                    artworkGrid
                }
            }
        }
        #if !os(tvOS)
        .background(Color(uiColor: .systemBackground))
        #endif
        .onAppear {
            if !searchText.isEmpty {
                DLOG("Auto-searching with initial search text: \(searchText)")
                Task {
                    await performSearch()
                }
            }
        }
    }

    private var searchControls: some View {
        VStack(spacing: 12) {
            // Search bar with button
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("Search artwork...", text: $searchText)
                #if !os(tvOS)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                #endif
                    .onSubmit {
                        Task {
                            addToHistory(searchText)
                            await performSearch()
                        }
                    }

                // Recent searches menu
                if #available(tvOS 17.0, *) {
                    Menu {
                        ForEach(searchHistory, id: \.self) { term in
                            Button(term) {
                                searchText = term
                                Task {
                                    await performSearch()
                                }
                            }
                        }
                        if !searchHistory.isEmpty {
                            Divider()
                            Button("Clear History", role: .destructive) {
                                searchHistory.removeAll()
                            }
                        }
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .disabled(searchHistory.isEmpty)
                } else {
                    // Fallback on earlier versions
                }

                Button {
                    Task {
                        addToHistory(searchText)
                        await performSearch()
                    }
                } label: {
                    Text("Search")
                }
                .disabled(searchText.isEmpty)
            }

            systemSelector
                .onChange(of: selectedSystem) { _ in
                    if !searchText.isEmpty {
                        Task {
                            await performSearch()
                        }
                    }
                }

            // Artwork type selector
            ArtworkTypeSelector(selectedTypes: $selectedTypes)
                .onChange(of: selectedTypes) { _ in
                    if !searchText.isEmpty {
                        Task {
                            await performSearch()
                        }
                    }
                }
        }
        .padding()
    }

    /// All systems with a non-empty libretro database name, sorted alphabetically
    private var sortedSystems: [SystemIdentifier] {
        SystemIdentifier.allCases
            .filter { !$0.libretroDatabaseName.isEmpty }
            .sorted { $0.libretroDatabaseName < $1.libretroDatabaseName }
    }

    /// Platform-adaptive system selector
    @ViewBuilder
    private var systemSelector: some View {
        #if os(tvOS)
        /// Horizontal pill-button row for tvOS -- focusable with Siri remote
        VStack(alignment: .leading, spacing: 8) {
            Text("System")
                .font(.caption)
                .foregroundColor(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    systemPillButton(label: "Any", system: nil)
                    ForEach(sortedSystems, id: \.self) { system in
                        systemPillButton(label: system.libretroDatabaseName, system: system)
                    }
                }
                .padding(.horizontal, 4)
            }
        }
        #else
        HStack {
            Text("System:")
            Picker("System", selection: $selectedSystem) {
                Text("Any").tag(nil as SystemIdentifier?)
                ForEach(sortedSystems, id: \.self) { system in
                    Text(system.libretroDatabaseName)
                        .tag(Optional(system))
                }
            }
            Spacer()
        }
        #endif
    }

    /// Single pill-shaped button for a system filter option
    private func systemPillButton(label: String, system: SystemIdentifier?) -> some View {
        let isSelected = selectedSystem == system
        return Button {
            selectedSystem = system
        } label: {
            Text(label)
                .font(.callout)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.2))
                .foregroundColor(isSelected ? .white : .primary)
                .clipShape(Capsule())
        }
        .controllerButtonStyle(.plain)
    }

    /// Adaptive grid column sizing per platform
    private var gridColumns: [GridItem] {
        #if os(tvOS)
        [GridItem(.adaptive(minimum: 300, maximum: 400), spacing: 40)]
        #else
        [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 20)]
        #endif
    }

    /// Thumbnail height scaled for platform
    private var thumbnailHeight: CGFloat {
        #if os(tvOS)
        300
        #else
        150
        #endif
    }

    private var artworkGrid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 20) {
                    ForEach(groupedResults, id: \.0) { source, artworks in
                        VStack(alignment: .leading, spacing: 8) {
                            Button {
                                withAnimation {
                                    if collapsedGroups.contains(source) {
                                        collapsedGroups.remove(source)
                                    } else {
                                        collapsedGroups.insert(source)
                                    }
                                }
                            } label: {
                                HStack {
                                    Text(source)
                                        .font(.headline)
                                    Spacer()
                                    Image(systemName: collapsedGroups.contains(source) ? "chevron.right" : "chevron.down")
                                }
                                .contentShape(Rectangle())
                            }
                            .controllerButtonStyle(.plain)
                            .padding(.horizontal)

                            if !collapsedGroups.contains(source) {
                                LazyVGrid(columns: gridColumns, spacing: 20) {
                                    ForEach(artworks, id: \.url) { artwork in
                                        artworkGridItem(artwork)
                                    }
                                }
                                .padding(.horizontal)
                                .transition(.move(edge: .top).combined(with: .opacity))
                            }
                        }

                        Divider()
                    }
                }
                .padding(.vertical)
                .onChange(of: lastViewedArtwork) { artwork in
                    if let artwork = artwork {
                        withAnimation {
                            proxy.scrollTo(artwork.url, anchor: .center)
                        }
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $showDetail) {
            if let lastViewed = lastViewedArtwork {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    withAnimation {
                        self.lastViewedArtwork = nil
                    }
                }
            }
        } content: {
            if let artwork = selectedArtwork {
                ArtworkDetailView(
                    artworks: displayResults,
                    initialArtwork: artwork,
                    onSelect: { selection in
                        showDetail = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                onSelect(selection)
                            }
                        }
                    },
                    onPageChange: { artwork in
                        lastViewedArtwork = artwork
                    }
                )
            }
        }
        .onChange(of: showDetail) { isShown in
            if !isShown {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    selectedArtwork = nil
                }
            }
        }
    }

    private func performSearch() async {
        isLoading = true
        errorMessage = nil
        artworkResults.removeAll()
        hasSearched = true

        do {
            // Make sure we're passing all selected types
            DLOG("Performing search with text: \(searchText), system: \(String(describing: selectedSystem)), types: \(selectedTypes)")
            if let results = try await PVLookup.shared.searchArtwork(
                byGameName: searchText,
                systemID: selectedSystem,
                artworkTypes: selectedTypes  // Verify this is set correctly
            ) {
                DLOG("Got \(results.count) results")
                artworkResults = results
            }
        } catch {
            errorMessage = error.localizedDescription
            DLOG("Search error: \(error)")
        }

        isLoading = false
    }

    enum LoadingState {
        case loading
        case loaded
        case error(Error)

        var isLoading: Bool {
            if case .loading = self { return true }
            return false
        }

        var error: Error? {
            if case .error(let error) = self { return error }
            return nil
        }
    }

    private func loadArtwork(from url: URL) async {
        loadingStates[url] = .loading
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            if let uiImage = UIImage(data: data) {
                await MainActor.run {
                    previewImages[url] = Image(uiImage: uiImage)
                    loadingStates[url] = .loaded
                }
            }
        } catch {
            await MainActor.run {
                loadingStates[url] = .error(error)
                DLOG("Failed to load artwork: \(error.localizedDescription)")
            }
        }
    }

    private func addToHistory(_ search: String) {
        guard !search.isEmpty,
              !searchHistory.contains(search) else { return }

        var newHistory = searchHistory
        newHistory.insert(search, at: 0)
        if newHistory.count > 10 {
            newHistory.removeLast()
        }

        searchHistory = newHistory
        UserDefaults.standard.set(newHistory, forKey: "artworkSearchHistory")
    }

    @ViewBuilder
    private func artworkGridItem(_ artwork: ArtworkMetadata) -> some View {
        Button {
            selectedArtwork = artwork
            showDetail = true
        } label: {
            VStack {
                Group {
                    if let loadingState = loadingStates[artwork.url] {
                        switch loadingState {
                        case .loading:
                            ProgressView()
                        case .loaded:
                            if let image = previewImages[artwork.url] {
                                image
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                            }
                        case .error(let error):
                            VStack {
                                Image(systemName: "exclamationmark.triangle")
                                    .foregroundColor(.red)
                                Text(error.localizedDescription)
                                    .font(.caption)
                                    .foregroundColor(.red)
                            }
                        }
                    } else {
                        Color.clear
                            .onAppear {
                                Task {
                                    await loadArtwork(from: artwork.url)
                                }
                            }
                    }
                }
                .frame(height: thumbnailHeight)

                VStack(alignment: .leading, spacing: 2) {
                    if let gameName = artwork.description {
                        Text(gameName)
                            .font(.caption)
                            .lineLimit(1)
                    }

                    HStack {
                        Text(artwork.type.displayName)
                            .font(.caption)

                        if let system = artwork.systemID?.libretroDatabaseName {
                            Text("•")
                                .font(.caption)
                            Text(system)
                                .font(.caption)
                        }
                    }

                    if let resolution = artwork.resolution {
                        Text(resolution)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
            .background(Color.secondary.opacity(0.1))
            .cornerRadius(10)
        }
        #if os(tvOS)
        .controllerButtonStyle(.card)
        #else
        .controllerButtonStyle(.plain)
        #endif
    }

    private var loadingView: some View {
        VStack(spacing: 12) {
            ProgressView()
                .scaleEffect(1.5)
            Text("Searching for artwork...")
                .foregroundColor(.secondary)
        }
    }

    private var errorView: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundColor(.red)

            Text(errorMessage ?? "Unknown error")
                .foregroundColor(.red)
                .multilineTextAlignment(.center)

            Button {
                Task {
                    await performSearch()
                }
            } label: {
                Label("Try Again", systemImage: "arrow.clockwise")
                    .padding(.horizontal)
                    .padding(.vertical, 8)
            }
            .controllerButtonStyle(.bordered)
        }
        .padding()
    }
}

/// Standalone grid item view for artwork results
struct ArtworkGridItem: View {
    let artwork: ArtworkMetadata
    let allArtworks: [ArtworkMetadata]
    let onSelect: (ArtworkSelectionData) -> Void
    let showSystem: Bool
    let onArtworkViewed: (ArtworkMetadata) -> Void

    @State private var image: Image?
    @State private var isLoading = true
    @State private var showDetail = false
    @State private var shouldScrollOnDismiss = false

    /// Thumbnail height scaled for platform
    private var thumbnailHeight: CGFloat {
        #if os(tvOS)
        300
        #else
        150
        #endif
    }

    var body: some View {
        Button {
            showDetail = true
        } label: {
            VStack(spacing: 4) {
                Group {
                    if let image = image {
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else if isLoading {
                        ProgressView()
                    } else {
                        Image(systemName: "photo")
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .foregroundColor(.gray)
                    }
                }
                .frame(height: thumbnailHeight)

                VStack(alignment: .leading, spacing: 2) {
                    if let gameName = artwork.description {
                        Text(gameName)
                            .font(.caption)
                            .lineLimit(1)
                    }

                    HStack {
                        Text(artwork.type.displayName)
                            .font(.caption)

                        if showSystem, let system = artwork.systemID?.libretroDatabaseName {
                            Text("•")
                                .font(.caption)
                            Text(system)
                                .font(.caption)
                        }
                    }

                    if let resolution = artwork.resolution {
                        Text(resolution)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
            .background(Color.secondary.opacity(0.1))
            .cornerRadius(10)
        }
        #if os(tvOS)
        .controllerButtonStyle(.card)
        #else
        .controllerButtonStyle(.plain)
        #endif
        .fullScreenCover(isPresented: $showDetail) {
            if shouldScrollOnDismiss {
                onArtworkViewed(artwork)
            }
            shouldScrollOnDismiss = false
        } content: {
            ArtworkDetailView(
                artworks: allArtworks,
                initialArtwork: artwork,
                onSelect: onSelect,
                onPageChange: { artwork in
                    shouldScrollOnDismiss = true
                }
            )
        }
        .task {
            await loadImage()
        }
    }

    private func loadImage() async {
        isLoading = true
        defer { isLoading = false }

        do {
            let (data, _) = try await URLSession.shared.data(from: artwork.url)
            if let uiImage = UIImage(data: data) {
                image = Image(uiImage: uiImage)
            }
        } catch {
            ELOG("Error loading image: \(error)")
        }
    }
}

// Add this new view for artwork type selection
struct ArtworkTypeSelector: View {
    @Binding var selectedTypes: ArtworkType

    private let allTypes: [ArtworkType] = [
        .boxFront, .boxBack, .screenshot, .titleScreen,
        .clearLogo, .banner, .fanArt, .manual
    ]

    // Helper to count selected types
    private var selectedCount: Int {
        allTypes.filter { selectedTypes.contains($0) }.count
    }

    var body: some View {
        if #available(tvOS 17.0, *) {
            Menu {
                ForEach(allTypes, id: \.rawValue) { type in
                    Button {
                        if selectedTypes.contains(type) {
                            selectedTypes.remove(type)
                        } else {
                            selectedTypes.insert(type)
                        }
                    } label: {
                        HStack {
                            Text(type.displayName)
                            if selectedTypes.contains(type) {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }

                Divider()

                Button("Select All") {
                    selectedTypes = ArtworkType(allTypes)
                }

                Button("Clear All") {
                    selectedTypes = []
                }

                Button("Reset to Defaults") {
                    selectedTypes = .defaults
                }
            } label: {
                HStack {
                    Text("Artwork Types")
                    Image(systemName: "chevron.up.chevron.down")
                    Spacer()
                    // Show count of selected types using our helper
                    if selectedCount > 0 {
                        Text("\(selectedCount) selected")
                            .foregroundColor(.secondary)
                    }
                }
            }
        } else {
            // Fallback on earlier versions
        }
    }
}

struct NoResultsView: View {
    let searchText: String

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 40))
                .foregroundColor(.gray)

            Text("No artwork found")
                .font(.headline)
                .foregroundColor(.primary)

            if !searchText.isEmpty {
                Text("No results found for \"\(searchText)\"")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }

            Text("Try adjusting your search or artwork type filters")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .padding()
    }
}

#if DEBUG
// Environment key for sample data
private struct SampleArtworkResultsKey: EnvironmentKey {
    static let defaultValue: [ArtworkMetadata] = []
}

extension EnvironmentValues {
    var sampleArtworkResults: [ArtworkMetadata] {
        get { self[SampleArtworkResultsKey.self] }
        set { self[SampleArtworkResultsKey.self] = newValue }
    }
}

#Preview("Artwork Search") {
    NavigationStack {
        ArtworkSearchView { selection in
            print("Preview selected artwork: \(selection.metadata.url)")
        }
        .navigationTitle("Artwork Search")
    }
}

#Preview("Artwork Search - With Results") {
    NavigationStack {
        ArtworkSearchView { selection in
            print("Preview selected artwork: \(selection.metadata.url)")
        }
        .navigationTitle("Artwork Search")
    }
    .environment(\.sampleArtworkResults, [
        ArtworkMetadata(
            url: URL(string: "https://cdn.thegamesdb.net/images/original/boxart/front/136-1.jpg")!,
            type: .boxFront,
            resolution: "2100x1500",
            description: nil,
            source: "TheGamesDB"
        ),
        ArtworkMetadata(
            url: URL(string: "https://cdn.thegamesdb.net/images/original/screenshot/136-1.jpg")!,
            type: .screenshot,
            resolution: "1920x1080",
            description: nil,
            source: "TheGamesDB"
        ),
        ArtworkMetadata(
            url: URL(string: "https://retrodb.net/images/boxart/snes/super-mario-world.jpg")!,
            type: .boxFront,
            resolution: "800x600",
            description: nil,
            source: "LibretroDB"
        )
    ])
}
#endif

extension String {
    func cleanedForSearch() -> String {
        var cleaned = self

        // Remove text in brackets: [], (), {}
        let bracketPatterns = [
            "\\[.*?\\]",  // Square brackets
            "\\(.*?\\)",  // Parentheses
            "\\{.*?\\}"   // Curly braces
        ]

        for pattern in bracketPatterns {
            cleaned = cleaned.replacingOccurrences(
                of: pattern,
                with: "",
                options: .regularExpression
            )
        }

        // Remove specific characters when surrounded by spaces
        let charsToRemove = ",:;!^%&*+/-"
        let spacePattern = "\\s[\(charsToRemove)]\\s"

        cleaned = cleaned.replacingOccurrences(
            of: spacePattern,
            with: " ",
            options: .regularExpression
        )

        // Trim whitespace and newlines
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
