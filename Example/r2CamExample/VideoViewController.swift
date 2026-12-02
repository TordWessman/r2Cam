//
//  VideoViewController.swift
//  r2CamExample
//
//  Created by Tord Wessman on 2024-05-03.
//

import Foundation
import AVFoundation
import UIKit
import SwiftUI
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

        // The `VideConnection` will report state changes.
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

struct VideoView: UIViewControllerRepresentable {

    typealias UIViewControllerType = VideoViewController

    let viewModel: VideoViewModel

    func makeUIViewController(context: Context) -> VideoViewController {
        return VideoViewController(viewModel: viewModel)
    }

    func updateUIViewController(_ uiViewController: VideoViewController, context: Context) { }
}

/// Wraps an `AVSampleBufferDisplayLayer`
class VideoViewController: UIViewController {

    private let displayLayer = AVSampleBufferDisplayLayer()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let viewModel: VideoViewModel
    private var spinnerSubscription: AnyCancellable?
    
    init(viewModel: VideoViewModel) {
        viewModel.configure(displayLayer: displayLayer)
        self.viewModel = viewModel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        // Keep the video below every subview, regardless of insertion order.
        displayLayer.zPosition = -1
        view.layer.addSublayer(displayLayer)

        spinner.color = .white
        spinner.hidesWhenStopped = true
        spinner.layer.zPosition = 1
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])

        spinnerSubscription = viewModel.showsSpinnerPublisher
            .sink { [weak self] show in
                guard let self else { return }
                if show {
                    self.view.bringSubviewToFront(self.spinner)
                    self.spinner.startAnimating()
                } else {
                    self.spinner.stopAnimating()
                }
            }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        displayLayer.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        viewModel.stop()
    }
}
