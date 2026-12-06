import XCTest
import AppKit
@testable import RemoteCore

final class ProtocolTests: XCTestCase {
    func testMessageChannelSplitsAndCombinesFrames() {
        let channel = MessageChannel()
        var messages: [Message] = []
        channel.onMessage = { messages.append($0) }

        let frame = MessageChannel.frame(.ping, Data([0x01, 0x02, 0x03]))
        channel.append(frame.prefix(3))
        XCTAssertTrue(messages.isEmpty, "partial frame must not produce a message")
        channel.append(frame.suffix(from: 3))
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].type, .ping)
        XCTAssertEqual(messages[0].payload, Data([0x01, 0x02, 0x03]))

        channel.append(frame + frame)
        XCTAssertEqual(messages.count, 3)
        XCTAssertEqual(messages[2].type, .ping)
    }

    func testMessageChannelRejectsOversizedFrame() {
        let channel = MessageChannel()
        var error: ProtocolError?
        channel.onProtocolError = { error = $0 }
        // length = 0x7FFFFFFF, type = 0x10, no payload
        channel.append(Data([0x7F, 0xFF, 0xFF, 0xFF, 0x10]))
        XCTAssertNotNil(error, "oversized frame must trigger a protocol error")
    }

    func testMessageChannelRecoversAfterOversizedFrame() {
        let channel = MessageChannel()
        var messages: [Message] = []
        channel.onMessage = { messages.append($0) }
        channel.append(Data([0x7F, 0xFF, 0xFF, 0xFF, 0x10]))
        channel.append(MessageChannel.frame(.ping, Data([0xAA])))
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].type, .ping)
        XCTAssertEqual(messages[0].payload, Data([0xAA]))
    }

    func testHMACKnownVector() {
        // RFC 4231 test case 2: key "Jefe", data "what do ya want for nothing?"
        let mac = Auth.hmac(password: "Jefe", salt: Data("what do ya want for nothing?".utf8))
        XCTAssertEqual(mac.hexString, "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
        XCTAssertTrue(Auth.constantTimeEqual(mac, mac))
        XCTAssertFalse(Auth.constantTimeEqual(mac, Data(repeating: 0, count: 32)))
    }

    func testHostProofBindsPasswordSaltAndToken() {
        let salt = Data((0..<32).map(UInt8.init))
        let token: UInt64 = 0x1122_3344_5566_7788
        let proof = Auth.hostProof(password: "correct horse", salt: salt, tokens: [token, 7, 8, 9])
        XCTAssertEqual(proof.count, 32)
        XCTAssertTrue(Auth.constantTimeEqual(
            proof,
            Auth.hostProof(password: "correct horse", salt: salt, tokens: [token, 7, 8, 9])
        ))
        XCTAssertFalse(Auth.constantTimeEqual(
            proof,
            Auth.hostProof(password: "wrong horse", salt: salt, tokens: [token, 7, 8, 9])
        ))
        XCTAssertFalse(Auth.constantTimeEqual(
            proof,
            Auth.hostProof(password: "correct horse", salt: salt, tokens: [token, 7, 8, 10])
        ))
        XCTAssertFalse(Auth.constantTimeEqual(
            proof,
            Auth.hostProof(password: "correct horse", salt: Data(repeating: 1, count: 32), tokens: [token, 7, 8, 9])
        ))
    }

    func testPairingCodeIsHighEntropyAndGrouped() {
        let alphabet = Set("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var seen = Set<String>()
        for _ in 0..<32 {
            let code = Auth.randomPassword()
            XCTAssertEqual(code.count, 29)
            let groups = code.split(separator: "-")
            XCTAssertEqual(groups.map(\.count), [5, 5, 5, 5, 5])
            XCTAssertTrue(code.replacingOccurrences(of: "-", with: "").allSatisfy { alphabet.contains($0) })
            XCTAssertFalse(code.allSatisfy(\.isNumber), "new pairing codes must not be 6-digit numeric codes")
            seen.insert(code)
        }
        XCTAssertEqual(seen.count, 32, "pairing codes must not repeat")
    }

    func testVideoPacketHeaderRoundTrip() {
        let header = VideoPacketHeader(
            keyframe: true,
            frameID: 0x1234_5678,
            ptsMicros: 9_876_543_210,
            chunkIndex: 7,
            chunkCount: 42,
            token: 0x1122_3344_5566_7788
        )
        let payload = Data([0xAA, 0xBB, 0xCC])
        let decoded = VideoPacketHeader.decode(header.encode() + payload)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.0.keyframe, true)
        XCTAssertEqual(decoded?.0.frameID, 0x1234_5678)
        XCTAssertEqual(decoded?.0.ptsMicros, 9_876_543_210)
        XCTAssertEqual(decoded?.0.chunkIndex, 7)
        XCTAssertEqual(decoded?.0.chunkCount, 42)
        XCTAssertEqual(decoded?.0.token, 0x1122_3344_5566_7788)
        XCTAssertEqual(decoded?.1, payload)

        var bad = header.encode()
        bad[0] = 0
        XCTAssertNil(VideoPacketHeader.decode(bad + payload), "bad magic must be rejected")
    }

    func testAudioPacketHeaderRoundTrip() {
        let header = AudioPacketHeader(
            seq: 99,
            frames: 960,
            chunkIndex: 1,
            chunkCount: 4,
            token: 0x0102_0304_0506_0708
        )
        let payload = Data(repeating: 0x5A, count: 32)
        let decoded = AudioPacketHeader.decode(header.encode() + payload)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.0.seq, 99)
        XCTAssertEqual(decoded?.0.frames, 960)
        XCTAssertEqual(decoded?.0.chunkIndex, 1)
        XCTAssertEqual(decoded?.0.chunkCount, 4)
        XCTAssertEqual(decoded?.0.token, 0x0102_0304_0506_0708)
        XCTAssertEqual(decoded?.1, payload)
    }

    func testInputEventRoundTrip() {
        let events: [RemoteInputEvent] = [
            .mouseMove(x: 0.25, y: 0.75),
            .mouseMoveRelative(dx: -12.5, dy: 33.25),
            .mouseButton(button: 2, down: true, clickCount: 3),
            .scroll(dx: 1.5, dy: -40),
            .key(keyCode: 0x37, down: false, flags: 8),
            .flags(0b0010_1001)
        ]
        for event in events {
            let decoded = RemoteInputEvent.decode(event.encode())
            XCTAssertNotNil(decoded, "failed to decode \(event)")
        }
        guard case .mouseMove(let x, let y)? = RemoteInputEvent.decode(events[0].encode()) else {
            return XCTFail("expected mouseMove")
        }
        XCTAssertEqual(x, 0.25)
        XCTAssertEqual(y, 0.75)
        guard case .mouseButton(let button, let down, let click)? = RemoteInputEvent.decode(events[2].encode()) else {
            return XCTFail("expected mouseButton")
        }
        XCTAssertEqual(button, 2)
        XCTAssertTrue(down)
        XCTAssertEqual(click, 3)
    }

    func testDisplayListRoundTrip() {
        let displays = [
            DisplayInfo(id: 1, name: "Built-in", pixelWidth: 2704, pixelHeight: 1756,
                        pointWidth: 1352, pointHeight: 878, isMain: true),
            DisplayInfo(id: 2, name: "External", pixelWidth: 3840, pixelHeight: 2160,
                        pointWidth: 1920, pointHeight: 1080, isMain: false)
        ]
        let decoded = DisplayInfo.decodeList(DisplayInfo.encodeList(displays))
        XCTAssertEqual(decoded, displays)
    }

    func testQualityPresetSizes() {
        XCTAssertEqual(QualityPreset.smooth.captureSize(pixelWidth: 3840, pixelHeight: 2160).0, 1280)
        XCTAssertEqual(QualityPreset.high.captureSize(pixelWidth: 3840, pixelHeight: 2160).0, 2560)
        XCTAssertEqual(QualityPreset.ultra.captureSize(pixelWidth: 3840, pixelHeight: 2160).0, 3840)
        XCTAssertEqual(QualityPreset.ultra.captureSize(pixelWidth: 2704, pixelHeight: 1756).0, 2704)
        XCTAssertEqual(QualityPreset.high.bitrate(fps: 60), 30_000_000)
        XCTAssertEqual(QualityPreset.smooth.bitrate(fps: 120), 16_000_000)
    }

    func testClipboardPayload() {
        let text: ClipboardContent = .text("HGD Link 剪贴板 🚀")
        XCTAssertEqual(ClipboardPayload.decode(ClipboardPayload.encode(text)), text)
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01])
        let image: ClipboardContent = .png(png)
        XCTAssertEqual(ClipboardPayload.decode(ClipboardPayload.encode(image)), image)
    }
}

