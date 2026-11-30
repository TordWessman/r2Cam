//
//  UDPClient.swift
//
//
//  UDP implementation of NetworkClient for receiving video frames.
//  Expects packets with header: [frame_id(4)][total_size(4)][jpeg_data...]
//

import Foundation
import Network

@available(iOS 13.0, macOS 10.15, *)
class UDPClient: NetworkClient {

    private let networkQueue: DispatchQueue
    private var connection: NWConnection?
    private let host: NWEndpoint.Host
    private let port: NWEndpoint.Port

    weak var delegate: NetworkClientDelegate?

    private static let headerSize = 8 // 4 bytes frame_id + 4 bytes total_size

    private static func createParams() -> NWParameters {
        let params = NWParameters.udp
        if let isOption = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            isOption.version = .v4
        }
        params.preferNoProxies = true
        return params
    }

    init(host: String, port: UInt16, networkQueue: DispatchQueue? = nil) {
        self.host = NWEndpoint.Host(host)
        self.port = NWEndpoint.Port(integerLiteral: port)
        self.networkQueue = networkQueue ?? DispatchQueue(label: "udp_queue_\(host)", qos: .userInitiated)
    }

    private func createConnection() {
        self.connection = NWConnection(host: host, port: port, using: Self.createParams())

        connection?.stateUpdateHandler = { [weak self] newState in
            guard let self else { return }

            switch newState {
            case .ready:
                self.receiveData()
            case .failed(let error):
                self.delegate?.networkClient(received: error)
            case .waiting(let error):
                self.delegate?.networkClient(received: error)
            default:
                break
            }
        }
    }

    func start() {
        if connection?.state != .setup {
            stop()
        }
        createConnection()
        connection?.start(queue: networkQueue)
    }

    func stop() {
        connection?.cancel()
        connection = nil
    }

    private func receiveData() {
        connection?.receiveMessage { [weak self] (data, context, isComplete, error) in
            guard let self else { return }

            if let data = data, data.count > Self.headerSize {
                // Parse header (big-endian)
                let frameId = data.prefix(4).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
                let declaredSize = data.dropFirst(4).prefix(4).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }

                // Extract payload (skip 8-byte header)
                let payload = data.dropFirst(Self.headerSize)
                self.delegate?.networkClient(received: [UInt8](payload))
            } else if let error = error {
                self.delegate?.networkClient(received: error)
            }

            // Continue receiving
            if error == nil {
                self.receiveData()
            }
        }
    }
}
