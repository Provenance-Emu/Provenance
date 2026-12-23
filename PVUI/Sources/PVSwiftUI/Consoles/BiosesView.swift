//
//  BiosesView.swift
//  PVUI
//
//  Created by Joseph Mattiello on 11/17/24.
//

import SwiftUI
import RealmSwift
import PVLibrary
import PVThemes
import PVUIBase

/// A view that displays BIOS files for a console system
struct BiosesView: View {
    @ObservedRealmObject var console: PVSystem
    @ObservedObject private var themeManager = ThemeManager.shared
#if os(iOS)
    @Environment(\.openURL) private var openURL
#endif

    /// State to track if the BIOS section is expanded
    @State private var isExpanded: Bool = false
    @State private var dragOffset: CGFloat = 0

    /// Storage key for expanded state
    private var storageKey: String {
        "BiosesView.isExpanded.\(console.identifier)"
    }

    /// Constants for the view
    private enum Constants {
        static let tabHeight: CGFloat = 30
        static let dragThreshold: CGFloat = 50
#if os(iOS)
        static let expandedFillOpacity: Double = 0.82
        /// Height of the "BIOS Guide" link row appended below the BIOS list.
        /// Must be included in `calculateContentHeight()` or the container clips it.
        static let guideRowHeight: CGFloat = 36
#else
        /// tvOS has no browser, so no guide row is rendered.
        static let guideRowHeight: CGFloat = 0
#endif
    }

