// Swift 5 · iOS 15.0+ · Settings store
// Android equivalent: data/local/StoragePaths.kt + the Settings screen's
// preferences. On iOS without a container entitlement the writable root is a
// real path under /var/mobile, so this exposes it instead of hiding it.

import Foundation
import SwiftUI

final class AppSettings: ObservableObject {
    private enum Key {
        static let bridgeURL = "bridge.url"
        static let appearance = "ui.appearance"
        static let workspace = "fs.workspace"
        static let model = "agent.model"
        static let provider = "agent.provider"
        static let autoStartBridge = "bridge.autostart"
        static let fontSize = "ui.fontsize"
    }

    private let defaults: UserDefaults

    @Published var bridgeURLString: String {
        didSet { defaults.set(bridgeURLString, forKey: Key.bridgeURL) }
    }
    @Published var appearance: Appearance {
        didSet { defaults.set(appearance.rawValue, forKey: Key.appearance) }
    }
    @Published var workspacePath: String {
        didSet { defaults.set(workspacePath, forKey: Key.workspace) }
    }
    @Published var modelID: String {
        didSet { defaults.set(modelID, forKey: Key.model) }
    }
    @Published var provider: String {
        didSet { defaults.set(provider, forKey: Key.provider) }
    }
    @Published var autoStartBridge: Bool {
        didSet { defaults.set(autoStartBridge, forKey: Key.autoStartBridge) }
    }
    @Published var fontSize: Double {
        didSet { defaults.set(fontSize, forKey: Key.fontSize) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        // Default bridge address: the loopback the Go server binds when it is
        // started inside this process (see PORTING.md / AgentRuntime.startBridge).
        let storedBridge = defaults.string(forKey: Key.bridgeURL)
        self.bridgeURLString = storedBridge ?? "http://127.0.0.1:8422"

        let storedAppearance = defaults.string(forKey: Key.appearance)
        self.appearance = Appearance(rawValue: storedAppearance ?? "") ?? .dark

        self.workspacePath = defaults.string(forKey: Key.workspace) ?? AppSettings.defaultWorkspace()
        self.modelID = defaults.string(forKey: Key.model) ?? "claude-sonnet-4-5"
        self.provider = defaults.string(forKey: Key.provider) ?? "anthropic"
        self.autoStartBridge = defaults.object(forKey: Key.autoStartBridge) as? Bool ?? true
        self.fontSize = defaults.object(forKey: Key.fontSize) as? Double ?? 14
    }

    var bridgeURL: URL {
        URL(string: bridgeURLString) ?? URL(string: "http://127.0.0.1:8422")!
    }

    /// /var/mobile/AntiGem when unsandboxed (TrollStore), Documents/AntiGem
    /// otherwise so a signed build still boots instead of failing silently.
    static func defaultWorkspace() -> String {
        let unsandboxed = FileManager.default.isWritableFile(atPath: "/var/mobile")
        if unsandboxed {
            let path = "/var/mobile/AntiGem/workspace"
            try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            return path
        }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let path = docs.appendingPathComponent("AntiGem/workspace").path
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }
}
