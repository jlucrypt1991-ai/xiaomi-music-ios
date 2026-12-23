import Foundation

/// 咪咕音乐：官方 H5 接口，移植自 MiguSource.java / musicdl 的 migu.py。
///
///   搜索  c.musicapp.migu.cn/v1.0/content/search_all.do
///   取链  c.musicapp.migu.cn/strategy/listen-url/h5/v2.4
///   解密  magic(AB CD 01) + seed 的异或加法，密钥 Jk8qzuePiJ1qE3mDYhLQ3T73DtDoAhLP
enum MiguSource {

    static let ID = "MiguMusicClient"
    static let SHORT = "Migu"
    static let LABEL = "咪咕音乐"

    private static let MAGIC: [UInt8] = [0xAB, 0xCD, 0x01]
    private static let KEY: [UInt8] = Array("Jk8qzuePiJ1qE3mDYhLQ3T73DtDoAhLP".utf8)

    static func headers() -> [String: String] {
        [
            "User-Agent": Http.UA,
            "Accept": "application/json, text/plain, */*",
            "Origin": "https://h5.nf.migu.cn",
            "Referer": "https://h5.nf.migu.cn/",
            "ua": "Android_migu",
            "version": "6.8.8",
            "channel": "014021I",
            "subchannel": "014021I",
        ]
    }

    /// 监听地址解密：明文[i] = (密文[4+i] + seed - key[i%len]) & 0xFF
    static func decrypt(_ raw: Data) -> String {
        let bytes = [UInt8](raw)
        if bytes.count < 5 { return String(decoding: raw, as: UTF8.self) }
        if bytes[0] != MAGIC[0] || bytes[1] != MAGIC[1] || bytes[2] != MAGIC[2] {
            return String(decoding: raw, as: UTF8.self)
        }
        let seed = Int(bytes[3])
        var plain = [UInt8](repeating: 0, count: bytes.count - 4)
        for i in 0..<plain.count {
            let k = Int(KEY[i % KEY.count]) & 0xFF
            plain[i] = UInt8((Int(bytes[4 + i]) + seed - k) & 0xFF)
        }
        return String(decoding: plain, as: UTF8.self)
    }

    static func search(_ keyword: String, _ limit: Int) -> [Song] {
        let switchJson = "{\"song\":1,\"album\":0,\"singer\":0,\"tagSong\":1,\"mvSong\":0,\"bestShow\":1}"
        let url = "https://c.musicapp.migu.cn/v1.0/content/search_all.do?text=" + Http.enc(keyword)
            + "&pageNo=1&pageSize=\(limit)&isCopyright=1&sort=1&searchSwitch=" + Http.enc(switchJson)
        let r = Http.request(url, headers: headers(), timeout: 15)
        if r.code != 200 { return [] }
        let root = J.parse(r.raw)
        let items = J.arr(J.obj(root, "songResultData"), "result")
        if items.isEmpty { return [] }
        let songs = resolveAll(items) { resolve($0) }
        var out: [Song] = []
        for s in songs where !s.url.isEmpty {
            if out.count >= limit { break }
            out.append(s)
            Song.Registry.put(s)
        }
        return out
    }

    private static func resolve(_ it: [String: Any]) -> Song? {
        let contentId = J.str(it, "contentId")
        let copyrightId = J.str(it, "copyrightId")
        if contentId.isEmpty || copyrightId.isEmpty { return nil }

        // 搜集可用音质：rateFormats + newRateFormats + audioFormats，按体积降序试
        var formats: [[String: Any]] = []
        formats += J.arr(it, "rateFormats")
        formats += J.arr(it, "newRateFormats")
        formats += J.arr(it, "audioFormats")
        formats.sort { sizeOf($0) > sizeOf($1) }

        var tries = 0
        for f in formats {
            if tries >= 3 { break }
            let formatType = J.str(f, "formatType")
            let resourceType = J.str(f, "resourceType")
            if formatType.isEmpty || resourceType.isEmpty || formatType == "Z3D" { continue }
            tries += 1
            if let s = listenUrl(it, contentId, copyrightId, formatType, resourceType), !s.url.isEmpty {
                return s
            }
        }
        return nil
    }

    private static func sizeOf(_ f: [String: Any]) -> Double {
        var v = J.str(f, "size")
        if v.isEmpty {
            let ios = J.str(f, "iosSize")
            v = ios.isEmpty ? J.str(f, "androidSize", "0") : ios
        }
        v = v.replacingOccurrences(of: "MB", with: "").replacingOccurrences(of: "mb", with: "")
            .trimmingCharacters(in: .whitespaces)
        return Double(v) ?? 0
    }

