import Foundation
import Darwin

/// 进程内的极简 HTTP 服务：只绑定 127.0.0.1。
/// 移植自 LocalServer.java：静态页 + SSE 搜索 + Range 代理 + 下载进度，全部由 App 自己顶上。
final class LocalServer {

    static let basePort = 5099

    private var listenFd: Int32 = -1
    private(set) var port = basePort
    private var running = false

    private let stateLock = NSLock()
    private var downloads: [String: Download] = [:]
    private let cacheLock = NSLock()
    private var coverCache: [String: Data] = [:]
    private var imgCache: [String: Data] = [:]

    // MARK: - 启停

    func start() throws -> Int {
        signal(SIGPIPE, SIG_IGN)
        var bound = false
        for p in Self.basePort..<(Self.basePort + 12) {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            if fd < 0 { continue }
            var yes: Int32 = 1
            let intSize = socklen_t(MemoryLayout<Int32>.size)
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, intSize)
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, intSize)

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(UInt16(p).bigEndian)
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let rc = withUnsafePointer(to: &addr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if rc == 0 && listen(fd, 50) == 0 {
                listenFd = fd
                port = p
                bound = true
                break
            }
            close(fd)
        }
        if !bound {
            throw NSError(domain: "LocalServer", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "127.0.0.1 无可用端口"])
        }
        running = true
        let t = Thread { [weak self] in self?.acceptLoop() }
        t.name = "http-accept"
        t.start()
        return port
    }

    func stop() {
        running = false
        if listenFd >= 0 {
            close(listenFd)
            listenFd = -1
        }
    }

    private func acceptLoop() {
        while running {
            var sa = sockaddr()
            var len = socklen_t(MemoryLayout<sockaddr>.size)
            let cfd = accept(listenFd, &sa, &len)
            if cfd < 0 {
                if !running { return }
                continue
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handle(fd: cfd)
            }
        }
    }

    // MARK: - 连接读写

    /// 带缓冲的读取器：readLine 逐行读头，readExact 读 body
    private final class Conn {
        let fd: Int32
        private var buf: [UInt8] = []
        private var pos = 0

        init(fd: Int32) { self.fd = fd }

        func readLine() -> String? {
            var out: [UInt8] = []
            while true {
                if pos >= buf.count {
                    var tmp = [UInt8](repeating: 0, count: 8192)
                    let n = recv(fd, &tmp, tmp.count, 0)
                    if n <= 0 {
                        return out.isEmpty ? nil : String(decoding: out, as: UTF8.self)
                    }
                    buf = Array(tmp[0..<n])
                    pos = 0
                }
                let b = buf[pos]
                pos += 1
                if b == 0x0A { break }
                if b != 0x0D { out.append(b) }
                if out.count > 8192 { break }
            }
            return String(decoding: out, as: UTF8.self)
        }

        func readExact(_ count: Int) -> Data {
            var out = Data()
            while out.count < count {
                if pos < buf.count {
                    let take = min(count - out.count, buf.count - pos)
                    out.append(contentsOf: buf[pos..<(pos + take)])
                    pos += take
                    continue
                }
                var tmp = [UInt8](repeating: 0, count: 65536)
                let n = recv(fd, &tmp, min(tmp.count, count - out.count), 0)
                if n <= 0 { break }
                out.append(contentsOf: tmp[0..<n])
            }
            return out
        }
    }

    @discardableResult
    static func sendAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            guard let base = raw.baseAddress else { return true }
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(fd, base + sent, raw.count - sent, 0)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    /// 响应写出器
    struct Out {
        let fd: Int32

        func raw(_ data: Data) { _ = LocalServer.sendAll(fd, data) }
        func str(_ s: String) { raw(Data(s.utf8)) }

        func json(_ obj: Any) {
            let d = Data(J.json(obj).utf8)
            str("HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\n"
                + "Content-Length: \(d.count)\r\nConnection: close\r\n\r\n")
            raw(d)
        }

        func text(_ code: Int, _ body: String) {
            let d = Data(body.utf8)
            let reason = code == 404 ? "Not Found" : code == 403 ? "Forbidden" : code == 400 ? "Bad Request" : code == 502 ? "Bad Gateway" : "OK"
            str("HTTP/1.1 \(code) \(reason)\r\nContent-Type: text/plain; charset=utf-8\r\n"
                + "Content-Length: \(d.count)\r\nConnection: close\r\n\r\n")
            raw(d)
        }
    }

    // MARK: - 请求入口

    private func handle(fd: Int32) {
        let conn = Conn(fd: fd)
        var tv = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        defer { close(fd) }

        guard let requestLine = conn.readLine(), !requestLine.isEmpty else { return }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return }
        let method = String(parts[0])
        let target = String(parts[1])

        var headers: [String: String] = [:]
        var guardCount = 0
        while guardCount < 100, let line = conn.readLine(), !line.isEmpty {
            guardCount += 1
            if let i = line.firstIndex(of: ":") {
                let k = line[..<i].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }

        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        var body = Data()
        if contentLength > 0 && contentLength < (1 << 20) {
            body = conn.readExact(contentLength)
        }

        var path = target
        var query = ""
        if let q = target.firstIndex(of: "?") {
            path = String(target[..<q])
            query = String(target[target.index(after: q)...])
        }
        route(method: method, path: path, query: query, headers: headers, body: body, out: Out(fd: fd))
    }

    private func route(method: String, path: String, query: String, headers: [String: String],
                       body: Data, out: Out) {
        if path == "/" || path == "/index.html" {
            sendAsset(out, "index.html", "text/html; charset=utf-8")
            return
        }
        if path.hasPrefix("/static/") {
            let name = String(path.dropFirst("/static/".count))
            if name.contains("..") { out.text(403, "forbidden"); return }
            sendAsset(out, name, mimeOf(name))
            return
        }
        if path == "/api/sources" {
            let arr: [[String: Any]] = [
                ["id": MiguSource.ID, "label": MiguSource.LABEL, "short": MiguSource.SHORT, "default": true],
                ["id": NeteaseSource.ID, "label": NeteaseSource.LABEL, "short": NeteaseSource.SHORT, "default": false],
            ]
            out.json(arr)
            return
        }
        if path == "/api/search" {
            let qm = parseQuery(query)
            searchStream(out, qm["q"] ?? "", qm["sources"] ?? "")
            return
        }
        if path.hasPrefix("/api/stream/") {
            streamAudio(out, String(path.dropFirst("/api/stream/".count)), headers)
            return
        }
        if path == "/api/pimg" {
            let qm = parseQuery(query)
            imgProxy(out, qm["url"] ?? "")
            return
        }
        if path.hasPrefix("/api/cover/") {
            cover(out, String(path.dropFirst("/api/cover/".count)))
            return
        }
        if path.hasPrefix("/api/lyric/") {
            let token = String(path.dropFirst("/api/lyric/".count))
            out.json(["lyric": lyricOf(token)])
            return
        }
        if path == "/api/download" && method == "POST" {
            let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            let token = J.str(obj, "token")
            if let song = Song.Registry.get(token) {
                let d = Download(song: song)
                stateLock.lock()
                downloads[d.id] = d
                stateLock.unlock()
                d.start()
                out.json(["download_id": d.id])
            } else {
                out.json(["error": "曲目已失效，请重新搜索"])
            }
            return
        }
        if path.hasPrefix("/api/download/") && path.hasSuffix("/progress") {
            let id = String(path.dropFirst("/api/download/".count).dropLast("/progress".count))
            downloadProgress(out, id)
            return
        }
        if path.hasPrefix("/api/file/") {
            let id = String(path.dropFirst("/api/file/".count))
            stateLock.lock()
            let d = downloads[id]
            stateLock.unlock()
            guard let dl = d, let f = dl.file, FileManager.default.fileExists(atPath: f.path) else {
                out.text(404, "not ready")
                return
            }
            sendFile(out, f, dl.filename)
            return
        }
        out.text(404, "not found")
    }

    // MARK: - 静态资源

    private func assetData(_ name: String) -> Data? {
        let clean = (name as NSString).lastPathComponent
        if let p = Bundle.main.path(forResource: clean, ofType: nil) {
            return try? Data(contentsOf: URL(fileURLWithPath: p))
        }
        if let p = Bundle.main.path(forResource: clean, ofType: nil, inDirectory: "www") {
            return try? Data(contentsOf: URL(fileURLWithPath: p))
        }
        return nil
    }

    private func sendAsset(_ out: Out, _ name: String, _ mime: String) {
        guard let data = assetData(name) else {
            out.text(404, "asset missing: \(name)")
            return
        }
        out.str("HTTP/1.1 200 OK\r\nContent-Type: \(mime)\r\nContent-Length: \(data.count)\r\n"
            + "Cache-Control: no-store\r\nConnection: close\r\n\r\n")
        out.raw(data)
    }

    private func mimeOf(_ name: String) -> String {
        let n = name.lowercased()
        if n.hasSuffix(".css") { return "text/css; charset=utf-8" }
        if n.hasSuffix(".js") { return "application/javascript; charset=utf-8" }
        if n.hasSuffix(".png") { return "image/png" }
        if n.hasSuffix(".jpg") || n.hasSuffix(".jpeg") { return "image/jpeg" }
        if n.hasSuffix(".svg") { return "image/svg+xml" }
        if n.hasSuffix(".woff2") { return "font/woff2" }
        return "text/plain; charset=utf-8"
    }

    // MARK: - SSE 搜索

    private func labelOf(_ id: String) -> String {
        if id == MiguSource.ID { return MiguSource.LABEL }
        if id == NeteaseSource.ID { return NeteaseSource.LABEL }
        return id
    }

    private func writeEvent(_ out: Out, _ event: String, _ data: String) {
        out.str("event: \(event)\ndata: \(data)\n\n")
    }

    private func searchStream(_ out: Out, _ keyword: String, _ sourcesParam: String) {
        out.str("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream; charset=utf-8\r\n"
            + "Cache-Control: no-cache\r\nX-Accel-Buffering: no\r\nConnection: close\r\n\r\n")

        let known = [MiguSource.ID, NeteaseSource.ID]
        var wanted: [String] = []
        for s in sourcesParam.split(separator: ",") {
            let t = s.trimmingCharacters(in: .whitespaces)
            if known.contains(t) && !wanted.contains(t) { wanted.append(t) }
        }
        if wanted.isEmpty { wanted.append(MiguSource.ID) }
        if keyword.trimmingCharacters(in: .whitespaces).isEmpty {
            writeEvent(out, "done", "{\"count\":0}")
            return
        }

        let lock = NSLock()
        var alive = wanted.count
        var total = 0
        let group = DispatchGroup()

        for src in wanted {
            writeEvent(out, "source_start", J.json(["source": src, "label": labelOf(src)]))
            group.enter()
            Thread {
                var n = 0
                let list = src == MiguSource.ID
                    ? MiguSource.search(keyword, 8)
                    : NeteaseSource.search(keyword, 8)
                for s in list {
                    lock.lock()
                    self.writeEvent(out, "result", J.json(s.toJson()))
                    n += 1
                    total += 1
                    lock.unlock()
                }
                lock.lock()
                self.writeEvent(out, "source_done",
                                J.json(["source": src, "count": n, "timed_out": false]))
                alive -= 1
                if alive == 0 {
                    self.writeEvent(out, "done", J.json(["count": total]))
                }
                lock.unlock()
                group.leave()
            }.start()
        }

        // 等所有音源跑完再返回，否则连接一关 SSE 就断在半路
        _ = group.wait(timeout: .now() + 45)
    }

    // MARK: - 音频代理

    private func streamAudio(_ out: Out, _ token: String, _ clientHeaders: [String: String]) {
        guard let song = Song.Registry.get(token), !song.url.isEmpty else {
            out.text(404, "no track")
            return
        }
        var h: [String: String] = ["User-Agent": Http.UA]
        if song.sourceId == MiguSource.ID {
            h["Referer"] = "https://h5.nf.migu.cn/"
            h["Origin"] = "https://h5.nf.migu.cn"
        } else {
            h["Referer"] = "https://music.163.com/"
        }
        let streamer = AudioStreamer(fd: out.fd)
        streamer.run(url: song.url, headers: h, range: clientHeaders["range"])
    }

    // MARK: - 封面 / 图片代理 / 歌词

    private func cover(_ out: Out, _ token: String) {
        guard let song = Song.Registry.get(token), !song.coverUrl.isEmpty else {
            out.text(404, "no cover")
            return
        }
        cacheLock.lock()
        var data = coverCache[token]
        cacheLock.unlock()
        if data == nil {
            let r = Http.request(song.coverUrl, headers: [
                "User-Agent": Http.UA,
                "Referer": song.sourceId == MiguSource.ID ? "https://h5.nf.migu.cn/" : "https://music.163.com/",
            ], timeout: 15)
            if r.code == 200 && !r.raw.isEmpty {
                data = r.raw
                cacheLock.lock()
                if coverCache.count > 200 { coverCache.removeAll() }
                coverCache[token] = r.raw
                cacheLock.unlock()
            }
        }
        guard let d = data else { out.text(404, "cover fail"); return }
        let ct = song.coverUrl.contains(".png") ? "image/png"
            : song.coverUrl.contains(".webp") ? "image/webp" : "image/jpeg"
        out.str("HTTP/1.1 200 OK\r\nContent-Type: \(ct)\r\nContent-Length: \(d.count)\r\n"
            + "Cache-Control: max-age=86400\r\nConnection: close\r\n\r\n")
        out.raw(d)
    }

    /// 通用图片代理：播放历史里的封面是持久化的远程 URL，token 已失效，只能按 URL 反代（只放行咪咕和网易云图床）
    private func imgProxy(_ out: Out, _ url: String) {
        if !url.hasPrefix("http") { out.text(400, "bad url"); return }
        let host = Http.hostOf(url).lowercased()
        let allowed = host.hasSuffix("migu.cn") || host.hasSuffix("126.net")
            || host.hasSuffix("127.net") || host.hasSuffix("music.163.com")
        if !allowed { out.text(403, "host not allowed"); return }

        cacheLock.lock()
        var data = imgCache[url]
        cacheLock.unlock()
        if data == nil {
            let r = Http.request(url, headers: [
                "User-Agent": Http.UA,
                "Referer": host.contains("126.net") ? "https://music.163.com/" : "https://h5.nf.migu.cn/",
            ], timeout: 15)
            if r.code == 200 && !r.raw.isEmpty {
                data = r.raw
                cacheLock.lock()
                if imgCache.count > 300 { imgCache.removeAll() }
                imgCache[url] = r.raw
                cacheLock.unlock()
            }
        }
        guard let d = data else { out.text(404, "img fail"); return }
        let u = url.lowercased()
        let ct = u.contains(".png") ? "image/png" : u.contains(".webp") ? "image/webp" : "image/jpeg"
        out.str("HTTP/1.1 200 OK\r\nContent-Type: \(ct)\r\nContent-Length: \(d.count)\r\n"
            + "Cache-Control: max-age=86400\r\nConnection: close\r\n\r\n")
        out.raw(d)
    }

    private func lyricOf(_ token: String) -> String {
        guard let song = Song.Registry.get(token) else { return "" }
        return song.sourceId == MiguSource.ID ? MiguSource.lyric(song) : NeteaseSource.lyric(song)
    }

    // MARK: - 下载进度 / 文件

    private func downloadProgress(_ out: Out, _ id: String) {
        stateLock.lock()
        let d = downloads[id]
        stateLock.unlock()
        guard let dl = d else { out.text(404, "no download"); return }
        out.str("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream; charset=utf-8\r\n"
            + "Cache-Control: no-cache\r\nConnection: close\r\n\r\n")
        while true {
            let st = dl.state()
            writeEvent(out, "progress", J.json(st))
            let s = st["status"] as? String ?? ""
            if s == "done" || s == "error" { return }
            Thread.sleep(forTimeInterval: 0.4)
        }
    }

    private func sendFile(_ out: Out, _ f: URL, _ filename: String) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: f.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        let enc = filename.addingPercentEncoding(withAllowedCharacters: allowed) ?? filename
        out.str("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(size)\r\n"
            + "Content-Disposition: attachment; filename*=UTF-8''\(enc)\r\nConnection: close\r\n\r\n")
        guard let fh = try? FileHandle(forReadingFrom: f) else { return }
        while true {
            let chunk = (try? fh.read(upToCount: 65536)) ?? nil
            guard let c = chunk, !c.isEmpty else { break }
            if !LocalServer.sendAll(out.fd, c) { break }
        }
        try? fh.close()
    }

    // MARK: - 工具

    private func parseQuery(_ q: String) -> [String: String] {
        var m: [String: String] = [:]
        if q.isEmpty { return m }
        for pair in q.split(separator: "&") {
            guard let i = pair.firstIndex(of: "=") else { continue }
            let rk = String(pair[..<i])
            let rv = String(pair[pair.index(after: i)...]).replacingOccurrences(of: "+", with: " ")
            let k = rk.removingPercentEncoding ?? rk
            let v = rv.removingPercentEncoding ?? rv
            m[k] = v
        }
        return m
    }
}