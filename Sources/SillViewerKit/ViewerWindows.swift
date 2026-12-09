import AppKit
import SwiftUI
import Combine
import SillClientCore
import StreamProtocol

private enum ViewerStyle {
    static let accent = Color(red: 155/255, green: 183/255, blue: 1)
}

/// Owns every viewer window; host windows have their own lifecycle.
@MainActor public final class ViewerWindows: NSObject, NSWindowDelegate {
    private var devicesWindow: NSWindow?
    private var streams: [NSWindow: ViewerSession] = [:]
    private let browser: SillClient
    public init(localHostID: String? = nil, recognitionKey: Data? = nil) {
        if let localHostID { SillClient.viewerHostIdentity = (localHostID, recognitionKey) }
        browser = SillClient()
        super.init()
        browser.observeViewerSavedHosts()
    }

    public func showDevices() {
        if let window = devicesWindow { present(window); return }
        let window = makeWindow(title: "Your devices", size: NSSize(width: 640, height: 460))
        window.minSize = NSSize(width: 480, height: 340)
        window.setFrameAutosaveName("SillDevices")
        window.setFrameUsingName("SillDevices")
        window.contentView = NSHostingView(rootView: DevicesView(client: browser) { [weak self] device, session in
            self?.open(device: device, session: session)
        }.tint(ViewerStyle.accent))
        devicesWindow = window
        browser.startBrowsing()
        present(window)
    }
    private func open(device: ViewerDevice?, session existing: ViewerSession? = nil) {
        let session = existing ?? ViewerSession(device: device)
        let window = makeWindow(title: session.client.state.hostInfo?.name ?? session.name, size: NSSize(width: 1100, height: 720))
        window.minSize = NSSize(width: 700, height: 420)
        window.backgroundColor = .black
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.collectionBehavior.insert(.fullScreenPrimary)
        let frameName = "SillStream-\(session.client.state.hostInfo?.macID ?? device?.id ?? "address")"
        window.setFrameAutosaveName(frameName)
        window.setFrameUsingName(frameName)
        streams[window] = session
        session.window = window
        window.contentView = NSHostingView(rootView: StreamWindowView(session: session, client: session.client).tint(ViewerStyle.accent))
        present(window)
        if existing == nil { session.connect() }
    }
    private func makeWindow(title: String, size: NSSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.title = title
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }
    private func present(_ window: NSWindow) {
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        streams.removeValue(forKey: window)?.disconnect()
        if window === devicesWindow { devicesWindow = nil }
        if streams.isEmpty && devicesWindow == nil { NSApp.setActivationPolicy(.accessory) }
    }
    public func toggleExactKeys() { active?.exact.toggle() }
    public func toggleCaptureKeyboard() { active?.capture.toggle() }
    public func toggleFullScreen() { active?.window?.toggleFullScreen(nil) }
    public func disconnect() { active?.disconnect() }
    public var hasActiveStream: Bool { active != nil }
    public var exactKeys: Bool { active?.exact ?? false }
    public var capturesKeyboard: Bool { active?.capture ?? false }
    private var active: ViewerSession? { NSApp.keyWindow.flatMap { streams[$0] } }
}

@MainActor private final class ViewerSession: ObservableObject {
    let client: SillClient
    var streamView: StreamView
    @Published private(set) var renderID = UUID()
    private(set) var device: ViewerDevice?
    @Published var exact = false
    @Published var capture = false
    @Published var connecting = true
    @Published var disconnecting = false
    @Published var pairing = false
    weak var window: NSWindow?
    private var subscription: AnyCancellable?
    private var deadline: Timer?
    var name: String { device?.name ?? "New connection" }
    init(device: ViewerDevice?) {
        let client = SillClient()
        self.client = client
        client.observeViewerSavedHosts()
        streamView = StreamView(client: client)
        self.device = device
        subscription = client.$state.sink { [weak self] state in
            guard let self else { return }
            if state.connected {
                self.connecting = false; self.pairing = false; self.deadline?.invalidate()
                self.window?.title = state.hostInfo?.name ?? self.name
                if let info = state.hostInfo {
                    if self.device == nil {
                        self.device = ViewerDevice(id: info.macID, name: info.name, platform: info.os)
                        self.window?.setFrameAutosaveName("SillStream-\(info.macID)")
                    }
                    UserDefaults.standard.set(info.os, forKey: "ViewerPlatform-\(info.macID)")
                }
            }
            if state.pairingHost != nil { self.pairing = true; self.connecting = false }
            if case .failed = state.pairing { self.connecting = false }
            let status = state.status.lowercased()
            if status.contains("failed") || status.contains("disconnected") || status.contains("refused") { self.connecting = false }
        }
    }
    func connect() {
        guard !disconnecting else { return }
        streamView.stop()
        streamView = StreamView(client: client)
        renderID = UUID()
        connecting = true
        guard let device else { connecting = false; pairing = true; return }
        // The browser's IDs describe its discoveries; a separate session resolves the saved identity
        // or waits for its own Bonjour snapshot before using an unsaved service ID.
        if device.nearbyID != nil {
            client.startBrowsing()
            waitForNearby(device, until: Date().addingTimeInterval(8))
        } else { client.connectSaved(device.id) }
        deadline?.invalidate()
        deadline = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.connecting = false }
        }
    }
    private func waitForNearby(_ device: ViewerDevice, until: Date) {
        if let host = client.state.hosts.first(where: { $0.savedID == device.id || $0.id == device.nearbyID }) {
            client.connect(hostID: host.id); return
        }
        guard Date() < until else { connecting = false; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.connecting else { return }
            self.waitForNearby(device, until: until)
        }
    }
    func disconnect() {
        deadline?.invalidate(); connecting = false; capture = false
        client.cancelPairing()
        NotificationCenter.default.post(name: StreamView.willDisconnect, object: client)
        disconnecting = true
        client.synchronizeInput { [weak self, client] _ in
            client.disconnect()
            DispatchQueue.main.async { self?.disconnecting = false }
        }
    }
    deinit { deadline?.invalidate() }
}

