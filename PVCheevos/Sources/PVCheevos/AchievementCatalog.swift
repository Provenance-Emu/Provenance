import Foundation

/// Public challenge metadata, independent of a player's progress.
public struct AchievementCatalog: Sendable {
    public struct Entry: Identifiable, Sendable {
        public let id: Int
        public let title: String
        public let goal: String
        public let points: Int
        public let badge: String?

        init(_ id: Int, _ title: String, _ goal: String, _ points: Int, badge: String? = nil) {
            self.id = id
            self.title = title
            self.goal = goal
            self.points = points
            self.badge = badge
        }
    }

    public let gameID: Int
    public let title: String
    public let entries: [Entry]
    /// nil means progress is unavailable. Never infer locked status from missing data.
    public let earned: Set<Int>?

    /// Six editorial picks from https://retroachievements.org/game/14336 by MrOwnership.
    /// Goals are condensed for TV. This selection is available without an account.
    public static let homebrewHighlights = AchievementCatalog(
        gameID: 14336, title: "Micro Mages", entries: [
            Entry(110575, "Haunted Dungeon Speedrun I", "Finish Haunted Dungeon in 2:25 or less on Normal.", 10),
            Entry(110577, "Valhalla Tower", "Reach the end of Valhalla Tower on Normal.", 2),
            Entry(110574, "Haunted Dungeon Damageless I", "Clear the dungeon on Normal without taking a hit.", 5),
            Entry(110580, "Valhalla Tower Wall Jump Challenge I", "Clear the tower on Normal with at most five wall jumps.", 10),
            Entry(110581, "Jungle Temple", "Make it through Jungle Temple on Normal.", 2),
            Entry(110585, "Demon Fortress", "Finish Demon Fortress on Normal.", 2)
        ], earned: nil)
}
