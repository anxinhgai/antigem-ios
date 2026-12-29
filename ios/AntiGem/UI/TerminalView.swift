// Swift 5 · iOS 15.0+ · Terminal
// Android equivalent: termux-terminal-emulator (real xterm-256colour widget
// over a pty). iOS has no fork/exec of a Linux shell, so this is a socket
// terminal: the bridge owns the pty, this view renders the stream and sends
// keystrokes back over a WebSocket. Full port notes in PORTING.md / "exec".

import SwiftUI
import Combine

final class TerminalSession: ObservableObject {
    @Published private(set) var scrollback: String = ""
    @Published private(set) var connected = false
    @Published private(set) var statusLine = "disconnected"

    private var socket: URLSessionWebSocketTask?
    private var receiveLoop: Task<Void, Never>?
    private let capacity = 200_000

    func connect(baseURL: URL) {
        disconnect()
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return }
        components.scheme = (components.scheme == "https") ? "wss" : "ws"
        components.path = "/api/ios/term"

        guard let url = components.url else { return }
        let task = URLSession.shared.webSocketTask(with: url)
        socket = task
        task.resume()
        connected = true
        statusLine = "connecting to \(url.host ?? "?")"

        receiveLoop = Task { [weak self] in
            guard let self = self else { return }
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    switch message {
                    case .string(let text):
                        self.append(text)
                    case .data(let data):
                        self.append(String(decoding: data, as: UTF8.self))
                    @unknown default:
                        break
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.statusLine = "closed: \(error.localizedDescription)"
                        self.connected = false
                    }
                    break
                }
            }
        }
    }

    func send(_ text: String) {
        guard let socket = socket, connected else { return }
        socket.send(.string(text)) { error in
            guard let error = error else { return }
            DispatchQueue.main.async {
                self.statusLine = "send failed: \(error.localizedDescription)"
            }
        }
    }

    func send(bytes: [UInt8]) {
        guard let socket = socket, connected else { return }
        socket.send(.data(Data(bytes))) { _ in }
    }

    func disconnect() {
        receiveLoop?.cancel()
        receiveLoop = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        connected = false
    }

    private func append(_ chunk: String) {
        // Ring-buffer by character budget: an agent that cats a build log will
        // otherwise grow this string until the app is killed for memory.
        var next = scrollback + chunk
        if next.count > capacity {
            next = String(next.suffix(capacity))
        }
        let value = next
        // receive() delivers off the main thread; @Published must not be
        // poked from there or SwiftUI logs mutation-during-update warnings.
        if Thread.isMainThread {
            scrollback = value
        } else {
            DispatchQueue.main.async { self.scrollback = value }
        }
    }
}

struct TerminalView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.colorScheme) private var scheme
    @StateObject private var session = TerminalSession()
    @State private var command: String = ""
    @State private var autoScroll = true

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(session.scrollback.isEmpty ? "— not connected —" : session.scrollback)
                        .font(Theme.mono(12))
                        .foregroundColor(session.scrollback.isEmpty ? Theme.dimText(scheme) : .green)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .id("tail")
                }
                .background(Color.black.edgesIgnoringSafeArea(.all))
                .onChange(of: session.scrollback) { _ in
                    if autoScroll { proxy.scrollTo("tail", anchor: .bottom) }
                }
            }

            keyRow

            HStack(spacing: 8) {
                Text("$")
                    .font(Theme.mono(13, weight: .bold))
                    .foregroundColor(.green)
                TextField("command", text: $command)
                    .font(Theme.mono(13))
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .onSubmit(submit)
                Button(action: submit) {
                    Image(systemName: "return")
                        .foregroundColor(Theme.accent)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Theme.elevated(scheme))
        }
        .navigationTitle("Terminal")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 14) {
                    Text(session.statusLine)
                        .font(Theme.mono(10))
                        .foregroundColor(Theme.dimText(scheme))
                    Button {
                        if session.connected {
                            session.disconnect()
                        } else {
                            session.connect(baseURL: settings.bridgeURL)
                        }
                    } label: {
                        Image(systemName: session.connected ? "bolt.slash" : "bolt.fill")
                    }
                }
            }
        }
        .onDisappear { session.disconnect() }
    }

    private var keyRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(["TAB", "CTRL-C", "CTRL-D", "ESC", "↑", "↓", "←", "→", "|"], id: \.self) { key in
                    Button(key) {
                        session.send(Self.escape(key))
                    }
                    .font(Theme.mono(11, weight: .semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Theme.elevated(scheme))
                    .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }

    private func submit() {
        guard !command.isEmpty else { return }
        session.send(command + "\n")
        command = ""
    }

    /// Terminal control sequences. iOS keyboards have no Esc/Ctrl, so the row
    /// above is the only way to interrupt a running agent CLI.
    static func escape(_ key: String) -> String {
        switch key {
        case "TAB": return "\u{09}"
        case "ESC": return "\u{1B}"
        case "CTRL-C": return "\u{03}"
        case "CTRL-D": return "\u{04}"
        case "↑": return "\u{1B}[A"
        case "↓": return "\u{1B}[B"
        case "→": return "\u{1B}[C"
        case "←": return "\u{1B}[D"
        default: return key
        }
    }
}
