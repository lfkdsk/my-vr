import CoreGraphics
import Foundation

/// A real window on this Mac.
public struct WindowInfo: Identifiable, Equatable, Hashable, Sendable {
    public var id: CGWindowID
    public var pid: pid_t
    public var bundleID: String
    public var appName: String
    public var title: String
    /// Points, origin at the top left of the main display.
    public var frame: CGRect
    /// False when minimised, hidden or on another desktop: macOS then usually delivers no picture.
    public var isOnScreen: Bool
    public init(id: CGWindowID, pid: pid_t, bundleID: String, appName: String, title: String, frame: CGRect, isOnScreen: Bool = true) {
        self.isOnScreen = isOnScreen
        self.id = id; self.pid = pid; self.bundleID = bundleID; self.appName = appName; self.title = title; self.frame = frame
    }
    public var label: String { title.isEmpty ? appName : "\(appName) — \(title)" }
}

/// What a layout remembers about a window.
public struct WindowKey: Codable, Equatable, Sendable {
    public var bundleID: String
    public var appName: String
    public var title: String
    public init(bundleID: String, appName: String, title: String) {
        self.bundleID = bundleID; self.appName = appName; self.title = title
    }
    public init(_ w: WindowInfo) { self.init(bundleID: w.bundleID, appName: w.appName, title: w.title) }
}

public enum WindowMatcher {
    /// Lower case, without unread counters, edit markers or a trailing application name.
    public static func normalize(_ title: String, appName: String = "") -> String {
        var t = title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.replacingOccurrences(of: #"^[\(\[（]\d+\+?[\)\]）]\s*"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"^[•●*]\s*"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s*[—–-]\s*(edited|已编辑)$"#, with: "", options: .regularExpression)
        let app = appName.lowercased()
        if !app.isEmpty {
            for dash in [" - ", " — ", " – "] where t.hasSuffix(dash + app) { t.removeLast((dash + app).count) }
        }
        return t
    }

    /// 0 when it is another application, otherwise 0.1...1 by how alike the titles are.
    public static func score(_ key: WindowKey, _ w: WindowInfo) -> Double {
        guard key.bundleID.lowercased() == w.bundleID.lowercased() else { return 0 }
        if key.title == w.title { return 1 }
        let a = normalize(key.title, appName: key.appName), b = normalize(w.title, appName: w.appName)
        if a == b { return 0.95 }
        guard !a.isEmpty, !b.isEmpty else { return 0.1 }
        if min(a.count, b.count) >= 4, a.contains(b) || b.contains(a) { return 0.8 }
        let ta = tokens(a), tb = tokens(b)
        let union = ta.union(tb).count
        return 0.1 + (union == 0 ? 0 : 0.6 * Double(ta.intersection(tb).count) / Double(union))
    }

    /// One window per key at most, best pairs first. Keys without a window of the same application get nil.
    public static func assign(_ keys: [WindowKey], to windows: [WindowInfo]) -> [WindowInfo?] {
        var pairs: [(score: Double, k: Int, w: Int)] = []
        for (k, key) in keys.enumerated() {
            for (w, window) in windows.enumerated() {
                let s = score(key, window)
                if s > 0 { pairs.append((s, k, w)) }
            }
        }
        pairs.sort { ($1.score, $0.k, $0.w) < ($0.score, $1.k, $1.w) }
        var out = [WindowInfo?](repeating: nil, count: keys.count), used = Set<Int>()
        for p in pairs where out[p.k] == nil && !used.contains(p.w) { out[p.k] = windows[p.w]; used.insert(p.w) }
        return out
    }

    /// Accessibility gives no window number, so find the captured window by frame and title.
    public static func indexOfAccessibilityWindow(for w: WindowInfo, among list: [(title: String, frame: CGRect)]) -> Int? {
        func cost(_ e: (title: String, frame: CGRect)) -> Double {
            let f = abs(e.frame.minX - w.frame.minX) + abs(e.frame.minY - w.frame.minY)
                + abs(e.frame.width - w.frame.width) + abs(e.frame.height - w.frame.height)
            return Double(f) + (e.title == w.title ? 0 : 40)
        }
        guard let best = list.indices.min(by: { cost(list[$0]) < cost(list[$1]) }) else { return nil }
        let hit = list[best]
        return hit.title == w.title || cost(hit) <= 60 ? best : nil
    }

    private static func tokens(_ s: String) -> Set<String> {
        var out = Set<String>()
        s.enumerateSubstrings(in: s.startIndex..., options: .byWords) { t, _, _, _ in if let t { out.insert(t) } }
        return out
    }
}
