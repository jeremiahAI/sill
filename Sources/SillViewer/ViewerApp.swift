import SwiftUI
import AppKit
import Combine
import SillClientCore
import StreamProtocol

@main enum ViewerEntry {
    static func main() {
        if CommandLine.arguments.dropFirst().first == "test" { Headless.run(); return }
        ViewerApp.main()
    }
}

struct ViewerApp: App {
    @StateObject private var client = SillClient()
    var body: some Scene {
        Window("Sill Viewer", id: "viewer") { ViewerRoot(client: client).frame(minWidth: 760,minHeight: 480) }
    }
}

struct ViewerRoot: View {
    @ObservedObject var client: SillClient
    @State private var address = ""
    @State private var code = ""
    @State private var pairing = false
    @State private var error = ""
    @State private var exact = false
    @State private var capture = false
    var body: some View {
        VStack(spacing: 0) {
            if client.state.connected {
                StreamSurface(client: client, exact: exact, capture: $capture)
            } else {
                List {
                    Section("Nearby hosts") {
                        ForEach(client.state.hosts) { host in
                            Button(host.name) { client.connect(hostID: host.id) }
                        }
                    }
                    Section("Saved hosts") {
                        ForEach(client.savedHosts, id: \.id) { host in
                            Button(host.name) { client.connectSaved(host.id) }
                        }
                    }
                    Button("Connect to address…") { pairing = true }
                }
            }
            HStack { Text(client.state.status); Spacer(); Text(error).foregroundStyle(.red) }.padding(8)
        }
        .toolbar {
            if client.state.connected {
                Menu("Source") {
                    Button("Desktop") { client.selectSource(.desktop) }
                    ForEach(client.state.windows) { window in
                        Button("\(window.appName): \(window.title)") { client.selectSource(.window(window.id)) }
                    }
                    Button("Next display") { client.nextDisplay() }
                }
                Toggle("Exact keys",isOn: $exact)
                Toggle("Capture keyboard",isOn: $capture)
                Button("Disconnect") {
                    capture = false
                    NotificationCenter.default.post(name: StreamView.willDisconnect, object: client)
                    client.synchronizeInput { _ in client.disconnect() }
                }
            } else { Button("Connect to address…") { pairing = true } }
        }
        .sheet(isPresented: $pairing) {
            VStack(alignment: .leading,spacing: 14) {
                Text("Connect to a Sill host").font(.headline)
                if let host = client.state.pairingHost { Text("Enter the code shown by \(host), or paste its pairing link.") }
                TextField("Address or sill pairing link",text: $address).disabled(pairingBusy)
                TextField("12-digit pairing code (if required)",text: $code).disabled(pairingBusy)
                Text(pairingStatus).font(.caption)
                Text(error).foregroundStyle(.red)
                HStack {
                    Button("Cancel") { client.cancelPairing(); pairing = false }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Connect") { connect() }.keyboardShortcut(.defaultAction).disabled(pairingBusy)
                }
            }.padding(24).frame(width: 420)
        }
        .onChange(of: client.state.pairingHost) { _, host in
            if host != nil { address = ""; code = ""; pairing = true }
        }
        .onOpenURL { url in address = url.absoluteString; pairing = true }
        .onChange(of: client.state.connected) { _, connected in if connected { pairing = false } }
        .onAppear { client.startBrowsing() }
    }
    private var pairingBusy: Bool {
        if case .working = client.state.pairing { return true }
        return false
    }
    private var pairingStatus: String {
        switch client.state.pairing {
        case .idle: return client.state.pairingHost == nil ? "Enter a pairing code if the host requires one." : client.state.status
        case .working(let message), .failed(let message): return message
        case .paired(let name): return "Paired with \(name)."
        }
    }
    private func connect() {
        do {
            if address.lowercased().hasPrefix("sill:") {
                let link = try PairLink.parse(address).get()
                client.pair(link: link)
            } else if client.state.pairingHost != nil {
                client.pairHome(code: code)
            } else if !code.isEmpty {
                client.pair(code: code,address: address)
            } else { try client.connect(address: address); pairing = false }
            error = ""
        } catch { self.error = String(describing: error) }
    }
}

struct StreamSurface: NSViewRepresentable {
    let client: SillClient
    let exact: Bool
    @Binding var capture: Bool
    func makeNSView(context: Context) -> StreamView { StreamView(client: client) }
    func updateNSView(_ view: StreamView,context: Context) {
        view.exact = exact
        view.captureReleased = { capture = false }
        view.captureWanted = capture
    }
    static func dismantleNSView(_ view: StreamView,coordinator: ()) {
        view.stop()
        if view.client.state.connected {
            let client = view.client
            client.synchronizeInput { _ in client.disconnect() }
        }
    }
}
