import Foundation

/// Turns arbitrary byte chunks into the most recent text lines.
public struct LineBuffer: Sendable {
    public let capacity: Int
    public let maxLineBytes: Int
    public private(set) var lines: [String] = []
    private var partial = Data()

    public init(capacity: Int = 400, maxLineBytes: Int = 4096) {
        self.capacity = capacity; self.maxLineBytes = maxLineBytes
    }

    public mutating func append(_ data: Data) {
        // Splitting on the newline byte first keeps UTF-8 characters whole across chunks.
        var parts = data.split(separator: 0x0a, omittingEmptySubsequences: false)[...]
        guard let first = parts.popFirst() else { return }
        partial.append(first)
        for part in parts {
            lines.append(Self.clean(partial))
            partial = Data(part)
        }
        if partial.count > maxLineBytes { lines.append(Self.clean(partial)); partial = Data() }
        if lines.count > capacity { lines.removeFirst(lines.count - capacity) }
    }

    /// Finished lines plus the unfinished last one.
    public var visible: [String] { partial.isEmpty ? lines : lines + [Self.clean(partial)] }

    public mutating func removeAll() { lines = []; partial = Data() }

    static func clean(_ d: Data) -> String {
        String(decoding: d, as: UTF8.self)
            .replacingOccurrences(of: "\u{1b}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\t", with: "    ")
    }
}

/// Follows a file like `tail -F`: survives truncation, replacement and the file not existing yet.
/// Not synchronised: use each instance from one queue.
public final class FileTail: @unchecked Sendable {
    public let url: URL
    public private(set) var buffer: LineBuffer
    public private(set) var exists = false
    private let backlog: UInt64
    private var offset: UInt64 = 0
    private var inode: UInt64?

    public init(url: URL, backlog: Int = 64 * 1024, capacity: Int = 400) {
        self.url = url; self.backlog = UInt64(backlog); buffer = LineBuffer(capacity: capacity)
    }

    /// Reads whatever is new. Returns true when the visible text or the file's existence changed.
    public func poll() -> Bool {
        var st = stat()
        guard stat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, let h = try? FileHandle(forReadingFrom: url) else {
            let changed = exists
            exists = false; inode = nil
            return changed
        }
        defer { try? h.close() }
        var changed = !exists
        exists = true
        let size = UInt64(st.st_size)
        if inode != UInt64(st.st_ino) || size < offset {
            if inode != nil || !buffer.visible.isEmpty { buffer.removeAll(); changed = true }
            inode = UInt64(st.st_ino)
            offset = 0
        }
        guard size > offset else { return changed }
        var dropFirstLine = false
        if size - offset > backlog { offset = size - backlog; dropFirstLine = true; buffer.removeAll() }
        guard (try? h.seek(toOffset: offset)) != nil, var data = try? h.read(upToCount: Int(size - offset)), !data.isEmpty else { return changed }
        offset += UInt64(data.count)
        if dropFirstLine, let nl = data.firstIndex(of: 0x0a) { data = data[data.index(after: nl)...] }
        buffer.append(data)
        return true
    }
}
