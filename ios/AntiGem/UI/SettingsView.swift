// Swift 5 · iOS 15.0+ · Setup screen
// Android equivalent: ui/settings + ui/onboarding, plus one screen iOS needs that
// Android does not: a diagnostics panel, because on a TrollStore build "is this
// app actually unsandboxed?" is the first question every bug report starts with.

import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var bridge: BridgeClient
    @Environment(\.colorScheme) private var scheme

    @State private var anthropicKey: String = Keychain.get(KeychainAccount.anthropic) ?? ""
    @State private var openAIKey: String = Keychain.get(KeychainAccount.openaiCompatible) ?? ""
    @State private var diag: [DiagnosticRow] = []
    @State private var checking = false

    var body: some View {
        Form {
            Section(header: Text("Bridge")) {
                HStack {
                    Text("Server")
                    Spacer()
                    TextField("http://127.0.0.1:8422", text: $settings.bridgeURLString)
                        .multilineTextAlignment(.trailing)
                        .font(Theme.mono(12))
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }
                Toggle("Start bridge with app", isOn: $settings.autoStartBridge)
                Button {
                    Task {
                        checking = true
                        await bridge.checkHealth()
                        checking = false
                    }
                } label: {
                    HStack {
                        Text("Check connection")
                        Spacer()
                        if checking {
                            ProgressView()
                        } else {
                            Text(bridge.reachable ? "online" : "offline")
                                .foregroundColor(bridge.reachable ? .green : .orange)
                        }
                    }
                }
                if let error = bridge.lastError {
                    Text(error)
                        .font(Theme.mono(10))
                        .foregroundColor(.orange)
                }
            }

            Section(header: Text("Agent"), footer: Text("Keys live in the Keychain, not in preferences. They are never sent anywhere except the provider you pick.")) {
                Picker("Provider", selection: $settings.provider) {
                    ForEach(LLMProvider.allCases) { provider in
                        Text(provider.label).tag(provider.rawValue)
                    }
                }
                HStack {
                    Text("Model")
                    Spacer()
                    TextField("claude-sonnet-4-5", text: $settings.modelID)
                        .multilineTextAlignment(.trailing)
                        .font(Theme.mono(12))
                        .autocapitalization(.none)
                }
                SecureField("Anthropic API key", text: $anthropicKey)
                    .onChange(of: anthropicKey) { Keychain.set($0, for: KeychainAccount.anthropic) }
                SecureField("OpenAI-compatible key", text: $openAIKey)
                    .onChange(of: openAIKey) { Keychain.set($0, for: KeychainAccount.openaiCompatible) }
            }

            Section(header: Text("Appearance")) {
                Picker("Theme", selection: $settings.appearance) {
                    ForEach(Appearance.allCases) { style in
                        Text(style.label).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                HStack {
                    Text("Code size")
                    Slider(value: $settings.fontSize, in: 10...20, step: 1)
                    Text("\(Int(settings.fontSize))")
                        .font(Theme.mono(12))
                        .frame(width: 22)
                }
            }

            Section(header: Text("Storage")) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Workspace")
                        .font(.system(size: 13))
                    Text(settings.workspacePath)
                        .font(Theme.mono(10))
                        .foregroundColor(Theme.dimText(scheme))
                }
            }

            Section(header: Text("Diagnostics"), footer: Text("On a TrollStore install the app should report unsandboxed with the entitlement set applied. If it does not, the IPA was signed without scripts/trollstore-entitlements.plist.")) {
                ForEach(diag) { row in
                    HStack(alignment: .top) {
                        Text(row.label)
                            .font(Theme.mono(11))
                        Spacer()
                        Text(row.value)
                            .font(Theme.mono(11))
                            .foregroundColor(row.ok ? .green : .orange)
                            .multilineTextAlignment(.trailing)
                    }
                }
                Button("Run diagnostics") { diag = Diagnostics.run(workspace: settings.workspacePath) }
            }

            Section(header: Text("About")) {
                HStack {
                    Text("Version")
                    Spacer()
                    Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
                        .foregroundColor(Theme.dimText(scheme))
                }
                HStack {
                    Text("Minimum iOS")
                    Spacer()
                    Text("15.0")
                        .foregroundColor(Theme.dimText(scheme))
                }
            }
        }
        .navigationTitle("Setup")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if diag.isEmpty { diag = Diagnostics.run(workspace: settings.workspacePath) }
        }
    }
}

// MARK: - Diagnostics

struct DiagnosticRow: Identifiable {
    let id = UUID()
    let label: String
    let value: String
    let ok: Bool
}

enum Diagnostics {
    /// Six probes that answer "did TrollStore actually give me the powers I
    /// think I have" without needing a jailbreak or a connected Mac.
    static func run(workspace: String) -> [DiagnosticRow] {
        var rows: [DiagnosticRow] = []

        // 1. Container escape: writing outside our own sandbox.
        let probePath = "/var/mobile/.antigem-probe"
        let wroteOutside = (try? "probe".write(toFile: probePath, atomically: true, encoding: .utf8)) != nil
        try? FileManager.default.removeItem(atPath: probePath)
        rows.append(DiagnosticRow(label: "no-container",
                                  value: wroteOutside ? "unsandboxed" : "sandboxed",
                                  ok: wroteOutside))

        // 2. HOME: a container build gets a UUID cage.
        rows.append(DiagnosticRow(label: "home",
                                  value: NSHomeDirectory(),
                                  ok: !NSHomeDirectory().contains("/Containers/Data/Application/")))

        // 3. Exec: can we spawn a Mach-O that is not in the OS dyld cache.
        rows.append(DiagnosticRow(label: "exec",
                                  value: canSpawnBundledBinary() ? "allowed" : "blocked",
                                  ok: canSpawnBundledBinary()))

        // 4. Workspace writability.
        let writable = FileManager.default.isWritableFile(atPath: workspace)
        rows.append(DiagnosticRow(label: "workspace", value: writable ? "writable" : "read-only", ok: writable))

        // 5. Jailbreak-adjacent surface: is /private/preboot visible at all.
        let preboot = FileManager.default.fileExists(atPath: "/private/preboot")
        rows.append(DiagnosticRow(label: "preboot", value: preboot ? "visible" : "hidden", ok: preboot))

        // 6. Platform: iOS version this IPA is actually running on.
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        rows.append(DiagnosticRow(label: "ios", value: os, ok: true))

        return rows
    }

    /// CoreTrust-bypassed binaries live in the bundle and are not signed by
    /// Apple; `posix_spawn` succeeding on one is the proof that
    /// run-unsigned-code is in effect. Fails harmlessly on a signed build.
    static func canSpawnBundledBinary() -> Bool {
        guard let helper = Bundle.main.path(forResource: "antigem-exec-probe", ofType: nil) else {
            return false
        }
        var pid: pid_t = 0
        var argv: [UnsafeMutablePointer<CChar>?] = [strdup(helper), nil]
        defer { free(argv[0]) }
        let result = posix_spawn(&pid, helper, nil, nil, &argv, environ)
        if result == 0 {
            waitpid(pid, nil, 0)
            return true
        }
        return false
    }
}
