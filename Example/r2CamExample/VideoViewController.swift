//
//  VideoViewController.swift
//  r2CamExample
//
//  Created by Tord Wessman on 2024-05-03.
//

import AVFoundation
import UIKit
import Combine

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
