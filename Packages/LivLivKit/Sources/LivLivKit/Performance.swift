#if canImport(Metal) && canImport(SwiftUI)
import Foundation
import QuartzCore

/// How fast the stage draws, chosen in Settings. The motion keeps to the clock whatever the rate: a lower one shows the
/// same movement less often, for less work, battery and heat
public enum FrameRateMode: String, CaseIterable, Identifiable, Sendable {
    /// 60 a second, less when the device is in Low Power Mode, warm, or the frames take too long to make
    case auto
    /// 30 a second: about half the work
    case battery
    /// 60 a second
    case standard
    /// up to the display's own rate (120 on a ProMotion display), still less when the device is hot
    case smooth
    public var id: String { rawValue }
}

/// What the stage may spend on a frame now, from the device's state (thermal state, Low Power Mode), the user's choice and
/// how long the last frames took to make: the frame rate, the drawing's pixels per point, and whether the extra shading
/// passes (Tuning's effects) are drawn. It only ever asks for less than the user chose.
@MainActor
public final class PerformanceGovernor: ObservableObject {
    public var mode: FrameRateMode = .auto { didSet { if mode != oldValue { decide() } } }
    /// the frame rate the stage asks the display for now
    @Published public private(set) var frameRate = 60
    /// the most pixels per point the drawing may use now (the stage's own maxPixelRatio caps it too)
    @Published public private(set) var pixelRatioCap = 3.0
    /// the effects' extra passes are drawn (off when the device is hot)
    @Published public private(set) var effectsAllowed = true
    /// the measured frame rate and the CPU time a frame takes to put together and encode (ms), averaged
    @Published public private(set) var measuredFPS = 0.0
    @Published public private(set) var frameMilliseconds = 0.0
    /// why the rate is lower than asked, for Settings (nil: it is not)
    @Published public private(set) var reason: Reason?
    public enum Reason: String, Sendable { case lowPower, warm, hot, slow }

    private var thermal = ProcessInfo.processInfo.thermalState
    private var lowPower = false
    /// the frames' cost against their budget: a slow device steps down (auto) after 2 s over 85 %, back up after 6 s under 40 %
    private var slowStep = false, over = 0.0, under = 0.0
    private var cpuEMA = 0.0, fpsEMA = 0.0, published = 0.0
    private var observers: [NSObjectProtocol] = []
    /// the display's most frames a second
    public var displayMax = 60

    public init() {
        #if os(iOS) || os(visionOS)
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        #endif
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.thermal = ProcessInfo.processInfo.thermalState; self?.decide() }
        })
        #if os(iOS) || os(visionOS)
        observers.append(nc.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled; self?.decide() }
        })
        #endif
        decide()
    }

    /// one frame drawn: `dt` since the one before, `cpu` seconds spent making it on the CPU
    public func frame(dt: Double, cpu: Double) {
        guard dt > 0, dt < 0.5 else { return }
        cpuEMA += (cpu - cpuEMA) * 0.05
        fpsEMA += (1 / dt - fpsEMA) * 0.05
        published += dt
        if published > 0.5 { published = 0; measuredFPS = fpsEMA; frameMilliseconds = cpuEMA * 1000 }
        guard mode == .auto else { if slowStep { slowStep = false; decide() }; return }
        let budget = 1 / Double(max(1, frameRate))
        if cpu > 0.85 * budget { over += dt; under = 0 } else if cpu < 0.4 * budget { under += dt; over = 0 } else { over = 0; under = 0 }
        if !slowStep && over > 2 { slowStep = true; over = 0; decide() }
        else if slowStep && under > 6 { slowStep = false; under = 0; decide() }
    }

    private func decide() {
        var rate: Int, why: Reason?
        switch mode {
        case .battery: rate = 30
        case .standard, .auto: rate = 60
        case .smooth: rate = max(60, displayMax)
        }
        if mode == .auto && lowPower { rate = 30; why = .lowPower }
        if mode == .auto && slowStep && rate > 30 { rate = 30; why = .slow }
        var cap = 3.0, effects = true
        switch thermal {
        case .serious:
            if rate > 30 { rate = 30; why = .warm }
            cap = 1.5
        case .critical:
            rate = min(rate, 24); why = .hot
            cap = 1; effects = false
        case .fair:
            if rate > 60 { rate = 60; why = .warm }
        default: break
        }
        if lowPower { cap = min(cap, 2) }
        frameRate = min(rate, max(30, displayMax)); pixelRatioCap = cap; effectsAllowed = effects; reason = why
    }
}
#endif
