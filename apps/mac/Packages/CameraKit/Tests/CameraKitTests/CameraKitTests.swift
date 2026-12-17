import Foundation
import Testing
@testable import CameraKit

@Suite struct CameraAddressTests {
    @Test func takesWhatPeopleType() {
        let plain = CameraAddress(" 10.1.2.40 ")
        #expect(plain?.url == "rtsp://10.1.2.40:554/1")
        #expect(plain?.text == "10.1.2.40")
        #expect(CameraAddress("rtsp://10.1.2.41/2")?.url == "rtsp://10.1.2.41:554/2")
        #expect(CameraAddress("rtsp://10.1.2.41/2")?.text == "rtsp://10.1.2.41:554/2")
        #expect(CameraAddress("stage-camera.local")?.host == "stage-camera.local")
        #expect(CameraAddress("10.1.2.40:8554")?.port == 8554)
    }

    @Test func turnsDownMistypes() {
        for text in ["", "10.1.2", "10.1.2.400", "10.1.2.40 41", "http://10.1.2.40", "10.1.2.40:99999", "rtsp://me:secret@10.1.2.40/1"] {
            #expect(CameraAddress(text) == nil, "\(text)")
        }
    }
}

@Suite struct RTSPMessageTests {
    // As the church's camera 2 describes itself.
    static let sdp = """
        v=0
        o=CameraStreaming 3132335948 1236907222000 IN IP4 10.1.2.41
        s=10
        a=control:*
        m=video 0 RTP/AVP 96
        a=control:trackID=0
        a=rtpmap:96 H264/90000
        a=fmtp:96 packetization-mode=1;profile-level-id=640028;sprop-parameter-sets=Z2QAKKzSAeAIn5YQAAA+kAAOqcBA,aMqPLA==
        a=framesize:96 1920-1080
        m=audio 0 RTP/AVP 104
        a=control:trackID=1
        a=rtpmap:104 MPEG4-GENERIC/32000/2
        """

    @Test func findsThePicture() throws {
        let track = try #require(CameraVideoTrack(sdp: Self.sdp, base: "rtsp://10.1.2.41:554/1"))
        #expect(track.control == "rtsp://10.1.2.41:554/1/trackID=0")
        #expect(track.codec == "H264")
        #expect(track.parameterSets.map { $0[0] & 0x1F } == [7, 8])
    }

    @Test func readsTheSession() throws {
        let response = try #require(RTSPResponse(
            head: "RTSP/1.0 200 OK\r\nCSeq: 3\r\nSession: 8A2F;timeout=40\r\nTransport: RTP/AVP/TCP;unicast;interleaved=2-3",
            body: Data()))
        #expect(response.session?.id == "8A2F")
        #expect(response.session?.timeout == 40)
        #expect(response.videoChannel == 2)
        #expect(RTSPResponse(head: "HTTP/1.1 200 OK", body: Data()) == nil)
    }
}

@Suite struct H264AssemblerTests {
    private func packet(_ sequence: UInt16, _ stamp: UInt32, marker: Bool = false, _ payload: [UInt8]) -> Data {
        var bytes: [UInt8] = [0x80, (marker ? 0x80 : 0) | 96, UInt8(sequence >> 8), UInt8(sequence & 0xFF)]
        bytes += withUnsafeBytes(of: stamp.bigEndian, Array.init)
        return Data(bytes + [0, 0, 0, 1] + payload)
    }

    private let sets = [Data([0x67, 1]), Data([0x68, 2])]

