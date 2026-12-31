import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = Store(hidden: Store.savedHidden(), order: Store.savedOrder(), piles: Store.savedPiles())
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var subscriptions: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: ["showPercentages": true])
        item.button?.target = self
        item.button?.action = #selector(togglePanel)

        let host = NSHostingController(rootView: PanelView(store: store))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient

        // objectWillChange fires before the change lands, so hop once around the run loop.
        store.objectWillChange.map { _ in () }
            .merge(with: NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).map { _ in () })
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.updateMenuBar() }
            .store(in: &subscriptions)

        Timer.publish(every: 300, tolerance: 30, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.store.refreshAll() }
            .store(in: &subscriptions)

        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .delay(for: .seconds(5), scheduler: RunLoop.main) // give Wi-Fi time to reconnect
            .sink { [weak self] _ in self?.store.refreshAll() }
            .store(in: &subscriptions)

        updateMenuBar()
        store.refreshAll()
    }

    /// Opening the app again, from Finder or Spotlight, shows the panel.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !popover.isShown { togglePanel() }
        return false
    }

    private func updateMenuBar() {
        let readings = menuBarReadings(store)
        let summary = readings.map(\.summary).joined(separator: ", ")
        let image = readings.isEmpty
            ? NSImage(systemSymbolName: "gauge.with.dots.needle.67percent", accessibilityDescription: nil)
            : menuBarImage(readings, showsNumbers: UserDefaults.standard.bool(forKey: "showPercentages"))
        image?.accessibilityDescription = summary.isEmpty ? appName : summary
        item.button?.image = image
        item.button?.toolTip = summary.isEmpty ? appName : summary
    }

    @objc private func togglePanel() {
        guard let button = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            store.refreshAll(ifOlderThan: 60)
            NSApp.activate()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}

signal(SIGPIPE, SIG_IGN) // a CLI that quits early must not take the app down with it
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate // a weak reference; `delegate` lives until run() returns, at quit
    app.setActivationPolicy(.accessory)
    // Never shown, but without it Command-V does nothing in the key field.
    let edit = NSMenu(title: "Edit"), menu = NSMenu(), item = menu.addItem(withTitle: "Edit", action: nil, keyEquivalent: "")
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    item.submenu = edit
    app.mainMenu = menu
    withExtendedLifetime(delegate) { app.run() }
}
