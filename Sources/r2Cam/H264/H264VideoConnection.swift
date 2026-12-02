//
//  H264VideoConnection.swift
//  
//
//  Created by Tord Wessman on 2024-05-03.
//

import Foundation
import AVFoundation

public class H264VideoConnection: VideoConnection, H264DecoderDelegate, NetworkClientDelegate {

    private let operationQueue = OperationQueue()
    private let parser: H264Parser
    private var decoder: H264Decodable
    private let client: NetworkClient

    private(set) public var mediaSize: CGSize?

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

    public weak var delegate: VideoConnectionDelegate?
    public weak var displayLayer: AVSampleBufferDisplayLayer? {
        didSet {
            decoder.displayLayer = displayLayer
        }
    }

    public init(client: NetworkClient, stallDetection: StallDetectionConfiguration = .default) {
        self.client = client
        self.stallDetection = stallDetection
        self.stallMonitor = StallMonitor(configuration: stallDetection)
        let decoder = H264Decoder()
        self.decoder = decoder
        self.parser = H264Parser(decoder: decoder)
        self.operationQueue.maxConcurrentOperationCount = 1
        client.delegate = self
        decoder.delegate = self
        configureStallMonitor()
    }

    //MARK: - H264DecoderDelegate

    func h264Decoder(emitted sampleBuffer: CMSampleBuffer) {
        stallMonitor.markFrameEmitted()
        logFirstFrameIfNeeded()
        delegate?.videoConnection(received: sampleBuffer)
    }

    func h264Decoder(detected mediaSize: CGSize) {
        self.mediaSize = mediaSize
        delegate?.videoConnection(detected: mediaSize)
    }

    //MARK: - NetworkClientDelegate

    public func networkClient(received data: [UInt8]) {
        stallMonitor.markBytesReceived()
        operationQueue.addOperation { [weak self] in
            guard let self else { return }

            do {
                try self.parser.parse(buffer: data)
            } catch {
                delegate?.videoConnection(error: error)
            }
        }
    }

    public func networkClient(received error: Error) {
        delegate?.videoConnection(error: error)
        delegate?.videoConnection(stateChanged: .warning(error))
        scheduleReconnect()
    }

    //MARK: - Public Methods

    public func start() throws {
        parser.running = true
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
        parser.running = false
        client.stop()
        endBuffering()
        delegate?.videoConnection(stateChanged: .disconnected)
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

        // Reset parser and decoder state for fresh stream
        parser.reset()
        decoder.reset()
        displayLayer?.flush()
        stallMonitor.reset()
        resetFirstFrameTracking()

        do {
            parser.running = true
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
