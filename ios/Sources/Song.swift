import Foundation

/// 一首解析完成的歌：前端拿 token 播放/下载，服务端靠 token 找回真实地址。
/// 对应安卓版 Song.java
final class Song {
    let token: String
    var sourceId = ""      // MiguMusicClient / NeteaseMusicClient
    var sourceShort = ""   // Migu / Netease
    var sourceLabel = ""   // 咪咕音乐 / 网易云音乐
    var songName = ""
    var singers = ""
    var album = ""
    var ext = "mp3"
    var sizeBytes: Int64 = 0
    var fileSize = ""
    var duration = ""      // h:mm:ss
    var durationSec = 0
    var coverUrl = ""
    var lyricUrl = ""
    var url = ""           // 真实音频地址
    var lyric = ""
    var rid = ""           // 平台内部 id

    init() {
        let u = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        token = String(u.prefix(12))
    }

    var lossless: Bool {
        ["flac", "wav", "ape", "alac"].contains(ext)
    }

    /// 前端 /api/search 的 result 事件体
    func toJson() -> [String: Any] {
        var o: [String: Any] = [:]
        o["token"] = token
        o["source"] = sourceShort
        o["source_label"] = sourceLabel
        o["song_name"] = songName.isEmpty ? "未知曲目" : songName
        o["singers"] = singers.isEmpty ? "未知艺人" : singers
        o["album"] = album
        o["ext"] = ext
        o["file_size"] = fileSize
        o["duration"] = duration
        o["cover_url"] = coverUrl
        o["has_lyric"] = !lyric.isEmpty
        o["lossless"] = lossless
        return o
    }

    static func hms(_ sec: Int) -> String {
        if sec <= 0 { return "" }
        let h = sec / 3600
        let m = (sec % 3600) / 60
        let s = sec % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }

    static func mb(_ bytes: Int64) -> String {
        if bytes <= 0 { return "" }
        return String(format: "%.2f MB", Double(bytes) / 1048576.0)
    }

    /// 进程内注册表：token -> Song
    final class Registry {
        private static var map: [String: Song] = [:]
        private static var order: [String] = []
        private static let lock = NSLock()

        static func put(_ s: Song) {
            lock.lock()
            defer { lock.unlock() }
            if map[s.token] == nil { order.append(s.token) }
            map[s.token] = s
            if map.count > 800 {
                for _ in 0..<200 where !order.isEmpty {
                    let k = order.removeFirst()
                    map.removeValue(forKey: k)
                }
            }
        }

        static func get(_ token: String) -> Song? {
            lock.lock()
            defer { lock.unlock() }
            return map[token]
        }
    }
}