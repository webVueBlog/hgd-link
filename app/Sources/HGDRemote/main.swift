import AppKit
import Foundation
import Darwin

signal(SIGPIPE, SIG_IGN)

let app = NSApplication.shared
setbuf(stdout, nil)

if CommandLine.arguments.contains("--encoder-bench") {
    EncoderBenchmark.runAll()
    exit(0)
}

if CommandLine.arguments.contains("--self-test") {
    let controller = SelfTestController()
    app.delegate = controller
    app.setActivationPolicy(.accessory)
    app.run()
} else {
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
}
