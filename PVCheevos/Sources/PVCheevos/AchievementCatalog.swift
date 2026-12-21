import Foundation

/// Public challenge metadata, independent of a player's progress.
public struct AchievementCatalog: Sendable {
    /// One published challenge in the game’s set.
    public struct Entry: Identifiable, Sendable {
        /// RetroAchievements challenge identifier.
        public let id: Int
        /// Name of the challenge.
        public let title: String
        /// Conditions required to unlock the challenge.
        public let goal: String
        /// Points awarded for the challenge.
        public let points: Int
        /// RetroAchievements badge name used to construct the image URL.
        public let badge: String?

        init(_ id: Int, _ title: String, _ goal: String, _ points: Int, badge: String? = nil) {
            self.id = id
            self.title = title
            self.goal = goal
            self.points = points
            self.badge = badge
        }
    }

    /// RetroAchievements game identifier.
    public let gameID: Int
    /// Title of the game.
    public let title: String
    /// Published challenges in display order.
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
