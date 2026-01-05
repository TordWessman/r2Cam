# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Build Commands

This is an iOS-only library (uses UIKit). Build for iOS simulator:

```bash
# Build for iOS simulator
swift build --sdk /Applications/Xcode.app/Contents/Developer/Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk \
  -Xswiftc "-target" -Xswiftc "arm64-apple-ios13.0-simulator"

# Run tests (requires iOS simulator destination)
xcodebuild test -scheme r2Cam -destination 'platform=iOS Simulator,name=iPhone 15'
```

## Project Overview

r2Cam is a Swift Package for real-time video streaming from devices like Raspberry Pi and ESP32-CAM. It receives H.264 or JPEG video streams over TCP and displays them via `AVSampleBufferDisplayLayer`.

**Minimum Requirements:** iOS 13.0 / macOS 10.15, Swift 5.8

## Architecture

### Core Components

**VideoConnection Protocol** (`Sources/r2Cam/VideoConnection.swift`)
- Main public interface for video stream handling
- Provides `start()`/`stop()` lifecycle, `displayLayer` for rendering, and `delegate` for callbacks
- Two implementations: `H264VideoConnection` and `JPEGVideoConnection`

**VideoConnectionFactory** (`Sources/r2Cam/VideoConnectionFactory.swift`)
- Singleton factory for creating connections
- Usage: `VideoConnectionFactory.shared.create(.h264(host: "...", port: 4444))`

### Data Flow Pipeline

```
TCPClient → Parser → Decoder → AVSampleBufferDisplayLayer
```

**H.264 Pipeline:**
- `TCPClient` receives raw bytes
- `H264Parser` extracts NAL units from the byte stream
- `H264Decoder` creates `CMSampleBuffer` using VideoToolbox APIs (handles SPS/PPS parameter sets)
- Buffers enqueued to display layer

**JPEG Pipeline:**
- `TCPClient` receives raw bytes
- `JPEGParser` finds JPEG frames by SOI (0xFF 0xD8) and EOI (0xFF 0xD9) markers
- `JPEGDecoder` converts to `UIImage` → `CVPixelBuffer` → `CMSampleBuffer`
- Buffers enqueued to display layer

### Network Layer

- `NetworkClient` protocol abstracts transport
- `TCPClient` implements TCP using `NWConnection` (Network.framework)
- Currently only TCP is supported

### Key Protocols

- `VideoConnectionDelegate`: Receive frames, errors, and media size detection
- `NetworkClientDelegate`: Low-level data/error callbacks
- `H264Decodable`, `FrameParser`, `FrameDecoder`: Internal abstractions for codec components
