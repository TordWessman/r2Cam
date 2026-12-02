//
//  ContentView.swift
//  r2CamExample
//
//  Created by Tord Wessman on 2024-05-02.
//

import SwiftUI
import r2Cam

struct ContentView: View {

    // For ESP-32 streaming. Set the address in Config/Local.xcconfig (see StreamConfig).
    @StateObject var videoViewModelJPEG = VideoViewModel(.jpeg(host: StreamConfig.esp32Host, port: StreamConfig.esp32Port))

    // For Raspberry Pi streaming. Set the address in Config/Local.xcconfig (see StreamConfig).
    @StateObject var videoViewModelH264 = VideoViewModel(.h264(host: StreamConfig.piHost, port: StreamConfig.piPort))

    var body: some View {
        VStack {
            Text("ESP-32 Camera")
                .bold()
            ZStack {
                VideoView(viewModel: videoViewModelJPEG)
                    .frame(width: 320, height: 240)
                Text(videoViewModelJPEG.errorMessage)
            }.padding()
            Button("Start ESP-32 Stream") {
                videoViewModelJPEG.start()
            }
            .padding(10)
            Text("Raspberry Pi Camera")
                .bold()
            ZStack {
                VideoView(viewModel: videoViewModelH264)
                    .frame(width: 320, height: 240)
                Text(videoViewModelH264.errorMessage)
            }.padding()
            Button("Start Raspberry Pi Stream") {
                videoViewModelH264.start()
            }
            Spacer()

        }
        .padding()
    }
}