    private static func listenUrl(_ it: [String: Any], _ contentId: String, _ copyrightId: String,
                                  _ toneFlag: String, _ resourceType: String) -> Song? {
        let url = "https://c.musicapp.migu.cn/strategy/listen-url/h5/v2.4"
            + "?contentId=" + contentId
            + "&copyrightId=" + copyrightId
            + "&resourceType=" + resourceType
            + "&netType=01"
            + "&toneFlag=" + toneFlag
            + "&scene="
            + "&lowerQualityContentId=" + contentId
        var h = headers()
        h["Content-Type"] = "application/json;charset=UTF-8"
        h["birth"] = "h5page"
        h["signature"] = "1"
        let r = Http.request(url, headers: h, timeout: 15)
        if r.code != 200 { return nil }

        let plain = decrypt(r.raw)
        if plain.isEmpty { return nil }
        let root = J.parse(plain)
        let data = J.obj(root, "data")
        var downloadUrl = J.str(data, "url")
        if downloadUrl.isEmpty {
            downloadUrl = "https://app.pd.nf.migu.cn/MIGUM3.0/v1.0/content/sub/listenSong.do"
                + "?channel=mx&copyrightId=" + copyrightId
                + "&contentId=" + contentId
                + "&toneFlag=" + toneFlag
                + "&resourceType=" + resourceType
                + "&userId=15548614588710179085069&netType=00"
        }
        if !downloadUrl.hasPrefix("http") { return nil }
        // 128k 那头换成 320k
        downloadUrl = downloadUrl.replacingOccurrences(of: "/MP3_128_16_Stero/", with: "/MP3_320_16_Stero/")

        // 探一下真身：拿真实体积/容器格式，顺便把放不出来的档位丢掉
        let probe = Http.probe(downloadUrl, headers: ["User-Agent": Http.UA, "Referer": "https://h5.nf.migu.cn/"])
        if !probe.ok { return nil }
        if !probe.url.isEmpty { downloadUrl = probe.url }

        var dur = 0
        if let song = J.obj(data, "song") {
            dur = Int(floor(J.num(song, "duration", 0)))
        }

        let s = Song()
        s.sourceId = ID
        s.sourceShort = SHORT
        s.sourceLabel = LABEL
        s.rid = contentId
        let name = J.str(it, "name")
        s.songName = clean(name.isEmpty ? J.str(it, "songName") : name)
        s.singers = joinNames(J.arr(it, "singers"), "name")
        if s.singers.isEmpty { s.singers = joinNames(J.arr(it, "singerList"), "name") }
        s.album = clean(J.str(it, "album"))
        if s.album.isEmpty { s.album = joinNames(J.arr(it, "albums"), "name") }
        s.coverUrl = coverUrl(it)
        s.durationSec = dur
        s.duration = Song.hms(dur)
        s.url = downloadUrl
        s.ext = Http.guessExt(downloadUrl, probe.mime)
        s.sizeBytes = probe.size
        s.fileSize = Song.mb(probe.size)
        s.lyricUrl = lyricUrl(contentId, copyrightId)
        return s
    }

    private static func lyricUrl(_ contentId: String, _ copyrightId: String) -> String {
        // 懒加载，播放时再取，搜索阶段不发这个请求
        return "https://app.c.nf.migu.cn/MIGUM3.0/strategy/pc/listen/v1.0?scene=&netType=01"
            + "&resourceType=2&copyrightId=" + copyrightId + "&contentId=" + contentId + "&toneFlag=PQ"
    }

    private static func coverUrl(_ it: [String: Any]) -> String {
        let imgs = J.arr(it, "imgItems")
        if let last = imgs.last {
            let u = J.str(last, "img")
            if !u.isEmpty { return u.hasPrefix("http") ? u : "https://d.musicapp.migu.cn" + u }
        }
        for k in ["img3", "img2", "img1"] {
            let u = J.str(it, k)
            if !u.isEmpty { return u.hasPrefix("http") ? u : "https://d.musicapp.migu.cn" + u }
        }
        return ""
    }

    private static func joinNames(_ arr: [[String: Any]], _ field: String) -> String {
        var parts: [String] = []
        for o in arr {
            let n = clean(J.str(o, field))
            if !n.isEmpty { parts.append(n) }
        }
        return parts.joined(separator: ", ")
    }

    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 播放时按需取歌词：先拿 lrcUrl，再拉正文
    static func lyric(_ s: Song) -> String {
        if !s.lyric.isEmpty { return s.lyric }
        let h = [
            "User-Agent": Http.UA,
            "Referer": "https://y.migu.cn/",
            "ua": "Android_migu",
            "version": "6.8.8",
            "channel": "014021I",
            "subchannel": "014021I",
        ]
        let r = Http.request(s.lyricUrl, headers: h, timeout: 15)
        if r.code == 200 {
            let root = J.parse(r.raw)
            let lrc = J.str(J.obj(root, "data"), "lrcUrl")
            if !lrc.isEmpty {
                let lr = Http.request(lrc, headers: h, timeout: 15)
                if lr.code == 200 { s.lyric = cleanLrc(lr.text) }
            }
        }
        return s.lyric
    }

    static func cleanLrc(_ text: String) -> String {
        var out = ""
        for line in text.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if t.hasPrefix("[") && (t.contains("ti:") || t.contains("ar:") || t.contains("al:")
                || t.contains("by:") || t.contains("offset:")) { continue }
            out += line + "\n"
        }
        return out
    }
}