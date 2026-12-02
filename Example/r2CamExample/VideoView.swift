//
//  VideoView.swift
//  r2CamExample
//
//  Created by Tord Wessman on 2026-01-05.
//

import SwiftUI

/// SwiftUI wrapper for `VideoViewController`.
struct VideoView: UIViewControllerRepresentable {

    typealias UIViewControllerType = VideoViewController

    let viewModel: VideoViewModel

    func makeUIViewController(context: Context) -> VideoViewController {
        return VideoViewController(viewModel: viewModel)
    }

    func updateUIViewController(_ uiViewController: VideoViewController, context: Context) { }
}
