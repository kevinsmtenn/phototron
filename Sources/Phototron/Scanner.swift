import AppKit
import Foundation
import Photos
import Vision

struct ScanResult {
    var cards: [ReviewCard]
    var cursor: Date?
    var analyzed: Int
}

/// Builds one daily batch of review cards. Runs off the main thread.
final class Scanner {
    private let reviewed: Set<String>
    private let cursor: Date?
    private let batchSize: Int
    private let threshold: Float
    private let range: (start: Date, end: Date)?
    private let only: CardKind?
    /// When set, only these items are looked at (a filtered slice of the library).
    private let allowed: Set<String>?
    private let progress: (String) -> Void

    init(reviewed: Set<String>, cursor: Date?, batchSize: Int, threshold: Float,
         range: (start: Date, end: Date)?, only: CardKind?, allowed: Set<String>? = nil, progress: @escaping (String) -> Void) {
        self.reviewed = reviewed
        self.cursor = cursor
        self.batchSize = batchSize
        self.threshold = threshold
        self.range = range
        self.only = only
        self.allowed = allowed
        self.progress = progress
    }

    private struct Item {
        let asset: PHAsset
        let date: Date
        let image: CGImage
        let sharp: Double
        let luma: Double
        var fp: VNFeaturePrintObservation?
        var printTried = false
    }

    /// Limits a fetch to the chosen date range, combined with any extra predicate.
    private func scoped(_ extra: NSPredicate? = nil) -> NSPredicate? {
        var parts: [NSPredicate] = []
        if let range {
            parts.append(NSPredicate(format: "creationDate >= %@ AND creationDate < %@",
                                     range.start as NSDate, range.end as NSDate))
        }
        if let extra { parts.append(extra) }
        if parts.isEmpty { return nil }
        return NSCompoundPredicate(andPredicateWithSubpredicates: parts)
    }

    /// Already decided, or outside the slice being cleaned up.
    private func skip(_ id: String) -> Bool {
        if reviewed.contains(id) { return true }
        if let allowed, !allowed.contains(id) { return true }
        return false
    }

    /// Card allowance for a kind: its share of a mixed batch, or the whole batch when focused on it.
    private func quota(_ kind: CardKind, mixed: Int) -> Int {
        guard let only else { return mixed }
        return only == kind ? batchSize : 0
    }

