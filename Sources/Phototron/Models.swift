import Foundation
import Photos

/// Thresholds you can tune. Rebuild after changing.
enum Tuning {
    /// Photos taken within this many seconds of each other are compared for similarity.
    static let pairWindow: TimeInterval = 120
    /// Laplacian variance below this (on a small thumbnail) is flagged as blurry.
    static let blurVariance: Double = 30
    /// Mean brightness (0-1) below this is flagged as very dark.
    static let darkLuma: Double = 0.07
    /// Photos with fewer pixels than this are flagged as low resolution.
    static let lowResPixels = 500_000
    /// Videos at least this big show up as "large video" cards.
    static let largeVideoBytes: Int64 = 100 * 1024 * 1024
    /// Videos shot within this gap of each other count as one session.
    static let sessionGap: TimeInterval = 20 * 60
    static let sessionMinVideos = 3
    /// Upper bound of photos analysed per batch, so a scan never runs long.
    static let maxPhotosPerPass = 3000
    /// Most thumbnails shown on one card.
    static let gridCap = 12
}

enum CardKind: String {
    case screenshots, recordings, duplicates, quality, largeVideo, videoSession, videoDuplicates, shortClips

    var title: String {
        switch self {
        case .videoDuplicates: return "Duplicate videos"
        case .shortClips: return "Short clips"
        case .screenshots: return "Screenshots"
        case .recordings: return "Screen recordings"
        case .duplicates: return "Similar shots"
        case .quality: return "Low quality"
        case .largeVideo: return "Large video"
        case .videoSession: return "Video session"
        }
    }

    var symbol: String {
        switch self {
        case .videoDuplicates: return "film.stack"
        case .shortClips: return "timer"
        case .screenshots: return "camera.viewfinder"
        case .recordings: return "record.circle"
        case .duplicates: return "square.on.square"
        case .quality: return "eye.slash"
        case .largeVideo: return "externaldrive"
        case .videoSession: return "film.stack"
        }
    }
}

/// What a batch covers: the daily mix, or one kind of clutter.
enum Scope: String, CaseIterable, Identifiable {
    case mix, later, duplicates, quality, screenshots, recordings, largeVideo, videoDuplicates, shortClips

    var id: String { rawValue }
    var kind: CardKind? { CardKind(rawValue: rawValue) }

    var title: String { kind?.title ?? (self == .later ? "Decide later" : "Daily sweep") }
    var symbol: String { kind?.symbol ?? (self == .later ? "clock.arrow.circlepath" : "sparkles") }

    var blurb: String {
        switch self {
        case .mix: return "A short mix of everything: similar shots, weak photos, screenshots and heavy videos."
        case .later: return "Cards you set aside to decide when you have a clearer head or a bigger screen."
        case .duplicates: return "Bursts and near-identical photos. The best one is kept for you."
        case .quality: return "Blurry, very dark or tiny photos."
        case .screenshots: return "Screenshots, oldest first. All start in the trash; keep the ones you still need."
        case .recordings: return "Screen recordings, biggest first."
        case .largeVideo: return "Your biggest videos, largest first."
        case .videoDuplicates: return "Copies of the same video: same length, resolution and file size."
        case .shortClips: return "Videos under 5 seconds, which are often accidental."
        }
    }
}

struct ReviewCard: Identifiable {
    let id = UUID()
    let kind: CardKind
    let assets: [PHAsset]
    let reason: String
    /// localIdentifiers currently marked for deletion.
    var marked: Set<String>
}

struct Persisted: Codable {
    var reviewed: Set<String> = []
    var cursor: Date? = nil
    var totalFreedBytes: Int64 = 0
    var totalDeleted: Int = 0
    var streak: Int = 0
    var lastCompletedDay: String? = nil
    var reminderEnabled: Bool = true
    var reminderHour: Int = 18
    var reminderMinute: Int = 0
    var batchSize: Int = 10
    var similarity: Double = 0.4
    // Optional so older state files still load.
    /// Items marked for deletion but not yet deleted (survives quitting mid-batch).
    var pendingDelete: [String]? = nil
    var claudeModel: String? = nil
    var autoClaude: Bool? = nil
    /// Learned scoring weights and how often you've agreed with the suggested pick.
    var weights: [Double]? = nil
    var calib: [String: [Int]]? = nil
    var agreeCount: Int? = nil
    var overrideCount: Int? = nil
    var faceMatch: Double? = nil
    var rangeEnabled: Bool? = nil
    var rangeStart: Date? = nil
    var rangeEnd: Date? = nil

    /// Start (inclusive) and end (exclusive) of the date range, when one is on.
    var activeRange: (start: Date, end: Date)? {
        guard rangeEnabled == true, let s = rangeStart, let e = rangeEnd else { return nil }
        let cal = Calendar.current
        let lo = cal.startOfDay(for: min(s, e))
        let hi = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: max(s, e))) ?? max(s, e)
        return (lo, hi)
    }

    static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Phototron", isDirectory: true)
        // Early builds were called PhotoSweep; carry their data over once.
        let legacy = base.appendingPathComponent("PhotoSweep", isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path), fm.fileExists(atPath: legacy.path) {
            try? fm.moveItem(at: legacy, to: dir)
        }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("state.json")
    }

    static func load() -> Persisted {
        guard let d = try? Data(contentsOf: fileURL),
              let p = try? JSONDecoder().decode(Persisted.self, from: d) else { return Persisted() }
        return p
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) {
            try? d.write(to: Persisted.fileURL, options: .atomic)
        }
    }
}

