import AppKit
import Combine
import CoreGraphics
import Foundation
import os.log

enum ShortcutTapDecision: Equatable, Sendable {
    case passThrough
    case consumeOnly
    case consumeAndTrigger
}

struct ShortcutMatcher: Sendable {
    var shortcut: TranscriptionShortcut
    private(set) var isFunctionKeyDown: Bool = false
    private(set) var functionKeyUsedWithOtherKey: Bool = false

    private static let relevantModifiersMask: CGEventFlags = [
        .maskCommand,
        .maskAlternate,
        .maskControl,
        .maskShift
    ]

    init(shortcut: TranscriptionShortcut) {
        self.shortcut = shortcut
    }

    mutating func reset() {
        isFunctionKeyDown = false
        functionKeyUsedWithOtherKey = false
    }

    mutating func handleEvent(
        type: CGEventType,
        keyCode: UInt16,
        flags: CGEventFlags,
        isAutoRepeat: Bool
    ) -> ShortcutTapDecision {
        switch shortcut.kind {
        case .functionKey:
            return handleFunctionKeyEvent(
                type: type,
                keyCode: keyCode,
                flags: flags,
                isAutoRepeat: isAutoRepeat
            )
        case .keyCombination:
            return handleKeyCombinationEvent(
                type: type,
                keyCode: keyCode,
                flags: flags,
                isAutoRepeat: isAutoRepeat
            )
        }
    }

    private mutating func handleFunctionKeyEvent(
        type: CGEventType,
        keyCode: UInt16,
        flags: CGEventFlags,
        isAutoRepeat: Bool
    ) -> ShortcutTapDecision {
        let isFnKeyCode = keyCode == TranscriptionShortcut.functionKeyCode
            || keyCode == TranscriptionShortcut.globeKeyCode
        let otherModifiersHeld = !flags.intersection(Self.relevantModifiersMask).isEmpty

        if type == .flagsChanged && isFnKeyCode {
            let fnFlagActive = flags.contains(.maskSecondaryFn)

            if fnFlagActive {
                if otherModifiersHeld {
                    reset()
                    return .passThrough
                }
                if !isFunctionKeyDown {
                    isFunctionKeyDown = true
                    functionKeyUsedWithOtherKey = false
                }
                return .consumeOnly
            } else {
                let wasDown = isFunctionKeyDown
                let usedWithOther = functionKeyUsedWithOtherKey
                reset()

                if wasDown && !usedWithOther && !otherModifiersHeld {
                    return .consumeAndTrigger
                }
                return wasDown ? .consumeOnly : .passThrough
            }
        }

        if (type == .keyDown || type == .keyUp) && isFnKeyCode {
            if isAutoRepeat {
                return .consumeOnly
            }
            if type == .keyDown && !otherModifiersHeld {
                isFunctionKeyDown = true
                functionKeyUsedWithOtherKey = false
                return .consumeOnly
            }
            if type == .keyUp {
                let wasDown = isFunctionKeyDown
                let usedWithOther = functionKeyUsedWithOtherKey
                reset()
                if wasDown && !usedWithOther && !otherModifiersHeld {
                    return .consumeAndTrigger
                }
                return wasDown ? .consumeOnly : .passThrough
            }
        }

        if type == .keyDown && isFunctionKeyDown {
            // Preserve Fn+Arrow, Fn+Delete, and Fn+F-key combos without triggering transcription
            functionKeyUsedWithOtherKey = true
        }

        return .passThrough
    }

    private mutating func handleKeyCombinationEvent(
        type: CGEventType,
        keyCode: UInt16,
        flags: CGEventFlags,
        isAutoRepeat: Bool
    ) -> ShortcutTapDecision {
        guard type == .keyDown, !isAutoRepeat else {
            return .passThrough
        }

        let currentModifiers = flags.intersection(Self.relevantModifiersMask).rawValue
        let expectedModifiers = CGEventFlags(rawValue: shortcut.modifiersRawValue)
            .intersection(Self.relevantModifiersMask)
            .rawValue

        if keyCode == shortcut.keyCode && currentModifiers == expectedModifiers {
            return .consumeAndTrigger
        }

        return .passThrough
    }
}

@MainActor
final class GlobalShortcutMonitor: ObservableObject {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "NewNet",
        category: "GlobalShortcutMonitor"
    )

    @Published var isEnabled: Bool = false {
        didSet {
            if isEnabled {
                start()
            } else {
                stop()
            }
        }
    }

    @Published var shortcut: TranscriptionShortcut = .functionKey {
        didSet {
            matcher.shortcut = shortcut
            matcher.reset()
        }
    }

    @Published private(set) var isRunning: Bool = false
    @Published private(set) var hasPermissionError: Bool = false

    var onTrigger: (() -> Void)?

    private var matcher: ShortcutMatcher
    private let tapController = CGEventTapController()
    private var cancellables: Set<AnyCancellable> = []

    init(shortcut: TranscriptionShortcut = .functionKey) {
        self.shortcut = shortcut
        self.matcher = ShortcutMatcher(shortcut: shortcut)

        PermissionsManager.shared.$isAccessibilityGranted
            .receive(on: DispatchQueue.main)
            .sink { [weak self] granted in
                guard let self else { return }
                if granted {
                    if self.hasPermissionError {
                        self.hasPermissionError = false
                    }
                    if self.isEnabled && !self.isRunning {
                        self.start()
                    }
                } else if self.isRunning {
                    self.stop()
                    if self.isEnabled {
                        self.hasPermissionError = true
                    }
                }
            }
            .store(in: &cancellables)
    }

    isolated deinit {
        tapController.stop()
    }

    func start() {
        guard !isRunning else { return }

        guard SystemPermissionsHelper.isAccessibilityGranted else {
            hasPermissionError = true
            Self.logger.warning("Accessibility permission missing for global speech shortcut")
            return
        }
        hasPermissionError = false
        matcher.reset()

        let eventMask = CGEventMask(
            (1 << CGEventType.flagsChanged.rawValue)
                | (1 << CGEventType.keyDown.rawValue)
                | (1 << CGEventType.keyUp.rawValue)
        )

        let started = tapController.start(
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask
        ) { [weak self] proxy, type, event in
            guard let self else { return Unmanaged.passUnretained(event) }
            return self.handleCGEvent(proxy: proxy, type: type, event: event)
        }

        guard started else {
            hasPermissionError = true
            Self.logger.error("Failed to create CGEvent tap for global speech shortcut")
            return
        }

        self.isRunning = true
        Self.logger.info("Global speech shortcut tap installed (\(self.shortcut.displayName))")
    }

    func stop() {
        guard isRunning else { return }

        tapController.stop()
        self.isRunning = false
        matcher.reset()
        Self.logger.info("Global speech shortcut tap removed")
    }

    private func handleCGEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        _ = proxy
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            matcher.reset()
            return Unmanaged.passUnretained(event)
        }

        guard type == .flagsChanged || type == .keyDown || type == .keyUp else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let decision = matcher.handleEvent(
            type: type,
            keyCode: keyCode,
            flags: event.flags,
            isAutoRepeat: isAutoRepeat
        )

        switch decision {
        case .passThrough:
            return Unmanaged.passUnretained(event)
        case .consumeOnly:
            return nil
        case .consumeAndTrigger:
            DispatchQueue.main.async { [weak self] in
                self?.onTrigger?()
            }
            return nil
        }
    }
}
