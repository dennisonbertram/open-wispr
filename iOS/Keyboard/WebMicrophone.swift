import UIKit
import WebKit

/// Records inside the keyboard. iOS refuses the microphone to a keyboard, but WebKit records in a process of its own,
/// so a hidden page does it. The method comes from github.com/stephancill/ios-keyboard-dictation.
/// Apple may close this route; the panel then uses the app, as before.
@MainActor
final class WebMicrophone: NSObject {
    enum Event { case started, samples([Int16]), ended, failed }
    var receive: (Event) -> Void = { _ in }

    private let page: WKWebView
    private var beat: Timer?
    private var isLoaded = false
    private var startsWhenLoaded = false

    init(in view: UIView) {
        let setup = WKWebViewConfiguration()
        setup.allowsInlineMediaPlayback = true
        setup.mediaTypesRequiringUserActionForPlayback = []
        setup.websiteDataStore = .nonPersistent()
        // WebKit slows down pages that are hidden or outside a window, so this one is only too small to see.
        page = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: setup)
        super.init()
        setup.userContentController.add(Messages(self), name: "mic")
        page.uiDelegate = self
        page.navigationDelegate = self
        page.alpha = 0.01
        page.isUserInteractionEnabled = false
        page.accessibilityElementsHidden = true
        view.insertSubview(page, at: 0)
        load()
    }

    /// Browsers give the microphone only to secure pages. This address is never contacted.
    private func load() { page.loadHTMLString(Self.source, baseURL: URL(string: "https://keyboard.openwispr.invalid/")) }

    func start() {
        guard isLoaded else { return startsWhenLoaded = true }
        beat = .scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.run("lastBeat = performance.now()") }
        }
        run("begin()")
    }

    func stop() {
        startsWhenLoaded = false
        beat?.invalidate()
        run("finish()")
    }

    func remove() {
        stop()
        page.configuration.userContentController.removeScriptMessageHandler(forName: "mic")
        page.removeFromSuperview()
    }

    private func run(_ script: String) { page.evaluateJavaScript(script + "; 0") }

    fileprivate func hear(_ body: Any) {
        if let text = body as? String, let data = Data(base64Encoded: text) {
            return receive(.samples(data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }))
        }
        switch body as? Int {
        case 0:
            isLoaded = true
            if startsWhenLoaded { startsWhenLoaded = false; start() }
        case 1: receive(.started)
        case 2: beat?.invalidate(); receive(.ended)
        default: beat?.invalidate(); receive(.failed)
        }
    }

    /// Posts 0 loaded, 1 started, 2 ended, 3 failed, or 16 kHz samples as text.
    /// The page stops by itself 3 seconds after the keyboard has gone.
    private static let source = """
    <!doctype html><script>
    const post = m => webkit.messageHandlers.mic.postMessage(m);
    let lastBeat = 0, active = null;
    const close = quiet => {
      if (!active) return;
      const a = active; active = null;
      clearInterval(a.watch);
      if (a.node) { a.node.onaudioprocess = null; a.node.disconnect(); }
      a.stream?.getTracks().forEach(t => { t.onended = null; t.stop(); });
      a.context?.close().catch(() => {});
      try { navigator.audioSession.type = 'auto'; } catch (_) {}
      if (quiet !== true) post(2);
    };
    const finish = () => { const a = active; setTimeout(() => { if (active === a) close(); }, 150); };
    const begin = async () => {
      if (active) close(true); // The last one was still closing.
      const a = active = {};
      lastBeat = performance.now();
      try {
        try { navigator.audioSession.type = 'play-and-record'; } catch (_) {}
        a.stream = await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: true } });
        if (active !== a) return a.stream.getTracks().forEach(t => t.stop());
        a.stream.getTracks().forEach(t => t.onended = () => { if (active === a) close(); });
        a.context = new AudioContext();
        await a.context.resume();
        if (active !== a) return a.context.close();
        a.context.onstatechange = () => { if (active === a && a.context.state !== 'running') close(); };
        a.watch = setInterval(() => { if (performance.now() - lastBeat > 3000) close(); }, 500);
        const step = a.context.sampleRate / 16000;
        let position = 0, sum = 0, count = 0;
        a.node = a.context.createScriptProcessor(2048, 1, 1);
        a.node.onaudioprocess = event => {
          const out = [];
          for (const s of event.inputBuffer.getChannelData(0)) {
            sum += s; count++; position++;
            if (position >= step) { position -= step; out.push(Math.max(-1, Math.min(1, sum / count)) * 32767); sum = count = 0; }
          }
          post(btoa(String.fromCharCode(...new Uint8Array(new Int16Array(out).buffer))));
        };
        a.context.createMediaStreamSource(a.stream).connect(a.node);
        a.node.connect(a.context.destination);
        post(1);
      } catch (e) {
        console.log(e);
        if (active === a) { a.stream?.getTracks().forEach(t => t.stop()); active = null; post(3); }
      }
    };
    post(0);
    </script>
    """
}

extension WebMicrophone: WKUIDelegate, WKNavigationDelegate {
    func webView(
        _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) { decisionHandler(type == .microphone ? .grant : .deny) }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isLoaded = false
        beat?.invalidate()
        receive(.ended)
        load()
    }
}

/// WebKit keeps its message handler alive, so it must not hold the microphone.
private final class Messages: NSObject, WKScriptMessageHandler {
    weak var target: WebMicrophone?
    init(_ target: WebMicrophone) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { target?.hear(message.body) }
}