    /// Only show view if there are BIOSes
    @ViewBuilder
    var body: some View {
        if !console.bioses.isEmpty {
            VStack(spacing: 0) {
                // Tab indicator
                tabIndicator

                // Content container with fixed height animation
                ZStack(alignment: .top) {
                    if isExpanded {
                        biosContent
                            .transition(
                                .asymmetric(
                                    insertion: .opacity.combined(with: .scale(scale: 0.95, anchor: .top)).animation(.spring(response: 0.4, dampingFraction: 0.7)),
                                    removal: .opacity.combined(with: .scale(scale: 0.95, anchor: .top)).animation(.spring(response: 0.3, dampingFraction: 0.7))
                                )
                            )
                    }
                }
                .clipped() // Clip the content container
                .frame(height: isExpanded ? calculateContentHeight() : 0)
                .animation(.spring(response: 0.4, dampingFraction: 0.7), value: isExpanded)
            }
            #if os(iOS)
            .background {
                // Opaque enough to read the rows once open; the closed tab stays see-through.
                Color(themeManager.currentPalette.gameLibraryBackground)
                    .opacity(isExpanded ? Constants.expandedFillOpacity : 0)
            }
            .libraryDockChrome()
            #else
            .background(
                ZStack {
                    Color(themeManager.currentPalette.dark
                        ? UIColor.black.withAlphaComponent(RetroPauseChrome.panelFillOpacityDark)
                        : UIColor.white.withAlphaComponent(RetroPauseChrome.panelFillOpacityLight)
                    )
                    RetroTheme.RetroGridView()
                        .opacity(themeManager.currentPalette.dark ? 0.15 : 0.1)
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: RetroPauseChrome.panelCornerRadius)
                    .strokeBorder(RetroPauseChrome.panelBorderGradient, lineWidth: RetroPauseChrome.panelStrokeLineWidth)
            )
            .clipShape(RoundedRectangle(cornerRadius: RetroPauseChrome.panelCornerRadius))
            #endif
            .offset(y: dragOffset)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: dragOffset)
            #if !os(tvOS)
            .gesture(
                DragGesture()
                    .onChanged { value in
                        let translation = value.translation.height
                        if isExpanded {
                            dragOffset = min(0, translation)
                        } else {
                            dragOffset = max(0, translation)
                        }
                    }
                    .onEnded { value in
                        let translation = value.translation.height
                        if abs(translation) > Constants.dragThreshold {
                            withAnimation {
                                isExpanded.toggle()
                                UserDefaults.standard.set(isExpanded, forKey: storageKey)
                            }
                        }
                        dragOffset = 0
                    }
            )
            #endif
            .onTapGesture {
                withAnimation {
                    isExpanded.toggle()
                    UserDefaults.standard.set(isExpanded, forKey: storageKey)
                }
            }
            .onAppear {
                // Load saved expansion state
                isExpanded = UserDefaults.standard.bool(forKey: storageKey)
            }
        }
    }

    private var tabGradient: LinearGradient {
        LinearGradient(
            gradient: Gradient(colors: [
                themeManager.currentPalette.defaultTintColor.swiftUIColor ?? RetroTheme.retroPink,
                RetroTheme.retroPurple,
                RetroTheme.retroBlue
            ]),
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private var tabGlow: Color {
        (themeManager.currentPalette.defaultTintColor.swiftUIColor ?? RetroTheme.retroPink).opacity(0.7)
    }

    private var tabTitle: some View {
        Text("BIOSes (\(console.bioses.count))")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(tabGradient)
    }

    #if os(iOS)
    /// One slim line, so the closed tab covers as little of the games as possible.
    private var tabIndicator: some View {
        HStack(spacing: 6) {
            Image(systemName: "memorychip")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(tabGradient)
                .shadow(color: tabGlow, radius: 2)
            tabTitle
            Image(systemName: "chevron.up")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(tabGradient)
                .rotationEffect(.degrees(isExpanded ? 180 : 0))
        }
        .frame(maxWidth: .infinity)
        .frame(height: Constants.tabHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
    #else
    private var tabIndicator: some View {
        HStack {
            Spacer()
            VStack(spacing: 4) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(tabGradient)
                    .shadow(color: tabGlow, radius: 2)
                tabTitle
            }
            .frame(height: Constants.tabHeight)
            .padding(.vertical, 6)
            Spacer()
        }
        // Add subtle pulse animation
        .modifier(PulseAnimation(isExpanded: isExpanded))
    }
    #endif

    private var biosContent: some View {
        VStack(spacing: 0) {
            // Retrowave-styled divider
            RetroDividerView()

            ForEach(console.bioses, id: \.expectedFilename) { bios in
                BiosRowView(biosFilename: bios.expectedFilename)
                    // Add hover effect for each row
                    .modifier(HoverEffect())

                RetroDividerView()
            }

#if os(iOS)
            biosGuideLink
#endif
        }
        .padding(.vertical, 8)
    }

#if os(iOS)
    /// Persistent link to the BIOS wiki page, for users who come looking here
    /// *before* they ever hit a launch-time "missing BIOS" alert.
    /// The enclosing panel's `.onTapGesture` only toggles expansion; a real
    /// `Button` takes priority over it, so the link stays tappable.
    private var biosGuideLink: some View {
        Button {
            openURL(BIOSGuideLink.url)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "book.fill")
                Text(BIOSGuideLink.actionTitle)
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 10, weight: .semibold))
            }
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(
                LinearGradient(
                    gradient: Gradient(colors: [RetroTheme.retroBlue, RetroTheme.retroPurple]),
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .shadow(color: RetroTheme.retroBlue.opacity(0.7), radius: 2)
            .frame(maxWidth: .infinity)
            .frame(height: Constants.guideRowHeight)
            .contentShape(Rectangle())
        }
        .controllerButtonStyle(.plain)
    }
#endif

    /// Calculate the height needed for the content based on number of BIOS entries
    private func calculateContentHeight() -> CGFloat {
        /// Height for each BIOS row (estimated) plus dividers
        let rowHeight: CGFloat = 44
        let dividerHeight: CGFloat = 1
        let padding: CGFloat = 16 // 8 top + 8 bottom

        /// Calculate total height based on number of BIOS entries
        /// Each entry has a row and a divider, plus one extra divider at the top
        /// and (on iOS) the trailing "BIOS Guide" link row.
        return CGFloat(console.bioses.count) * rowHeight +
               CGFloat(console.bioses.count + 1) * dividerHeight +
               padding + Constants.guideRowHeight
    }
}

/// Preview provider for BiosesView
#if DEBUG
struct BiosesView_Previews: PreviewProvider {
    static var previews: some View {
        BiosesView(console: PVSystem(identifier: "test", name: "Test System", shortName: "TEST", manufacturer: "Test"))
            .previewLayout(.sizeThatFits)
    }
}
#endif
