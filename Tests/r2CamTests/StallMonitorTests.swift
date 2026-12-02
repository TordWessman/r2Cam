import XCTest
@testable import r2Cam

final class StallMonitorTests: XCTestCase {

    private var time: TimeInterval = 0
    private var states: [StallState] = []
    private var timeouts = 0

    override func setUp() {
        super.setUp()
        time = 0
        states = []
        timeouts = 0
    }

    private func makeMonitor(_ configuration: StallDetectionConfiguration = .default) -> StallMonitor {
        let monitor = StallMonitor(configuration: configuration, now: { [unowned self] in self.time }, callbackQueue: nil)
        monitor.onStateChanged = { [unowned self] in self.states.append($0) }
        monitor.onNoDataTimeout = { [unowned self] in self.timeouts += 1 }
        // Arm timing without starting the real timer; evaluate() is driven manually.
        monitor.reset()
        return monitor
    }

    /** Emits frames (with bytes) at a fixed interval. */
    private func play(_ monitor: StallMonitor, frames: Int, interval: TimeInterval) {
        for _ in 0..<frames {
            time += interval
            monitor.markBytesReceived()
            monitor.markFrameEmitted()
            monitor.evaluate()
        }
    }

    func testNoStallBeforeFirstFrame() {
        let monitor = makeMonitor(.init(reconnectTimeout: nil))
        time = 3
        monitor.markBytesReceived()
        monitor.evaluate()
        XCTAssertEqual(states, [])
    }

    func testNetworkStall() {
        let monitor = makeMonitor()
        play(monitor, frames: 10, interval: 0.033)
        time += 0.2
        monitor.evaluate()
        XCTAssertEqual(states, [])
        time += 0.1
        monitor.evaluate()
        XCTAssertEqual(states, [.stalled(.network)])
    }

    func testDecodingStall() {
        let monitor = makeMonitor()
        play(monitor, frames: 10, interval: 0.033)
        for _ in 0..<10 {
            time += 0.05
            monitor.markBytesReceived()
            monitor.evaluate()
        }
        XCTAssertEqual(states, [.stalled(.decoding)])
    }

    func testResumeAfterStallWithoutDuplicateCallbacks() {
        let monitor = makeMonitor()
        play(monitor, frames: 10, interval: 0.033)
        time += 1
        monitor.evaluate()
        monitor.evaluate()
        play(monitor, frames: 3, interval: 0.033)
        XCTAssertEqual(states, [.stalled(.network), .playing])
    }

    func testThresholdAdaptsToFrameRate() {
        let monitor = makeMonitor()
        play(monitor, frames: 30, interval: 0.1) // 10 fps → threshold ≈ 0.3 s
        time += 0.28
        monitor.evaluate()
        XCTAssertEqual(states, [])
        time += 0.07
        monitor.evaluate()
        XCTAssertEqual(states, [.stalled(.network)])
    }

    func testNoDataTimeoutFiresOnceAndRearmsAfterReset() {
        let monitor = makeMonitor(.init(reconnectTimeout: 5))
        play(monitor, frames: 5, interval: 0.033)
        time += 5.1
        monitor.evaluate()
        time += 5
        monitor.evaluate()
        XCTAssertEqual(timeouts, 1)

        monitor.reset()
        time += 5.1
        monitor.evaluate()
        XCTAssertEqual(timeouts, 2)
    }

    func testNoDataTimeoutWithoutAnyBytes() {
        let monitor = makeMonitor(.init(reconnectTimeout: 5))
        time += 5.1
        monitor.evaluate()
        XCTAssertEqual(timeouts, 1)
    }

    func testNilReconnectTimeoutNeverFires() {
        let monitor = makeMonitor(.init(reconnectTimeout: nil))
        play(monitor, frames: 5, interval: 0.033)
        time += 60
        monitor.evaluate()
        XCTAssertEqual(timeouts, 0)
        XCTAssertEqual(states, [.stalled(.network)])
    }

    func testDisabled() {
        let monitor = makeMonitor(.init(isEnabled: false))
        play(monitor, frames: 5, interval: 0.033)
        time += 60
        monitor.evaluate()
        XCTAssertEqual(states, [])
        XCTAssertEqual(timeouts, 0)
    }
}