private extension Data {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}

final class FileReceiverTests: XCTestCase {
    private func makeDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("hgd-file-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testPathTraversalStaysInsideDestination() {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let receiver = FileReceiver(destination: directory)
        let completed = expectation(description: "completed")
        var completedURL: URL?
        receiver.onCompleted = { _, url in
            completedURL = url
            completed.fulfill()
        }
        receiver.begin(id: 1, name: "../../evil.sh", size: 4)
        receiver.chunk(id: 1, data: Data("test".utf8))
        receiver.end(id: 1)
        wait(for: [completed], timeout: 2)
        XCTAssertEqual(completedURL?.deletingLastPathComponent().standardizedFileURL.path,
                       directory.standardizedFileURL.path)
        XCTAssertEqual(completedURL?.lastPathComponent, "evil.sh")
    }

    func testTruncatedTransferFailsAndRemovesPartialFile() {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let receiver = FileReceiver(destination: directory)
        let failed = expectation(description: "failed")
        receiver.onFailed = { _ in failed.fulfill() }
        receiver.onCompleted = { _, _ in XCTFail("truncated transfer must not complete") }
        receiver.begin(id: 2, name: "partial.bin", size: 10)
        receiver.chunk(id: 2, data: Data(repeating: 1, count: 5))
        receiver.end(id: 2)
        wait(for: [failed], timeout: 2)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        XCTAssertTrue(leftovers.isEmpty, "partial file must be removed: \(leftovers)")
    }

