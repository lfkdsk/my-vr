import Foundation

public enum PanelSource: Codable, Equatable, Sendable {
    case window(WindowKey)
    case metrics
    case log(path: String)
}

public struct SavedPanel: Codable, Equatable, Sendable {
    public var source: PanelSource
    public var placement: PanelPlacement
    public init(source: PanelSource, placement: PanelPlacement) { self.source = source; self.placement = placement }
}

public struct NamedLayout: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    public var panels: [SavedPanel]
    public var id: String { name }
    public init(name: String, panels: [SavedPanel]) { self.name = name; self.panels = panels }
}

public struct EnvironmentOptions: Codable, Equatable, Sendable {
    public var gradient = true
    public var stars = false
    public var grid = false
    public init(gradient: Bool = true, stars: Bool = false, grid: Bool = false) {
        self.gradient = gradient; self.stars = stars; self.grid = grid
    }
}

public struct DeskDocument: Codable, Equatable, Sendable {
    public var layouts: [NamedLayout] = []
    /// Restored at the next launch.
    public var last: [SavedPanel] = []
    public var environment = EnvironmentOptions()
    /// Added to the display link's own estimate when predicting.
    public var extraPredictionMilliseconds: Double = 8
    public init() {}

    /// Saving under an existing name replaces it.
    public mutating func save(_ layout: NamedLayout) {
        if let i = layouts.firstIndex(where: { $0.name == layout.name }) { layouts[i] = layout } else { layouts.append(layout) }
    }
}

public struct LayoutStore: Sendable {
    public var url: URL
    public init(url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("my-vr/desk.json")) { self.url = url }

    /// An unreadable file is moved aside, not overwritten.
    public func load() -> DeskDocument {
        guard let data = try? Data(contentsOf: url) else { return DeskDocument() }
        if let doc = try? JSONDecoder().decode(DeskDocument.self, from: data) { return doc }
        let bad = url.appendingPathExtension("bad")
        try? FileManager.default.removeItem(at: bad)
        try? FileManager.default.moveItem(at: url, to: bad)
        return DeskDocument()
    }

    public func save(_ doc: DeskDocument) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try e.encode(doc).write(to: url, options: .atomic)
    }
}
