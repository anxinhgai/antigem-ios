// Swift 5 · iOS 15.0+ · Chat screen
// Android equivalent: ui/chat (Compose LazyColumn + tool cards + model picker).
// Same reading order: reversed scroll, tool steps collapsed above the text,
// one input bar pinned to the bottom with a stop button while streaming.

import SwiftUI

struct ChatView: View {
    @EnvironmentObject private var runtime: AgentRuntime
    @EnvironmentObject private var bridge: BridgeClient
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.colorScheme) private var scheme

    @State private var draft: String = ""
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            statusStrip
            transcript
            inputBar
        }
        .background(Theme.surface(scheme).edgesIgnoringSafeArea(.all))
        .navigationTitle("AntiGem")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button {
                    runtime.newConversation()
                } label: {
                    Image(systemName: "square.and.pencil")
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Section("Model") {
                        ForEach(["claude-sonnet-4-5", "claude-opus-4-1", "deepseek-chat", "gpt-5-codex"], id: \.self) { id in
                            Button {
                                settings.modelID = id
                            } label: {
                                if settings.modelID == id {
                                    Label(id, systemImage: "checkmark")
                                } else {
                                    Text(id)
                                }
                            }
                        }
                    }
                    Section("Provider") {
                        ForEach(LLMProvider.allCases) { provider in
                            Button(provider.label) { settings.provider = provider.rawValue }
                        }
                    }
                } label: {
                    Image(systemName: "cpu")
                }
            }
        }
    }

    private var statusStrip: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(bridge.reachable ? Color.green : Color.orange)
                .frame(width: 7, height: 7)
            Text(bridge.reachable
                 ? "bridge · \(bridge.health?.version ?? "ok")"
                 : "bridge offline · \(settings.bridgeURLString)")
                .font(Theme.mono(11))
                .foregroundColor(Theme.dimText(scheme))
            Spacer()
            Text(settings.modelID)
                .font(Theme.mono(11))
                .foregroundColor(Theme.dimText(scheme))
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Theme.elevated(scheme))
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if runtime.messages.isEmpty {
                        emptyState
                    }
                    ForEach(runtime.messages) { message in
                        MessageRow(message: message, scheme: scheme)
                            .id(message.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .onChange(of: runtime.messages.last?.text) { _ in
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No conversation yet")
                .font(.system(size: 15, weight: .semibold))
            Text("The agent runs natively on this device: it reads and writes \(settings.workspacePath) and calls the model directly. Terminal and editor are on the other tabs.")
                .font(.system(size: 13))
                .foregroundColor(Theme.dimText(scheme))
        }
        .padding(.top, 24)
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            // iOS 15 has no growing TextField (`TextField(axis:)` is 16+), so the
            // input is a single-line field. Vertical growth is an optional
            // upgrade gated on #available, not a hard dependency.
            TextField("Ask, or describe what to build", text: $draft)
                .font(.system(size: 15))
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Theme.elevated(scheme))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .focused($inputFocused)
                .disabled(runtime.isRunning)

            Button {
                if runtime.isRunning {
                    runtime.stop()
                } else {
                    let text = draft
                    draft = ""
                    runtime.send(text)
                }
            } label: {
                Image(systemName: runtime.isRunning ? "stop.fill" : "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 34, height: 34)
                    .background(runtime.isRunning ? Color.red : Theme.accent)
                    .clipShape(Circle())
            }
            .disabled(!runtime.isRunning && draft.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.surface(scheme))
    }
}

private struct MessageRow: View {
    let message: ChatMessage
    let scheme: ColorScheme
    @State private var stepsExpanded = false

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 40) }

            VStack(alignment: .leading, spacing: 6) {
                if !message.steps.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.12)) { stepsExpanded.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: stepsExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                            Text("\(message.steps.count) steps")
                                .font(Theme.mono(11))
                        }
                        .foregroundColor(Theme.dimText(scheme))
                    }
                    .buttonStyle(.plain)

                    if stepsExpanded {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(message.steps) { step in
                                HStack(alignment: .top, spacing: 5) {
                                    Text(symbol(for: step.kind))
                                        .font(Theme.mono(10))
                                        .foregroundColor(Theme.accent)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(step.title)
                                            .font(Theme.mono(11))
                                            .foregroundColor(Theme.dimText(scheme))
                                        if !step.detail.isEmpty {
                                            Text(step.detail)
                                                .font(Theme.mono(10))
                                                .foregroundColor(Theme.dimText(scheme).opacity(0.7))
                                                .lineLimit(3)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(8)
                        .background(Theme.elevated(scheme))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }

                if !message.text.isEmpty {
                    Text(message.text)
                        .font(.system(size: 15))
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(message.role == .user ? Theme.accentSoft.opacity(0.25) : Theme.elevated(scheme))
                        .foregroundColor(.primary)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                if message.isStreaming && message.text.isEmpty {
                    HStack(spacing: 4) {
                        ProgressView().scaleEffect(0.6)
                        Text("thinking")
                            .font(Theme.mono(11))
                            .foregroundColor(Theme.dimText(scheme))
                    }
                }
            }

            if message.role != .user { Spacer(minLength: 40) }
        }
    }

    private func symbol(for kind: AgentStep.Kind) -> String {
        switch kind {
        case .thinking: return "○"
        case .tool: return "▸"
        case .edit: return "✎"
        case .result: return "←"
        }
    }
}
