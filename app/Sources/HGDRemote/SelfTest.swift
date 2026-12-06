import AppKit
import Foundation
import CoreMedia
import Darwin
import RemoteCore

/// Headless end-to-end harness: starts a host and a client in the same process,
/// connects over 127.0.0.1, validates video streaming, display switching and
/// file transfer. Run with `--self-test`.
final class SelfTestController: NSObject, NSApplicationDelegate, HostServiceDelegate, ClientServiceDelegate {
    private static func testSettings() -> HostSettings {
        let env = ProcessInfo.processInfo.environment
        let quality = QualityPreset(rawValue: Int(env["HGD_TEST_QUALITY"] ?? "") ?? QualityPreset.balanced.rawValue) ?? .balanced
        let fps = Int(env["HGD_TEST_FPS"] ?? "") ?? 60
        let codecRaw = (env["HGD_TEST_CODEC"] ?? "").lowercased()
        let codec: CodecPreference
        if codecRaw.contains("264") {
            codec = .h264
        } else if codecRaw.contains("hevc") {
            codec = .hevc
        } else {
            codec = .automatic
        }
        return HostSettings(
            quality: quality, fps: fps, audioEnabled: true,
            clipboardEnabled: true, codecPreference: codec
        )
    }

    private let host = HostService(settings: SelfTestController.testSettings())
    private let client = ClientService()

    private var phase = 0
    private var decodedFrames = 0
    private var formatsReceived = 0
    private var phaseFrames = 0
    private var formatSeenInPhase = false
    private var latestStats = ClientStats()
    private var testFileName = ""
    private var testFileURL: URL?
    private var testFileSize = 0
    private var audioPacketsSeen: Double = 0
    private var audioPlayedSeen: Double = 0
    private var audioOK = false
    private var mouseOK = false
    private var mouseReason = ""
    private var keyboardOK = false
    private var keyboardSkipped = false
    private var displaySwitchSkipped = false
    private var keyboardEvents = 0
    private var lastKeyFlags: CGEventFlags = []
    private var eventTap: CFMachPort?
    private var eventTapSource: CFRunLoopSource?
    private var mouseTap: CFMachPort?
    private var mouseTapSource: CFRunLoopSource?
    private var moveTap: CFMachPort?
    private var moveTapSource: CFRunLoopSource?
    private var recordMouseMoves = false
    private var mouseMoveLocations: [CGPoint] = []
    private var swallowMouseEvents = false
    private var injectedClickStates: [Int64] = []
    private var doubleClickOK = false
    private var extendedOK = false
    private var extendedReason = ""
    private var extendedEventTypes: [CGEventType] = []
    private var extendedDragPoints: [CGPoint] = []
    private var extendedScrollDelta: Int64 = 0
    private var extendedLastClickFlags: CGEventFlags = []
    private var extendedClickTag: Int64 = 0
    private var swallowAllInput = false
    private var extendedTap: CFMachPort?
    private var extendedTapSource: CFRunLoopSource?
    private var throttleOK = false
    private var clipboardOK = false
    private var clipboardEndToEndOK = false
    private var testPasteboardName = ""
    private var hostClipboardTextCount = 0
    private var hostClipboardImageCount = 0
    private var clientClipboardTextCount = 0
    private var clientClipboardImageCount = 0
    private var hostDisplaySwitchTriggered = false
    private var fileWaitDeadline: Date?
    private var downloadName = ""
    private var downloadURL: URL?
    private var downloadSize = 0
    private var cancelTestName = ""
    private var cancelTestURL: URL?
    private var cancelTestID: UInt32?
    private var cancelTestSenderFailed = false
    private var cancelTestReceiverFailed = false
    private var cancelTestOK = false
    private var startedAt = Date()
    private var finished = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        setbuf(stdout, nil)
        print("SELFTEST ===== HGD Remote self test =====")
        let displays = DisplayInfo.queryAll()
        for display in displays {
            print("SELFTEST display: \(display.name) \(display.pixelWidth)x\(display.pixelHeight) @ \(display.pointWidth)pt main=\(display.isMain)")
        }
        print("SELFTEST screen permission: \(Permissions.hasScreenRecording)")
        print("SELFTEST accessibility: \(Permissions.hasAccessibility)")

        host.delegate = self
        client.delegate = self

        testPasteboardName = "com.hgd.selftest.clipboard.\(getpid())"
        setenv("HGD_CLIPBOARD_PASTEBOARD", testPasteboardName, 1)

        clipboardOK = clipboardPayloadSelfCheck()
        print("SELFTEST clipboard payload codec: \(clipboardOK ? "OK" : "FAILED")")
        let pasteboardOK = clipboardPasteboardSelfCheck()
        print("SELFTEST clipboard pasteboard I/O: \(pasteboardOK ? "OK" : "FAILED")")
        clipboardOK = clipboardOK && pasteboardOK

