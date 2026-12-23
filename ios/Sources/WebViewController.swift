import UIKit
import WebKit
import AVFoundation
import MediaPlayer

/// 小米音乐 iOS 版外壳：WKWebView 加载本机 127.0.0.1 服务，原生层负责音频会话、后台播放、远程控制和下载落盘。
/// 对应安卓版 MainActivity.java + PlaybackService.java
final class WebViewController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {

    private var webView: WKWebView!
    private var server: LocalServer?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .white

        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true

        let ucc = cfg.userContentController
        ucc.add(self, name: "native")
        // 对应安卓的 addJavascriptInterface(bridge, "Native")
        let js = """
        (function(){
          if (window.Native) return;
          window.Native = {
            playback: function(active, title, artist){
              window.webkit.messageHandlers.native.postMessage({
                fn: 'playback', active: !!active,
                title: title == null ? '' : String(title),
                artist: artist == null ? '' : String(artist)
              });
            },
            toast: function(msg){
              window.webkit.messageHandlers.native.postMessage({
                fn: 'toast', msg: msg == null ? '' : String(msg)
              });
            },
            openSettings: function(){}
          };
        })();
        """
        ucc.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true))

        webView = WKWebView(frame: view.bounds, configuration: cfg)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = true
        webView.backgroundColor = .white
        webView.scrollView.backgroundColor = .white
        // 页面自己用 env(safe-area-inset-*) 做安全区，这里不让系统再叠一层
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.bounces = false
        view.addSubview(webView)

        do {
            let s = LocalServer()
            let port = try s.start()
            server = s
            webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!))
        } catch {
            webView.loadHTMLString(offlinePage(error.localizedDescription), baseURL: nil)
        }

        // 静音键不掐音频：一启动就把会话设成 playback
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        setupRemoteCommands()
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .darkContent }

    override var prefersHomeIndicatorAutoHidden: Bool { false }

    deinit {
        server?.stop()
    }

    // MARK: - JS 桥

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "native", let body = message.body as? [String: Any] else { return }
        let fn = body["fn"] as? String ?? ""
        switch fn {
        case "playback":
            let active = body["active"] as? Bool ?? false
            let title = body["title"] as? String ?? ""
            let artist = body["artist"] as? String ?? ""
            updatePlayback(active: active, title: title, artist: artist)
        case "toast":
            NSLog("toast: \(body["msg"] as? String ?? "")")
        default:
            break
        }
    }

    /// 对应安卓 PlaybackService：起/停音频会话，让息屏后 <audio> 继续走
    private func updatePlayback(active: Bool, title: String, artist: String) {
        let session = AVAudioSession.sharedInstance()
        do {
            if active {
                try session.setCategory(.playback, mode: .default, options: [])
                try session.setActive(true)
                var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                if !title.isEmpty { info[MPMediaItemPropertyTitle] = title }
                if !artist.isEmpty { info[MPMediaItemPropertyArtist] = artist }
                MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            } else {
                MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
                try? session.setActive(false, options: [.notifyOthersOnDeactivation])
            }
        } catch {
            NSLog("audio session error: \(error.localizedDescription)")
        }
    }

    /// 锁屏/耳机控制：和安卓通知栏按钮一样，回灌页面按钮点击
    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in
            self?.evalJs("document.querySelector('#playBtn').click()")
            return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            self?.evalJs("document.querySelector('#playBtn').click()")
            return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.evalJs("document.querySelector('#playBtn').click()")
            return .success
        }
        c.nextTrackCommand.addTarget { [weak self] _ in
            self?.evalJs("document.querySelector('#nextBtn').click()")
            return .success
        }
        c.previousTrackCommand.addTarget { [weak self] _ in
            self?.evalJs("document.querySelector('#prevBtn').click()")
            return .success
        }
    }

    private func evalJs(_ code: String) {
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(code, completionHandler: nil)
        }
    }

    // MARK: - 下载（/api/file/:id 带 attachment 头，交给 WKDownload）

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if let http = navigationResponse.response as? HTTPURLResponse,
           let disp = http.value(forHTTPHeaderField: "Content-Disposition"),
           disp.lowercased().contains("attachment") {
            decisionHandler(.download)
            return
        }
        decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            completionHandler(nil)
            return
        }
        let ns = suggestedFilename as NSString
        let base = ns.deletingPathExtension
        let ext = ns.pathExtension
        var name = suggestedFilename
        var dest = dir.appendingPathComponent(name)
        var i = 1
        while FileManager.default.fileExists(atPath: dest.path) {
            name = ext.isEmpty ? "\(base)-\(i)" : "\(base)-\(i).\(ext)"
            dest = dir.appendingPathComponent(name)
            i += 1
        }
        completionHandler(dest)
    }

    func downloadDidFinish(_ download: WKDownload) {
        NSLog("download finished")
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        NSLog("download failed: \(error.localizedDescription)")
    }

    // MARK: - 离线兜底页

    private func offlinePage(_ reason: String) -> String {
        let r = reason.replacingOccurrences(of: "<", with: "&lt;")
        return "<!DOCTYPE html><html><head><meta charset='utf-8'>"
            + "<meta name='viewport' content='width=device-width,initial-scale=1'>"
            + "<style>body{margin:0;min-height:100vh;display:grid;place-items:center;"
            + "font-family:-apple-system,system-ui,'PingFang SC',sans-serif;color:#F6F3FA;"
            + "background:linear-gradient(165deg,#16112a,#0a0714)}"
            + ".c{max-width:360px;padding:26px 22px;border-radius:26px;text-align:center;"
            + "background:rgba(255,255,255,.08);border:1px solid rgba(255,255,255,.2)}"
            + "h1{font-size:18px}p{color:rgba(246,243,250,.6);font-size:13px;margin-top:8px}</style>"
            + "</head><body><div class='c'><h1>内置服务没起来</h1><p>" + r + "</p></div></body></html>"
    }
}