#if os(tvOS)
import SwiftUI
import PVCheevos

/// TV focus moves the detail pane without starting an emulation or achievement session.
struct TVAchievementBrowser: View {
    let client: RetroAchievementsClient
    @Environment(\.dismiss) private var dismiss
    @State private var catalog = AchievementCatalog.homebrewHighlights
    @State private var authenticated = false
    @State private var search = ""
    @State private var request: Int?
    @State private var generation = 0
    @State private var isFeatured = true
    @State private var loading = false
    @State private var message: String?
    @State private var detail: AchievementCatalog.Entry?
    @FocusState private var focused: Int?

    private let gold = Color(red: 1, green: 0.78, blue: 0.33)
    private let violet = Color(red: 0.68, green: 0.59, blue: 1)
    private var selected: AchievementCatalog.Entry? {
        catalog.entries.first { $0.id == focused } ?? catalog.entries.first
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.10, green: 0.06, blue: 0.21), .black],
                           startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea()
            RadialGradient(colors: [.purple.opacity(0.34), .clear],
                           center: UnitPoint(x: 0.77, y: 0.44), startRadius: 0, endRadius: 780)
                .ignoresSafeArea()
            VStack(alignment: .leading, spacing: 32) {
                header
                if loading {
                    ProgressView("Loading achievements").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let selected {
                    HStack(spacing: 72) {
                        ScrollView {
                            LazyVStack(spacing: 16) {
                                ForEach(catalog.entries) { entry in row(entry) }
                            }.padding(18)
                        }
                        .focusSection()
                        .frame(maxWidth: .infinity)
                        challenge(selected)
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    Text("No published achievements for this game.")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(.horizontal, 30)
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .task {
            await client.waitForInitialSession()
            authenticated = client.isAuthenticated
        }
        .task(id: generation) { await load() }
        .onExitCommand { dismiss() }
        .alert("Couldn’t load achievements", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) { Button("OK") {} } message: { Text(message ?? "") }
        .sheet(item: $detail) { entry in
            ScrollView {
                VStack(spacing: 42) {
                    Text(entry.title).font(.title.bold())
                    Text(entry.goal)
                    Text("RetroAchievements  •  #\(entry.id)  •  \(entry.points) pts").foregroundStyle(gold)
                    Button("Done") { detail = nil }
                }.multilineTextAlignment(.center).padding(100)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 30) {
            VStack(alignment: .leading, spacing: 12) {
                Label("RETROACHIEVEMENTS", systemImage: "trophy.fill")
                    .font(.caption.bold()).tracking(3).foregroundStyle(gold)
                Text(catalog.title).font(.system(size: 66, weight: .bold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.55)
                if let earned = catalog.earned {
                    Text("\(earned.count) of \(catalog.entries.count) earned").foregroundStyle(violet)
                } else {
                    Text(isFeatured ? "NES   /   Homebrew highlights" : "\(catalog.entries.count) achievements")
                        .foregroundStyle(violet)
                }
            }
            Spacer()
            if authenticated {
                if request != nil { Button("Highlights") { request = nil; generation += 1 } }
                TextField("Game ID", text: $search).keyboardType(.numberPad).frame(width: 280)
                Button("Browse") {
                    guard let id = Int(search), id > 0, UInt32(exactly: id) != nil else {
                        message = "Enter the numeric ID from a RetroAchievements game page."
                        return
                    }
                    request = id
                    generation += 1
                }.disabled(loading)
            } else {
                Text("Sign in to browse full sets and track progress.")
                    .font(.caption).foregroundStyle(.white.opacity(0.76))
            }
        }.padding(.horizontal, 18)
    }

    private func icon(_ entry: AchievementCatalog.Entry) -> String {
        if catalog.earned?.contains(entry.id) == true { return "checkmark.seal.fill" }
        if entry.title.localizedCaseInsensitiveContains("Speedrun") { return "stopwatch.fill" }
        if entry.title.localizedCaseInsensitiveContains("Damageless") { return "shield.fill" }
        if entry.title.localizedCaseInsensitiveContains("Jump") { return "arrow.up.forward.circle.fill" }
        return "flag.checkered"
    }

    private func row(_ entry: AchievementCatalog.Entry) -> some View {
        let active = focused == entry.id
        return Button { detail = entry } label: {
            HStack(spacing: 22) {
                Image(systemName: icon(entry)).frame(width: 48)
                    .foregroundStyle(active ? Color.indigo : gold)
                Text(entry.title).font(.system(size: 32, weight: .semibold))
                    .lineLimit(2).minimumScaleFactor(0.8)
                Spacer()
                Text("\(entry.points) pts").font(.caption.monospacedDigit())
            }
            .foregroundStyle(active ? Color.black : .white)
            .padding(.horizontal, 28).frame(maxWidth: .infinity, minHeight: 94)
            .background(active ? Color.white : .white.opacity(0.09), in: RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .focused($focused, equals: entry.id)
        .accessibilityValue(catalog.earned.map { $0.contains(entry.id) ? "Earned" : "Not earned" } ?? "")
    }

    private func challenge(_ entry: AchievementCatalog.Entry) -> some View {
        VStack(spacing: 28) {
            ZStack {
                Circle().fill(.purple.opacity(0.22))
                Circle().stroke(violet.opacity(0.45), lineWidth: 2)
                Circle().inset(by: 14).stroke(violet.opacity(0.3), lineWidth: 2)
                Image(systemName: icon(entry)).font(.system(size: 108)).foregroundStyle(gold)
                if let badge = entry.badge, !badge.isEmpty, badge.allSatisfy({ $0.isNumber }),
                   let url = URL(string: "https://media.retroachievements.org/Badge/\(badge).png") {
                    AsyncImage(url: url) { image in
                        image.resizable().interpolation(.none).scaledToFit()
                            .frame(width: 158, height: 158).clipShape(RoundedRectangle(cornerRadius: 24))
                    } placeholder: { EmptyView() }
                }
            }.frame(width: 238, height: 238)
            Text("\(entry.points) POINTS").font(.caption.bold()).tracking(3).foregroundStyle(gold)
            Text(entry.title).font(.system(size: 52, weight: .bold, design: .rounded))
                .lineLimit(2).minimumScaleFactor(0.68)
            Text(entry.goal).font(.body).foregroundStyle(.white.opacity(0.85))
                .lineLimit(3).minimumScaleFactor(0.8)
            if let earned = catalog.earned {
                Text(earned.contains(entry.id) ? "Earned" : "Not earned").foregroundStyle(violet)
            }
        }.multilineTextAlignment(.center).padding(.horizontal, 30)
    }

    private func load() async {
        guard let id = request else {
            isFeatured = true
            catalog = .homebrewHighlights
            loading = false
            return
        }
        loading = true
        do {
            let result = try await client.achievementCatalog(gameID: id)
            guard !Task.isCancelled, request == id else { return }
            isFeatured = false
            catalog = result
        } catch {
            guard !Task.isCancelled, request == id else { return }
            message = "Check the game ID, network connection and RetroAchievements sign-in, then try again."
            request = isFeatured ? nil : catalog.gameID
        }
        loading = false
    }
}
#endif
