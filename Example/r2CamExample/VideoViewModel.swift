//
//  VideoViewModel.swift
//  r2CamExample
//
//  Created by Tord Wessman on 2026-01-05.
//

import Foundation
import AVFoundation
import Combine
import r2Cam

@MainActor
class VideoViewModel: ObservableObject, VideoConnectionDelegate {

    private var videoConnection: VideoConnection

    @Published private(set) var errorMessage = ""
    @Published private(set) var isLoading = false
    @Published private(set) var isBuffering = false

    /** Emits `true` while connecting or waiting for the first frame. */
    var showsSpinnerPublisher: AnyPublisher<Bool, Never> {
        $isLoading.combineLatest($isBuffering)
            .map { $0 || $1 }
            // Smooths the brief gap between "connecting" ending and "buffering" starting.
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    init(_ type: VideoConnectionFactory.StreamType) {
        triggerNetworkAuthorizationDialog()

        // Create a `VideoConnection` implementation given `type`.
        self.videoConnection = VideoConnectionFactory.shared.create(type)

        // The `VideoConnection` will report state changes.
        self.videoConnection.delegate = self
    }

    func configure(displayLayer: AVSampleBufferDisplayLayer) {

        // In order for the videoConnection to handle the rendering, we set the `displayLayer` property.
        videoConnection.displayLayer = displayLayer
    }

    func start() {
        isLoading = true
        errorMessage = ""
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try self.videoConnection.start()
            } catch {
                self.errorMessage = "Unable to connect: \(error)"
            }
            self.isLoading = false
        }
    }

    func stop() {
        videoConnection.stop()
    }

    // Delegate methods must be `nonisolated`: in a `@MainActor` class, an isolated method does not
    // satisfy the protocol requirement, and the library's default implementation is called instead.
    // Callbacks arrive on background threads, so hop to the main actor before touching state.

    nonisolated func videoConnection(detected mediaSize: CGSize) {
        print("new media size: \(mediaSize)")
    }

    nonisolated func videoConnection(isBuffering state: BufferingState) {
        print("[Example] buffering: \(state)")
        Task { @MainActor [weak self] in
            self?.isBuffering = (state == .buffering)
        }
    }

    nonisolated func videoConnection(error: Error) {
        Task { @MainActor [weak self] in
            self?.errorMessage = "\(error)"
        }
    }
}
