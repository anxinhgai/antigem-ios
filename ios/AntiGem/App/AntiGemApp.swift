// Swift 5 · iOS 15.0+ · AntiGem iOS entry point
// Replaces Android's MainActivity + Compose host. No storyboard, no UIKit
// lifecycle: SwiftUI App, one WindowGroup, settings injected as EnvironmentObject.

import SwiftUI

@main
struct AntiGemApp: App {
    @StateObject private var settings = AppSettings()
    @StateObject private var bridge: BridgeClient
    @StateObject private var runtime = AgentRuntime()

    init() {
        let settings = AppSettings()
        _settings = StateObject(wrappedValue: settings)
        _bridge = StateObject(wrappedValue: BridgeClient(baseURL: settings.bridgeURL))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(settings)
                .environmentObject(bridge)
                .environmentObject(runtime)
                .onAppear {
                    Theme.applyAppearance(settings.appearance)
                    runtime.attach(bridge: bridge, settings: settings)
                }
                .onChange(of: settings.appearance) { newValue in
                    Theme.applyAppearance(newValue)
                }
                .onChange(of: settings.bridgeURLString) { newValue in
                    if let url = URL(string: newValue) { bridge.update(baseURL: url) }
                }
        }
    }
}
