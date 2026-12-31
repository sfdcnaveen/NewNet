import AppKit

enum MenuBarSpeechState: Equatable {
    case inactive
    case loadingModel
    case recording(audioLevel: Float)
    case transcribing
    case failed
}

final class MenuBarSpeedIndicator: NSView {
    var snapshot: NetworkSpeedSnapshot = .zero {
        didSet {
            needsDisplay = true
        }
    }

    var quickText: String? {
        didSet {
            needsDisplay = true
        }
    }

    var isKeepAwakeActive: Bool = false {
        didSet {
            if oldValue != isKeepAwakeActive {
                needsDisplay = true
            }
        }
    }

    var speechState: MenuBarSpeechState = .inactive {
        didSet {
            if oldValue != speechState {
                needsDisplay = true
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Allow clicks to pass through to the status bar button.
        nil
    }

    override var isFlipped: Bool {
        true
    }

    var preferredWidth: CGFloat {
        ceil(contentWidth)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        if speechState != .inactive {
            drawSpeechState(in: bounds)
            return
        }

        if let quickText {
            drawQuickText(quickText, in: bounds)
            return
        }

        if snapshot.downloadBytesPerSecond <= 0, snapshot.uploadBytesPerSecond <= 0 {
            drawIdleState(in: bounds)
            return
        }

        drawActiveState(in: bounds)
    }

    private static let horizontalInset: CGFloat = 6
    private static let activeLineSpacing: CGFloat = -1
    private static let coffeeIconWidth: CGFloat = 14
    private static let coffeeIconHeight: CGFloat = 11
    private static let coffeeIconSpacing: CGFloat = 4
    private static let speechWaveformWidth: CGFloat = 18

    private static let idleFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    private static let activeFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
    private static let quickFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)

    private static let rightAlignedParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.alignment = .right
        style.lineBreakMode = .byClipping
        return style
    }()

    private static let idleAttributes: [NSAttributedString.Key: Any] = [
        .font: idleFont,
        .foregroundColor: NSColor.labelColor,
        .paragraphStyle: rightAlignedParagraphStyle
    ]
    private static let activeAttributes: [NSAttributedString.Key: Any] = [
        .font: activeFont,
        .foregroundColor: NSColor.labelColor,
        .paragraphStyle: rightAlignedParagraphStyle
    ]
    private static let quickAttributes: [NSAttributedString.Key: Any] = [
        .font: quickFont,
        .foregroundColor: NSColor.labelColor,
        .paragraphStyle: rightAlignedParagraphStyle
    ]

    private static let transcribingSymbolImage: NSImage? = configuredSymbol(
        named: "waveform",
        accessibilityDescription: "Transcribing",
        pointSize: 12,
        color: .labelColor
    )
    private static let failedSymbolImage: NSImage? = configuredSymbol(
        named: "exclamationmark.triangle",
        accessibilityDescription: "Speech transcription failed",
        pointSize: 12,
        color: .labelColor
    )
    private static let coffeeSymbolImage: NSImage? = configuredSymbol(
        named: "cup.and.saucer.fill",
        accessibilityDescription: "Keep Awake Active",
        pointSize: 10,
        color: .systemOrange
    )

