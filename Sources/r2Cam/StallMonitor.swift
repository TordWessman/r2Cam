//
//  StallMonitor.swift
//
//
//  Watchdog detecting playback stalls (frames not arriving in time) and
//  silent network connections (no bytes arriving at all).
//

import Foundation
import QuartzCore

final class StallMonitor {

    var onStateChanged: ((StallState) -> Void)?
    var onNoDataTimeout: (() -> Void)?

    private let configuration: StallDetectionConfiguration
    private let now: () -> TimeInterval
    private let callbackQueue: DispatchQueue?
    private let timerQueue = DispatchQueue(label: "r2cam.stallmonitor", qos: .userInitiated)
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?

    // Guarded by `lock`
    private var startTime: TimeInterval?
    private var lastBytes: TimeInterval?
    private var lastFrame: TimeInterval?
    private var averageFrameInterval: TimeInterval?
    private var state: StallState = .playing
    private var timeoutFired = false

    private let emaAlpha = 0.1

    /**
     - parameter now: Clock in seconds. Injectable for tests.
     - parameter callbackQueue: Queue for callbacks. `nil` calls them synchronously (tests).
     */
    init(configuration: StallDetectionConfiguration,
         now: @escaping () -> TimeInterval = CACurrentMediaTime,
         callbackQueue: DispatchQueue? = .main) {
        self.configuration = configuration
        self.now = now
        self.callbackQueue = callbackQueue
    }

    deinit {
        timer?.cancel()
    }

    var currentState: StallState {
        lock.lock(); defer { lock.unlock() }
        return state
    }

    // MARK: - Lifecycle

    /** Clears timing and starts the periodic check. */
    func start() {
        guard configuration.isEnabled else { return }
        reset()
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        let interval = max(configuration.checkInterval, 0.01)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.evaluate() }
        timer.resume()
        self.timer = timer
    }

    /** Stops the periodic check. */
    func stop() {
        timer?.cancel()
        timer = nil
        lock.lock()
        startTime = nil
        lock.unlock()
    }

    /** Clears timing (e.g. on reconnect) and re-arms the no-data timeout. Keeps the reported state. */
    func reset() {
        guard configuration.isEnabled else { return }
        lock.lock()
        startTime = now()
        lastBytes = nil
        lastFrame = nil
        averageFrameInterval = nil
        timeoutFired = false
        lock.unlock()
    }

    // MARK: - Marks

    func markBytesReceived() {
        guard configuration.isEnabled else { return }
        lock.lock()
        lastBytes = now()
        lock.unlock()
    }

    func markFrameEmitted() {
        guard configuration.isEnabled else { return }
        let t = now()
        var resumed = false
        lock.lock()
        if let lastFrame {
            let interval = t - lastFrame
            // Ignore gaps so a stall doesn't inflate the expected interval.
            if interval <= threshold() {
                if let average = averageFrameInterval {
                    averageFrameInterval = average + emaAlpha * (interval - average)
                } else {
                    averageFrameInterval = interval
                }
            }
        }
        lastFrame = t
        if state != .playing {
            state = .playing
            resumed = true
        }
        lock.unlock()

        if resumed {
            notifyStateChange()
        }
    }

    // MARK: - Evaluation

    /** Checks the stream for stalls. Called periodically by the timer; internal for tests. */
    func evaluate() {
        guard configuration.isEnabled else { return }
        let t = now()
        var newState: StallState?
        var fireTimeout = false

        lock.lock()
        guard let startTime else {
            lock.unlock()
            return
        }

        let limit = threshold()
        if let lastFrame, t - lastFrame > limit {
            let networkSilent = lastBytes.map { t - $0 > limit } ?? true
            let stalled = StallState.stalled(networkSilent ? .network : .decoding)
            if state != stalled {
                state = stalled
                newState = stalled
            }
        }

        if let timeout = configuration.reconnectTimeout, !timeoutFired {
            let lastActivity = max(lastBytes ?? startTime, startTime)
            if t - lastActivity > timeout {
                timeoutFired = true
                fireTimeout = true
            }
        }
        lock.unlock()

        if newState != nil {
            notifyStateChange()
        }
        if fireTimeout {
            dispatch { [weak self] in self?.onNoDataTimeout?() }
        }
    }

    // MARK: - Private

    /** Must be called with `lock` held. */
    private func threshold() -> TimeInterval {
        let adaptive = (averageFrameInterval ?? 0) * configuration.frameIntervalMultiplier
        return max(configuration.minimumStallThreshold, adaptive)
    }

    /** Accessed only from the callback context. */
    private var deliveredState: StallState = .playing

    /** Delivers the *current* state, so callbacks racing onto the callback queue can't arrive out of order. */
    private func notifyStateChange() {
        dispatch { [weak self] in
            guard let self else { return }
            let latest = self.currentState
            guard latest != self.deliveredState else { return }
            self.deliveredState = latest
            self.onStateChanged?(latest)
        }
    }

    private func dispatch(_ block: @escaping () -> Void) {
        if let callbackQueue {
            callbackQueue.async(execute: block)
        } else {
            block()
        }
    }
}
