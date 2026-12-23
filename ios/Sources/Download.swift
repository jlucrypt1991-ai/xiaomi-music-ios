import Foundation

/// 下载任务：对应 LocalServer.java 里的 Dl。边下边记进度，前端通过 SSE 拉 /api/download/:id/progress。
final class Download: NSObject, URLSessionDataDelegate {

    let id: String
    let song: Song
    let filename: String

    private let lock = NSLock()
    private var status = "downloading"
    private var downloaded: Int64 = 0
    private var totalSize: Int64 = 0
    private var speed: Int64 = 0
    private var message = ""
    private(set) var file: URL?

    private var session: URLSession?
    private var handle: FileHandle?
    private var lastTick = Date()
    private var lastBytes: Int64 = 0
    private let done = DispatchSemaphore(value: 0)

    init(song: Song) {
        self.id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)).lowercased()
        self.song = song
        let bad = CharacterSet(charactersIn: "\\/:*?\"<>|")
        var safe = "\(song.songName) - \(song.singers)".components(separatedBy: bad).joined(separator: "_")
        if safe.count > 80 { safe = String(safe.prefix(80)) }
        self.filename = safe + "." + song.ext
        super.init()
    }

    func start() {
        let t = Thread { [self] in self.run() }
        t.name = "dl-\(id)"
        t.start()
    }

    private func run() {
        guard let u = URL(string: song.url) else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dl", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("\(id)_\(filename)")
        file = f
        FileManager.default.createFile(atPath: f.path, contents: nil)
        handle = try? FileHandle(forWritingTo: f)

        var req = URLRequest(url: u)
        req.timeoutInterval = 25
        req.setValue(Http.UA, forHTTPHeaderField: "User-Agent")
        if song.sourceId == MiguSource.ID {
            req.setValue("https://h5.nf.migu.cn/", forHTTPHeaderField: "Referer")
            req.setValue("https://h5.nf.migu.cn", forHTTPHeaderField: "Origin")
        } else {
            req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 600
        cfg.httpShouldSetCookies = false
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        session = s
        s.dataTask(with: req).resume()

        _ = done.wait(timeout: .now() + 600)
        s.finishTasksAndInvalidate()
        try? handle?.close()

        lock.lock()
        if status == "downloading" {
            status = "error"
            message = "timeout"
        }
        lock.unlock()
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            lock.lock(); status = "error"; message = "bad response"; lock.unlock()
            completionHandler(.cancel)
            return
        }
        if http.statusCode / 100 != 2 {
            lock.lock(); status = "error"; message = "HTTP \(http.statusCode)"; lock.unlock()
            completionHandler(.cancel)
            return
        }
        lock.lock()
        if let cl = http.value(forHTTPHeaderField: "Content-Length"), let n = Int64(cl) {
            totalSize = n
        }
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        handle?.write(data)
        let now = Date()
        lock.lock()
        downloaded += Int64(data.count)
        let dt = now.timeIntervalSince(lastTick)
        if dt > 0.5 {
            speed = Int64(Double(downloaded - lastBytes) / dt)
            lastTick = now
            lastBytes = downloaded
        }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        if let e = error {
            if status != "error" {
                status = "error"
                message = e.localizedDescription
            }
        } else if status == "downloading" {
            if totalSize <= 0 { totalSize = downloaded }
            status = "done"
            speed = 0
        }
        lock.unlock()
        done.signal()
    }

    func state() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        var o: [String: Any] = [
            "status": status,
            "downloaded": downloaded,
            "total": totalSize,
            "speed": speed,
            "name": filename,
        ]
        if !message.isEmpty { o["message"] = message }
        return o
    }
}