    private static func configuredSymbol(
        named name: String,
        accessibilityDescription: String,
        pointSize: CGFloat,
        color: NSColor
    ) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: accessibilityDescription)?
            .withSymbolConfiguration(config)
    }

    private var extraCoffeeWidth: CGFloat {
        isKeepAwakeActive ? (Self.coffeeIconWidth + Self.coffeeIconSpacing) : 0
    }

    private var uploadText: String {
        "\(ByteCountFormatter.menuBarSpeedString(for: snapshot.uploadBytesPerSecond))↑"
    }

    private var downloadText: String {
        "\(ByteCountFormatter.menuBarSpeedString(for: snapshot.downloadBytesPerSecond))↓"
    }

    private var contentWidth: CGFloat {
        let baseWidth: CGFloat
        if speechState != .inactive {
            baseWidth = Self.speechWaveformWidth
        } else if let quickText {
            baseWidth = measuredWidth(for: quickText, font: Self.quickFont)
        } else if snapshot.downloadBytesPerSecond <= 0, snapshot.uploadBytesPerSecond <= 0 {
            baseWidth = measuredWidth(for: "0", font: Self.idleFont)
        } else {
            baseWidth = max(
                measuredWidth(for: uploadText, font: Self.activeFont),
                measuredWidth(for: downloadText, font: Self.activeFont)
            )
        }

        return baseWidth + (Self.horizontalInset * 2) + extraCoffeeWidth
    }

    private func drawSpeechState(in rect: NSRect) {
        let rightEdge = rect.maxX - Self.horizontalInset - extraCoffeeWidth
        let originX = rightEdge - Self.speechWaveformWidth

        switch speechState {
        case .inactive:
            break
        case .loadingModel:
            let dotCount = 3
            let dotSize: CGFloat = 3
            let dotSpacing: CGFloat = 3
            let totalWidth = CGFloat(dotCount) * dotSize + CGFloat(dotCount - 1) * dotSpacing
            let startX = rightEdge - totalWidth
            let y = floor((rect.height - dotSize) / 2)

            NSColor.labelColor.withAlphaComponent(0.75).setFill()
            for index in 0..<dotCount {
                let x = startX + CGFloat(index) * (dotSize + dotSpacing)
                let dotRect = NSRect(x: x, y: y, width: dotSize, height: dotSize)
                NSBezierPath(ovalIn: dotRect).fill()
            }
        case .recording(let level):
            let barCount = 5
            let barWidth: CGFloat = 2
            let barSpacing: CGFloat = 2
            let weights: [CGFloat] = [0.45, 0.80, 1.0, 0.75, 0.50]
            let clamped = min(max(CGFloat(level), 0), 1)
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

            NSColor.labelColor.setFill()
            for index in 0..<barCount {
                let barHeight: CGFloat
                if reduceMotion {
                    barHeight = 4 + (9 * weights[index])
                } else {
                    barHeight = max(4, min(14, 4 + (clamped * 10 * weights[index])))
                }
                let x = originX + CGFloat(index) * (barWidth + barSpacing)
                let y = floor((rect.height - barHeight) / 2)
                let barRect = NSRect(x: x, y: y, width: barWidth, height: barHeight)
                NSBezierPath(roundedRect: barRect, xRadius: 1, yRadius: 1).fill()
            }
        case .transcribing:
            drawCachedSymbol(Self.transcribingSymbolImage, rightEdge: rightEdge, in: rect)
        case .failed:
            drawCachedSymbol(Self.failedSymbolImage, rightEdge: rightEdge, in: rect)
        }

        drawCoffeeIcon(in: rect)
    }

    private func drawCachedSymbol(_ image: NSImage?, rightEdge: CGFloat, in rect: NSRect) {
        guard let image else { return }

        let symbolWidth = min(Self.speechWaveformWidth, image.size.width)
        let symbolHeight = min(14, image.size.height)
        let iconRect = NSRect(
            x: rightEdge - symbolWidth,
            y: floor((rect.height - symbolHeight) / 2),
            width: symbolWidth,
            height: symbolHeight
        )
        image.draw(
            in: iconRect,
            from: NSRect(origin: .zero, size: image.size),
            operation: .sourceOver,
            fraction: 1.0,
            respectFlipped: true,
            hints: nil
        )
    }

    private func drawQuickText(_ text: String, in rect: NSRect) {
        let attributed = NSAttributedString(string: text, attributes: Self.quickAttributes)
        let size = attributed.size()
        let drawRect = NSRect(
            x: rect.maxX - Self.horizontalInset - extraCoffeeWidth - size.width,
            y: floor((rect.height - size.height) / 2),
            width: size.width,
            height: size.height
        )
        attributed.draw(in: drawRect)
        drawCoffeeIcon(in: rect)
    }

    private func drawIdleState(in rect: NSRect) {
        let text = NSAttributedString(string: "0", attributes: Self.idleAttributes)
        let size = text.size()
        let drawRect = NSRect(
            x: rect.maxX - Self.horizontalInset - extraCoffeeWidth - size.width,
            y: floor((rect.height - size.height) / 2),
            width: size.width,
            height: size.height
        )

        text.draw(in: drawRect)
        drawCoffeeIcon(in: rect)
    }

    private func drawActiveState(in rect: NSRect) {
        let topText = NSAttributedString(string: uploadText, attributes: Self.activeAttributes)
        let bottomText = NSAttributedString(string: downloadText, attributes: Self.activeAttributes)

        let topSize = topText.size()
        let bottomSize = bottomText.size()
        let totalHeight = topSize.height + bottomSize.height + Self.activeLineSpacing
        let startY = floor((rect.height - totalHeight) / 2)

        let topRect = NSRect(
            x: rect.maxX - Self.horizontalInset - extraCoffeeWidth - topSize.width,
            y: startY,
            width: topSize.width,
            height: topSize.height
        )

        let bottomRect = NSRect(
            x: rect.maxX - Self.horizontalInset - extraCoffeeWidth - bottomSize.width,
            y: startY + topSize.height + Self.activeLineSpacing,
            width: bottomSize.width,
            height: bottomSize.height
        )

        topText.draw(in: topRect)
        bottomText.draw(in: bottomRect)
        drawCoffeeIcon(in: rect)
    }

    private func drawCoffeeIcon(in rect: NSRect) {
        guard isKeepAwakeActive, let image = Self.coffeeSymbolImage else { return }

        let iconRect = NSRect(
            x: rect.maxX - Self.horizontalInset - Self.coffeeIconWidth,
            y: floor((rect.height - Self.coffeeIconHeight) / 2),
            width: Self.coffeeIconWidth,
            height: Self.coffeeIconHeight
        )

        // respectFlipped: true ensures the image draws right-side-up in a flipped NSView
        image.draw(
            in: iconRect,
            from: NSRect(origin: .zero, size: image.size),
            operation: .sourceOver,
            fraction: 1.0,
            respectFlipped: true,
            hints: nil
        )
    }

    private func measuredWidth(for text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}
