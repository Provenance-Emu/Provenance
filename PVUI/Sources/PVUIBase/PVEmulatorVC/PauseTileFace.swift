import SkinKitWidgets
import SwiftUI

/// Geometry shared with controller navigation so every visible column is reachable.
enum PauseTileLayout {
    static let spacing: CGFloat = 6
    static let contentInset: CGFloat = 12
    static let minimumWidth: CGFloat = 74

    static func columns(panelWidth: CGFloat, accessibility: Bool = false) -> Int {
        let minimum = accessibility ? minimumWidth * 1.8 : minimumWidth
        let available = max(0, panelWidth - contentInset * 2)
        return max(1, min(8, Int((available + spacing) / (minimum + spacing))))
    }

    /// The fewest columns that lay every section out in as few rows as `maxColumns` would.
    ///
    /// A section of four cells needs four columns however many fit, and nine cells on an
    /// eight-column panel take two rows either way, so five columns hold them. The grid
    /// is as wide as its widest section needs and no wider.
    static func balancedColumns(tileCounts: [Int], maxColumns: Int) -> Int {
        let limit = max(1, maxColumns)
        let needed = tileCounts.filter { $0 > 0 }.map { count -> Int in
            let rows = (count + limit - 1) / limit
            return (count + rows - 1) / rows
        }
        return min(limit, needed.max() ?? limit)
    }

    /// How tall a page's grid is, worked out from its groups rather than measured, so every
    /// page can be given the tallest page's height without a layout pass feeding back.
    /// A titled group has a title line and a gap above its cells; groups are split by a
    /// one-point divider with `sectionSpacing` on each side.
    static func gridHeight(groups: [(titled: Bool, count: Int)], columns: Int, tileHeight: CGFloat,
                           spacing: CGFloat, titleHeight: CGFloat, titleGap: CGFloat,
                           sectionSpacing: CGFloat) -> CGFloat {
        let drawn = groups.filter { $0.count >= 1 }
        guard !drawn.isEmpty else { return 0 }
        let cols = max(1, columns)
        let cells = drawn.reduce(CGFloat(0)) { total, group in
            let rows = CGFloat((group.count + cols - 1) / cols)
            let title = group.titled ? titleHeight + titleGap : 0
            return total + title + rows * tileHeight + (rows - 1) * spacing
        }
        return cells + CGFloat(drawn.count - 1) * (sectionSpacing * 2 + 1)
    }

    /// A column count and the panel width that holds it.
    struct Fit: Equatable {
        let columns: Int
        let width: CGFloat
    }

    /// Shrinks a panel to the columns its sections need, keeping each cell the width it
    /// has on the full panel. `tileCounts` is empty when the panel shows something other
    /// than the grid (search results), which keeps the full width.
    static func fit(fullWidth: CGFloat, maxColumns: Int, tileCounts: [Int],
                    inset: CGFloat, spacing: CGFloat, minimumWidth: CGFloat) -> Fit {
        let limit = max(1, maxColumns)
        let columns = balancedColumns(tileCounts: tileCounts, maxColumns: limit)
        guard columns < limit else { return Fit(columns: limit, width: fullWidth) }
        let cell = (fullWidth - inset * 2 - spacing * CGFloat(limit - 1)) / CGFloat(limit)
        let width = cell * CGFloat(columns) + spacing * CGFloat(columns - 1) + inset * 2
        return Fit(columns: columns, width: min(fullWidth, max(width, minimumWidth)))
    }
}

/// Tile face: a light glyph over its label, on a tinted translucent cell with a hairline rim.
struct PauseTileFace: View {
    let label: String
    let icon: String
    let badge: String?
    let accent: Color
    let isFocused: Bool
    var usesWidgets = false
    var iconTheme: WidgetTheme?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ScaledMetric(relativeTo: .caption) private var labelSize = PauseTileMetrics.labelSize

    private var height: CGFloat {
        Self.height(accessibility: dynamicTypeSize.isAccessibilitySize,
                    regular: horizontalSizeClass == .regular, labelSize: labelSize)
    }

