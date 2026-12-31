import SwiftUI

// MARK: - Design Tokens

enum DesignTokens {
    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let small: CGFloat = 8
        static let medium: CGFloat = 12
        static let large: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
    }
    
    enum Radius {
        static let chip: CGFloat = 6
        static let small: CGFloat = 8
        static let medium: CGFloat = 12
        static let large: CGFloat = 16
        static let panel: CGFloat = 22
    }
    
    enum Animation {
        /// Used for subtle hover and press states
        static let hover = SwiftUI.Animation.spring(response: 0.22, dampingFraction: 0.75, blendDuration: 0.1)
        
        /// Used for layout changes, insertion, and state transitions
        static let transition = SwiftUI.Animation.spring(response: 0.32, dampingFraction: 0.82, blendDuration: 0.15)
        
        /// Used for fluid tab morphing and matched geometry transitions
        static let tabMorph = SwiftUI.Animation.spring(response: 0.35, dampingFraction: 0.8, blendDuration: 0.2)
        
        /// Used for progress bar movement
        static let progress = SwiftUI.Animation.interactiveSpring(response: 0.28, dampingFraction: 0.82)
    }

    enum Colors {
        /// High-legibility accent blue for icons, glyphs, and text over translucent Liquid Glass.
        static func adaptiveAccent(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? Color(red: 0.44, green: 0.76, blue: 1.0)
                : Color.accentColor
        }
    }
}

private enum GlassStroke {
    static func width(for contrast: ColorSchemeContrast) -> CGFloat {
        contrast == .increased ? 1.25 : 0.75
    }

    static func opaqueBorderColor(
        tint: Color?,
        isActive: Bool,
        contrast: ColorSchemeContrast,
        activeOpacity: (increased: Double, normal: Double) = (0.90, 0.60),
        tintOpacity: (increased: Double, normal: Double) = (0.85, 0.50),
        neutralIncreasedOpacity: Double = 0.35
    ) -> Color {
        let isIncreased = contrast == .increased
        if let tint {
            return tint.opacity(isIncreased ? tintOpacity.increased : tintOpacity.normal)
        } else if isActive {
            return Color.accentColor.opacity(isIncreased ? activeOpacity.increased : activeOpacity.normal)
        } else {
            return isIncreased ? Color.primary.opacity(neutralIncreasedOpacity) : Color(nsColor: .separatorColor)
        }
    }
}

// MARK: - Liquid Glass Panel Modifier

struct LiquidGlassPanelModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DesignTokens.Radius.panel, style: .continuous)
        let isIncreasedContrast = contrast == .increased
        
        if reduceTransparency {
            content
                .background {
                    shape.fill(Color(nsColor: .windowBackgroundColor))
                }
                .overlay {
                    shape.strokeBorder(
                        Color(nsColor: .separatorColor).opacity(isIncreasedContrast ? 0.95 : 0.65),
                        lineWidth: isIncreasedContrast ? 1.5 : 1.0
                    )
                }
        } else {
            content
                .glassEffect(.regular, in: shape)
                .overlay {
                    if isIncreasedContrast {
                        shape.strokeBorder(Color.primary.opacity(0.35), lineWidth: 1.25)
                    } else {
                        shape.strokeBorder(specularGradient, lineWidth: 1)
                    }
                }
                .shadow(
                    color: colorScheme == .dark ? Color.black.opacity(0.35) : Color.black.opacity(0.12),
                    radius: 20,
                    x: 0,
                    y: 8
                )
        }
    }

    private var specularGradient: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: colorScheme == .dark ? Color.white.opacity(0.60) : Color.white.opacity(0.90), location: 0.0),
                .init(color: colorScheme == .dark ? Color.cyan.opacity(0.25) : Color.cyan.opacity(0.40), location: 0.25),
                .init(color: colorScheme == .dark ? Color.white.opacity(0.12) : Color.white.opacity(0.35), location: 0.60),
                .init(color: colorScheme == .dark ? Color.purple.opacity(0.15) : Color.purple.opacity(0.25), location: 0.85),
                .init(color: colorScheme == .dark ? Color.white.opacity(0.30) : Color.white.opacity(0.55), location: 1.0)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

// MARK: - Liquid Glass Card Modifier

