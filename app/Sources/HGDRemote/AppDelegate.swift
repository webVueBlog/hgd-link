import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var window: NSWindow!
    private var statusItem: NSStatusItem?
    private var statusLabelItem: NSMenuItem!
    private var hostToggleItem: NSMenuItem!
    private var disconnectItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "HGD 远程"
        window.titlebarAppearsTransparent = false
        window.isMovableByWindowBackground = true
        window.backgroundColor = NSColor(calibratedRed: 0.055, green: 0.06, blue: 0.075, alpha: 1)
        window.appearance = NSAppearance(named: .darkAqua)
        window.collectionBehavior = [.fullScreenPrimary]
        window.minSize = NSSize(width: 880, height: 600)
        window.isReleasedWhenClosed = false
        if !window.setFrameUsingName("HGDMainWindow") {
            window.center()
        }
        window.setFrameAutosaveName("HGDMainWindow")
        window.contentView = NSHostingView(rootView: MainView())
        window.makeKeyAndOrderFront(nil)
        self.window = window

        setupStatusItem()
        NSApp.activate(ignoringOtherApps: true)

        // Unattended access: if enabled, start the host after launch.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            HostViewModel.shared.autoStartIfNeeded()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        HostViewModel.shared.stop()
        ClientViewModel.shared.disconnect()
    }

    // MARK: - Status item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let image = NSImage(
                systemSymbolName: "rectangle.inset.filled.and.person.filled",
                accessibilityDescription: "HGD 远程"
            )
            image?.isTemplate = true
            button.image = image
            button.toolTip = "HGD 远程"
        }

        let menu = NSMenu()
        menu.delegate = self

        statusLabelItem = NSMenuItem(title: "主机：未启动", action: nil, keyEquivalent: "")
        statusLabelItem.isEnabled = false
        menu.addItem(statusLabelItem)
        menu.addItem(.separator())

        let showItem = NSMenuItem(title: "显示主窗口", action: #selector(showWindow), keyEquivalent: "")
        showItem.target = self
        menu.addItem(showItem)

        hostToggleItem = NSMenuItem(title: "启动主机", action: #selector(toggleHost), keyEquivalent: "")
        hostToggleItem.target = self
        menu.addItem(hostToggleItem)

        disconnectItem = NSMenuItem(title: "断开远程连接", action: #selector(disconnectClient), keyEquivalent: "")
        disconnectItem.target = self
        menu.addItem(disconnectItem)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出 HGD 远程", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let host = HostViewModel.shared
        let client = ClientViewModel.shared
        statusLabelItem.title = "主机：\(host.statusTitle)"
        hostToggleItem.title = host.isRunning ? "停止主机" : "启动主机"
        hostToggleItem.isEnabled = true
        disconnectItem.isEnabled = client.isConnected || client.isBusy || client.isRetrying
    }

    // MARK: - Actions

    @objc private func showWindow() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func toggleHost() {
        let host = HostViewModel.shared
        host.isRunning ? host.stop() : host.start()
    }

    @objc private func disconnectClient() {
        ClientViewModel.shared.disconnect()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - Menus

    private func buildMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: "关于 HGD 远程", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 HGD 远程", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 HGD 远程", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let fileItem = NSMenuItem()
        mainMenu.addItem(fileItem)
        let fileMenu = NSMenu(title: "文件")
        fileItem.submenu = fileMenu
        fileMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenu.addItem(.separator())
        let closeAll = fileMenu.addItem(withTitle: "退出 HGD 远程", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        closeAll.keyEquivalentModifierMask = [.command]

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "编辑")
        editItem.submenu = editMenu
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let windowItem = NSMenuItem()
        mainMenu.addItem(windowItem)
        let windowMenu = NSMenu(title: "窗口")
        windowItem.submenu = windowMenu
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        let fullscreen = windowMenu.addItem(withTitle: "进入全屏幕", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullscreen.keyEquivalentModifierMask = [.command, .control]
        NSApp.windowsMenu = windowMenu
        NSApp.mainMenu = mainMenu
    }
}
