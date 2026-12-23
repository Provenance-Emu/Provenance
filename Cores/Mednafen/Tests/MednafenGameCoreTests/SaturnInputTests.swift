import MednafenGameCoreC
import MednafenGameCoreOptions
import PVCoreBridge
import Testing

@Test func saturnDigitalPadLayout() {
    let expected: [(PVSaturnButton, Int32)] = [
        (.up, 4), (.down, 5), (.left, 6), (.right, 7),
        (.a, 10), (.b, 8), (.c, 9), (.x, 2), (.y, 1), (.z, 0),
        (.l, 15), (.r, 3), (.start, 11)
    ]
    #expect(InputMaps.SSMap.count == expected.count)
    for (button, bit) in expected {
        #expect(MednafenSaturnButtonBit(button.rawValue) == bit)
        #expect(InputMaps.SSMap[button.rawValue] == bit)
    }
    #expect(MednafenSaturnButtonBit(PVSaturnButton.leftAnalog.rawValue) == -1)
    #expect(MednafenSaturnButtonBit(-1) == -1)
}

@Test func saturnSkinAndControllerButtonsRemainIndependent() {
    var skin: UInt32 = 0
    MednafenSaturnSetButton(&skin, PVSaturnButton.l.rawValue, true)
    MednafenSaturnSetButton(&skin, PVSaturnButton.r.rawValue, true)
    #expect(MednafenSaturnPadState(&skin, 0) == 0x8008)
    MednafenSaturnSetButton(&skin, PVSaturnButton.start.rawValue, true)
    #expect(MednafenSaturnPadState(&skin, 0) == 0x8808)
    MednafenSaturnSetButton(&skin, PVSaturnButton.start.rawValue, false)
    #expect(MednafenSaturnPadState(&skin, 0x0800) == 0x8808)
    #expect(MednafenSaturnPadState(&skin, 0) == 0x8008)
    MednafenSaturnSetButton(&skin, PVSaturnButton.l.rawValue, false)
    #expect(MednafenSaturnPadState(&skin, 0) == 8)
    MednafenSaturnSetButton(&skin, PVSaturnButton.r.rawValue, false)
    MednafenSaturnSetButton(&skin, PVSaturnButton.leftAnalog.rawValue, true)
    #expect(MednafenSaturnPadState(&skin, 0) == 0)
}