struct AssetInfo: Codable {
    let bytes: Int64
    let filename: String
    /// File format of the original, e.g. "HEIC", "JPEG", "RAW", "RAW + JPEG", "MOV".
    var format: String? = nil
}

/// File sizes and original filenames. Looking them up is slow (and very slow for iCloud videos),
/// so results are kept in memory and on disk between launches.
final class SizeCache {
    static let shared = SizeCache()
    private var map: [String: AssetInfo] = [:]
    private var dirty = false
    private let lock = NSLock()

    private static var url: URL {
        Persisted.fileURL.deletingLastPathComponent().appendingPathComponent("sizes.json")
    }

    private init() {
        if let d = try? Data(contentsOf: SizeCache.url),
           let saved = try? JSONDecoder().decode([String: AssetInfo].self, from: d) {
            map = saved
        }
    }

    /// Answer from memory only; never blocks.
    func peek(_ id: String) -> AssetInfo? {
        lock.lock(); defer { lock.unlock() }
        // Entries saved before formats were recorded are measured again once.
        guard let hit = map[id], hit.format != nil else { return nil }
        return hit
    }

    private static let rawExtensions: Set<String> = ["ARW", "DNG", "CR2", "CR3", "NEF", "RAF", "ORF", "RW2", "SRW", "PEF", "3FR", "IIQ", "RAW"]

    /// Works out the original's format from its files: a RAW alone, a RAW with its JPEG, or a plain type.
    private static func format(of resources: [PHAssetResource]) -> String {
        var raw = false
        var plain: [String] = []
        for r in resources where r.type == .photo || r.type == .alternatePhoto || r.type == .video {
            var ext = (r.originalFilename as NSString).pathExtension.uppercased()
            if rawExtensions.contains(ext) {
                raw = true
                continue
            }
            if ext == "JPG" { ext = "JPEG" }
            if ext == "HEIF" { ext = "HEIC" }
            if !ext.isEmpty && !plain.contains(ext) { plain.append(ext) }
        }
        if raw { return plain.first.map { "RAW + \($0)" } ?? "RAW" }
        return plain.first ?? ""
    }

    /// May take a while the first time. Don't call on the main thread for many assets.
    func info(_ asset: PHAsset) -> AssetInfo {
        let id = asset.localIdentifier
        if let hit = peek(id) { return hit }

        var total: Int64 = 0
        var name = ""
        let sizeSelector = NSSelectorFromString("fileSize")
        let resources = PHAssetResource.assetResources(for: asset)
        for r in resources {
            if r.responds(to: sizeSelector), let n = r.value(forKey: "fileSize") as? NSNumber {
                total += n.int64Value
            }
            if name.isEmpty { name = r.originalFilename }
        }
        let info = AssetInfo(bytes: total, filename: name, format: SizeCache.format(of: resources))
        lock.lock(); map[id] = info; dirty = true; lock.unlock()
        return info
    }

    /// Writes new measurements to disk so the next scan doesn't repeat them.
    func save() {
        lock.lock()
        let snapshot = map
        let needed = dirty
        dirty = false
        lock.unlock()
        guard needed, let d = try? JSONEncoder().encode(snapshot) else { return }
        try? d.write(to: SizeCache.url, options: .atomic)
    }
}

/// Short labels for what kind of item something is: RAW, Live Photo, burst, slo-mo and so on.
enum MediaTags {
    static func tags(_ a: PHAsset, format: String?) -> [String] {
        var t: [String] = []
        if let f = format, f.hasPrefix("RAW") { t.append(f) }
        let s = a.mediaSubtypes
        if s.contains(.photoLive) { t.append("LIVE") }
        if a.representsBurst { t.append("BURST") }
        if a.playbackStyle == .imageAnimated { t.append("GIF") }
        if s.contains(.photoHDR) { t.append("HDR") }
        if s.contains(.photoDepthEffect) { t.append("PORTRAIT") }
        if s.contains(.photoPanorama) { t.append("PANO") }
        if s.contains(.videoHighFrameRate) { t.append("SLO-MO") }
        if s.contains(.videoTimelapse) { t.append("TIME-LAPSE") }
        if s.contains(.videoCinematic) { t.append("CINEMATIC") }
        if s.contains(.photoScreenshot) { t.append("SCREENSHOT") }
        return t
    }
}

enum Fmt {
    static func bytes(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }

    static func duration(_ t: TimeInterval) -> String {
        let s = Int(t.rounded())
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func day(_ d: Date?) -> String {
        guard let d else { return "Unknown date" }
        return d.formatted(date: .abbreviated, time: .omitted)
    }

    static func dayKey(_ d: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar.current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }
}
