import AppKit
import Combine
import CoreGraphics
import Foundation
import os.log

@MainActor
final class ScrollInverterService: ObservableObject {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "NewNet", category: "ScrollInverter")

    @Published var isEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "settings.scrollInversionEnabled")
            if isEnabled {
                start()
            } else {
                stop()
            }
        }
    }
    @Published var invertVertical: Bool = true {
        didSet {
            UserDefaults.standard.set(invertVertical, forKey: "settings.scrollInvertVertical")
        }
    }
    @Published var invertHorizontal: Bool = true {
        didSet {
            UserDefaults.standard.set(invertHorizontal, forKey: "settings.scrollInvertHorizontal")
        }
    }
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var hasPermissionError: Bool = false

    private let tapController = CGEventTapController()
    private var cancellables: Set<AnyCancellable> = []

    init() {
        let storedEnabled = UserDefaults.standard.bool(forKey: "settings.scrollInversionEnabled")
        self.invertVertical = UserDefaults.standard.object(forKey: "settings.scrollInvertVertical") as? Bool ?? true
        self.invertHorizontal = UserDefaults.standard.object(forKey: "settings.scrollInvertHorizontal") as? Bool ?? true
        if storedEnabled {
            self.isEnabled = true
            start()
        }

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

    func toggle() {
        isEnabled.toggle()
    }

    // MARK: - Lifecycle

    func start() {
        guard !isRunning else { return }

        guard SystemPermissionsHelper.isAccessibilityGranted else {
            hasPermissionError = true
            Self.logger.warning("Accessibility permission is missing for Scroll Inverter")
            return
        }
        hasPermissionError = false

        let eventMask = CGEventMask(1 << CGEventType.scrollWheel.rawValue)
        let started = tapController.start(
            place: .tailAppendEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask
        ) { [weak self] proxy, type, event in
            guard let self else { return Unmanaged.passUnretained(event) }
            return self.handleEvent(proxy: proxy, type: type, event: event)
        }

        guard started else {
            hasPermissionError = true
            Self.logger.error("Failed to create CGEvent tap for scroll wheel")
            return
        }

        isRunning = true
        Self.logger.info("Scroll Inverter event tap successfully installed")
    }

    func stop() {
        guard isRunning else { return }
        tapController.stop()
        isRunning = false
        Self.logger.info("Scroll Inverter event tap removed")
    }

    // MARK: - Event Tap Callback

    private func handleEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        _ = proxy
        guard type == .scrollWheel else {
            return Unmanaged.passUnretained(event)
        }

        let momentumPhase = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        let scrollPhase = event.getIntegerValueField(.scrollWheelEventScrollPhase)

        // Detect physical mouse wheels using momentumPhase == 0 && scrollPhase == 0 instead of rejecting continuous events
        guard momentumPhase == 0 && scrollPhase == 0 else {
            return Unmanaged.passUnretained(event)
        }

        if invertVertical {
            let delta1 = event.getDoubleValueField(.scrollWheelEventDeltaAxis1)
            let fixed1 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            let point1 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)

            if delta1 != 0 || fixed1 != 0 || point1 != 0 {
                event.setDoubleValueField(.scrollWheelEventDeltaAxis1, value: -delta1)
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -fixed1)
                if point1 != 0 {
                    event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -point1)
                }
            }
        }

        if invertHorizontal {
            let delta2 = event.getDoubleValueField(.scrollWheelEventDeltaAxis2)
            let fixed2 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
            let point2 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)

            if delta2 != 0 || fixed2 != 0 || point2 != 0 {
                event.setDoubleValueField(.scrollWheelEventDeltaAxis2, value: -delta2)
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: -fixed2)
                if point2 != 0 {
                    event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: -point2)
                }
            }
        }

        return Unmanaged.passUnretained(event)
    }
}
