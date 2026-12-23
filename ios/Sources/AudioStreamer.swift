import Foundation
import Darwin

/// 带 Range 的音频透传：<audio> 要能拖进度，就必须原样转 206。
/// 对应 LocalServer.java 里的 streamAudio()，这里用 URLSessionDataDelegate 边收边写回客户端 socket。
final class AudioStreamer: NSObject, URLSessionDataDelegate {

    private let fd: Int32
    private let done = DispatchSemaphore(value: 0)
    private var session: URLSession?
    private var sentHead = false
    private var finished = false

    init(fd: Int32) { self.fd = fd }

    func run(url: String, headers: [String: String], range: String?) {
        guard let u = URL(string: url) else {
            writeText(502, "bad url")
            return
        }
        var req = URLRequest(url: u)
        req.timeoutInterval = 25
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let r = range, !r.isEmpty { req.setValue(r, forHTTPHeaderField: "Range") }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 180
        cfg.httpShouldSetCookies = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil

        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        session = s
        s.dataTask(with: req).resume()
        _ = done.wait(timeout: .now() + 180)
        s.finishTasksAndInvalidate()
    }

    private func writeText(_ code: Int, _ body: String) {
        if sentHead { return }
        sentHead = true
        let d = Data(body.utf8)
        let head = "HTTP/1.1 \(code) X\r\nContent-Type: text/plain; charset=utf-8\r\n"
            + "Content-Length: \(d.count)\r\nConnection: close\r\n\r\n"
        LocalServer.sendAll(fd, Data(head.utf8))
        LocalServer.sendAll(fd, d)
    }

    private func signalDone() {
        if finished { return }
        finished = true
        done.signal()
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            writeText(502, "stream error: bad response")
            signalDone()
            return
        }
        let code = http.statusCode
        if code != 200 && code != 206 {
            completionHandler(.cancel)
            writeText(502, "stream error: HTTP \(code)")
            signalDone()
            return
        }
        let ct = http.value(forHTTPHeaderField: "Content-Type") ?? "audio/mpeg"
        var head = code == 206 ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n"
        head += "Content-Type: \(ct)\r\n"
        head += "Accept-Ranges: bytes\r\n"
        if let cl = http.value(forHTTPHeaderField: "Content-Length") {
            head += "Content-Length: \(cl)\r\n"
        }
        if let cr = http.value(forHTTPHeaderField: "Content-Range") {
            head += "Content-Range: \(cr)\r\n"
        }
        head += "Connection: close\r\n\r\n"
        sentHead = true
        LocalServer.sendAll(fd, Data(head.utf8))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if !LocalServer.sendAll(fd, data) {
            // 客户端断开（用户切歌/拖进度），直接取消上游
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let e = error, !sentHead {
            writeText(502, "stream error: \(e.localizedDescription)")
        }
        signalDone()
    }
}