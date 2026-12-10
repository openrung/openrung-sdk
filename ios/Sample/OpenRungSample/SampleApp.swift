// SPDX-License-Identifier: MPL-2.0

import OpenRung
import SwiftUI

/// Everything an application does with the SDK, on one screen: declare hosts, start it, send a
/// request through a session the helper was applied to, and show the state.
///
/// It can be driven without touching the screen, with launch arguments:
///
///     xcrun simctl launch --console booted org.openrung.sdk.sample \
///         -hosts example.org -mode auto -url https://example.org/ -telemetry NO
///
/// With `-url` it starts the SDK and fetches once. Every line it shows is also printed.
@main
struct SampleApp: App {
    @StateObject private var model = SampleModel()

    var body: some Scene {
        WindowGroup {
            SampleView(model: model)
                .task { await model.followState() }
                .task { await model.runLaunchArguments() }
        }
    }
}

@MainActor
final class SampleModel: ObservableObject {
    @Published var hosts = "example.org"
    @Published var mode = OpenRungMode.auto
    @Published var url = "https://example.org/"
    @Published var telemetry = true
    @Published var state = OpenRung.state
    @Published var lines: [String] = []

    func followState() async {
        for await state in OpenRung.states {
            self.state = state
            show("state: \(state.rawValue)")
        }
    }

    func runLaunchArguments() async {
        let arguments = UserDefaults.standard
        if let hosts = arguments.string(forKey: "hosts") { self.hosts = hosts }
        if let mode = arguments.string(forKey: "mode").flatMap(OpenRungMode.init(rawValue:)) { self.mode = mode }
        if arguments.object(forKey: "telemetry") != nil { telemetry = arguments.bool(forKey: "telemetry") }
        guard let url = arguments.string(forKey: "url") else { return }
        self.url = url
        start()
        await fetch()
    }

    func start() {
        let declared = hosts.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" }).map(String.init)
        let config = OpenRungConfig(hosts: declared, mode: mode, telemetry: telemetry) { [weak self] line in
            // The logger runs on a queue of the SDK's. A released application leaves it unset.
            Task { @MainActor in self?.show("sdk: \(line)") }
        }
        do {
            let running = try OpenRung.start(config)
            show(running ? "started in \(mode.rawValue): \(declared.joined(separator: ", "))" : "the SDK cannot run here; connections go direct")
        } catch {
            show("refused: \(error.localizedDescription)")
        }
    }

    func stop() {
        OpenRung.stop()
        show("stopped")
    }

    func fetch() async {
        guard let target = URL(string: url) else {
            show("not a URL: \(url)")
            return
        }
        // A session keeps the proxy configuration it was created with, so the sample makes one
        // for every request and follows whatever mode the SDK is in now. An application makes
        // its sessions once, after it has started the SDK.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.openRung()
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let watch = RequestWatch()
        let began = Date()
        do {
            let (data, response) = try await session.data(from: target, delegate: watch)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let milliseconds = Int(Date().timeIntervalSince(began) * 1000)
            show("HTTP \(status) \(watch.summary), \(data.count) bytes, \(milliseconds) ms")
            if data.count <= 200, let text = String(data: data, encoding: .utf8) {
                show(text.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        } catch {
            // Only a TLS handshake failure for a declared host is passed on; the SDK ignores
            // every other error. Nothing is retried.
            OpenRung.reportFailure(error)
            let milliseconds = Int(Date().timeIntervalSince(began) * 1000)
            show("failed after \(milliseconds) ms: \(error.localizedDescription) (\((error as NSError).code))")
        }
    }

    func show(_ line: String) {
        print("OpenRungSample: \(line)")
        lines.append(line)
    }
}

/// Notes how a request travelled, from its metrics.
private final class RequestWatch: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""

    var summary: String { lock.withLock { text } }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let last = metrics.transactionMetrics.last else { return }
        let path = last.isProxyConnection ? "through the SDK's proxy" : "outside the SDK"
        lock.withLock { text = "over \(last.networkProtocolName ?? "?"), \(path)" }
    }
}

struct SampleView: View {
    @ObservedObject var model: SampleModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("State: \(model.state.rawValue)")
                .font(.headline)
                .accessibilityIdentifier("state")
            TextField("Declared hosts", text: $model.hosts)
                .accessibilityIdentifier("hosts")
            Picker("Mode", selection: $model.mode) {
                ForEach(OpenRungMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("Telemetry", isOn: $model.telemetry)
            TextField("URL", text: $model.url)
                .keyboardType(.URL)
                .accessibilityIdentifier("url")
            HStack {
                Button("Start") { model.start() }
                Button("Stop") { model.stop() }
                Button("Fetch") { Task { await model.fetch() } }
            }
            .buttonStyle(.bordered)
            ScrollView {
                Text(model.lines.joined(separator: "\n"))
                    .font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("log")
            }
        }
        .textFieldStyle(.roundedBorder)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .padding()
    }
}