    func run() -> ScanResult {
        var cards: [ReviewCard] = []
        let n = batchSize
        let shotMax = quota(.screenshots, mixed: max(1, n / 8))
        let recMax = quota(.recordings, mixed: 1)
        // Sessions are no longer a clean-up category; Library filters cover "videos from one night".
        let sessionMax = 0
        let largeMax = quota(.largeVideo, mixed: max(1, n / 6))
        let dupVideoMax = quota(.videoDuplicates, mixed: max(1, n / 8))
        let shortMax = quota(.shortClips, mixed: 1)
        let needVideos = shotMax > 0 || recMax > 0 || sessionMax > 0 || largeMax > 0 || dupVideoMax > 0 || shortMax > 0

        // ---- Videos: sizes, screen recordings, sessions, large files ----
        progress("Looking at videos…")
        let vOpts = PHFetchOptions()
        vOpts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        vOpts.predicate = scoped()
        let vFetch = PHAsset.fetchAssets(with: .video, options: vOpts)
        var videos: [PHAsset] = []
        if needVideos {
            vFetch.enumerateObjects { a, _, _ in
                if !self.skip(a.localIdentifier) && !a.isFavorite { videos.append(a) }
            }
        }

        var recordings: [PHAsset] = []
        var normalVideos: [PHAsset] = []
        for (i, v) in videos.enumerated() {
            if Task.isCancelled { break }
            if i % 200 == 0 && i > 0 { progress("Measuring videos… \(i) of \(videos.count)") }
            let name = SizeCache.shared.info(v).filename.lowercased()
            if name.hasPrefix("rpreplay") || name.hasPrefix("screenrecording") || name.contains("screen recording") {
                recordings.append(v)
            } else {
                normalVideos.append(v)
            }
        }

        // ---- Screenshots ----
        progress("Collecting screenshots…")
        let sOpts = PHFetchOptions()
        sOpts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        sOpts.predicate = scoped(NSPredicate(format: "(mediaSubtypes & %d) != 0",
                                             Int(PHAssetMediaSubtype.photoScreenshot.rawValue)))
        let sFetch = PHAsset.fetchAssets(with: .image, options: sOpts)
        var shots: [PHAsset] = []
        let shotPhotoCards = shotMax
        if shotMax > 0 {
            sFetch.enumerateObjects { a, _, stop in
                if !self.skip(a.localIdentifier) && !a.isFavorite { shots.append(a) }
                if shots.count >= shotPhotoCards * Tuning.gridCap { stop.pointee = true }
            }
        }
        var s = 0
        while s < shots.count {
            let chunk = Array(shots[s..<min(s + Tuning.gridCap, shots.count)])
            s += Tuning.gridCap
            cards.append(ReviewCard(
                kind: .screenshots, assets: chunk,
                reason: "\(chunk.count) screenshot\(chunk.count == 1 ? "" : "s") from \(Fmt.day(chunk.first?.creationDate)) onward. All set to go in the trash; switch any you want to keep.",
                marked: Set(chunk.map { $0.localIdentifier })))
        }
        let sortedRecordings = recordings.sorted {
            SizeCache.shared.info($0).bytes > SizeCache.shared.info($1).bytes
        }
        var r = 0
        var recCards = 0
        while r < sortedRecordings.count && recCards < recMax {
            let chunk = Array(sortedRecordings[r..<min(r + 6, sortedRecordings.count)])
            r += 6
            recCards += 1
            let total = chunk.reduce(Int64(0)) { $0 + SizeCache.shared.info($1).bytes }
            cards.append(ReviewCard(
                kind: .recordings, assets: chunk,
                reason: "\(chunk.count) screen recording\(chunk.count == 1 ? "" : "s") · \(Fmt.bytes(total)). Trash the ones you don't need.",
                marked: []))
        }

        // ---- Duplicate videos ----
        // A real copy (re-import, AirDrop back to yourself, a second export) keeps the original
        // recording time and length. Distinct clips never share a recording time to the second,
        // so that is the main test; the opening frame must also look the same. File size and
        // resolution are not used: constant-bitrate clips of equal length often match by chance,
        // and copies are often re-encoded at another size.
        var used = Set<String>()
        var videoDupCards: [ReviewCard] = []
        if dupVideoMax > 0 {
            let timed = normalVideos
                .filter { $0.duration >= 1 && $0.creationDate != nil }
                .sorted { $0.creationDate! < $1.creationDate! }
            var candidates: [[PHAsset]] = []
            var run: [PHAsset] = []
            func closeRun() {
                if run.count > 1 { candidates.append(run) }
                run = []
            }
            for v in timed {
                if let first = run.first,
                   v.creationDate!.timeIntervalSince(first.creationDate!) <= 2,
                   abs(v.duration - first.duration) <= 0.5 {
                    run.append(v)
                } else {
                    closeRun()
                    run = [v]
                }
            }
            closeRun()

            // Confirm by picture: compare the opening frames.
            var groups: [[PHAsset]] = []
            for cand in candidates {
                progress("Checking possible duplicate videos…")
                let prints = cand.map { a -> VNFeaturePrintObservation? in
                    guard let cg = Scanner.thumbnail(a, side: 320) else { return nil }
                    return Scanner.featurePrint(cg)
                }
                guard let base = prints[0] else { continue }
                var group: [PHAsset] = [cand[0]]
                for j in 1..<cand.count {
                    guard let p = prints[j] else { continue }
                    var d: Float = 10
                    try? p.computeDistance(&d, to: base)
                    if d < 0.25 { group.append(cand[j]) }
                }
                if group.count > 1 { groups.append(group) }
            }
            groups.sort { a, b in
                SizeCache.shared.info(a[0]).bytes * Int64(a.count - 1) > SizeCache.shared.info(b[0]).bytes * Int64(b.count - 1)
            }
            for group in groups.prefix(dupVideoMax) {
                // Keep the largest copy (usually the original quality); the rest go in the trash by default.
                let ordered = Array(group.sorted {
                    SizeCache.shared.info($0).bytes > SizeCache.shared.info($1).bytes
                }.prefix(Tuning.gridCap))
                ordered.forEach { used.insert($0.localIdentifier) }
                let extra = ordered.dropFirst()
                let frees = extra.reduce(Int64(0)) { $0 + SizeCache.shared.info($1).bytes }
                videoDupCards.append(ReviewCard(
                    kind: .videoDuplicates, assets: ordered,
                    reason: "\(ordered.count) copies of one recording: same recording time and length, and the same opening frame. Keeping the largest frees \(Fmt.bytes(frees)). Play them to be sure.",
                    marked: Set(extra.map { $0.localIdentifier })))
            }
        }

        // ---- Short clips: under 5 seconds, often accidental ----
        var shortCards: [ReviewCard] = []
        if shortMax > 0 {
            let clips = normalVideos.filter { $0.duration > 0 && $0.duration < 5 && !used.contains($0.localIdentifier) }
            var c = 0
            while c < clips.count && shortCards.count < shortMax {
                let chunk = Array(clips[c..<min(c + Tuning.gridCap, clips.count)])
                c += Tuning.gridCap
                chunk.forEach { used.insert($0.localIdentifier) }
                let bytes = chunk.reduce(Int64(0)) { $0 + SizeCache.shared.info($1).bytes }
                shortCards.append(ReviewCard(
                    kind: .shortClips, assets: chunk,
                    reason: "\(chunk.count) clip\(chunk.count == 1 ? "" : "s") under 5 seconds · \(Fmt.bytes(bytes)). Rest the pointer on one to preview it, and trash the accidents.",
                    marked: []))
            }
        }

        // ---- Video sessions ----
        var clusters: [[PHAsset]] = []
        var current: [PHAsset] = []
        for v in normalVideos where !used.contains(v.localIdentifier) {
            let d = v.creationDate ?? .distantPast
            if let last = current.last, d.timeIntervalSince(last.creationDate ?? .distantPast) <= Tuning.sessionGap {
                current.append(v)
            } else {
                if current.count >= Tuning.sessionMinVideos { clusters.append(current) }
                current = [v]
            }
        }
        if current.count >= Tuning.sessionMinVideos { clusters.append(current) }

        func sumBytes(_ list: [PHAsset]) -> Int64 {
            list.reduce(Int64(0)) { $0 + SizeCache.shared.info($1).bytes }
        }
        let rankedSessions = clusters.map { ($0, sumBytes($0)) }.sorted { $0.1 > $1.1 }.prefix(sessionMax)
        var sessionCards: [ReviewCard] = []
        for (group, _) in rankedSessions {
            let shown = Array(group.prefix(Tuning.gridCap))
            shown.forEach { used.insert($0.localIdentifier) }
            let more = group.count > shown.count ? " (showing \(shown.count) of \(group.count))" : ""
            sessionCards.append(ReviewCard(
                kind: .videoSession, assets: shown,
                reason: "\(Fmt.day(group.first?.creationDate)) · \(shown.count) videos · \(Fmt.bytes(sumBytes(shown)))\(more). Grouped only because they were shot within minutes of each other; they are not duplicates and nothing is pre-selected.",
                marked: []))
        }

        // ---- Large videos ----
        var largeCards: [ReviewCard] = []
        let large = normalVideos
            .filter { !used.contains($0.localIdentifier) && SizeCache.shared.info($0).bytes >= Tuning.largeVideoBytes }
            .sorted { SizeCache.shared.info($0).bytes > SizeCache.shared.info($1).bytes }
            .prefix(largeMax)
        for v in large {
            largeCards.append(ReviewCard(
                kind: .largeVideo, assets: [v],
                reason: "\(Fmt.bytes(SizeCache.shared.info(v).bytes)) · \(Fmt.duration(v.duration)) · \(Fmt.day(v.creationDate))",
                marked: []))
        }

        // ---- Photos: similar shots + low quality, walking forward from the cursor ----
        cards.append(contentsOf: videoDupCards)
        cards.append(contentsOf: shortCards)
        let remaining = max(4, n - cards.count - sessionCards.count - largeCards.count)
        var qualityMax = max(2, remaining / 3)
        var dupMax = max(2, remaining - qualityMax)
        if let only {
            dupMax = only == .duplicates ? n : 0
            qualityMax = only == .quality ? n : 0
        }
        let walks = dupMax > 0 || qualityMax > 0

        let iOpts = PHFetchOptions()
        iOpts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        iOpts.predicate = scoped()
        let iFetch = PHAsset.fetchAssets(with: .image, options: iOpts)
        let count = iFetch.count

        var start = 0
        if let cursor {
            var lo = 0, hi = count
            while lo < hi {
                let mid = (lo + hi) / 2
                let d = iFetch.object(at: mid).creationDate ?? .distantPast
                if d <= cursor { lo = mid + 1 } else { hi = mid }
            }
            start = lo
            if start >= count { start = 0 }
        }

        var dupCards: [ReviewCard] = []
        var qualCards: [ReviewCard] = []
        var cluster: [Item] = []
        var analyzed = 0
        var lastDate: Date? = nil
        var i = start

        func flush() {
            if cluster.count >= 2 {
                if dupCards.count < dupMax {
                    let ranked = cluster.sorted { a, b in
                        if a.asset.isFavorite != b.asset.isFavorite { return a.asset.isFavorite }
                        let pa = a.asset.pixelWidth * a.asset.pixelHeight
                        let pb = b.asset.pixelWidth * b.asset.pixelHeight
                        if pa != pb { return pa > pb }
                        return a.sharp > b.sharp
                    }
                    let shown = Array(ranked.prefix(Tuning.gridCap))
                    let marked = Set(shown.dropFirst().filter { !$0.asset.isFavorite }.map { $0.asset.localIdentifier })
                    dupCards.append(ReviewCard(
                        kind: .duplicates, assets: shown.map { $0.asset },
                        reason: "\(shown.count) similar shots from \(Fmt.day(shown.first?.asset.creationDate)). The best one is kept — click to change.",
                        marked: marked))
                }
            } else if let one = cluster.first, !one.asset.isFavorite, qualCards.count < qualityMax {
                var why: String? = nil
                let px = one.asset.pixelWidth * one.asset.pixelHeight
                if px > 0 && px < Tuning.lowResPixels {
                    why = "Low resolution (\(one.asset.pixelWidth)×\(one.asset.pixelHeight))"
                } else if one.luma < Tuning.darkLuma {
                    why = "Very dark"
                } else if one.sharp < Tuning.blurVariance {
                    why = "Looks blurry or has almost no detail"
                }
                if let why {
                    qualCards.append(ReviewCard(
                        kind: .quality, assets: [one.asset],
                        reason: "\(why) · \(Fmt.day(one.asset.creationDate))",
                        marked: []))
                }
            }
            cluster.removeAll()
        }

        while i < count && analyzed < Tuning.maxPhotosPerPass && !Task.isCancelled
                && (dupCards.count < dupMax || qualCards.count < qualityMax) {
            autoreleasepool {
                let a = iFetch.object(at: i)
                i += 1
                if let d = a.creationDate { lastDate = d }
                if self.skip(a.localIdentifier) || a.mediaSubtypes.contains(.photoScreenshot) { return }
                guard let cg = Scanner.thumbnail(a, side: 320) else { return }
                analyzed += 1
                if analyzed % 100 == 0 { self.progress("Analysed \(analyzed) photos…") }

                let m = Scanner.measure(cg)
                var item = Item(asset: a, date: a.creationDate ?? .distantPast, image: cg,
                                sharp: m.sharp, luma: m.luma, fp: nil)

                if let last = cluster.last, item.date.timeIntervalSince(last.date) <= Tuning.pairWindow {
                    let lastPrint = Scanner.ensurePrint(&cluster[cluster.count - 1])
                    let curPrint = Scanner.ensurePrint(&item)
                    if let lp = lastPrint, let cp = curPrint {
                        var dist: Float = 10
                        try? lp.computeDistance(&dist, to: cp)
                        if dist < self.threshold {
                            cluster.append(item)
                            return
                        }
                    }
                }
                flush()
                cluster = [item]
            }
        }
        flush()

        SizeCache.shared.save()
        let newCursor: Date? = !walks ? cursor : ((i >= count) ? nil : (lastDate ?? cursor))
        cards.append(contentsOf: dupCards)
        cards.append(contentsOf: qualCards)
        cards.append(contentsOf: largeCards)
        cards.append(contentsOf: sessionCards)
        return ScanResult(cards: cards, cursor: newCursor, analyzed: analyzed)
    }

