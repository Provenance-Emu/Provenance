//
//  RetroWaveColors.swift
//  PVUI
//
//  Created by Joseph Mattiello on 3/31/25.
//

import SwiftUI
import UIKit
import PVThemes

// MARK: - Retrowave Design System

/// Coordinated accents shared by SwiftUI and UIKit. Dynamic resolution uses the
/// theme manager's synchronized palette snapshot, including off-main UIKit reads.
public enum RetroThemeColors {
    public enum Role: Sendable {
        case primary, secondary, tertiary, background, surface
        /// Body text on `background` and `surface`; `secondaryText` is its dimmed form.
        case text, secondaryText
    }

    public static func color(_ role: Role) -> UIColor {
        UIColor { traits in
            resolvedColor(role, palette: ThemeManager.shared.paletteForColorResolution, traits: traits)
        }
    }

    /// How much `secondaryText` keeps of `text`.
    static let secondaryTextAlpha: CGFloat = 0.6

    static func resolvedColor(_ role: Role, palette: any UXThemePalette, traits: UITraitCollection) -> UIColor {
        let tint = palette.defaultTintColor.resolvedColor(with: traits)
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        tint.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
        switch role {
        case .text, .secondaryText:
            let text = (palette.settingsCellText ?? palette.gameLibraryText).resolvedColor(with: traits)
            return role == .text ? text : text.withAlphaComponent(secondaryTextAlpha)
        case .primary:
            if palette is RetroWaveThemePalette { return UIColor(red: 0.40, green: 0.80, blue: 0.90, alpha: 1) }
            return tint
        case .secondary, .tertiary:
            if palette is RetroWaveThemePalette {
                return role == .secondary
                    ? UIColor(red: 0.69, green: 0.55, blue: 0.91, alpha: 1)
                    : palette.defaultTintColor
            }
            // Keep gradients and highlights in the theme's accent family.
            let secondary = role == .secondary
            return UIColor(hue: hue,
                           saturation: saturation * (palette.dark ? (secondary ? 0.72 : 0.86) : 1),
                           brightness: palette.dark
                               ? brightness + (1 - brightness) * (secondary ? 0.35 : 0.65)
                               : brightness * (secondary ? 0.88 : 0.76),
                           alpha: 1)
        case .background, .surface:
            let base = (role == .background ? palette.gameLibraryBackground
                        : palette.gameLibraryCellBackground ?? palette.gameLibraryHeaderBackground).resolvedColor(with: traits)
            var red: CGFloat = 0
            var green: CGFloat = 0
            var blue: CGFloat = 0
            base.getRed(&red, green: &green, blue: &blue, alpha: nil)
            let amount: CGFloat = palette.dark ? (role == .background ? 0.055 : 0.10) : 0.025
            var tintRed: CGFloat = 0
            var tintGreen: CGFloat = 0
            var tintBlue: CGFloat = 0
            tint.getRed(&tintRed, green: &tintGreen, blue: &tintBlue, alpha: nil)
            return UIColor(red: red * (1 - amount) + tintRed * amount,
                           green: green * (1 - amount) + tintGreen * amount,
                           blue: blue * (1 - amount) + tintBlue * amount, alpha: 1)
        }
    }
}

// Retrowave color palette
public extension Color {
    /// Legacy names map to distinct semantic roles in the active theme.
    static var retroPink: Color { Color(RetroThemeColors.color(.tertiary)) }
    static var retroPurple: Color { Color(RetroThemeColors.color(.secondary)) }
    static var retroBlue: Color { Color(RetroThemeColors.color(.primary)) }
    static var retroDarkBlue: Color { Color(RetroThemeColors.color(.surface)) }
    static let retroGreen = Color(red: 0.27, green: 0.90, blue: 0.81)
    static let retroYellow = Color(red: 0.91, green: 0.80, blue: 0.45)
    static let retroOrange = Color(red: 0.98, green: 0.5, blue: 0.2)
    static var retroBlack: Color { Color(RetroThemeColors.color(.background)) }
    /// Text that reads on `retroBlack` in every theme, light ones included.
    static var retroText: Color { Color(RetroThemeColors.color(.text)) }
    /// Secondary detail text: `retroText` at `RetroThemeColors.secondaryTextAlpha`.
    static var retroSecondaryText: Color { Color(RetroThemeColors.color(.secondaryText)) }
    static let retroCyan = Color(red: 0.19, green: 0.86, blue: 0.85)
    static let retroBlackClear = Color.black.opacity(0.001)

    // Gradient helpers
    public static let retroSunset = LinearGradient(
        gradient: Gradient(colors: [.retroYellow, .retroPink, .retroPurple]),
        startPoint: .top,
        endPoint: .bottom
    )
    
    public static let retroGrid = LinearGradient(
        gradient: Gradient(colors: [.retroBlue.opacity(0.7), .retroPurple.opacity(0.7)]),
        startPoint: .top,
        endPoint: .bottom
    )
    
    public static let retroNeon = LinearGradient(
        gradient: Gradient(colors: [.retroPink, .retroPurple]),
        startPoint: .leading,
        endPoint: .trailing
    )
    
    public static let retroCyber = LinearGradient(
        gradient: Gradient(colors: [.retroBlue, .retroPurple]),
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    
    // Gradient helpers
    public static let retroGradient = LinearGradient(
        gradient: Gradient(colors: [.retroPurple, .retroPink]),
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    
    public static let retroSunsetGradient = LinearGradient(
        gradient: Gradient(colors: [.retroYellow, .retroPink, .retroPurple]),
        startPoint: .top,
        endPoint: .bottom
    )
}
