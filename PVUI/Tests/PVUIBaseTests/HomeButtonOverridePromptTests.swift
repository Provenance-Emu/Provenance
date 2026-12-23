#if os(iOS) || targetEnvironment(macCatalyst)
import Testing
@testable import PVUIBase

struct HomeButtonOverridePromptTests {
    @Test func promptIsSuppressedDuringGameplay() {
        #expect(HomeButtonOverridePrompt.canPrompt(hasActiveCore: false))
        #expect(!HomeButtonOverridePrompt.canPrompt(hasActiveCore: true))
    }
}
#endif
