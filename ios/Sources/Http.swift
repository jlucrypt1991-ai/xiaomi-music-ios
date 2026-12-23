import Foundation

/// 极简 HTTP 客户端，移植自 Http.java（原版基于 HttpURLConnection，这里换成 URLSession）。
/// 自定义头、表单 POST、跟随跳转、gzip（URLSession 自动解）。
enum Http {

    static let UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/148.0.0.0 Safari/537.36"

    struct Resp {
        var code: Int = 0
        var raw = Data()
        var finalUrl: String = ""
        var mime: String = ""
        var contentRange: String = ""
        var contentLength: Int64 = -1
        var text: String { String(data: raw, encoding: .utf8) ?? "" }
    }

    /// 通用请求。阻塞调用：每次新建 ephemeral session，避免 cookie 串台和连接复用。
    static func request(_ url: String, method: String = "GET", headers: [String: String]? = nil,
                        body: Data? = nil, contentType: String? = nil,
                        timeout: TimeInterval = 20) -> Resp {
        var out = Resp()
        out.finalUrl = url
        guard let u = URL(string: url) else { return out }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout + 10
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: u)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if let h = headers { for (k, v) in h { req.setValue(v, forHTTPHeaderField: k) } }
        if let b = body {
            if let ct = contentType { req.setValue(ct, forHTTPHeaderField: "Content-Type") }
            req.httpBody = b
        }

        let sem = DispatchSemaphore(value: 0)
        let lock = NSLock()
        let task = session.dataTask(with: req) { data, resp, _ in
            if let http = resp as? HTTPURLResponse {
                lock.lock()
                out.code = http.statusCode
                out.finalUrl = http.url?.absoluteString ?? url
                out.raw = data ?? Data()
                out.mime = http.value(forHTTPHeaderField: "Content-Type") ?? ""
                out.contentRange = http.value(forHTTPHeaderField: "Content-Range") ?? ""
                if let cl = http.value(forHTTPHeaderField: "Content-Length"), let n = Int64(cl) {
                    out.contentLength = n
                }
                lock.unlock()
            }
            sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + timeout + 15)
        return out
    }

    static func get(_ url: String, _ hdrs: [String: String]? = nil) -> Resp {
        request(url, headers: hdrs, timeout: 15)
    }

    static func postForm(_ url: String, _ form: String, _ hdrs: [String: String]? = nil) -> Resp {
        var h = hdrs ?? [:]
        h["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
        return request(url, method: "POST", headers: h, body: Data(form.utf8),
                       contentType: "application/x-www-form-urlencoded; charset=UTF-8", timeout: 15)
    }

    static func postJson(_ url: String, _ json: String, _ hdrs: [String: String]? = nil) -> Resp {
        var h = hdrs ?? [:]
        h["Content-Type"] = "application/json;charset=UTF-8"
        return request(url, method: "POST", headers: h, body: Data(json.utf8),
                       contentType: "application/json;charset=UTF-8", timeout: 15)
    }

    /// 探一下真实音频地址：Range 请求跟随跳转，拿 Content-Length/Content-Type。
    struct Probe {
        var url = ""
        var size: Int64 = 0
        var mime = ""
        var ok = false
    }

    static func probe(_ url: String, headers: [String: String]? = nil) -> Probe {
        var p = Probe()
        var h = headers ?? [:]
        h["Range"] = "bytes=0-1"
        h["Accept"] = "*/*"
        let r = request(url, headers: h, timeout: 15)
        p.url = r.finalUrl.isEmpty ? url : r.finalUrl
        p.mime = r.mime
        var size: Int64 = 0
        if let slash = r.contentRange.lastIndex(of: "/") {
            let tail = r.contentRange[r.contentRange.index(after: slash)...]
                .trimmingCharacters(in: .whitespaces)
            size = Int64(tail) ?? 0
        }
        if size == 0, r.contentLength > 0 { size = r.contentLength }
        p.size = size
        let m = p.mime.lowercased()
        p.ok = (r.code == 200 || r.code == 206) && size > 200 * 1024 && !m.contains("html")
        return p
    }

    /// 从 URL 或 content-type 猜后缀
    static func guessExt(_ url: String?, _ mime: String?) -> String {
        let u = (url ?? "").lowercased()
        let m = (mime ?? "").lowercased()
        if m.contains("flac") || u.contains(".flac") { return "flac" }
        if m.contains("wav") || u.contains(".wav") { return "wav" }
        if m.contains("mp4") || m.contains("m4a") || u.contains(".m4a") { return "m4a" }
        if m.contains("aac") { return "aac" }
        if u.contains(".ape") { return "ape" }
        return "mp3"
    }

    static func hostOf(_ url: String) -> String {
        URL(string: url)?.host ?? ""
    }

    /// 对应 java.net.URLEncoder.encode(s, "UTF-8")
    static func enc(_ s: String?) -> String {
        let src = s ?? ""
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.*")
        return src.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}