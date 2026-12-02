//
//  StreamConfig.swift
//  r2CamExample
//

import Foundation

/// Camera addresses, read from Info.plist.
///
/// The values come from `Config/Example.xcconfig`. To use your own cameras without committing
/// their addresses, copy `Config/Local.xcconfig.template` to `Config/Local.xcconfig` (git-ignored)
/// and override the values there.
enum StreamConfig {

    /// ESP32-CAM, JPEG over TCP.
    static let esp32Host = string("R2CamESP32Host")
    static let esp32Port = port("R2CamESP32Port")

    /// Raspberry Pi, H.264 over TCP.
    static let piHost = string("R2CamPiHost")
    static let piPort = port("R2CamPiPort")

    private static func string(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
    }

    private static func port(_ key: String) -> UInt16 {
        UInt16(string(key)) ?? 0
    }
}