    func testBidiAndControlCharactersAreRemovedFromFileName() {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let receiver = FileReceiver(destination: directory)
        let completed = expectation(description: "completed")
        var completedURL: URL?
        receiver.onCompleted = { _, url in
            completedURL = url
            completed.fulfill()
        }
        receiver.begin(id: 4, name: "evil\u{202E}fdp\nexe", size: 4)
        receiver.chunk(id: 4, data: Data("test".utf8))
        receiver.end(id: 4)
        wait(for: [completed], timeout: 2)
        XCTAssertEqual(completedURL?.lastPathComponent, "evilfdpexe")
    }

    func testDeclaredSizeOverflowIsRejected() {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let receiver = FileReceiver(destination: directory)
        let failed = expectation(description: "failed")
        receiver.onFailed = { _ in failed.fulfill() }
        receiver.begin(id: 3, name: "too-big.bin", size: 4)
        receiver.chunk(id: 3, data: Data(repeating: 2, count: 5))
        wait(for: [failed], timeout: 2)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        XCTAssertTrue(leftovers.isEmpty)
    }
}

final class EncodeCreditTests: XCTestCase {
    func testBoundsInFlightAndRecovers() {
        let credit = EncodeCredit(limit: 2)
        XCTAssertTrue(credit.acquire())
        XCTAssertTrue(credit.acquire())
        XCTAssertFalse(credit.acquire())
        XCTAssertEqual(credit.current, 2)
        credit.release()
        XCTAssertTrue(credit.acquire())
        XCTAssertEqual(credit.current, 2)
        credit.release()
        credit.release()
        XCTAssertEqual(credit.current, 0)
        credit.release() // must not go negative
        XCTAssertEqual(credit.current, 0)
    }
}

