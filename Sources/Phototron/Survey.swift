import Foundation
import Photos

/// A rough map of where the reclaimable space is, so you can start with the biggest win.
struct Survey: Codable {
    var date: Date
    var scopeLabel: String
    var largeVideoBytes: Int64 = 0
    var largeVideoCount = 0
    var sessionBytes: Int64 = 0
    var sessionCount = 0
    var recordingBytes: Int64 = 0
    var recordingCount = 0
    var screenshotBytes: Int64 = 0      // estimated from a sample
    var screenshotCount = 0
    var burstBytes: Int64 = 0           // estimated from a sample
    var burstCount = 0
    var photoCount = 0
    var videoCount = 0
    var videoBytes: Int64 = 0

    static var url: URL {
        Persisted.fileURL.deletingLastPathComponent().appendingPathComponent("survey.json")
    }

    static func load() -> Survey? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Survey.self, from: d)
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { try? d.write(to: Survey.url, options: .atomic) }
    }
}

enum Surveyor {
    /// Runs off the main thread. Items you've already decided on, and favorites, are left out.
    static func run(range: (start: Date, end: Date)?, scopeLabel: String, decided: Set<String>,
                    progress: @escaping (String) -> Void) -> Survey {
        var s = Survey(date: Date(), scopeLabel: scopeLabel)

        func options(_ extra: NSPredicate? = nil) -> PHFetchOptions {
            let o = PHFetchOptions()
            o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
            var parts: [NSPredicate] = []
            if let range {
                parts.append(NSPredicate(format: "creationDate >= %@ AND creationDate < %@",
                                         range.start as NSDate, range.end as NSDate))
            }
            if let extra { parts.append(extra) }
            if !parts.isEmpty { o.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: parts) }
            return o
        }

        // Videos: exact sizes.
        progress("Measuring videos…")
        var videos: [PHAsset] = []
        PHAsset.fetchAssets(with: .video, options: options()).enumerateObjects { a, _, _ in
            if !decided.contains(a.localIdentifier) && !a.isFavorite { videos.append(a) }
        }
        var normal: [PHAsset] = []
        for (i, v) in videos.enumerated() {
            if i % 200 == 0 && i > 0 { progress("Measuring videos… \(i) of \(videos.count)") }
            let info = SizeCache.shared.info(v)
            s.videoCount += 1
            s.videoBytes += info.bytes
            let name = info.filename.lowercased()
            if name.hasPrefix("rpreplay") || name.hasPrefix("screenrecording") || name.contains("screen recording") {
                s.recordingCount += 1
                s.recordingBytes += info.bytes
            } else {
                normal.append(v)
                if info.bytes >= Tuning.largeVideoBytes {
                    s.largeVideoCount += 1
                    s.largeVideoBytes += info.bytes
                }
            }
        }
        var current: [PHAsset] = []
        func closeSession() {
            if current.count >= Tuning.sessionMinVideos {
                s.sessionCount += current.count
                s.sessionBytes += current.reduce(Int64(0)) { $0 + SizeCache.shared.info($1).bytes }
            }
        }
        for v in normal {
            let d = v.creationDate ?? .distantPast
            if let last = current.last, d.timeIntervalSince(last.creationDate ?? .distantPast) <= Tuning.sessionGap {
                current.append(v)
            } else {
                closeSession()
                current = [v]
            }
        }
        closeSession()

        // Photos: count screenshots and burst-like shots, and estimate sizes from a sample.
        progress("Counting photos…")
        var shots: [PHAsset] = []
        var photoSample: [PHAsset] = []
        var lastDate: Date? = nil
        let images = PHAsset.fetchAssets(with: .image, options: options())
        let every = max(1, images.count / 200)
        images.enumerateObjects { a, i, _ in
            if decided.contains(a.localIdentifier) || a.isFavorite { return }
            if a.mediaSubtypes.contains(.photoScreenshot) {
                shots.append(a)
                return
            }
            s.photoCount += 1
            if i % every == 0 { photoSample.append(a) }
            if let d = a.creationDate {
                if let l = lastDate, d.timeIntervalSince(l) <= 3 { s.burstCount += 1 }
                lastDate = d
            }
        }
        progress("Estimating photo sizes…")
        func average(_ list: [PHAsset]) -> Int64 {
            guard !list.isEmpty else { return 0 }
            return list.reduce(Int64(0)) { $0 + SizeCache.shared.info($1).bytes } / Int64(list.count)
        }
        s.screenshotCount = shots.count
        let shotStride = max(1, shots.count / 150)
        var shotSample: [PHAsset] = []
        for (i, a) in shots.enumerated() where i % shotStride == 0 { shotSample.append(a) }
        s.screenshotBytes = average(shotSample) * Int64(shots.count)
        s.burstBytes = average(photoSample) * Int64(s.burstCount)
        SizeCache.shared.save()
        return s
    }
}