private struct DevicesView: View {
    @ObservedObject var client: SillClient
    let connect: (ViewerDevice?, ViewerSession?) -> Void
    @State private var adding = false
    @State private var addressSession = ViewerSession(device: nil)
    private var devices: [ViewerDevice] {
        ViewerDevices.merge(nearby: client.state.hosts.map {
            ViewerDevice(id: $0.savedID ?? $0.id, name: $0.name, nearbyID: $0.route == "remote" ? nil : $0.id)
        }, saved: client.viewerSavedHosts.map {
            ViewerDevice(id: $0.id, name: $0.name, lastConnected: $0.lastConnected,
                         platform: UserDefaults.standard.string(forKey: "ViewerPlatform-\($0.id)"))
        }, ownID: SillClient.localHost.id, allowSelf: SillClient.allowSelf)
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Your devices").font(.system(size: 28, weight: .bold))
                if devices.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "laptopcomputer.and.arrow.down").font(.system(size: 48, weight: .light)).foregroundStyle(ViewerStyle.accent)
                        Text("Devices running Sill nearby will appear here.").foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity).padding(.vertical, 20)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 16)], spacing: 16) {
                    ForEach(devices) { device in
                        VStack(alignment: .leading, spacing: 14) {
                            Image(systemName: ViewerDevices.symbol(platform: device.platform)).font(.system(size: 30)).foregroundStyle(ViewerStyle.accent)
                            Text(device.name).font(.headline).lineLimit(1)
                            Text(stateLine(device)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            Button("Connect") { connect(device, nil) }.buttonStyle(.borderedProminent)
                        }.frame(maxWidth: .infinity, minHeight: 140, alignment: .leading).padding(20)
                            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                    }
                    Button { addressSession = ViewerSession(device: nil); adding = true } label: {
                        VStack(spacing: 12) {
                            Image(systemName: "plus.circle").font(.system(size: 30, weight: .light))
                            Text("Add by address").font(.headline)
                        }.frame(maxWidth: .infinity, minHeight: 140).padding(20)
                            .background(RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [5])))
                    }.buttonStyle(.plain).foregroundStyle(ViewerStyle.accent)
                }
            }.padding(28)
        }.background(Color(nsColor: .windowBackgroundColor))
            .sheet(isPresented: $adding) {
                PairingSheet(client: addressSession.client, cancel: { adding = false; addressSession.disconnect() }, submitted: {})
                    .onReceive(addressSession.client.$state) { state in
                        if state.connected {
                            adding = false
                            connect(nil, addressSession)
                        }
                    }
            }
    }
    private func stateLine(_ device: ViewerDevice) -> String {
        if device.nearbyID != nil { return "Online nearby" }
        if let date = device.lastConnected { return "Saved, last connected \(date.formatted(.relative(presentation: .named)))" }
        return "Saved"
    }
}

private struct PairingSheet: View {
    @ObservedObject var client: SillClient
    let cancel: () -> Void
    let submitted: () -> Void
    @State private var address = ""
    @State private var code = ""
    @State private var error = ""
    private var busy: Bool { if case .working = client.state.pairing { return true }; return false }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(client.state.pairingHost.map { "Pair with \($0)" } ?? "Add by address").font(.title2.bold())
            Text("Enter the address and the code shown in Sill on your device.").foregroundStyle(.secondary)
            if client.state.pairingHost == nil {
                TextField("Address or sill pairing link", text: $address).textFieldStyle(.roundedBorder).disabled(busy)
            }
            TextField("000 000 000 000", text: $code).disabled(busy).font(.system(.title3, design: .monospaced)).monospacedDigit().textFieldStyle(.roundedBorder)
                .onChange(of: code) { _, value in code = ViewerDevices.pairingCode(value) }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            switch client.state.pairing {
            case .working(let message): HStack { ProgressView().controlSize(.small); Text(message) }
            case .failed(let message): Text(message).foregroundStyle(.red)
            default: EmptyView()
            }
            HStack {
                Button("Cancel") { client.cancelPairing(); cancel() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Connect", action: submit).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(busy)
            }
        }.padding(28).frame(width: 400)
    }
    private func submit() {
        do {
            error = ""
            if address.lowercased().hasPrefix("sill:") { client.pair(link: try PairLink.parse(address).get()) }
            else {
                guard code.filter(\.isNumber).count == 12 else { error = "Enter all 12 digits of the pairing code."; return }
                if client.state.pairingHost != nil { client.pairHome(code: code) }
                else {
                    _ = try AddressParser.parse(address).get()
                    client.pair(code: code, address: address)
                }
            }
            submitted()
        } catch { self.error = String(describing: error) }
    }
}

