import Foundation

public struct Playlist: Equatable, Sendable {
    public static let imageExtensions: Set<String> = ["heic", "heif", "jpg", "jpeg", "png", "tif", "tiff", "webp", "avif", "bmp", "gif", "jps", "mpo", "dng"]
    public static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "qt", "3gp", "mpg", "mpeg", "ts", "m2ts", "mts",
                                                      "mkv", "webm", "avi", "wmv", "flv", "ogv", "rmvb"]

    public private(set) var files: [URL] = []
    public private(set) var index = 0

    public init() {}

    public static func isMedia(_ url: URL) -> Bool {
        let e = url.pathExtension.lowercased()
        return imageExtensions.contains(e) || videoExtensions.contains(e)
    }

    public static func isImage(_ url: URL) -> Bool { imageExtensions.contains(url.pathExtension.lowercased()) }

    static func sorted(_ urls: [URL]) -> [URL] {
        urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Several files play in the order given.
    public init(files: [URL]) { self.files = files }

    /// Media in a folder in Finder order, positioned at `current`, which is always included.
    public init(folderContents: [URL], current: URL?) {
        var list = folderContents.filter { Self.isMedia($0) && !$0.lastPathComponent.hasPrefix(".") }
        func position(_ l: [URL]) -> Int? {
            l.firstIndex { $0.standardizedFileURL.path == current?.standardizedFileURL.path }
        }
        if let current, position(list) == nil { list.append(current) }
        files = Self.sorted(list)
        index = position(files) ?? 0
    }

    public var current: URL? { files.indices.contains(index) ? files[index] : nil }

    /// Moves by `step`, wrapping around. nil when there is nothing else to show.
    public mutating func advance(_ step: Int) -> URL? {
        guard files.count > 1 else { return nil }
        index = ((index + step) % files.count + files.count) % files.count
        return current
    }
}