    /// A cell's height. The pause menu also sizes its pages from this, so the two never differ.
    static func height(accessibility: Bool, regular: Bool, labelSize: CGFloat) -> CGFloat {
        #if os(tvOS)
        return PauseTileMetrics.tileHeight
        #else
        if accessibility {
            return max(PauseTileMetrics.accessibilityTileHeight, labelSize * 3.6 + 33)
        }
        return regular ? PauseTileMetrics.regularTileHeight : PauseTileMetrics.tileHeight
        #endif
    }

    private var iconSize: CGFloat {
        #if os(tvOS)
        return PauseTileMetrics.iconSize
        #else
        return horizontalSizeClass == .regular ? PauseTileMetrics.regularIconSize : PauseTileMetrics.iconSize
        #endif
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: RetroPauseChrome.menuCellCornerRadius())
    }

    private var content: some View {
        VStack(spacing: PauseTileMetrics.iconLabelGap) {
            Image(systemName: icon)
                .font(.system(size: iconSize, weight: .regular))
                .consoleIcon(icon, theme: iconTheme, diameter: iconSize + PauseTileMetrics.iconSlotPadding)
                .foregroundStyle(accent)
                .shadow(color: usesWidgets ? .clear : accent.opacity(isFocused ? 0.6 : 0.3), radius: isFocused ? 5 : 2)
                .frame(height: iconSize + PauseTileMetrics.iconSlotPadding)
                .accessibilityHidden(true)
            Group {
                if usesWidgets {
                    Text(label)
                } else {
                    Text(label).foregroundStyle(.primary)
                }
            }
                .font(.system(size: labelSize, weight: .medium))
                .multilineTextAlignment(.center)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 2)
                .minimumScaleFactor(PauseTileMetrics.labelMinimumScale)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 4)
        .padding(.top, 8)
        .padding(.bottom, 5)
        .frame(maxWidth: .infinity)
        .frame(height: height)
    }

    @ViewBuilder private var face: some View {
        if usesWidgets {
            content
        } else {
            content
                .background {
                    shape.fill(accent.opacity(isFocused ? RetroPauseChrome.menuCellFillOpacityFocused
                                                         : RetroPauseChrome.menuCellFillOpacityUnfocused))
                }
                .overlay {
                    shape.strokeBorder(
                        accent.opacity(isFocused ? RetroPauseChrome.menuCellStrokeOpacityFocused
                                                 : RetroPauseChrome.menuCellStrokeOpacityUnfocused),
                        lineWidth: isFocused ? RetroPauseChrome.menuCellStrokeWidthFocused
                                             : RetroPauseChrome.menuCellStrokeWidthUnfocused)
                }
        }
    }

    var body: some View {
        face
            .overlay(alignment: .topTrailing) {
                if let badge {
                    let value = Text(badge)
                        .font(.system(size: PauseTileMetrics.badgeSize, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                    Group {
                        if usesWidgets {
                            value.skinKitSurface(.badge)
                        } else {
                            value.foregroundStyle(.black).background(accent, in: Capsule())
                        }
                    }
                    .padding(.leading, PauseTileMetrics.badgeLeadingInset)
                    .offset(y: -4)
                }
            }
            .contentShape(shape)
            .accessibilityElement(children: .combine)
    }
}

#if DEBUG
#Preview("Pause tiles · native labels") {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 10) {
        PauseTileFace(label: "Browse Saves", icon: "square.grid.2x2", badge: nil, accent: .retroPurple, isFocused: true)
        PauseTileFace(label: "Internal Resolution", icon: "display", badge: "1920×1080 (4×)", accent: .retroBlue, isFocused: false)
        PauseTileFace(label: "Bilinear Texture Filtering", icon: "line.3.horizontal.decrease", badge: "Off", accent: .retroCyan, isFocused: false)
        PauseTileFace(label: "Quit (No Save)", icon: "rectangle.portrait.and.arrow.right", badge: nil, accent: .retroPink, isFocused: false)
    }
    .padding(16)
    .frame(width: 370)
    .background(Color.retroBlack)
}
#endif
