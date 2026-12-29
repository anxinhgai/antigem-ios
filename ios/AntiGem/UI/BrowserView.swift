// Swift 5 · iOS 15.0+ · In-app browser
// Android equivalent: ui/browser (WebView + agent-driven DOM automation over
// AccessibilityService). WKWebView gives the rendering half for free; the
// automation half is JavaScript-injected instead of accessibility nodes, which
// is the iOS equivalent and actually cleaner — see PORTING.md / "browser".

import SwiftUI
import WebKit

struct BrowserView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.colorScheme) private var scheme

    @StateObject private var model = WebModel()
    @State private var address: String = "http://127.0.0.1:3000"

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { model.goBack() } label: { Image(systemName: "chevron.left") }
                    .disabled(!model.canGoBack)
                Button { model.reload() } label: { Image(systemName: "arrow.clockwise") }
                TextField("address", text: $address)
                    .font(Theme.mono(12))
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Theme.surface(scheme))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .onSubmit { model.load(address) }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Theme.elevated(scheme))

            WebViewContainer(model: model)
        }
        .navigationTitle("Preview")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // The WKWebView is created in makeUIView, which can run after
            // onAppear. One runloop hop guarantees model.webView is set.
            DispatchQueue.main.async { model.load(address) }
        }
    }
}

final class WebModel: ObservableObject {
    @Published var canGoBack = false
    @Published var title: String = ""
    weak var webView: WKWebView?

    func load(_ address: String) {
        let normalized = address.contains("://") ? address : "http://\(address)"
        guard let url = URL(string: normalized) else { return }
        webView?.load(URLRequest(url: url))
    }

    func reload() { webView?.reload() }

    func goBack() {
        guard let webView = webView, webView.canGoBack else { return }
        webView.goBack()
    }

    /// The hook the agent uses: evaluate JS in the page it just built.
    func evaluate(_ script: String, completion: @escaping (Any?) -> Void) {
        webView?.evaluateJavaScript(script) { result, _ in completion(result) }
    }
}

struct WebViewContainer: UIViewRepresentable {
    @ObservedObject var model: WebModel

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        // Local previews served by the agent run on plain HTTP on loopback;
        // the Info.plist ATS exception covers the rest.
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        model.webView = webView
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let model: WebModel
        init(model: WebModel) { self.model = model }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            model.canGoBack = webView.canGoBack
            model.title = webView.title ?? ""
        }
    }
}
