//
//  JPEGVideoConnection.swift
//  
//
//  Created by Tord Wessman on 2024-05-02.
//

import Foundation
import AVFoundation

@available(iOS 13.0, macOS 10.15, *)
public class JPEGVideoConnection: VideoConnection, NetworkClientDelegate, JPEGDecoderDelegate {

    private let parser: FrameParser
    private let decoder: FrameDecoder
    private let client: NetworkClient
    private let operationQueue = OperationQueue()

    private(set) public var mediaSize: CGSize?
    public weak var delegate: VideoConnectionDelegate?
    public weak var displayLayer: AVSampleBufferDisplayLayer?

    // Reconnection properties
    private let reconnectInterval: TimeInterval = 5.0
    private let maxReconnectAttempts: Int = 10
    private var reconnectAttempt: Int = 0
    private var reconnectTimer: Timer?
    private var isReconnecting: Bool = false

    private let stallMonitor: StallMonitor
    private var hasReceivedFirstFrame = false
    private var isBuffering = false
    private var connectionStartTime: Date?
    private let stallDetection: StallDetectionConfiguration

    public enum Error: Swift.Error {
        case displayLayerIDeallocated
    }

    public init(client: NetworkClient, stallDetection: StallDetectionConfiguration = .default) {
        self.client = client
        self.stallDetection = stallDetection
        self.stallMonitor = StallMonitor(configuration: stallDetection)
        self.parser = JPEGParser()
        let decoder = JPEGDecoder()
        self.decoder = decoder
        self.client.delegate = self
        decoder.delegate = self
        self.operationQueue.maxConcurrentOperationCount = 1
        configureStallMonitor()
    }

    //MARK: - JPEGDecoderDelegate

    func jpegDecoder(detected mediaSize: CGSize) {
        delegate?.videoConnection(detected: mediaSize)
        self.mediaSize = mediaSize
    }

    //MARK: - NetworkClientDelegate

    public func networkClient(received data: [UInt8]) {
        stallMonitor.markBytesReceived()
        operationQueue.addOperation { [weak self] in
            guard let self else { return }
            do {
                try self.parser.addBuffer(data)
                while let frame = try self.parser.parse() {
                    if let sampleBuffer = try self.decode(frame: frame) {
                        try self.equeueFrame(sampleBuffer: sampleBuffer)
                    }
                }
            } catch {
                delegate?.videoConnection(error: error)
            }
        }
    }

    public func networkClient(received error: Swift.Error) {
        delegate?.videoConnection(error: error)
        delegate?.videoConnection(stateChanged: .warning(error))
        scheduleReconnect()
    }

    //MARK: - Public Methods

    public func start() throws {
        reconnectAttempt = 0
        isReconnecting = false
        resetFirstFrameTracking()
        try client.start()
        stallMonitor.start()
        delegate?.videoConnection(stateChanged: .connected)
        beginBuffering()
    }

    public func stop() {
        stallMonitor.stop()
        cancelReconnect()
        client.stop()
        endBuffering()
        delegate?.videoConnection(stateChanged: .disconnected)
    }

    //MARK: - Private Methods

    private func equeueFrame(sampleBuffer: CMSampleBuffer) throws {
        stallMonitor.markFrameEmitted()
        logFirstFrameIfNeeded()
        if let displayLayer, displayLayer.isReadyForMoreMediaData {
            displayLayer.enqueue(sampleBuffer)
            displayLayer.setNeedsDisplay()
        }
        if let delegate {
            delegate.videoConnection(received: sampleBuffer)
        }
    }

    private func decode(frame: [UInt8]) throws -> CMSampleBuffer? {
        var buffer: CMSampleBuffer?
        try DispatchQueue.main.sync {
            buffer = try self.decoder.decode(frame: frame)
        }
        return buffer
    }

    //MARK: - Private Stall Detection

    private func configureStallMonitor() {
        stallMonitor.onStateChanged = { [weak self] state in
            self?.delegate?.videoConnection(stallStateChanged: state)
        }
        stallMonitor.onNoDataTimeout = { [weak self] in
            guard let self else { return }
            let error = VideoConnectionError.noDataReceived(timeout: self.stallDetection.reconnectTimeout ?? 0)
            self.delegate?.videoConnection(error: error)
            self.delegate?.videoConnection(stateChanged: .warning(error))
            self.scheduleReconnect()
        }
    }

    //MARK: - Private Reconnection Methods

    private func scheduleReconnect() {
        guard !isReconnecting else { return }

        if reconnectAttempt >= maxReconnectAttempts {
            stallMonitor.stop()
            endBuffering()
            delegate?.videoConnection(stateChanged: .disconnected)
            return
        }

        isReconnecting = true
        client.stop()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reconnectTimer = Timer.scheduledTimer(withTimeInterval: self.reconnectInterval, repeats: false) { [weak self] _ in
                self?.attemptReconnect()
            }
        }
    }

    private func attemptReconnect() {
        reconnectAttempt += 1
        delegate?.videoConnection(stateChanged: .reconnecting(attempt: reconnectAttempt))

        // Reset parser state for fresh stream
        parser.reset()
        displayLayer?.flush()
        stallMonitor.reset()
        resetFirstFrameTracking()

        do {
            try client.start()
            reconnectAttempt = 0
            isReconnecting = false
            delegate?.videoConnection(stateChanged: .connected)
            beginBuffering()
        } catch {
            isReconnecting = false
            delegate?.videoConnection(error: error)
            delegate?.videoConnection(stateChanged: .warning(error))
            scheduleReconnect()
        }
    }

    private func cancelReconnect() {
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        isReconnecting = false
        reconnectAttempt = 0
    }

    //MARK: - First Frame Tracking

    private func resetFirstFrameTracking() {
        hasReceivedFirstFrame = false
        connectionStartTime = Date()
    }

    private func logFirstFrameIfNeeded() {
        guard !hasReceivedFirstFrame else { return }
        hasReceivedFirstFrame = true
        if let connectionStartTime {
            let elapsed = Date().timeIntervalSince(connectionStartTime)
            R2CamLogger.shared.log(text: "First frame received, video display begins (\(String(format: "%.2f", elapsed))s after connect)")
        } else {
            R2CamLogger.shared.log(text: "First frame received, video display begins")
        }
        endBuffering()
    }

    //MARK: - Buffering

    private func beginBuffering() {
        guard !hasReceivedFirstFrame, !isBuffering else { return }
        isBuffering = true
        delegate?.videoConnection(isBuffering: .buffering)
    }

    private func endBuffering() {
        guard isBuffering else { return }
        isBuffering = false
        delegate?.videoConnection(isBuffering: .idle)
    }
}