    // MARK: - Image helpers

    private static func thumbnail(_ asset: PHAsset, side: CGFloat) -> CGImage? {
        let opts = PHImageRequestOptions()
        opts.isSynchronous = true
        opts.deliveryMode = .highQualityFormat
        opts.resizeMode = .fast
        opts.isNetworkAccessAllowed = false
        var out: CGImage? = nil
        PHImageManager.default().requestImage(
            for: asset, targetSize: CGSize(width: side, height: side),
            contentMode: .aspectFit, options: opts
        ) { img, _ in
            out = img?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        return out
    }

    static func featurePrint(_ cg: CGImage) -> VNFeaturePrintObservation? {
        let req = VNGenerateImageFeaturePrintRequest()
        try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])
        return req.results?.first
    }

    private static func ensurePrint(_ item: inout Item) -> VNFeaturePrintObservation? {
        if item.printTried { return item.fp }
        item.printTried = true
        let req = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(cgImage: item.image, options: [:])
        try? handler.perform([req])
        item.fp = req.results?.first
        return item.fp
    }

    /// Sharpness (variance of the Laplacian) and mean brightness of a thumbnail.
    static func measure(_ cg: CGImage) -> (sharp: Double, luma: Double) {
        let w = min(cg.width, 320), h = min(cg.height, 320)
        guard w > 2, h > 2 else { return (1000, 0.5) }
        var px = [UInt8](repeating: 0, count: w * h)
        let drawn: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return (1000, 0.5) }

        var sum = 0.0, sumSq = 0.0, lum = 0.0
        var nLap = 0.0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let idx = y * w + x
                let c = Int(px[idx])
                let lap = Double(4 * c - Int(px[idx - 1]) - Int(px[idx + 1]) - Int(px[idx - w]) - Int(px[idx + w]))
                sum += lap
                sumSq += lap * lap
                lum += Double(c)
                nLap += 1
            }
        }
        guard nLap > 0 else { return (1000, 0.5) }
        let mean = sum / nLap
        return (sumSq / nLap - mean * mean, lum / nLap / 255.0)
    }
}
