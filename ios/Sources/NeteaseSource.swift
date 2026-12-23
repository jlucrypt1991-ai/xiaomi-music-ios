import Foundation

/// 网易云音乐：官方 cloudsearch 检索 + song/media/outer 直链，全部官方域名。
/// 移植自 NeteaseSource.java
enum NeteaseSource {

    static let ID = "NeteaseMusicClient"
    static let SHORT = "Netease"
    static let LABEL = "网易云音乐"

    static func headers() -> [String: String] {
        [
            "User-Agent": Http.UA,
            "Referer": "https://music.163.com/",
            "Origin": "https://music.163.com",
            "Accept": "*/*",
            "Cookie": "appver=8.7.01; os=pc; channel=netease;",
        ]
    }

    static func search(_ keyword: String, _ limit: Int) -> [Song] {
        let form = "s=" + Http.enc(keyword) + "&type=1&limit=\(limit)&offset=0&total=true&csrf_token="
        let r = Http.postForm("https://music.163.com/api/cloudsearch/pc", form, headers())
        if r.code != 200 { return [] }
        let root = J.parse(r.raw)
        let items = J.arr(J.obj(root, "result"), "songs")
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
        let id = J.str(it, "id")
        if id.isEmpty { return nil }
        let name = J.str(it, "name")
        var singer = names(J.arr(it, "ar"), "name")
        if singer.isEmpty { singer = names(J.arr(it, "artists"), "name") }
        var al = J.obj(it, "al")
        if al == nil { al = J.obj(it, "album") }
        let album = J.str(al, "name")
        var cover = J.str(al, "picUrl")
        if !cover.isEmpty {
            cover += cover.contains("?") ? "&param=300y300" : "?param=300y300"
        }
        let durSec = Int((J.num(it, "dt", 0) / 1000.0).rounded())

        // 官方外链：非 VIP 曲目会 302 到 CDN，可直接给 <audio>
        let outer = "https://music.163.com/song/media/outer/url?id=" + id + ".mp3"
        let p = Http.probe(outer, headers: ["User-Agent": Http.UA, "Referer": "https://music.163.com/"])
        if !p.ok { return nil }   // 版权受限 / 需要会员，直接丢弃，不占列表

        let s = Song()
        s.sourceId = ID
        s.sourceShort = SHORT
        s.sourceLabel = LABEL
        s.rid = id
        s.songName = name
        s.singers = singer
        s.album = album
        s.coverUrl = cover
        s.durationSec = durSec
        s.duration = Song.hms(durSec)
        s.url = p.url.isEmpty ? outer : p.url
        s.ext = Http.guessExt(s.url, p.mime)
        s.sizeBytes = p.size
        s.fileSize = Song.mb(p.size)
        return s
    }

    private static func names(_ arr: [[String: Any]], _ field: String) -> String {
        var parts: [String] = []
        for o in arr {
            let n = J.str(o, field).trimmingCharacters(in: .whitespaces)
            if !n.isEmpty { parts.append(n) }
        }
        return parts.joined(separator: ", ")
    }

    static func lyric(_ s: Song) -> String {
        if !s.lyric.isEmpty { return s.lyric }
        if s.rid.isEmpty { return "" }
        let url = "https://music.163.com/api/song/lyric?id=" + s.rid + "&lv=1&kv=1&tv=-1"
        let r = Http.request(url, headers: headers(), timeout: 15)
        if r.code == 200 {
            let root = J.parse(r.raw)
            if let lrc = J.obj(root, "lrc") {
                s.lyric = MiguSource.cleanLrc(J.str(lrc, "lyric"))
            }
        }
        return s.lyric
    }
}