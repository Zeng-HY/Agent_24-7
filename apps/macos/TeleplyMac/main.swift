import AppKit
import ServiceManagement
import WebKit

func label(_ key: String) -> String { NSLocalizedString(key, comment: "") }

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    let backend = BackendRunner()
    var healthy = false
    private var terminationSignal: DispatchSourceSignal?
    private var monitor: Task<Void, Never>?
    private var status: NSStatusItem!
    private var loginItem: NSMenuItem!
    private var window: NSWindow!
    private var web: WKWebView!
    private var ready = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { Task { @MainActor in NSApp.terminate(nil) } }
        source.resume()
        terminationSignal = source
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(named: "MenuTemplate")
        status.button?.image?.isTemplate = true
        let menu = NSMenu()
        for (key, action) in [("open", #selector(show)), ("report", #selector(report)), ("access", #selector(access)),
                              ("login", #selector(toggleLogin)), ("rebind", #selector(rebind)), ("quit", #selector(quit))] {
            let item = menu.addItem(withTitle: label(key), action: action, keyEquivalent: "")
            item.target = self
            if key == "login" { loginItem = item }
        }
        status.menu = menu
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(LocalPage(), forURLScheme: "teleply")
        web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 660),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        window.title = "Teleply"
        window.center()
        web.load(URLRequest(url: LocalPage.start))
        if CommandLine.arguments.contains("--show") { show() }
        do { try backend.start() } catch { NSLog("Backend launch: %@", error.localizedDescription) }
        monitor = Task {
            while !Task.isCancelled {
                healthy = await backend.healthy()
                await refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func refresh() async {
        let state = healthy ? "online" : (backend.running ? "starting" : "offline")
        status.button?.contentTintColor = healthy ? .systemGreen : (backend.running ? .systemYellow : .systemGray)
        status.button?.toolTip = label(state)
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        guard ready else { return }
        let model: [String: Any] = ["page": "status", "name": ProcessInfo.processInfo.hostName,
                                    "state": label(state), "online": healthy,
                                    "detail": label(AccessibilityHelper.trusted ? "granted" : "missing"),
                                    "agents": [], "retryVisible": !backend.running, "startup": loginItem.state == .on]
        do {
            let actions = ["access": label("access"), "report": label("report"), "rebind": label("rebind")]
            _ = try await web.callAsyncJavaScript("""
                window.render(model);
                const main = document.getElementById('statusView');
                const sectionLabel = main.querySelector('.section-label');
                const agentCard = main.querySelector('.agent-card');
                const hasAgents = Array.isArray(model.agents) && model.agents.length > 0;
                if (sectionLabel) {
                    sectionLabel.textContent = agentsLabel;
                    sectionLabel.hidden = !hasAgents;
                }
                if (agentCard) agentCard.hidden = !hasAgents;
                if (!document.getElementById('macActions')) {
                    const group = document.createElement('section');
                    group.id = 'macActions';
                    group.className = 'tp-card';
                    for (const action of ['access', 'report', 'rebind']) {
                        const button = document.createElement('button');
                        button.className = 'menu-row';
                        button.dataset.action = action;
                        button.textContent = actions[action];
                        group.append(button);
                    }
                    main.append(group);
                }
                const retry = document.getElementById('mainAction');
                if (model.retryVisible) retry.textContent = retryLabel;
                return true;
                """, arguments: ["model": model, "actions": actions, "retryLabel": label("retry"), "agentsLabel": label("agents")],
                in: nil, contentWorld: .page)
            if let pngPath = ProcessInfo.processInfo.environment["TELEPLY_SHOT_PNG"],
               let image = try? await web.takeSnapshot(configuration: nil),
               let tiff = image.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: URL(fileURLWithPath: pngPath), options: .atomic)
            }
            if let path = ProcessInfo.processInfo.environment["TELEPLY_SHOT_READY"] {
                try String(window.windowNumber).write(toFile: path, atomically: true, encoding: .utf8)
                if healthy { try "ok".write(toFile: path + ".healthy", atomically: true, encoding: .utf8) }
            }
        } catch { NSLog("Status page: %@", error.localizedDescription) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { ready = true }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if action.request.url == LocalPage.start && action.targetFrame?.isMainFrame == true {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        guard action.sourceFrame.isMainFrame, action.sourceFrame.request.url == LocalPage.start,
              let url = action.request.url, url.scheme == "agentremote-action" else { return }
        switch url.host {
        case "bind", "rebind": rebind()
        case "retry": do { try backend.start() } catch { NSAlert(error: error).runModal() }
        case "access": access()
        case "report": report()
        case "startup": toggleLogin()
        case "quit": quit()
        default: break
        }
    }

    @objc func show() { NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil) }
    @objc func report() { AccessibilityHelper.export(healthy: healthy, backend: backend) }
    @objc func access() { AccessibilityHelper.openSettings() }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func rebind() {
        do {
            try backend.rebind { [weak self] approved in
                guard let self else { return }
                if approved {
                    self.backend.stop()
                    do { try self.backend.start() } catch { NSAlert(error: error).runModal() }
                } else {
                    let alert = NSAlert()
                    alert.messageText = label("bindFailed")
                    alert.runModal()
                }
            }
            show()
        } catch { NSAlert(error: error).runModal() }
    }
    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { NSAlert(error: error).runModal() }
    }
    func applicationWillTerminate(_ notification: Notification) { monitor?.cancel(); backend.cancelBinding(); backend.stop() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
