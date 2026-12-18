import Foundation
import Network

/// Run a TCP desktop on loopback. Unlike USB there are no PeerTalk envelopes,
/// and records can arrive split across reads or together in the same read.
enum WiFiChecks {
    static func run() {
        precondition(IVCamTransport.isValidPCAddress("192.168.10.2"))
        for invalid in ["", "192.168.1.1:5895", "224.0.0.1", "127.0.0.1", "0.0.0.0", "10.0.0.999"] {
            precondition(!IVCamTransport.isValidPCAddress(invalid))
        }
        let queue = DispatchQueue(label: "wifi.check.desktop")
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let server = try! NWListener(using: parameters)
        let ready = Observations<Bool>()
        let connections = Observations<NWConnection>()
        server.stateUpdateHandler = { state in
            if case .ready = state { ready.append(true) }
        }
        server.newConnectionHandler = { socket in
            socket.start(queue: queue)
            connections.append(socket)
        }
        server.start(queue: queue)
        defer { server.cancel() }
        ready.wait { $0 }
        let port = server.port!.rawValue
        let transport = IVCamTransport()
        let statuses = Observations<String>()
        let controls = Observations<BridgeRequest>()
        transport.onStatus = { statuses.append($0) }
        transport.onBridgeControl = { controls.append($0) }
        let state = Data("wifi-state".utf8)
        transport.connect(host: "127.0.0.1", mode: .wifi, port: port, width: 1280, height: 720,
                          fps: 30, bitrate: 3_000_000, name: "Camera Bridge", bridgeState: state)
        let hello = WireFormatChecks.hex("88000000100000002000000000000000")
        var greeting = WireFormatChecks.hex("8800000010000000")
        greeting.append(UInt8(truncatingIfNeeded: port))
        greeting.append(UInt8(truncatingIfNeeded: port >> 8))
        greeting.append(Data(repeating: 0, count: 66))
        greeting.append(contentsOf: "CBPC".utf8)
        let request = WireFormatChecks.hex("8800000011000000120000000000000000000000")

        // A server lacking the receiver greeting must not start the camera stream.
        let other = connections.wait { _ in true }
        expect(hello, from: other)
        send(request, to: other)
        statuses.wait { $0.contains("Neuer WLAN-Versuch") }
        other.cancel()

        for index in 1...2 {
            let socket = connections.wait(after: index) { _ in true }
            expect(hello, from: socket)
            send(greeting.prefix(7), to: socket)
            send(greeting.dropFirst(7) + request, to: socket)
            let info = WireFormatChecks.hex("880000001300000000050000d00200001e0000000000000001000000")
                + Data(repeating: 0, count: 20)
            let settings = IVCamTransport.handshake(width: 1280, height: 720, fps: 30,
                                                   bitrate: 3_000_000, name: "Camera Bridge")
            let manifest = IVCamTransport.packet(type: 0x10, timestamp: 0x10003, payload: state)
            expect(info + settings + manifest, from: socket)
            let zoom = IVCamTransport.packet(type: 0x88, timestamp: 0x30,
                payload: Data(#"{"id":"wifi-zoom","action":"zoom","zoom":2.5}"#.utf8))
            send(zoom.prefix(10), to: socket)
            send(zoom.dropFirst(10), to: socket)
            controls.wait(after: index - 1) { $0.id == "wifi-zoom" && $0.zoom == 2.5 }
            let sps = WireFormatChecks.hex("6764001f"), pps = WireFormatChecks.hex("68ee3c80")
            let nals = [WireFormatChecks.hex("65030405")]
            transport.send(sps: sps, pps: pps, nals: nals, keyframe: true, seconds: 1, cameraStatus: [])
            let config = IVCamTransport.configuration(sps: sps, pps: pps)
            let video = IVCamTransport.videoPayload(nals: nals, keyframe: true)
            expect(IVCamTransport.packet(type: 9, timestamp: 0, payload: config)
                + IVCamTransport.packet(type: 9, timestamp: 0, payload: video), from: socket)
            let before = statuses.count
            socket.cancel()
            statuses.wait(after: before) { $0.contains("Neuer WLAN-Versuch") }
        }
        transport.disconnect()
        connections.expectQuiet(after: 3, seconds: 1.2)
        print("Wi-Fi handshake, control, video, reconnect and cancellation checks passed.")
    }

    private static func expect(_ expected: Data, from socket: NWConnection) {
        let received = Observations<Data>()
        socket.receive(minimumIncompleteLength: expected.count, maximumLength: expected.count) { data, _, _, error in
            precondition(error == nil)
            received.append(data ?? Data())
        }
        let actual = received.wait { _ in true }
        precondition(actual == expected, "Unexpected Wi-Fi bytes: \(actual as NSData)")
    }

    private static func send(_ bytes: Data, to socket: NWConnection) {
        let sent = Observations<Bool>()
        socket.send(content: bytes, completion: .contentProcessed { error in sent.append(error == nil) })
        precondition(sent.wait { _ in true })
    }
}
