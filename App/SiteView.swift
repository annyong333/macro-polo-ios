import SwiftUI
import WebKit

// Shows the website. The site keeps its passcode in its own storage under "appkit-token"; once the
// page has loaded, the app reads it from there, so there is only one place to sign in.
struct SiteView: UIViewRepresentable {
    let url: URL
    let onToken: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onToken: onToken) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()          // keeps the passcode between launches
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.contentInsetAdjustmentBehavior = .automatic
        web.allowsBackForwardNavigationGestures = false
        let refresh = UIRefreshControl()
        refresh.addTarget(context.coordinator, action: #selector(Coordinator.reload(_:)), for: .valueChanged)
        web.scrollView.refreshControl = refresh
        context.coordinator.web = web
        web.load(URLRequest(url: url))
        // The passcode can be typed after the page loads, so look for it again every few seconds until found.
        context.coordinator.timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            context.coordinator.readToken()
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onToken: (String) -> Void
        weak var web: WKWebView?
        var timer: Timer?
        private var last: String?

        init(onToken: @escaping (String) -> Void) { self.onToken = onToken }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.scrollView.refreshControl?.endRefreshing()
            readToken()
        }

        func readToken() {
            web?.evaluateJavaScript("localStorage.getItem('appkit-token')") { [weak self] value, _ in
                guard let self, let t = value as? String, !t.isEmpty, t != self.last else { return }
                self.last = t
                self.onToken(t)
            }
        }

        @objc func reload(_ sender: UIRefreshControl) { web?.reload() }

        // Links to other sites open in Safari rather than replacing the app's page.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let u = action.request.url, action.navigationType == .linkActivated,
               u.host != HealthSync.site.host {
                UIApplication.shared.open(u)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