private struct StreamWindowView: View {
    @ObservedObject var session: ViewerSession
    @ObservedObject var client: SillClient
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var toolbarVisible = true
    @State private var toolbarHovered = false
    @State private var hideTask: Task<Void, Never>?
    var body: some View {
        ZStack(alignment: .top) {
            Color.black
            if client.state.connected || session.connecting {
                StreamSurface(view: session.streamView, exact: session.exact, capture: $session.capture)
                    .id(session.renderID)
                    .onContinuousHover { phase in
                        if case .active(let point) = phase, point.y < 100 { revealToolbar() }
                    }
            }
            if client.state.connected {
                controls.padding(.top, 36).padding(.horizontal, 12)
                    .opacity(reduceMotion || toolbarVisible ? 1 : 0)
                    .allowsHitTesting(reduceMotion || toolbarVisible)
                    .onHover { toolbarHovered = $0; revealToolbar() }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: toolbarVisible)
            } else {
                VStack(spacing: 18) {
                    if session.connecting {
                        ProgressView().controlSize(.large)
                        Text("Connecting to \(session.name)…").font(.title3)
                    } else {
                        Image(systemName: "network.slash").font(.system(size: 40, weight: .light)).foregroundStyle(.secondary)
                        Text("Connection ended").font(.title2.bold())
                        Text(client.state.status).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        HStack {
                            Button("Reconnect") { session.connect() }.buttonStyle(.borderedProminent).disabled(session.disconnecting)
                            Button("Close") { session.window?.close() }
                        }
                    }
                }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.foregroundStyle(.white).ignoresSafeArea()
            .sheet(isPresented: $session.pairing) {
                PairingSheet(client: client, cancel: { session.pairing = false; session.disconnect() }, submitted: { session.connecting = true })
                    .tint(ViewerStyle.accent).foregroundStyle(.primary)
            }
            .onAppear { if client.state.connected { revealToolbar() } }
            .onChange(of: client.state.connected) { _, connected in if connected { revealToolbar() } }
            .onDisappear { hideTask?.cancel() }
    }
    private var controls: some View {
        HStack(spacing: 12) {
            Menu("Source") {
                Button("Desktop") { client.selectSource(.desktop) }
                ForEach(client.state.windows) { window in
                    Button("\(window.appName): \(window.title)") { client.selectSource(.window(window.id)) }
                }
                Button("Next display") { client.nextDisplay() }
            }.fixedSize()
            Divider().frame(height: 20)
            Picker("Keys", selection: $session.exact) {
                Text("Shortcuts").tag(false)
                Text("Exact").tag(true)
            }.pickerStyle(.segmented).frame(width: 145).help("Choose shortcut mapping or exact physical keys")
            Toggle(isOn: $session.capture) { Image(systemName: "keyboard").accessibilityLabel("Capture keyboard") }.toggleStyle(.button).help("Capture keyboard · Control–Option to release")
            Button { session.window?.toggleFullScreen(nil) } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }.help("Full Screen")
            HStack(spacing: 5) {
                Circle().fill(chipColor).frame(width: 6, height: 6)
                Text(client.state.stats?.rttMs.map { "\($0) ms" } ?? "— ms").font(.caption.monospacedDigit())
            }.accessibilityLabel("Round trip time")
            Button { session.disconnect() } label: { Image(systemName: "xmark.circle.fill") }.help("Disconnect")
        }.buttonStyle(.borderless).padding(.horizontal, 18).padding(.vertical, 12)
            .background(.ultraThinMaterial, in: Capsule()).environment(\.colorScheme, .dark)
    }
    private var chipColor: Color {
        switch ConnectionQuality(rtt: client.state.stats?.rttMs) {
        case .unknown: return .gray
        case .green: return .green
        case .amber: return .orange
        case .red: return .red
        }
    }
    private func revealToolbar() {
        toolbarVisible = true
        hideTask?.cancel()
        guard !reduceMotion else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            if !toolbarHovered { toolbarVisible = false }
        }
    }
}

private struct StreamSurface: NSViewRepresentable {
    let view: StreamView
    let exact: Bool
    @Binding var capture: Bool
    func makeNSView(context: Context) -> StreamView { view }
    func updateNSView(_ view: StreamView, context: Context) {
        view.exact = exact
        view.captureReleased = { capture = false }
        view.captureWanted = capture
    }
    // The session owns renderer cleanup. Dismantling an old surface after reconnect must
    // never clear callbacks that the replacement renderer just installed on the same client.
}