    @Test func putsAPictureBackTogether() {
        var assembler = H264Assembler(parameterSets: sets)
        do { let got = assembler.take(packet(1, 90, [0x7C, 0x85, 1, 2])); #expect(got.isEmpty) }
        do { let got = assembler.take(packet(2, 90, [0x7C, 0x05, 3])); #expect(got.isEmpty) }
        let done = assembler.take(packet(3, 90, marker: true, [0x7C, 0x45, 4]))
        #expect(done == [H264Picture(units: [Data([0x65, 1, 2, 3, 4])], timestamp: 90, isKey: true)])
        do { let got = assembler.take(packet(4, 180, marker: true, [0x41, 9])); #expect(got.map(\.isKey) == [false]) }
    }

    @Test func readsSetsSentTogether() {
        var assembler = H264Assembler()
        do { let got = assembler.take(packet(1, 90, [0x78, 0, 2, 0x67, 5, 0, 2, 0x68, 6])); #expect(got.isEmpty) }
        #expect(assembler.sps == Data([0x67, 5]))
        #expect(assembler.pps == Data([0x68, 6]))
        do { let got = assembler.take(packet(2, 90, marker: true, [0x65, 7])); #expect(got.count == 1) }
    }

    @Test func waitsForAKeyPictureAtTheStartAndAfterALoss() {
        var assembler = H264Assembler(parameterSets: sets)
        do { let got = assembler.take(packet(1, 90, marker: true, [0x41, 1])); #expect(got.isEmpty) }
        do { let got = assembler.take(packet(2, 180, marker: true, [0x65, 1])); #expect(got.count == 1) }
        // 3 never came.
        do { let got = assembler.take(packet(4, 270, marker: true, [0x41, 1])); #expect(got.isEmpty) }
        do { let got = assembler.take(packet(5, 360, marker: true, [0x41, 1])); #expect(got.isEmpty) }
        do { let got = assembler.take(packet(6, 450, marker: true, [0x65, 1])); #expect(got.count == 1) }
    }

    @Test func aNewTimeEndsAPictureWithNoMarker() {
        var assembler = H264Assembler(parameterSets: sets)
        do { let got = assembler.take(packet(65535, 90, [0x65, 1])); #expect(got.isEmpty) }
        do { let got = assembler.take(packet(0, 180, [0x41, 1])); #expect(got.map(\.timestamp) == [90]) }
    }

    @Test func survivesNonsense() {
        var assembler = H264Assembler(parameterSets: sets)
        for count in 0..<40 { do { let got = assembler.take(Data(repeating: 0xFF, count: count)); #expect(got.isEmpty) } }
        do { let got = assembler.take(packet(1, 90, marker: true, [0x78, 0xFF, 0xFF, 1])); #expect(got.isEmpty) }
        do { let got = assembler.take(packet(2, 90, marker: true, [0x7C])); #expect(got.isEmpty) }
    }
}

@Suite struct CameraPresetTests {
    @Test func namesThePreset() {
        #expect(CameraPreset.recall(5) == Data([0x81, 0x01, 0x04, 0x3F, 0x02, 0x05, 0xFF]))
    }

    // Both as the church's camera 2 answered.
    @Test func readsWhereItIs() {
        let place = Data([0x90, 0x50, 0, 3, 1, 2, 0xF, 0xF, 9, 9, 0xFF])
        #expect(CameraPreset.numbers(in: place, count: 2) == [0x312, -103])
        #expect(CameraPreset.numbers(in: Data([0x90, 0x50, 1, 5, 0xA, 0xB, 0xFF]), count: 1) == [0x15AB])
        #expect(CameraPreset.numbers(in: Data([0x90, 0x41, 0xFF]), count: 2) == nil)
    }

    private func at(_ pan: Int, zoom: Int = 100) -> CameraPreset.Position { .init(pan: pan, tilt: 0, zoom: zoom) }

    @Test func aMoveIsOverWhenItRests() {
        var settling = CameraPreset.Settling(start: at(0))
        do { let got = settling.take(at(0), at: 0.1); #expect(!got) }
        do { let got = settling.take(at(40), at: 0.3); #expect(!got) }
        do { let got = settling.take(at(80), at: 0.9); #expect(!got) }
        do { let got = settling.take(at(80), at: 1.0); #expect(!got) }
        do { let got = settling.take(at(80), at: 1.2); #expect(got) }
    }

    @Test func zoomCountsAsMoving() {
        var settling = CameraPreset.Settling(start: at(0))
        do { let got = settling.take(at(0, zoom: 500), at: 0.5); #expect(!got) }
        do { let got = settling.take(at(0, zoom: 900), at: 0.8); #expect(!got) }
        do { let got = settling.take(at(0, zoom: 900), at: 1.1); #expect(got) }
    }

    @Test func oneAlreadyThereIsGivenAMomentToStart() {
        var settling = CameraPreset.Settling(start: at(7))
        do { let got = settling.take(at(7), at: 0.1); #expect(!got) }
        do { let got = settling.take(at(7), at: 0.4); #expect(!got) }
        do { let got = settling.take(at(7), at: 0.65); #expect(got) }
    }

    @Test func anUnreachableCameraIsGivenUpOn() async {
        // Port 9 on this Mac: nothing listens there.
        #expect(await CameraPreset.go(to: 1, host: "127.0.0.1", port: 9) == .unreachable)
    }
}

/// A camera that isn't there: takes a preset, swings for a while, and says
/// where it is when asked, as the real ones do.
private final class PretendCamera: @unchecked Sendable {
    let port: UInt16
    private let listener: Int32
    private let lock = NSLock()
    private var movedAt: Date?
    private var preset: Int?
    private let moveSeconds: Double

    init(moveSeconds: Double) {
        self.moveSeconds = moveSeconds
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = bind(listener, $0, size)
                _ = getsockname(listener, $0, &size)
            }
        }
        listen(listener, 1)
        self.listener = listener
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in serve() }
    }

    deinit { close(listener) }

    var sentTo: Int? { lock.withLock { preset } }

    private func serve() {
        let client = accept(listener, nil, nil)
        guard client >= 0 else { return }
        var message: [UInt8] = []
        var byte: UInt8 = 0
        while recv(client, &byte, 1, 0) == 1 {
            message.append(byte)
            guard byte == 0xFF else { continue }
            let answer = lock.withLock { self.answer(message) }
            message = []
            _ = send(client, answer, answer.count, 0)
        }
        close(client)
    }

    private func answer(_ message: [UInt8]) -> [UInt8] {
        if message.starts(with: [0x81, 0x01, 0x04, 0x3F, 0x02]) {
            preset = Int(message[5])
            movedAt = Date()
            return [0x90, 0x41, 0xFF, 0x90, 0x51, 0xFF]
        }
        let way = movedAt.map { min(Date().timeIntervalSince($0) / moveSeconds, 1) } ?? 0
        let place = Int(way * 1000)
        let digits = [place >> 12, place >> 8, place >> 4, place].map { UInt8($0 & 0xF) }
        if message == [0x81, 0x09, 0x06, 0x12, 0xFF] { return [0x90, 0x50] + digits + digits + [0xFF] }
        return [0x90, 0x50] + digits + [0xFF]
    }
}

@Suite struct PresetMoveTests {
    @Test func waitsForTheCameraToArrive() async {
        let camera = PretendCamera(moveSeconds: 1.2)
        let outcome = await CameraPreset.go(to: 5, host: "127.0.0.1", port: camera.port)
        #expect(camera.sentTo == 5)
        guard case .arrived(let seconds) = outcome else { Issue.record("\(outcome)"); return }
        #expect(seconds > 1.2 && seconds < 1.9)
    }

    @Test func neverWaitsPastTheLimit() async {
        let camera = PretendCamera(moveSeconds: 30)
        let began = Date()
        #expect(await CameraPreset.go(to: 2, host: "127.0.0.1", port: camera.port, limit: 1) == .stillMoving)
        #expect(Date().timeIntervalSince(began) < 1.6)
    }

    @Test func somethingElseGoingUpStopsTheWait() async {
        let camera = PretendCamera(moveSeconds: 30)
        let began = Date()
        let task = Task { await CameraPreset.go(to: 2, host: "127.0.0.1", port: camera.port) }
        try? await Task.sleep(for: .seconds(0.5))
        task.cancel()
        _ = await task.value
        #expect(Date().timeIntervalSince(began) < 1.2)
    }
}

@Suite struct FramePacerTests {
    /// Thirty pictures a second, the first of every second 45 ms late and
    /// the ones behind it bunched up, as the cameras send them.
    @Test func lateKeyFramesDontShow() {
        var pacer = FramePacer<Int>()
        var arrivals: [(at: Double, number: Int)] = []
        var last = 0.0
        for number in 0..<600 {
            let due = Double(number) / 30 + (number % 30 == 0 ? 0.045 : 0)
            last = max(due, last + 0.002)
            arrivals.append((last, number))
        }
        var shown: [(at: Double, number: Int)] = []
        var next = 0
        for tick in 0..<19_000 {
            let now = Double(tick) / 1000
            while next < arrivals.count, arrivals[next].at <= now {
                pacer.add(arrivals[next].number, stamp: UInt32(arrivals[next].number * 3000), at: arrivals[next].at)
                next += 1
            }
            let frame = pacer.frame(at: now)
            if let frame, shown.last?.number != frame { shown.append((now, frame)) }
        }
        let steady = shown.filter { $0.at > 2 }
        let gaps = zip(steady.dropFirst(), steady).map { $0.at - $1.at }
        #expect(gaps.max()! < 0.036)
        #expect(gaps.min()! > 0.031)
        #expect(zip(steady.dropFirst(), steady).allSatisfy { $0.number == $1.number + 1 })
        // Held only as long as the lateness.
        #expect(steady.allSatisfy { $0.at - Double($0.number) / 30 < 0.05 })
    }

    @Test func aCameraThatRestartsKeepsShowing() {
        var pacer = FramePacer<Int>()
        for number in 0..<60 { pacer.add(number, stamp: UInt32(900_000 + number * 3000), at: Double(number) / 30) }
        _ = pacer.frame(at: 2)
        pacer.add(100, stamp: 0, at: 3)
        let shown = pacer.frame(at: 3.11)
        #expect(shown == 100)
    }

    @Test func nobodyWatchingKeepsOnlyAFew() {
        var pacer = FramePacer<Int>()
        for number in 0..<500 { pacer.add(number, stamp: UInt32(number * 3000), at: Double(number) / 30) }
        let shown = pacer.frame(at: 500.0 / 30)
        #expect(shown == 499)
    }
}

/// The church's own cameras, on the booth's network: CAMERA_LIVE=10.1.2.40,10.1.2.41.
/// Only watches; nothing moves.
@Suite struct CameraLiveRun {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CAMERA_LIVE"] != nil))
    func everyCameraShowsItsPicture() async throws {
        let hosts = ProcessInfo.processInfo.environment["CAMERA_LIVE"]!.split(separator: ",").map(String.init)
        let sources = hosts.compactMap { CameraAddress($0) }.map { NetworkCameraSource(address: $0) }
        let start = Date()
        var first: [Int: Double] = [:]
        var gaps = [[Double]](repeating: [], count: sources.count)
        var last = [(count: Int, at: Date)?](repeating: nil, count: sources.count)
        var seen = [ObjectIdentifier?](repeating: nil, count: sources.count)
        while Date().timeIntervalSince(start) < 12 {
            for (index, source) in sources.enumerated() {
                let count = source.frameCount
                let shown = source.latestFrame().map { ObjectIdentifier($0) }
                if count > 0, first[index] == nil {
                    first[index] = Date().timeIntervalSince(start)
                }
                if shown != nil, shown != seen[index] {
                    seen[index] = shown
                    if let at = last[index]?.at, count > 1 { gaps[index].append(Date().timeIntervalSince(at) * 1000) }
                    last[index] = (count, Date())
                }
            }
            usleep(500)
        }
        for (index, source) in sources.enumerated() {
            let sorted = gaps[index].dropFirst(40).sorted()
            print("CAMERA \(hosts[index]): \(source.state) first picture \(first[index] ?? -1)s, \(source.frameCount) pictures, gap ms median \(sorted[sorted.count / 2]) p99 \(sorted[sorted.count * 99 / 100]) max \(sorted.last ?? 0)")
            #expect(source.state.isReceiving)
            #expect(source.latestFrame() != nil)
            source.stop()
        }
    }
}
