import Foundation

/// JSON 取值小工具：对应 Java 里 org.json 的 optString / optJSONObject / optJSONArray
enum J {
    static func parse(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    static func parse(_ text: String) -> [String: Any] {
        parse(Data(text.utf8))
    }

    static func str(_ d: [String: Any]?, _ k: String, _ def: String = "") -> String {
        guard let d = d else { return def }
        if let s = d[k] as? String { return s }
        if let n = d[k] as? NSNumber { return n.stringValue }
        return def
    }

    static func num(_ d: [String: Any]?, _ k: String, _ def: Double = 0) -> Double {
        guard let d = d else { return def }
        if let n = d[k] as? NSNumber { return n.doubleValue }
        if let s = d[k] as? String, let v = Double(s) { return v }
        return def
    }

    static func obj(_ d: [String: Any]?, _ k: String) -> [String: Any]? {
        d?[k] as? [String: Any]
    }

    static func arr(_ d: [String: Any]?, _ k: String) -> [[String: Any]] {
        guard let a = d?[k] as? [Any] else { return [] }
        return a.compactMap { $0 as? [String: Any] }
    }

    static func json(_ o: Any) -> String {
        guard JSONSerialization.isValidJSONObject(o),
              let d = try? JSONSerialization.data(withJSONObject: o, options: []),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }
}

/// 并发解析一批搜索结果，最多 5 个并发，按原顺序返回成功项。
/// 对应 Java 里 newFixedThreadPool(5) + Future.get(14s) 那一段。
func resolveAll(_ items: [[String: Any]], timeout: TimeInterval = 25,
                _ fn: @escaping ([String: Any]) -> Song?) -> [Song] {
    if items.isEmpty { return [] }
    let lock = NSLock()
    var results = [Song?](repeating: nil, count: items.count)
    let sem = DispatchSemaphore(value: 5)
    let group = DispatchGroup()
    for (i, it) in items.enumerated() {
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            sem.wait()
            let s = fn(it)
            sem.signal()
            lock.lock()
            results[i] = s
            lock.unlock()
            group.leave()
        }
    }
    _ = group.wait(timeout: .now() + timeout)
    lock.lock()
    defer { lock.unlock() }
    return results.compactMap { $0 }
}