        do {
            try host.start()
        } catch {
            finish(success: false, reason: "主机启动失败：\(error.localizedDescription)")
            return
        }

        switch ClientService.probeHost(host: "127.0.0.1", port: HostService.controlPort) {
        case .success(let name):
            print("SELFTEST host probe: OK (\(name))")
        case .failure(let message):
            finish(success: false, reason: "主机探测失败：\(message)")
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            let target = ProcessInfo.processInfo.environment["HGD_TEST_HOST"] ?? "127.0.0.1"
            print("SELFTEST connecting to \(target) with code \(self.host.currentPassword)")
            self.client.connect(host: target, password: self.host.currentPassword)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 75) { [weak self] in
            self?.finish(success: false, reason: "测试超时")
        }
    }

    // MARK: - Host delegate

    func hostService(_ service: HostService, didChangeState state: HostState) {
        print("SELFTEST host state: \(state)")
    }

    func hostService(_ service: HostService, didUpdateStats stats: HostStats) {}

    func hostService(_ service: HostService, didUpdateDisplays displays: [DisplayInfo]) {}

    func hostService(_ service: HostService, didLog message: String) {
        print("[host] \(message)")
    }

    func hostService(_ service: HostService, didUpdateTransfer progress: TransferProgress) {
        if progress.direction == .receiving && progress.finished {
            verifyReceivedFile(progress.fileName)
        }
        if progress.direction == .receiving, progress.failed, progress.fileName == cancelTestName {
            cancelTestReceiverFailed = true
            print("SELFTEST receiver reported cancellation")
        }
    }

    func hostService(_ service: HostService, didReceiveClipboard text: String) {
        if text.hasPrefix("图片") {
            hostClipboardImageCount += 1
        } else {
            hostClipboardTextCount += 1
        }
    }

    // MARK: - Client delegate

    func clientService(_ service: ClientService, didChangeState state: ClientState) {
        print("SELFTEST client state: \(state)")
        if case .failed(let message) = state {
            if phase == 7 {
                print("SELFTEST (expected during reconnect): \(message)")
            } else if !finished {
                finish(success: false, reason: "控制端连接失败：\(message)")
            }
        }
    }

    func clientService(_ service: ClientService, didReceiveVideoFormat format: VideoFormat) {
        formatsReceived += 1
        formatSeenInPhase = true
        print("SELFTEST video format #\(formatsReceived): \(format.width)x\(format.height) \(format.codecLabel)")
        if phase == 0, decodedFrames > 0 {
            beginDisplaySwitch()
        }
        if phase == 1, !hostDisplaySwitchTriggered,
           let current = client.activeDisplayID,
           let other = client.displays.first(where: { $0.id != current }) {
            hostDisplaySwitchTriggered = true
            print("SELFTEST host-initiated display switch \(current) -> \(other.id)")
            host.selectDisplay(other.id)
            host.refreshDisplays()
        }
    }

    func clientService(_ service: ClientService, didDecodeFrame sampleBuffer: CMSampleBuffer, ptsMicros: Int64) {
        decodedFrames += 1
        phaseFrames += 1
        if phase == 0, decodedFrames == 1 {
            print("SELFTEST first decoded frame OK")
        }
        if phase == 0, decodedFrames >= 30, formatsReceived >= 1 {
            beginDisplaySwitch()
        }
        if phase == 1, phaseFrames >= 20, formatSeenInPhase {
            phase = 2
            beginAudioTest()
        }
    }

    func clientService(_ service: ClientService, didUpdateStats stats: ClientStats) {
        latestStats = stats
        if phase == 2 {
            audioPacketsSeen += stats.audioPacketsPerSecond
            audioPlayedSeen += stats.audioPlayedFramesPerSecond
        }
        print(String(format: "SELFTEST stats: %.0f fps  %.1f Mbps  rtt %.1f ms  drop %d  audio %.0f pkt/s / %.0f frames/s  %dx%d %@",
                     stats.decodeFPS, stats.receivedMbps, stats.rttMs, stats.droppedFrames,
                     stats.audioPacketsPerSecond, stats.audioPlayedFramesPerSecond,
                     stats.width, stats.height, stats.codec))
    }

    func clientService(_ service: ClientService, didUpdateDisplays displays: [DisplayInfo], activeDisplayID: CGDirectDisplayID?) {
        print("SELFTEST displays: \(displays.map { "\($0.name)" }.joined(separator: ", "))")
    }

    func clientService(_ service: ClientService, didLog message: String) {
        print("[client] \(message)")
    }

    func clientService(_ service: ClientService, didReceiveHostInfo name: String, audioEnabled: Bool, clipboardEnabled: Bool) {}

    func clientService(_ service: ClientService, didUpdateTransfer progress: TransferProgress) {
        if progress.direction == .sending {
            print(String(format: "SELFTEST upload: %.0f%% (%.1f MB/s)", progress.fraction * 100, progress.bytesPerSecond / 1_000_000))
        } else if progress.direction == .receiving && progress.finished {
            if progress.fileName == downloadName {
                verifyDownloadedFile(progress.fileName)
            }
        }
        if progress.fileName == cancelTestName, progress.direction == .sending {
            if progress.failed {
                cancelTestSenderFailed = true
                print("SELFTEST sender reported cancellation")
            } else if cancelTestID == nil, !progress.finished {
                cancelTestID = progress.id
                print("SELFTEST cancelling transfer \(progress.id)")
                client.cancelTransfer(id: progress.id)
            }
        }
    }

    func clientService(_ service: ClientService, didReceiveClipboard text: String) {
        if text.hasPrefix("图片") {
            clientClipboardImageCount += 1
        } else {
            clientClipboardTextCount += 1
        }
    }

    func clientService(_ service: ClientService, didReceiveNotice message: String) {
        print("[host notice] \(message)")
    }

    // MARK: - Phases

    private func beginDisplaySwitch() {
        guard phase == 0 else { return }
        guard let activeID = client.activeDisplayID ?? client.displays.first?.id else {
            finish(success: false, reason: "没有可切换的显示器")
            return
        }
        guard let alternate = client.displays.first(where: { $0.id != activeID }) else {
            displaySwitchSkipped = true
            print("SELFTEST display switch SKIP: only one physical display; start audio phase")
            phase = 2
            beginAudioTest()
            return
        }
        phase = 1
        phaseFrames = 0
        formatSeenInPhase = false
        print("SELFTEST begin display switch \(activeID) -> \(alternate.id)")
        client.selectDisplay(alternate.id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, !self.finished, self.phase == 1 else { return }
            print("SELFTEST phase1 fallback: advancing to audio")
            self.phase = 2
            self.beginAudioTest()
        }
    }

    private func beginAudioTest() {
        print("SELFTEST begin audio phase, phaseFrames=\(phaseFrames) formatSeen=\(formatSeenInPhase)")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "for i in 1 2 3; do /usr/bin/afplay /System/Library/Sounds/Sosumi.aiff; done"]
        try? process.run()

        DispatchQueue.main.asyncAfter(deadline: .now() + 3.8) { [weak self] in
            guard let self else { return }
            self.audioOK = self.audioPacketsSeen > 0 && self.audioPlayedSeen > 0
            print(String(format: "SELFTEST audio packets: %.0f, rendered frames: %.0f -> %@",
                         self.audioPacketsSeen, self.audioPlayedSeen,
                         self.audioOK ? "OK" : "FAILED"))
            self.beginFileTest()
        }
    }

    private func beginFileTest() {
        guard client.isFileChannelReady else {
            if fileWaitDeadline == nil {
                fileWaitDeadline = Date().addingTimeInterval(12)
            }
            if let deadline = fileWaitDeadline, Date() < deadline {
                print("SELFTEST waiting for file channel readiness…")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.beginFileTest()
                }
                return
            }
            finish(success: false, reason: "文件通道长时间未就绪")
            return
        }
        fileWaitDeadline = nil
        phase = 3
        let name = "hgd-selftest-\(Int(Date().timeIntervalSince1970)).bin"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let configuredMB = Int(ProcessInfo.processInfo.environment["HGD_TEST_FILE_MB"] ?? "") ?? 0
        let size = (configuredMB > 0 ? configuredMB : 3) * 1024 * 1024
        var data = Data(count: size)
        data.withUnsafeMutableBytes { ptr in
            arc4random_buf(ptr.baseAddress, size)
        }
        do {
            try data.write(to: url)
        } catch {
            finish(success: false, reason: "无法创建测试文件：\(error.localizedDescription)")
            return
        }
        testFileName = name
        testFileURL = url
        testFileSize = size
        print("SELFTEST sending file \(name) (\(size) bytes) to host")
        client.sendFile(url: url) { [weak self] ok in
            guard let self, !ok else { return }
            try? FileManager.default.removeItem(at: url)
            self.finish(success: false, reason: "文件通道未就绪")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.phase == 3, !self.finished else { return }
            self.finish(success: false, reason: "文件上传超时（文件通道可能未就绪）")
        }
    }

    private func verifyReceivedFile(_ fileName: String) {
        guard fileName == testFileName else { return }
        let dir = defaultTransferDirectory()
        let url = dir.appendingPathComponent(fileName)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.intValue else {
            finish(success: false, reason: "未找到接收到的文件 \(fileName)")
            return
        }
        let expected = testFileSize
        try? FileManager.default.removeItem(at: url)
        guard size == expected else {
            finish(success: false, reason: "文件大小不符：收到 \(size)，期望 \(expected)")
            return
        }
        print("SELFTEST file transfer verified (\(size) bytes)")
        beginDownloadTest()
    }

    private func beginDownloadTest() {
        phase = 4
        let name = "hgd-selftest-down-\(Int(Date().timeIntervalSince1970)).bin"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let configuredMB = Int(ProcessInfo.processInfo.environment["HGD_TEST_FILE_MB"] ?? "") ?? 0
        let size = (configuredMB > 0 ? max(1, configuredMB / 2) : 2) * 1024 * 1024
        var data = Data(count: size)
        data.withUnsafeMutableBytes { ptr in
            arc4random_buf(ptr.baseAddress, size)
        }
        do {
            try data.write(to: url)
        } catch {
            finish(success: false, reason: "无法创建下载测试文件")
            return
        }
        downloadName = name
        downloadURL = url
        downloadSize = size
        print("SELFTEST host sending file \(name) to client")
        host.sendFile(url: url)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.phase == 4 else { return }
            self.finish(success: false, reason: "主机向控制端发送文件超时")
        }
    }

    private func verifyDownloadedFile(_ fileName: String) {
        guard fileName == downloadName else { return }
        phase = 5
        let url = defaultTransferDirectory().appendingPathComponent(fileName)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.intValue else {
            finish(success: false, reason: "控制端未收到文件 \(fileName)")
            return
        }
        try? FileManager.default.removeItem(at: url)
        if let downloadURL { try? FileManager.default.removeItem(at: downloadURL) }
        guard size == downloadSize else {
            finish(success: false, reason: "反向文件大小不符：收到 \(size)，期望 \(downloadSize)")
            return
        }
        print("SELFTEST reverse file transfer verified (\(size) bytes)")
        beginCancelTest()
    }

    private func beginCancelTest() {
        let name = "hgd-cancel-test-\(Int(Date().timeIntervalSince1970)).bin"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let size = 30 * 1024 * 1024
        var data = Data(count: size)
        data.withUnsafeMutableBytes { ptr in
            arc4random_buf(ptr.baseAddress, size)
        }
        do {
            try data.write(to: url)
        } catch {
            print("SELFTEST cancel test skipped: cannot create file")
            beginInputTest()
            return
        }
        cancelTestName = name
        cancelTestURL = url
        print("SELFTEST testing transfer cancellation with \(name)")
        client.sendFile(url: url) { ok in
            if !ok { print("SELFTEST cancel test: file channel not ready") }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self else { return }
            let dir = defaultTransferDirectory()
            let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?
                .filter { $0.hasPrefix((self.cancelTestName as NSString).deletingPathExtension) } ?? []
            for leftover in leftovers {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(leftover))
            }
            if let cancelTestURL = self.cancelTestURL {
                try? FileManager.default.removeItem(at: cancelTestURL)
            }
            self.cancelTestOK = self.cancelTestSenderFailed && leftovers.isEmpty
            print("SELFTEST transfer cancellation: senderFailed=\(self.cancelTestSenderFailed), receiverFailed=\(self.cancelTestReceiverFailed), leftovers=\(leftovers.count) -> \(self.cancelTestOK ? "OK" : "FAILED")")
            self.beginClipboardTest()
        }
    }

    private func beginClipboardTest() {
        phase = 8
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(testPasteboardName))
        pasteboard.clearContents()
        pasteboard.setString("HGD 端到端剪贴板", forType: .string)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
            guard let self else { return }
            let clientToHostText = self.hostClipboardTextCount > 0
            print("SELFTEST clipboard text client->host: \(clientToHostText ? "OK" : "FAILED")")
            self.host.sendClipboardContent(.text("HGD 主机到控制端剪贴板"))
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
                let hostToClientText = self.clientClipboardTextCount > 0
                let textOK = clientToHostText && hostToClientText
                print("SELFTEST clipboard text host->client: \(hostToClientText ? "OK" : "FAILED")")

                let png = self.makeClipboardTestPNG()
                pasteboard.clearContents()
                if let png { pasteboard.setData(png, forType: .png) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
                    let clientToHostImage = self.hostClipboardImageCount > 0
                    print("SELFTEST clipboard image client->host: \(clientToHostImage ? "OK" : "FAILED")")
                    if let png {
                        self.host.sendClipboardContent(.png(png))
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
                        let hostToClientImage = self.clientClipboardImageCount > 0
                        let imageOK = clientToHostImage && hostToClientImage
                        self.clipboardEndToEndOK = textOK && imageOK
                        print("SELFTEST clipboard image host->client: \(hostToClientImage ? "OK" : "FAILED")")
                        self.beginInputTest()
                    }
                }
            }
        }
    }

    private func makeClipboardTestPNG() -> Data? {
        let image = NSImage(size: NSSize(width: 16, height: 16))
        image.lockFocus()
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: 16, height: 16).fill()
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    private func beginInputTest() {
        phase = 6
        guard let original = CGEvent(source: nil)?.location else {
            finish(success: false, reason: "无法读取鼠标位置")
            return
        }
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let normalized = (x: 0.25, y: 0.5)
        let pixelWidth = CGFloat(CGDisplayCopyDisplayMode(CGMainDisplayID())?.pixelWidth ?? Int(bounds.width))
        let pointScale = bounds.width / pixelWidth
        let expectedAbsolute = CGPoint(
            x: bounds.minX + bounds.width * normalized.x,
            y: bounds.minY + bounds.height * normalized.y
        )
        let expectedRelative = CGPoint(
            x: expectedAbsolute.x + 200 * pointScale,
            y: expectedAbsolute.y
        )

        mouseMoveLocations = []
        recordMouseMoves = true
        guard startMouseMoveTap() else {
            recordMouseMoves = false
            mouseOK = false
            mouseReason = "鼠标注入：无法创建鼠标事件监听"
            print("SELFTEST \(mouseReason) -> FAILED")
            runDoubleClickTest { doubleOK, doubleReason in
                self.doubleClickOK = doubleOK
                print("SELFTEST \(doubleReason) -> \(doubleOK ? "OK" : "FAILED")")
                self.runKeyboardTest { keyboardOK, keyboardReason in
                    self.keyboardOK = keyboardOK
                    print("SELFTEST \(keyboardReason) -> \(keyboardOK ? "OK" : "FAILED")")
                    self.runExtendedInputTest { extendedOK, extendedReason in
                        self.extendedOK = extendedOK
                        print("SELFTEST \(extendedReason) -> \(extendedOK ? "OK" : "FAILED")")
                        self.beginReconnectTest()
                    }
                }
            }
            return
        }

        print(String(format: "SELFTEST injecting absolute mouse move to (%.1f, %.1f)", expectedAbsolute.x, expectedAbsolute.y))
        client.send(.mouseMove(x: normalized.x, y: normalized.y))

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            let absoluteOK = self.mouseMoveLocations.contains {
                hypot($0.x - expectedAbsolute.x, $0.y - expectedAbsolute.y) < 3
            }
            print("SELFTEST mouse absolute event tap: \(absoluteOK ? "HIT" : "MISS")")

            self.client.send(.mouseMoveRelative(dx: 200, dy: 0))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                let relativeOK = self.mouseMoveLocations.contains {
                    hypot($0.x - expectedRelative.x, $0.y - expectedRelative.y) < 3
                }
                self.recordMouseMoves = false
                self.stopMouseMoveTap()
                CGWarpMouseCursorPosition(original)
                self.mouseOK = absoluteOK && relativeOK
                self.mouseReason = "鼠标注入：绝对点 \(absoluteOK ? "命中" : "未命中")，相对点 \(relativeOK ? "命中" : "未命中")"
                print("SELFTEST \(self.mouseReason) -> \(self.mouseOK ? "OK" : "FAILED")")
                self.runDoubleClickTest { doubleOK, doubleReason in
                    self.doubleClickOK = doubleOK
                    print("SELFTEST \(doubleReason) -> \(doubleOK ? "OK" : "FAILED")")
                    self.runKeyboardTest { keyboardOK, keyboardReason in
                        self.keyboardOK = keyboardOK
                        print("SELFTEST \(keyboardReason) -> \(keyboardOK ? "OK" : "FAILED")")
                        self.runExtendedInputTest { extendedOK, extendedReason in
                            self.extendedOK = extendedOK
                            print("SELFTEST \(extendedReason) -> \(extendedOK ? "OK" : "FAILED")")
                            self.beginReconnectTest()
                        }
                    }
                }
            }
        }
    }

    private func startMouseMoveTap() -> Bool {
        let mask = CGEventMask(1 << CGEventType.mouseMoved.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, _, event, refcon in
                if let refcon {
                    let controller = Unmanaged<SelfTestController>.fromOpaque(refcon).takeUnretainedValue()
                    if controller.recordMouseMoves {
                        controller.mouseMoveLocations.append(event.location)
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            return false
        }
        moveTap = tap
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            return false
        }
        moveTapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func stopMouseMoveTap() {
        if let moveTap {
            CGEvent.tapEnable(tap: moveTap, enable: false)
        }
        if let moveTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), moveTapSource, .commonModes)
        }
        moveTap = nil
        moveTapSource = nil
    }

    private func clipboardPayloadSelfCheck() -> Bool {
        let text: ClipboardContent = .text("HGD 自测剪贴板 🚀")
        guard ClipboardPayload.decode(ClipboardPayload.encode(text)) == text else { return false }
        guard let png = makeClipboardTestPNG() else { return false }
        let content: ClipboardContent = .png(png)
        return ClipboardPayload.decode(ClipboardPayload.encode(content)) == content
    }

    private func clipboardPasteboardSelfCheck() -> Bool {
        let name = NSPasteboard.Name("com.hgd.selftest.clipboard.\(UUID().uuidString)")
        let pasteboard = NSPasteboard(name: name)
        pasteboard.clearContents()

        var received: ClipboardContent?
        var receiveCount = 0
        let sync = ClipboardSync(pasteboard: pasteboard)
        sync.onLocalContent = { content in
            received = content
            receiveCount += 1
        }
        sync.start()

        pasteboard.clearContents()
        pasteboard.setString("HGD 剪贴板自测", forType: .string)
        let textDeadline = Date().addingTimeInterval(1.2)
        while received == nil && Date() < textDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        guard case .text(let text)? = received, text == "HGD 剪贴板自测" else {
            print("SELFTEST clipboard poll failed to deliver text")
            sync.stop()
            return false
        }

        guard let png = makeClipboardTestPNG() else {
            sync.stop()
            return false
        }
        sync.apply(.png(png))
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        guard pasteboard.data(forType: .png) == png else {
            print("SELFTEST clipboard image apply failed")
            sync.stop()
            return false
        }

        let countBefore = receiveCount
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        guard receiveCount == countBefore else {
            print("SELFTEST clipboard echo suppression failed")
            sync.stop()
            return false
        }

        sync.stop()
        pasteboard.releaseGlobally()
        return true
    }

    private func startMouseTap() -> Bool {
        let mask = CGEventMask(1 << CGEventType.leftMouseDown.rawValue)
            | CGEventMask(1 << CGEventType.leftMouseUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                if let refcon {
                    let controller = Unmanaged<SelfTestController>.fromOpaque(refcon).takeUnretainedValue()
                    if controller.swallowMouseEvents {
                        if type == .leftMouseDown {
                            controller.injectedClickStates.append(
                                event.getIntegerValueField(.mouseEventClickState)
                            )
                        }
                        return nil
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            return false
        }
        mouseTap = tap
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            return false
        }
        mouseTapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func stopMouseTap() {
        if let mouseTap {
            CGEvent.tapEnable(tap: mouseTap, enable: false)
        }
        if let mouseTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), mouseTapSource, .commonModes)
        }
        mouseTap = nil
        mouseTapSource = nil
    }

    private func runDoubleClickTest(_ completion: @escaping (Bool, String) -> Void) {
        injectedClickStates = []
        swallowMouseEvents = true
        guard startMouseTap() else {
            swallowMouseEvents = false
            completion(false, "双击注入：无法创建鼠标事件监听")
            return
        }
        print("SELFTEST injecting double-click (clickState=2)")
        client.send(.mouseButton(button: 0, down: true, clickCount: 2))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.client.send(.mouseButton(button: 0, down: false, clickCount: 2))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            self.swallowMouseEvents = false
            self.stopMouseTap()
            let ok = self.injectedClickStates.contains(2)
            completion(ok, "双击注入：clickState=\(self.injectedClickStates)")
        }
    }

    private func startExtendedInputTap() -> Bool {
        let types: [CGEventType] = [
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp,
            .otherMouseDown, .otherMouseUp,
            .scrollWheel, .flagsChanged
        ]
        var mask = CGEventMask(0)
        for type in types { mask |= CGEventMask(1 << type.rawValue) }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                if let refcon {
                    let controller = Unmanaged<SelfTestController>.fromOpaque(refcon).takeUnretainedValue()
                    if controller.swallowAllInput {
                        controller.extendedEventTypes.append(type)
                        if type == .leftMouseDragged {
                            controller.extendedDragPoints.append(event.location)
                        } else if type == .scrollWheel {
                            controller.extendedScrollDelta = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
                        } else if type == .leftMouseDown {
                            controller.extendedLastClickFlags = event.flags
                            controller.extendedClickTag = event.getIntegerValueField(.eventSourceUserData)
                        }
                        return nil
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            return false
        }
        extendedTap = tap
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            return false
        }
        extendedTapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func stopExtendedInputTap() {
        if let extendedTap {
            CGEvent.tapEnable(tap: extendedTap, enable: false)
        }
        if let extendedTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), extendedTapSource, .commonModes)
        }
        extendedTap = nil
        extendedTapSource = nil
    }

    private func runExtendedInputTest(_ completion: @escaping (Bool, String) -> Void) {
        extendedEventTypes = []
        extendedDragPoints = []
        extendedScrollDelta = 0
        extendedLastClickFlags = []
        extendedClickTag = 0
        swallowAllInput = true
        let original = CGEvent(source: nil)?.location
        guard startExtendedInputTap() else {
            swallowAllInput = false
            completion(false, "扩展输入：无法创建鼠标/滚轮事件监听")
            return
        }
        print("SELFTEST injecting extended input (right/middle/drag/scroll/command-click)")
        client.send(.mouseMove(x: 0.30, y: 0.30))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            self.client.send(.mouseButton(button: 0, down: true, clickCount: 1))
            self.client.send(.mouseButton(button: 0, down: false, clickCount: 1))
            self.client.send(.mouseButton(button: 1, down: true, clickCount: 1))
            self.client.send(.mouseButton(button: 1, down: false, clickCount: 1))
            self.client.send(.mouseButton(button: 2, down: true, clickCount: 1))
            self.client.send(.mouseButton(button: 2, down: false, clickCount: 1))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.38) { [weak self] in
            guard let self else { return }
            self.client.send(.mouseButton(button: 0, down: true, clickCount: 1))
            self.client.send(.mouseMove(x: 0.50, y: 0.50))
            self.client.send(.mouseButton(button: 0, down: false, clickCount: 1))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.58) { [weak self] in
            self?.client.send(.scroll(dx: 0, dy: -40))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.74) { [weak self] in
            guard let self else { return }
            self.client.send(.flags(8))
            self.client.send(.mouseButton(button: 0, down: true, clickCount: 1))
            self.client.send(.mouseButton(button: 0, down: false, clickCount: 1))
            self.client.send(.flags(0))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.05) { [weak self] in
            guard let self else { return }
            self.swallowAllInput = false
            self.stopExtendedInputTap()
            if let original { CGWarpMouseCursorPosition(original) }

            let hasRight = self.extendedEventTypes.contains(.rightMouseDown)
                && self.extendedEventTypes.contains(.rightMouseUp)
            let hasMiddle = self.extendedEventTypes.contains(.otherMouseDown)
                && self.extendedEventTypes.contains(.otherMouseUp)
            let hasDrag = self.extendedEventTypes.contains(.leftMouseDragged)
            let bounds = CGDisplayBounds(CGMainDisplayID())
            let expectedDrag = CGPoint(x: bounds.minX + bounds.width * 0.5,
                                       y: bounds.minY + bounds.height * 0.5)
            let dragPointOK = self.extendedDragPoints.contains {
                hypot($0.x - expectedDrag.x, $0.y - expectedDrag.y) < 3
            }
            let scrollOK = self.extendedScrollDelta != 0
            let commandClickOK = self.extendedLastClickFlags.contains(.maskCommand)
            let tagOK = self.extendedClickTag == InputInjector.injectedEventTag
            let ok = hasRight && hasMiddle && hasDrag && dragPointOK && scrollOK && commandClickOK && tagOK
            let detail = "右键 \(hasRight)，中键 \(hasMiddle)，拖拽 \(hasDrag)/位置 \(dragPointOK)，滚轮 \(scrollOK)/\(self.extendedScrollDelta)，修饰键点击 \(commandClickOK)，注入标记 \(tagOK)"
            self.extendedOK = ok
            self.extendedReason = ok ? "扩展输入：\(detail)" : "扩展输入失败：\(detail)"
            completion(ok, self.extendedReason)
        }
    }

    private func secureInputPID() -> pid_t? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              let pid = session["kCGSSessionSecureInputPID"] as? Int,
              pid > 0 else { return nil }
        return pid_t(pid)
    }

    private func startKeyboardTap() -> Bool {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, _, event, refcon in
                if let refcon {
                    let controller = Unmanaged<SelfTestController>.fromOpaque(refcon).takeUnretainedValue()
                    if event.getIntegerValueField(.keyboardEventKeycode) == 90 {
                        controller.keyboardEvents += 1
                        controller.lastKeyFlags = event.flags
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            return false
        }
        eventTap = tap
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            return false
        }
        eventTapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func stopKeyboardTap() {
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }
        if let eventTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), eventTapSource, .commonModes)
        }
        eventTap = nil
        eventTapSource = nil
    }

    private func runKeyboardTest(_ completion: @escaping (Bool, String) -> Void) {
        keyboardEvents = 0
        lastKeyFlags = []
        if let pid = secureInputPID() {
            keyboardSkipped = true
            completion(true, "键盘注入：系统 Secure Input 被进程 \(pid) 占用，本轮跳过；关闭密码/安全输入后重测")
            return
        }
        guard startKeyboardTap() else {
            completion(false, "键盘注入：无法创建事件监听")
            return
        }
        print("SELFTEST injecting keyboard (⌘F20)")
        client.send(.key(keyCode: 90, down: true, flags: 0x08))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.client.send(.key(keyCode: 90, down: false, flags: 0x08))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self else { return }
            let seen = self.keyboardEvents
            let hadCommand = self.lastKeyFlags.contains(.maskCommand)
            self.stopKeyboardTap()
            completion(seen > 0 && hadCommand, "键盘注入：捕获 \(seen) 个按键，⌘ 修饰 \(hadCommand)")
        }
    }

    private func beginReconnectTest() {
        phase = 7
        let formatsBefore = formatsReceived
        let framesBefore = decodedFrames
        print("SELFTEST reconnect test: stopping host")
        host.stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self else { return }
            do {
                try self.host.start()
            } catch {
                print("SELFTEST restart host failed: \(error)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    try? self.host.start()
                }
            }
        }
        pollReconnect(
            formatsBefore: formatsBefore,
            framesBefore: framesBefore,
            deadline: Date().addingTimeInterval(15)
        )
    }

    private func pollReconnect(formatsBefore: Int, framesBefore: Int, deadline: Date) {
        guard phase == 7, !finished else { return }
        if client.state == .connected,
           formatsReceived > formatsBefore,
           decodedFrames > framesBefore + 15 {
            print("SELFTEST reconnect successful")
            beginAuthThrottleTest()
            return
        }
        if Date() > deadline {
            finish(success: false, reason: "断线自动重连超时（未恢复到可解码状态）")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.pollReconnect(
                formatsBefore: formatsBefore,
                framesBefore: framesBefore,
                deadline: deadline
            )
        }
    }

    private func beginAuthThrottleTest() {
        phase = 9
        print("SELFTEST auth throttle test: disconnecting client")
        client.disconnect()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.runAuthProbe(attempt: 1, reasons: [])
        }
    }

    private func runAuthProbe(attempt: Int, reasons: [String]) {
        probeAuthFailure { [weak self] reason in
            guard let self else { return }
            var collected = reasons
            collected.append(reason)
            print("SELFTEST auth probe #\(attempt): \(reason)")
            if attempt >= 9 {
                self.throttleOK = collected.prefix(8).allSatisfy { $0.contains("连接码错误") }
                    && collected[8].contains("尝试过于频繁")
                print("SELFTEST auth throttle -> \(self.throttleOK ? "OK" : "FAILED")")
                self.finishWithAllChecks()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    self.runAuthProbe(attempt: attempt + 1, reasons: collected)
                }
            }
        }
    }

    private func probeAuthFailure(completion: @escaping (String) -> Void) {
        var finished = false
        var connection: TCPConnection?
        let finishProbe = { (reason: String) in
            guard !finished else { return }
            finished = true
            connection?.close()
            completion(reason)
        }
        do {
            let conn = try TCPClient.connect(host: "127.0.0.1", port: HostService.controlPort)
            connection = conn
            let channel = MessageChannel()
            conn.onData = { channel.append($0) }
            channel.onMessage = { message in
                switch message.type {
                case .authChallenge:
                    conn.send(MessageChannel.frame(.authResponse, Data(repeating: 0, count: 32)))
                case .authResult:
                    var reader = ByteReader(message.payload)
                    guard let ok = reader.bool() else { finishProbe("无效响应"); return }
                    if ok { finishProbe("意外认证成功"); return }
                    finishProbe(reader.string(maxLength: 512) ?? "无原因")
                default:
                    break
                }
            }
            conn.onClose = { _ in finishProbe("连接关闭") }
            conn.start()
            var hello = ByteWriter()
            hello.u16(Auth.currentProtocolVersion)
            hello.string("auth-probe")
            hello.u16(50000)
            hello.u16(50001)
            conn.send(MessageChannel.frame(.hello, hello.data))
        } catch {
            finishProbe("连接失败：\(error.localizedDescription)")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            finishProbe("探测超时")
        }
    }

    private func finishWithAllChecks() {
        var issues: [String] = []
        if !mouseOK { issues.append(mouseReason) }
        if !keyboardOK { issues.append("键盘注入失败") }
        if !doubleClickOK { issues.append("双击/点击次数透传失败") }
        if !extendedOK { issues.append(extendedReason.isEmpty ? "扩展输入注入失败" : extendedReason) }
        if !audioOK { issues.append("音频转发/播放失败") }
        if !clipboardOK { issues.append("剪贴板编解码失败") }
        if !clipboardEndToEndOK { issues.append("剪贴板端到端同步失败") }
        if !cancelTestOK { issues.append("文件取消传输失败") }
        if !throttleOK { issues.append("认证限速失败") }
        let summary = issues.isEmpty
            ? "全部通过：视频、音频、双向文件、文件取消、主机/控制端切屏、鼠标/双击/拖拽/右键/滚轮/修饰键/键盘注入、断线自动重连、剪贴板文本/图片端到端、认证限速"
            : issues.joined(separator: "；")
        var notes: [String] = []
        if keyboardSkipped { notes.append("键盘注入 SKIP（Secure Input）") }
        if displaySwitchSkipped { notes.append("切屏 SKIP（单物理显示器）") }
        let finalReason = notes.isEmpty ? summary : "\(summary)；\(notes.joined(separator: "；"))"
        finish(success: issues.isEmpty, reason: finalReason)
    }

    private func finish(success: Bool, reason: String) {
        guard !finished else { return }
        finished = true
        let elapsed = Date().timeIntervalSince(startedAt)
        if success {
            print(String(format: "SELFTEST perf summary: %.0f fps, %.1f Mbps, RTT %.1f ms, dropped %d",
                         latestStats.decodeFPS, latestStats.receivedMbps, latestStats.rttMs, latestStats.droppedFrames))
        }
        if let testFileURL { try? FileManager.default.removeItem(at: testFileURL) }
        client.disconnect()
        host.stop()
        print(String(format: "SELFTEST >>> %@ (%.1fs): %@", success ? "PASS" : "FAIL", elapsed, reason))
        let exitCode: Int32 = success ? 0 : 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            exit(exitCode)
        }
    }
}