final class ClipboardPrivacyTests: XCTestCase {
    func testDisabledSyncDoesNotSendContentCopiedWhileOff() {
        let name = "hgd.test.clipboard.\(UUID().uuidString)"
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(name))
        pasteboard.clearContents()
        let sync = ClipboardSync(pasteboard: pasteboard)
        var received: [ClipboardContent] = []
        sync.onLocalContent = { received.append($0) }
        sync.start()

        sync.isEnabled = false
        pasteboard.clearContents()
        pasteboard.setString("secret-\(UUID().uuidString)", forType: .string)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertTrue(received.isEmpty)

        sync.isEnabled = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertTrue(received.isEmpty, "content copied while sync was off must not be sent on enable")

        pasteboard.clearContents()
        pasteboard.setString("visible-after-enable", forType: .string)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(received.count, 1)
        sync.stop()
    }
}

final class PointerEventDispatcherTests: XCTestCase {
    func testForceMoveAndFlagsDeduplication() {
        let dispatcher = PointerEventDispatcher()
        var events: [RemoteInputEvent] = []
        dispatcher.onEvent = { events.append($0) }

        dispatcher.sendMove(x: 0.1, y: 0.2, force: true)
        dispatcher.sendFlags(1)
        dispatcher.sendFlags(1)
        dispatcher.sendFlags(0)
        XCTAssertEqual(events.count, 3)
        guard case .mouseMove(let x, let y)? = events.first else { return XCTFail() }
        XCTAssertEqual(x, 0.1)
        XCTAssertEqual(y, 0.2)
        guard case .flags(let f1) = events[1], case .flags(let f2) = events[2] else { return XCTFail() }
        XCTAssertEqual(f1, 1)
        XCTAssertEqual(f2, 0)
    }

    func testRememberFlagsSuppressesDuplicate() {
        let dispatcher = PointerEventDispatcher()
        var events: [RemoteInputEvent] = []
        dispatcher.onEvent = { events.append($0) }
        dispatcher.rememberFlags(8)
        dispatcher.sendFlags(8)
        XCTAssertTrue(events.isEmpty)
        dispatcher.sendFlags(8, force: true)
        XCTAssertEqual(events.count, 1)
    }

    func testFlushEmitsPendingMove() {
        let dispatcher = PointerEventDispatcher()
        dispatcher.moveInterval = 100
        var events: [RemoteInputEvent] = []
        dispatcher.onEvent = { events.append($0) }
        dispatcher.sendMove(x: 0.1, y: 0.1)   // first move is immediate
        dispatcher.sendMove(x: 0.4, y: 0.6)   // second is throttled
        XCTAssertEqual(events.count, 1)
        dispatcher.flush()
        XCTAssertEqual(events.count, 2)
        guard case .mouseMove(let x, let y)? = events.last else { return XCTFail() }
        XCTAssertEqual(x, 0.4)
        XCTAssertEqual(y, 0.6)
    }

    func testCancelDropsPendingMove() {
        let dispatcher = PointerEventDispatcher()
        dispatcher.moveInterval = 100
        var events: [RemoteInputEvent] = []
        dispatcher.onEvent = { events.append($0) }
        dispatcher.sendMove(x: 0.1, y: 0.1)   // immediate
        dispatcher.sendMove(x: 0.2, y: 0.2)   // pending
        dispatcher.cancel()
        dispatcher.flush()
        XCTAssertEqual(events.count, 1)
    }
}
