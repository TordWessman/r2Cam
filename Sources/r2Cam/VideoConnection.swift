//
//  VideoConnection.swift
//  
//
//  Created by Tord Wessman on 2024-05-02.
//

import Foundation
import CoreMedia
import AVFoundation

/** Connection state for monitoring and recovery. */
public enum VideoConnectionState: Equatable {
    /** Successfully connected and streaming. */
    case connected
    /** Disconnected after max reconnection attempts or manual stop. */
    case disconnected
    /** Attempting to reconnect after a failure. */
    case reconnecting(attempt: Int)
    /** A recoverable error occurred; reconnection will be attempted. */
    case warning(Error)

    public static func == (lhs: VideoConnectionState, rhs: VideoConnectionState) -> Bool {
        switch (lhs, rhs) {
        case (.connected, .connected), (.disconnected, .disconnected):
            return true
        case (.reconnecting(let a), .reconnecting(let b)):
            return a == b
        case (.warning, .warning):
            return true
        default:
            return false
        }
    }
}

/** Why playback is stalled. */
public enum StallReason: Equatable {
    /** No bytes are arriving from the network. */
    case network
    /** Bytes are arriving, but no frames are being produced (e.g. waiting for parameter sets or a keyframe). */
    case decoding
}

/** Playback continuity state, as observed by the stall watchdog. */
public enum StallState: Equatable {
    /** Frames are arriving in time. */
    case playing
    /** No frame has been produced within the expected interval. */
    case stalled(StallReason)
}

/** Initial buffering state: whether the connection is waiting for its first frame. */
public enum BufferingState: Equatable {
    /** Connected, but no frame has been displayed yet. */
    case buffering
    /** Not buffering: the first frame has been received, or the connection was stopped while buffering. */
    case idle
}

/** Errors reported by `VideoConnection` implementations. */
public enum VideoConnectionError: Error {
    /** No data has been received for `timeout` seconds; a reconnect will be attempted. */
    case noDataReceived(timeout: TimeInterval)
}

/** Configuration of the playback stall watchdog. */
public struct StallDetectionConfiguration {
    /** Set to `false` to disable stall detection entirely. */
    public var isEnabled: Bool
    /** Lower bound of the stall threshold, in seconds. */
    public var minimumStallThreshold: TimeInterval
    /** The stall threshold is `max(minimumStallThreshold, frameIntervalMultiplier × average frame interval)`. */
    public var frameIntervalMultiplier: Double
    /** If no bytes are received for this long, a reconnect is triggered. `nil` disables automatic reconnect on silence. */
    public var reconnectTimeout: TimeInterval?
    /** How often the watchdog checks the stream, in seconds. */
    public var checkInterval: TimeInterval

    public static let `default` = StallDetectionConfiguration()

    public init(isEnabled: Bool = true,
                minimumStallThreshold: TimeInterval = 0.25,
                frameIntervalMultiplier: Double = 3.0,
                reconnectTimeout: TimeInterval? = 30.0,
                checkInterval: TimeInterval = 0.1) {
        self.isEnabled = isEnabled
        self.minimumStallThreshold = minimumStallThreshold
        self.frameIntervalMultiplier = frameIntervalMultiplier
        self.reconnectTimeout = reconnectTimeout
        self.checkInterval = checkInterval
    }
}

/** Object capable of fetching raw image data, create sample buffers and enqueue to an `AVSampleBufferDisplayLayer`. */
public protocol VideoConnection: AnyObject {

    /** Instantiate the media server connection and start streaming. */
    func start() throws

    /** Cancels the media stream and the network connection. */
    func stop()

    /** Display layer receiving sample buffers. If one prefer to handle this manually, use  the delegate method `videoConnection(received sampleBuffer: CMSampleBuffer)` instead. */
    var displayLayer: AVSampleBufferDisplayLayer? { get set }

    /** `VideoConnectionDelegate` for receiving streaming updates. */
    var delegate: VideoConnectionDelegate? { get set }

    /** Size of the input media. Will be set once detected. */
    var mediaSize: CGSize? { get }
}

/** Callbacks for a `VideoConnection`. */
public protocol VideoConnectionDelegate: AnyObject {

    /** Optional method. Will be called if an error occurred during streaming. */
    func videoConnection(error: Error)

    /** Optional method. Will be called whenever a new frame is received.  */
    func videoConnection(received sampleBuffer: CMSampleBuffer)

    /** Optional method. Will be called whenever the media size has been detected. */
    func videoConnection(detected mediaSize: CGSize)

    /** Optional method. Will be called whenever the connection state changes (connected, warning, reconnecting, disconnected). */
    func videoConnection(stateChanged state: VideoConnectionState)

    /** Optional method. Will be called on the main queue whenever playback stalls or resumes. */
    func videoConnection(stallStateChanged state: StallState)

    /** Optional method. Called with `.buffering` when a connection is (re)established, and with `.idle` once the first frame arrives (or the connection stops before one does). */
    func videoConnection(isBuffering: BufferingState)
}

public extension VideoConnectionDelegate {

    func videoConnection(error: Error) {
        R2CamLogger.shared.log(text: "    ** VIDEO CONNECTION ERROR **\n\(error)")
    }

    func videoConnection(received sampleBuffer: CMSampleBuffer) { }

    func videoConnection(detected mediaSize: CGSize) { }

    func videoConnection(stateChanged state: VideoConnectionState) { R2CamLogger.shared.log(text: "Status changed to: \(state)") }

    func videoConnection(stallStateChanged state: StallState) { }

    func videoConnection(isBuffering: BufferingState) { R2CamLogger.shared.log(text: "Buffering state: \(isBuffering)") }
}
