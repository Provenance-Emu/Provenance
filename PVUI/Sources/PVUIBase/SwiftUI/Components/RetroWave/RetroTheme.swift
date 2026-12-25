import SwiftUI
import SkinKitWidgets
import PVUIBase
import PVThemes

/// RetroTheme provides retrowave styling elements for the Settings UI
public struct RetroTheme {
    // MARK: - Colors
    public static var retroPink: Color { Color.retroPink }
    public static var retroPurple: Color { Color.retroPurple }
    public static var retroBlue: Color { Color.retroBlue }
    public static var retroDarkBlue: Color { Color.retroDarkBlue }
    public static var retroBlack: Color { Color.retroBlack }
    public static var retroBlackClear: Color { Color.retroBlackClear }
    public static var retroGreen: Color { Color.retroGreen }

    // MARK: - Gradients
    public static let retroGradient = LinearGradient(
        gradient: Gradient(colors: [retroPink, retroPurple, retroBlue]),
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    public static let retroHorizontalGradient = LinearGradient(
        gradient: Gradient(colors: [retroPink, retroPurple, retroBlue]),
        startPoint: .leading,
        endPoint: .trailing
    )

    // MARK: - Text Styles
    public static func retroTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 20, weight: .bold, design: .rounded))
            .foregroundStyle(retroHorizontalGradient)
    }

    public static func retroText(_ text: String) -> some View {
        Text(text)
            .foregroundColor(.white)
    }

    // MARK: - Background Styles
    /// Theme-aware retro background that adapts to light/dark themes
    public struct RetroBackgroundView: View {
        @EnvironmentObject var themeManager: ThemeManager

        public init() {}

        public var body: some View {
            if let deck = themeManager.settingsConsoleStyle {
                ConsoleHousing(deck).ignoresSafeArea().allowsHitTesting(false)
            } else {
                classicBackground
            }
        }

        private var classicBackground: some View {
            GeometryReader { geometry in
                ZStack {
                    Color.retroBlack
                    RadialGradient(colors: [.retroPurple.opacity(0.15), .clear],
                                   center: .topTrailing, startRadius: 0, endRadius: max(geometry.size.width, geometry.size.height) * 0.8)
                    RadialGradient(colors: [.retroCyan.opacity(0.09), .clear],
                                   center: .bottomLeading, startRadius: 0, endRadius: max(geometry.size.width, geometry.size.height) * 0.65)
                    Canvas { context, size in
                        var grid = Path()
                        let spacing: CGFloat = 42
                        for x in stride(from: CGFloat.zero, through: size.width, by: spacing) {
                            grid.move(to: CGPoint(x: x, y: 0))
                            grid.addLine(to: CGPoint(x: x, y: size.height))
                        }
                        for y in stride(from: CGFloat.zero, through: size.height, by: spacing) {
                            grid.move(to: CGPoint(x: 0, y: y))
                            grid.addLine(to: CGPoint(x: size.width, y: y))
                        }
                        context.stroke(grid, with: .color(.retroBlue.opacity(themeManager.currentPalette.dark ? 0.055 : 0.08)), lineWidth: 0.5)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// Keep legacy screens in sync with the library while retaining Classic's grid.
    public static var retroBackground: some View { LegacyBackground() }

    private struct LegacyBackground: View {
        @ObservedObject private var manager = ThemeManager.shared

        var body: some View {
            if let deck = manager.settingsConsoleStyle {
                ConsoleHousing(deck).ignoresSafeArea().allowsHitTesting(false)
            } else {
                RetroTheme.classicGrid
            }
        }
    }

    private static var classicGrid: some View {
        ZStack {
            // Dark background
            retroBlack.edgesIgnoringSafeArea(.all)

            // Grid overlay
            RetroGridView()
                .edgesIgnoringSafeArea(.all)
                .opacity(0.3)
        }
    }

    // MARK: - Button Styles
    public struct RetroButtonStyle: ButtonStyle {
        @ObservedObject private var themeManager = ThemeManager.shared
        public func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .padding(.vertical, 10)
                .padding(.horizontal, 20)
                .background(
                    RoundedRectangle(cornerRadius: RetroPauseChrome.radiusSM)
                        .fill(Color(themeManager.currentPalette.settingsCellBackground ?? themeManager.currentPalette.gameLibraryHeaderBackground))
                        .overlay(
                            RoundedRectangle(cornerRadius: RetroPauseChrome.radiusSM)
                                .strokeBorder(RetroTheme.retroPink, lineWidth: 2)
                        )
                )
                .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
                .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText))
        }
    }

    // MARK: - Section Styles
    public struct RetroSectionStyle: ViewModifier {
        @ObservedObject private var themeManager = ThemeManager.shared

        public init() {}

        public func body(content: Content) -> some View {
            content
                .padding()
                .background(
                    RoundedRectangle(cornerRadius: RetroPauseChrome.radiusMD)
                        .fill(Color(themeManager.currentPalette.settingsCellBackground ?? themeManager.currentPalette.gameLibraryHeaderBackground))
                        .overlay(
                            RoundedRectangle(cornerRadius: RetroPauseChrome.radiusMD)
                                .strokeBorder(RetroTheme.retroGradient, lineWidth: 1)
                        )
                )
                .shadow(color: RetroTheme.retroPurple.opacity(0.06), radius: 10, x: 0, y: 5)
        }
    }

    // MARK: - Toggle Style
        public struct RetroToggleStyle: ToggleStyle {
        @State private var isAnimating = false
        #if os(tvOS)
        @FocusState private var isFocused: Bool
        #else
        @State private var isFocused = false
        #endif

        public init() {}

        public func makeBody(configuration: Configuration) -> some View {
            #if os(tvOS)
            // On tvOS, avoid default Button focus effect by using a focusable container
            toggleContent(configuration: configuration)
                .focusable(true)
                .focused($isFocused)
                .scaleEffect(isFocused ? 1.05 : 1.0)
                .animation(.easeInOut(duration: 0.2), value: isFocused)
                .onPlayPauseCommand {
                    withAnimation {
                        configuration.isOn.toggle()
                    }
                }
                .onTapGesture {
                    withAnimation {
                        configuration.isOn.toggle()
                    }
                }
            #else
            // On iOS, use the original tap gesture approach
            toggleContent(configuration: configuration)
                .controllerFocusable {
                    withAnimation { configuration.isOn.toggle() }
                }
                .onTapGesture {
                    withAnimation {
                        configuration.isOn.toggle()
                    }
                }
            #endif
        }

                private func toggleContent(configuration: Configuration) -> some View {
            HStack {
                configuration.label

                Spacer()

                ZStack {
                    // Background track
                    Group {
                        if configuration.isOn {
                            RoundedRectangle(cornerRadius: 16)
                                .fill(LinearGradient(gradient: Gradient(colors: [retroPurple.opacity(0.6), retroBlue.opacity(0.6)]),
                                                   startPoint: .leading,
                                                   endPoint: .trailing))
                        } else {
                            RoundedRectangle(cornerRadius: 16)
                                .fill(Color.black.opacity(0.5))
                        }
                    }
                    .frame(width: 50, height: 28)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .strokeBorder(
                                    LinearGradient(
                                        gradient: Gradient(colors: [
                                            isFocused ? retroPink.opacity(0.8) : retroPink,
                                            isFocused ? retroBlue.opacity(0.8) : retroBlue
                                        ]),
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    ),
                                    lineWidth: isFocused ? 2.5 : 1.5
                                )
                        )

                    // Thumb/knob
                    ZStack {
                        Circle()
                            .fill(
                                LinearGradient(
                                    gradient: Gradient(colors: [.white, .gray.opacity(0.7)]),
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: 24, height: 24)
                            .shadow(color: configuration.isOn ? retroPink.opacity(0.7) : Color.black.opacity(0.3),
                                    radius: configuration.isOn ? 5 : 2)

                        // Glow effect when on
                        if configuration.isOn {
                            Circle()
                                .fill(retroPink)
                                .frame(width: 10, height: 10)
                                .blur(radius: 3)
                                .opacity(isAnimating ? 0.7 : 0.4)
                                .animation(Animation.easeInOut(duration: 1.5).repeatForever(autoreverses: true), value: isAnimating)
                                .onAppear { isAnimating = true }
                        }
                    }
                    .offset(x: configuration.isOn ? 11 : -11)
                    .animation(.spring(response: 0.35, dampingFraction: 0.7), value: configuration.isOn)
                }
            }
        }
    }

    // MARK: - Supporting Views

    /// RetroGrid creates a grid background for retrowave aesthetic
    public struct RetroGridView: View {
        public init() {}
        public var body: some View {
            GeometryReader { geometry in
                ZStack {
                    // Horizontal grid lines
                    VStack(spacing: 20) {
                        ForEach(0..<Int(geometry.size.height / 20) + 1, id: \.self) { index in
                            Rectangle()
                                .fill(LinearGradient(
                                    gradient: Gradient(colors: [.clear, RetroTheme.retroPink.opacity(0.3), .clear]),
                                    startPoint: .leading,
                                    endPoint: .trailing
                                ))
                                .frame(height: 1)
                        }
                    }

                    // Vertical grid lines
                    HStack(spacing: 20) {
                        ForEach(0..<Int(geometry.size.width / 20) + 1, id: \.self) { index in
                            Rectangle()
                                .fill(LinearGradient(
                                    gradient: Gradient(colors: [.clear, RetroTheme.retroPink.opacity(0.2), .clear]),
                                    startPoint: .top,
                                    endPoint: .bottom
                                ))
                                .frame(width: 1)
                        }
                    }
                }
            }
        }
    }

    /// RetroIcon creates a stylized icon with retrowave styling
    struct RetroIcon: View {
        let systemName: String

        var body: some View {
            ZStack {
                Circle()
                    .fill(Color.black.opacity(0.6))
                    .frame(width: 36, height: 36)
                    .overlay(
                        Circle()
                            .strokeBorder(RetroTheme.retroGradient, lineWidth: 1.5)
                    )

                Image(systemName: systemName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(RetroTheme.retroHorizontalGradient)
            }
        }
    }
}

// MARK: - View Extensions
extension View {
    func retroSectionStyle() -> some View {
        self.modifier(RetroTheme.RetroSectionStyle())
    }
}