struct LiquidGlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = DesignTokens.Radius.medium
    var isHovered: Bool = false
    var isActive: Bool = false
    var tint: Color? = nil
    
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let strokeWidth = GlassStroke.width(for: contrast)
        
        if reduceTransparency {
            content
                .background {
                    ZStack {
                        shape.fill(Color(nsColor: .controlBackgroundColor))
                        if let tint {
                            shape.fill(tint.opacity(isActive ? 0.24 : 0.12))
                        } else if isActive {
                            shape.fill(Color.accentColor.opacity(0.20))
                        } else if isHovered {
                            shape.fill(Color.primary.opacity(0.06))
                        }
                    }
                }
                .overlay {
                    shape.strokeBorder(opaqueBorderColor, lineWidth: strokeWidth)
                }
        } else if let tint = tint {
            content
                .glassEffect(.regular.tint(tint.opacity(isActive ? 0.35 : 0.18)), in: shape)
                .overlay {
                    shape.strokeBorder(strokeGradient, lineWidth: strokeWidth)
                }
        } else if isActive {
            content
                .glassEffect(.regular.tint(Color.accentColor.opacity(0.25)), in: shape)
                .overlay {
                    shape.strokeBorder(strokeGradient, lineWidth: strokeWidth)
                }
        } else {
            content
                .glassEffect(.clear, in: shape)
                .overlay {
                    shape.strokeBorder(strokeGradient, lineWidth: strokeWidth)
                }
        }
    }

    private var opaqueBorderColor: Color {
        GlassStroke.opaqueBorderColor(tint: tint, isActive: isActive, contrast: contrast)
    }

    private var strokeGradient: LinearGradient {
        if let tint = tint {
            return LinearGradient(
                colors: [tint.opacity(0.7), tint.opacity(0.25)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else if isActive {
            return LinearGradient(
                colors: [Color.accentColor.opacity(0.75), Color.accentColor.opacity(0.30)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else if isHovered {
            return LinearGradient(
                colors: [
                    colorScheme == .dark ? Color.white.opacity(0.35) : Color.white.opacity(0.75),
                    colorScheme == .dark ? Color.white.opacity(0.10) : Color.white.opacity(0.25)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else {
            return LinearGradient(
                colors: [
                    colorScheme == .dark ? Color.white.opacity(0.20) : Color.white.opacity(0.50),
                    colorScheme == .dark ? Color.white.opacity(0.04) : Color.white.opacity(0.15)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }
}

// MARK: - Liquid Glass Control Modifier

struct LiquidGlassControlModifier: ViewModifier {
    var cornerRadius: CGFloat = DesignTokens.Radius.small
    var isHovered: Bool = false
    var isActive: Bool = false
    
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let strokeWidth = GlassStroke.width(for: contrast)
        
        if reduceTransparency {
            content
                .background {
                    ZStack {
                        shape.fill(Color(nsColor: .controlBackgroundColor))
                        if isActive {
                            shape.fill(Color.accentColor.opacity(0.22))
                        } else if isHovered {
                            shape.fill(Color.primary.opacity(0.06))
                        }
                    }
                }
                .overlay {
                    shape.strokeBorder(
                        GlassStroke.opaqueBorderColor(
                            tint: nil,
                            isActive: isActive,
                            contrast: contrast,
                            activeOpacity: (0.90, 0.65)
                        ),
                        lineWidth: strokeWidth
                    )
                }
        } else if isActive {
            content
                .glassEffect(.regular.interactive().tint(Color.accentColor.opacity(0.30)), in: shape)
                .overlay {
                    shape.strokeBorder(Color.accentColor.opacity(contrast == .increased ? 0.85 : 0.60), lineWidth: strokeWidth)
                }
        } else {
            content
                .glassEffect(.clear.interactive(), in: shape)
                .overlay {
                    shape.strokeBorder(strokeColor, lineWidth: strokeWidth)
                }
        }
    }
    
    private var strokeColor: Color {
        if isActive {
            return Color.accentColor.opacity(contrast == .increased ? 0.85 : 0.55)
        } else if isHovered {
            return contrast == .increased ? Color.primary.opacity(0.45) : (colorScheme == .dark ? Color.white.opacity(0.30) : Color.white.opacity(0.60))
        }
        return contrast == .increased ? Color.primary.opacity(0.28) : (colorScheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.35))
    }
}

// MARK: - Liquid Glass Pill Modifier

struct LiquidGlassPillModifier: ViewModifier {
    var tint: Color? = nil
    var isActive: Bool = false
    
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = Capsule(style: .continuous)
        let strokeWidth = GlassStroke.width(for: contrast)
        
        if reduceTransparency {
            content
                .background {
                    ZStack {
                        shape.fill(Color(nsColor: .controlBackgroundColor))
                        if let tint {
                            shape.fill(tint.opacity(isActive ? 0.28 : 0.14))
                        } else if isActive {
                            shape.fill(Color.accentColor.opacity(0.24))
                        }
                    }
                }
                .overlay {
                    shape.strokeBorder(opaquePillBorderColor, lineWidth: strokeWidth)
                }
        } else if let tint = tint {
            content
                .glassEffect(.regular.tint(tint.opacity(isActive ? 0.35 : 0.15)), in: shape)
                .overlay {
                    shape.strokeBorder(tint.opacity(contrast == .increased ? 0.80 : 0.50), lineWidth: strokeWidth)
                }
        } else if isActive {
            content
                .glassEffect(.regular.tint(Color.accentColor.opacity(0.28)), in: shape)
                .overlay {
                    shape.strokeBorder(Color.accentColor.opacity(contrast == .increased ? 0.85 : 0.60), lineWidth: strokeWidth)
                }
        } else {
            content
                .glassEffect(.clear, in: shape)
                .overlay {
                    shape.strokeBorder(
                        contrast == .increased
                            ? Color.primary.opacity(0.32)
                            : Color.white.opacity(colorScheme == .dark ? 0.15 : 0.40),
                        lineWidth: strokeWidth
                    )
                }
        }
    }

    private var opaquePillBorderColor: Color {
        GlassStroke.opaqueBorderColor(
            tint: tint,
            isActive: isActive,
            contrast: contrast,
            activeOpacity: (0.90, 0.65),
            tintOpacity: (0.85, 0.55)
        )
    }
}

// MARK: - Liquid Glass Button Style

struct LiquidGlassButtonStyle: ButtonStyle {
    var tint: Color? = nil
    var isProminent: Bool = false
    var cornerRadius: CGFloat = DesignTokens.Radius.small
    var isCircular: Bool = false
    var horizontalPadding: CGFloat = 10
    var verticalPadding: CGFloat = 6
    
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let resolvedForeground = isProminent
            ? Color.white
            : (tint == .accentColor ? DesignTokens.Colors.adaptiveAccent(for: colorScheme) : (tint ?? Color.primary))
        let strokeWidth = GlassStroke.width(for: contrast)

        Group {
            if isCircular {
                let shape = Circle()
                styledButtonContent(
                    configuration.label.foregroundStyle(resolvedForeground),
                    shape: shape,
                    isPressed: configuration.isPressed,
                    strokeWidth: strokeWidth
                )
            } else {
                let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                styledButtonContent(
                    configuration.label
                        .foregroundStyle(resolvedForeground)
                        .padding(.horizontal, horizontalPadding)
                        .padding(.vertical, verticalPadding),
                    shape: shape,
                    isPressed: configuration.isPressed,
                    strokeWidth: strokeWidth
                )
            }
        }
        .opacity(isEnabled ? 1.0 : 0.45)
        .scaleEffect(!reduceMotion && configuration.isPressed ? 0.94 : 1.0)
        .animation(reduceMotion ? nil : DesignTokens.Animation.hover, value: configuration.isPressed)
    }

    @ViewBuilder
    private func styledButtonContent<S: InsettableShape, Content: View>(
        _ content: Content,
        shape: S,
        isPressed: Bool,
        strokeWidth: CGFloat
    ) -> some View {
        if reduceTransparency {
            content
                .background {
                    ZStack {
                        shape.fill(isProminent ? (tint ?? Color.accentColor) : Color(nsColor: .controlBackgroundColor))
                        if isPressed {
                            shape.fill(Color.primary.opacity(0.12))
                        }
                    }
                }
                .overlay {
                    shape.strokeBorder(opaqueButtonBorderColor, lineWidth: strokeWidth)
                }
        } else {
            content
                .glassEffect(
                    isProminent
                        ? .regular.interactive().tint(tint ?? Color.accentColor)
                        : .clear.interactive(),
                    in: shape
                )
                .overlay {
                    if contrast == .increased {
                        shape.strokeBorder(opaqueButtonBorderColor, lineWidth: strokeWidth)
                    } else {
                        shape.strokeBorder(strokeGradient(isPressed: isPressed), lineWidth: strokeWidth)
                    }
                }
        }
    }

    private var opaqueButtonBorderColor: Color {
        if isProminent {
            return Color.white.opacity(contrast == .increased ? 0.75 : 0.40)
        } else if let tint {
            return tint.opacity(contrast == .increased ? 0.85 : 0.50)
        } else {
            return contrast == .increased ? Color.primary.opacity(0.38) : Color(nsColor: .separatorColor)
        }
    }

    private func strokeGradient(isPressed: Bool) -> LinearGradient {
        if isProminent {
            return LinearGradient(
                colors: [Color.white.opacity(0.6), Color.white.opacity(0.15)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        return LinearGradient(
            colors: [
                colorScheme == .dark ? Color.white.opacity(isPressed ? 0.40 : 0.25) : Color.white.opacity(0.60),
                colorScheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.20)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

// MARK: - Media Control Glyph Button Style

struct MediaControlGlyphButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        GlyphButtonBody(configuration: configuration)
    }

    private struct GlyphButtonBody: View {
        let configuration: Configuration
        @State private var isHovering = false
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let baseColor: Color = colorScheme == .dark ? .white : .primary
            let fillOpacity: Double = configuration.isPressed ? 0.22 : (isHovering ? 0.14 : 0.0)
            let borderOpacity: Double = isHovering ? (colorScheme == .dark ? 0.35 : 0.22) : 0.0

            configuration.label
                .background(
                    Circle()
                        .fill(baseColor.opacity(fillOpacity))
                )
                .overlay(
                    Circle()
                        .strokeBorder(baseColor.opacity(borderOpacity), lineWidth: 0.75)
                )
                .scaleEffect(!reduceMotion && configuration.isPressed ? 0.90 : 1.0)
                .onHover { isHovering = $0 }
                .animation(reduceMotion ? nil : DesignTokens.Animation.hover, value: isHovering)
                .animation(reduceMotion ? nil : DesignTokens.Animation.hover, value: configuration.isPressed)
        }
    }
}

// MARK: - Reusable Shared UI Components

/// Circular symbol badge used across cards, utility tiles, and empty/status rows.
struct CircularSymbolBadge: View {
    let systemName: String
    var tint: Color = .accentColor
    var size: CGFloat = 34
    var iconFont: Font = .system(size: 14, weight: .semibold)
    var backgroundOpacity: Double = 0.15

    var body: some View {
        ZStack {
            Circle()
                .fill(tint.opacity(backgroundOpacity))
                .frame(width: size, height: size)

            Image(systemName: systemName)
                .font(iconFont)
                .foregroundStyle(tint)
        }
    }
}

/// Inline validation or error banner with optional recovery action.
struct ValidationErrorBanner: View {
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: DesignTokens.Spacing.small) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.red)
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
            Spacer(minLength: 0)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderless)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.medium)
        .padding(.vertical, DesignTokens.Spacing.small)
        .liquidGlassCard(cornerRadius: DesignTokens.Radius.small, tint: .red)
    }
}

// MARK: - Scale Button Style

struct ScaleButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.92 : 1.0)
            .animation(reduceMotion ? nil : DesignTokens.Animation.hover, value: configuration.isPressed)
    }
}

// MARK: - View Extensions

extension View {
    func liquidGlassPanel() -> some View {
        modifier(LiquidGlassPanelModifier())
    }
    
    func liquidGlassCard(
        cornerRadius: CGFloat = DesignTokens.Radius.medium,
        isHovered: Bool = false,
        isActive: Bool = false,
        tint: Color? = nil
    ) -> some View {
        modifier(LiquidGlassCardModifier(cornerRadius: cornerRadius, isHovered: isHovered, isActive: isActive, tint: tint))
    }
    
    func liquidGlassControl(cornerRadius: CGFloat = DesignTokens.Radius.small, isHovered: Bool = false, isActive: Bool = false) -> some View {
        modifier(LiquidGlassControlModifier(cornerRadius: cornerRadius, isHovered: isHovered, isActive: isActive))
    }
    
    func liquidGlassPill(tint: Color? = nil, isActive: Bool = false) -> some View {
        modifier(LiquidGlassPillModifier(tint: tint, isActive: isActive))
    }
}

