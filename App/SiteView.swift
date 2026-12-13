import ReplayKit
import SwiftUI
import WebKit

// Shows the website. The site keeps its passcode in its own storage under "appkit-token"; once the
// page has loaded, the app reads it from there, so there is only one place to sign in.
// The page's "Record a Vitruvian workout" button (shown only inside the app) sends "record" here,
// which opens iOS's screen-broadcast sheet with Baseline's recording add-on already chosen.
struct SiteView: UIViewRepresentable {
    let url: URL
    let onToken: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onToken: onToken) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()          // keeps the passcode between launches
        config.userContentController.add(context.coordinator, name: "baseline")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = .clear
        // The page pads itself for the notch and the home indicator (viewport-fit=cover), so the web view mustn't add more.
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.allowsBackForwardNavigationGestures = false
        let refresh = UIRefreshControl()
        refresh.addTarget(context.coordinator, action: #selector(Coordinator.reload(_:)), for: .valueChanged)
        web.scrollView.refreshControl = refresh

        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        picker.preferredExtension = "com.billroth.macropolo.broadcast"
        picker.showsMicrophoneButton = false
        picker.alpha = 0.02
        web.addSubview(picker)
        context.coordinator.picker = picker

        context.coordinator.web = web
        web.load(URLRequest(url: url))
        // The passcode can be typed after the page loads, so look for it again every few seconds until found.
        context.coordinator.timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            context.coordinator.readToken()
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let onToken: (String) -> Void
        weak var web: WKWebView?
        weak var picker: RPSystemBroadcastPickerView?
        var timer: Timer?
        private var last: String?

        init(onToken: @escaping (String) -> Void) {
            self.onToken = onToken
            super.init()
            // Coming back from Vitruvian after a recording: ask the page to look for it straight away.
            NotificationCenter.default.addObserver(self, selector: #selector(becameActive),
                                                   name: UIApplication.didBecomeActiveNotification, object: nil)
        }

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

        @objc func becameActive() {
            web?.evaluateJavaScript("window.baselineCheckCapture && window.baselineCheckCapture()")
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.body as? String == "record", let picker else { return }
            // The broadcast sheet can only be opened through Apple's own button, so press it for the page.
            for case let button as UIButton in picker.subviews {
                button.sendActions(for: .touchUpInside)
            }
        }

        @objc func reload(_ sender: UIRefreshControl) { web?.reload() }

        // Links to other sites open in Safari rather than replacing the app's page.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let u = action.request.url, action.navigationType == .linkActivated,
               u.host != Shared.site.host {
                UIApplication.shared.open(u)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
