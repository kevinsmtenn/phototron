import AppKit
import Foundation
import Photos
import Security
import Vision

/// A verdict for one photo inside a group of similar shots.
struct Rating: Codable {
    var score: Int          // 0-100
    var keep: Bool
    var confidence: Int     // 50-97 (%)
    var notes: [String]
    /// Whether the photo's flaws look fixable in the Photos app, in plain words.
    var fix: String?
    var byClaude: Bool = false
    /// Main face as x, y, width, height (0-1, origin bottom-left), for jumping straight to it.
    var face: [Double]? = nil
    /// What the score was built from (look, sharpness, faces, exposure, familiar faces, bystanders).
    var f: [Double]? = nil
}

/// Someone you taught the app to recognise. Face data never leaves this Mac.
struct KnownPerson: Codable, Identifiable {
    var id = UUID()
    var name: String
    var prints: [Data]
}

enum PeopleStore {
    static var url: URL {
        Persisted.fileURL.deletingLastPathComponent().appendingPathComponent("people.json")
    }

    static func load() -> [KnownPerson] {
        guard let d = try? Data(contentsOf: url),
              let p = try? JSONDecoder().decode([KnownPerson].self, from: d) else { return [] }
        return p
    }

    static func save(_ people: [KnownPerson]) {
        if let d = try? JSONEncoder().encode(people) { try? d.write(to: url, options: .atomic) }
    }
}

/// The batch in progress, written to disk so quitting doesn't lose your place or the ratings.
struct SavedCard: Codable {
    var kind: String
    var assetIDs: [String]
    var reason: String
    var marked: [String]
    var ratings: [String: Rating]?
}

struct SavedSession: Codable {
    var cards: [SavedCard]
    var index: Int
    var cursor: Date?
    var scope: String
    var easyCount: Int?
}

/// One saved batch per sidebar category, so each category remembers its own place.
enum SessionStore {
    private static var folder: URL { Persisted.fileURL.deletingLastPathComponent() }

    static func url(_ scope: String) -> URL {
        folder.appendingPathComponent("session-\(scope).json")
    }

    static func load(_ scope: String) -> SavedSession? {
        guard let d = try? Data(contentsOf: url(scope)) else { return nil }
        return try? JSONDecoder().decode(SavedSession.self, from: d)
    }

    static func save(_ session: SavedSession) {
        if let d = try? JSONEncoder().encode(session) { try? d.write(to: url(session.scope), options: .atomic) }
    }

    static func clear(_ scope: String) {
        try? FileManager.default.removeItem(at: url(scope))
    }

    /// The single saved batch from earlier versions, handed over once and then removed.
    static func takeLegacy() -> SavedSession? {
        let old = folder.appendingPathComponent("session.json")
        guard let d = try? Data(contentsOf: old) else { return nil }
        try? FileManager.default.removeItem(at: old)
        return try? JSONDecoder().decode(SavedSession.self, from: d)
    }
}

/// Keeps decoded photos in memory so tiles, the viewer and flipping back and forth don't reload,
/// and warms up the next card before you get to it.
final class ImageStore {
    static let shared = ImageStore()

    final class Entry {
        let image: NSImage
        let pixels: CGFloat
        init(image: NSImage, pixels: CGFloat) {
            self.image = image
            self.pixels = pixels
        }
    }

    private let cache = NSCache<NSString, Entry>()

    private init() {
        cache.totalCostLimit = 900 * 1024 * 1024
    }

    /// The sharpest copy held for this photo, if any.
    func best(_ id: String) -> Entry? {
        cache.object(forKey: id as NSString)
    }

    func store(_ id: String, _ image: NSImage, pixels: CGFloat) {
        if let old = best(id), old.pixels >= pixels { return }
        let cost = Int(image.size.width * image.size.height * 4)
        cache.setObject(Entry(image: image, pixels: pixels), forKey: id as NSString, cost: cost)
    }

    /// Loads photos in the background so they are ready when shown.
    func prefetch(_ assets: [PHAsset], pixels: CGFloat) {
        for asset in assets.prefix(12) {
            let id = asset.localIdentifier
            if let hit = best(id), hit.pixels >= pixels * 0.85 { continue }
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .highQualityFormat
            opts.resizeMode = .fast
            opts.isNetworkAccessAllowed = true
            PHImageManager.default().requestImage(
                for: asset, targetSize: CGSize(width: pixels, height: pixels),
                contentMode: .aspectFit, options: opts
            ) { img, info in
                guard let img else { return }
                if (info?[PHImageResultIsDegradedKey] as? NSNumber)?.boolValue == true { return }
                self.store(id, img, pixels: max(img.size.width, img.size.height))
            }
        }
    }
}

enum ImageLoader {
    /// Uses the copy already on this Mac when there is one, and only then asks iCloud.
    static func local(_ asset: PHAsset, side: CGFloat) -> CGImage? {
        cgImage(asset, side: side, network: false) ?? cgImage(asset, side: side, network: true)
    }

    /// Synchronous load; call off the main thread.
    static func cgImage(_ asset: PHAsset, side: CGFloat, network: Bool) -> CGImage? {
        let opts = PHImageRequestOptions()
        opts.isSynchronous = true
        opts.deliveryMode = .highQualityFormat
        opts.resizeMode = .fast
        opts.isNetworkAccessAllowed = network
        var out: CGImage? = nil
        PHImageManager.default().requestImage(
            for: asset, targetSize: CGSize(width: side, height: side),
            contentMode: .aspectFit, options: opts
        ) { img, _ in
            out = img?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        return out
    }
}

// MARK: - On-device judge

enum Judge {
    /// Look, sharpness, face quality, exposure, familiar faces, bystanders (a penalty).
    static let defaultWeights: [Double] = [0.30, 0.25, 0.35, 0.10, 0.10, -0.15]

    private struct Features {
        var sharp: Double = 0
        var luma: Double = 0.5
        var aesthetics: Float? = nil
        var faceQuality: Float? = nil
        var mainFaces = 0
        var bystanders = 0
        var edgeBystander = false
        var names: [String] = []
        var loaded = false
        var face: CGRect? = nil
    }

    private static func facePrint(in cg: CGImage, box: CGRect) -> VNFeaturePrintObservation? {
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        var r = CGRect(x: box.minX * w, y: (1 - box.maxY) * h, width: box.width * w, height: box.height * h)
        r = r.insetBy(dx: -r.width * 0.15, dy: -r.height * 0.15).intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard r.width > 24, r.height > 24, let crop = cg.cropping(to: r) else { return nil }
        let req = VNGenerateImageFeaturePrintRequest()
        try? VNImageRequestHandler(cgImage: crop, options: [:]).perform([req])
        return req.results?.first
    }

    /// Face data for the most prominent face in a photo, used when teaching a person.
    static func largestFacePrint(of asset: PHAsset) -> Data? {
        guard let cg = ImageLoader.cgImage(asset, side: 1024, network: true) else { return nil }
        let req = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])
        let faces = (req.results ?? []).sorted {
            $0.boundingBox.width * $0.boundingBox.height > $1.boundingBox.width * $1.boundingBox.height
        }
        guard let face = faces.first, let print = facePrint(in: cg, box: face.boundingBox) else { return nil }
        return try? NSKeyedArchiver.archivedData(withRootObject: print, requiringSecureCoding: true)
    }

    static func rate(_ assets: [PHAsset], people: [KnownPerson], faceThreshold: Float,
                     weights: [Double] = Judge.defaultWeights) -> [String: Rating] {
        let known: [(name: String, prints: [VNFeaturePrintObservation])] = people.map { p in
            (p.name, p.prints.compactMap {
                try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: $0)
            })
        }

        var feats: [Features] = []
        for asset in assets {
            var f = Features()
            autoreleasepool {
                guard let cg = ImageLoader.local(asset, side: 1024) else { return }
                f.loaded = true
                let m = Scanner.measure(cg)
                f.sharp = m.sharp
                f.luma = m.luma

                let handler = VNImageRequestHandler(cgImage: cg, options: [:])
                let aesReq = VNCalculateImageAestheticsScoresRequest()
                try? handler.perform([aesReq])
                f.aesthetics = aesReq.results?.first?.overallScore

                let faceReq = VNDetectFaceCaptureQualityRequest()
                try? handler.perform([faceReq])
                let faces = (faceReq.results ?? []).sorted {
                    $0.boundingBox.width * $0.boundingBox.height > $1.boundingBox.width * $1.boundingBox.height
                }

                let humanReq = VNDetectHumanRectanglesRequest()
                humanReq.upperBodyOnly = true
                try? handler.perform([humanReq])
                let humans = humanReq.results?.count ?? 0

                if let biggest = faces.first {
                    let top = biggest.boundingBox.width * biggest.boundingBox.height
                    f.face = biggest.boundingBox
                    let main = faces.filter { $0.boundingBox.width * $0.boundingBox.height >= top * 0.3 }
                    let small = faces.filter { $0.boundingBox.width * $0.boundingBox.height < top * 0.3 }
                    f.mainFaces = main.count
                    let qualities = main.compactMap { $0.faceCaptureQuality }
                    if !qualities.isEmpty { f.faceQuality = qualities.reduce(0, +) / Float(qualities.count) }
                    f.bystanders = small.count + max(0, humans - faces.count)
                    f.edgeBystander = small.contains { $0.boundingBox.midX < 0.18 || $0.boundingBox.midX > 0.82 }

                    if !known.isEmpty {
                        for face in main.prefix(5) {
                            guard let fp = facePrint(in: cg, box: face.boundingBox) else { continue }
                            var best: (name: String, dist: Float)? = nil
                            for person in known {
                                for ref in person.prints {
                                    var d: Float = 10
                                    try? fp.computeDistance(&d, to: ref)
                                    if d < faceThreshold && d < (best?.dist ?? 10) { best = (person.name, d) }
                                }
                            }
                            if let best, !f.names.contains(best.name) { f.names.append(best.name) }
                        }
                    }
                } else {
                    f.bystanders = 0
                }
            }
            feats.append(f)
        }

        let maxSharp = max(feats.map { $0.sharp }.max() ?? 1, 1)
        var vectors: [[Double]] = []
        var scores: [Double] = []
        for f in feats {
            guard f.loaded else {
                vectors.append([0, 0, 0, 0, 0, 0])
                scores.append(0)
                continue
            }
            let v: [Double] = [
                Double(((f.aesthetics ?? 0) + 1) / 2),
                min(1, f.sharp / maxSharp),
                f.mainFaces > 0 ? Double(f.faceQuality ?? 0.5) : 0.5,
                1 - min(1, abs(f.luma - 0.45) / 0.45),
                min(1, Double(f.names.count) / 2),
                min(1, Double(f.bystanders) / 3),
            ]
            vectors.append(v)
            scores.append(score(v, weights: weights))
        }

        let topIndex = pick(scores: scores, favorites: assets.map { $0.isFavorite })
        let top = scores.isEmpty ? 0 : scores[topIndex]
        let second = scores.enumerated().filter { $0.offset != topIndex }.map { $0.element }.max() ?? 0

        var out: [String: Rating] = [:]
        for (i, asset) in assets.enumerated() {
            let f = feats[i]
            let sharpN = min(1, f.sharp / maxSharp)
            var notes: [String] = []
            if !f.loaded { notes.append("Couldn't load this photo") }
            if !f.names.isEmpty { notes.append("With " + f.names.joined(separator: ", ")) }
            if assets.count > 1 && sharpN >= 0.999 { notes.append("Sharpest of the set") }
            else if sharpN < 0.6 { notes.append("Softer than the best") }
            if let q = f.faceQuality {
                if q >= 0.6 { notes.append("Faces look good") }
                else if q < 0.3 { notes.append("Eyes closed, turned or blurred face") }
            }
            if f.bystanders > 0 { notes.append("\(f.bystanders) other \(f.bystanders == 1 ? "person" : "people") in frame") }
            if f.luma < 0.2 { notes.append("Dark") } else if f.luma > 0.8 { notes.append("Overexposed") }

            var fix: String? = nil
            if sharpN < 0.5 { fix = "Blur can't be fixed in Photos" }
            else if let q = f.faceQuality, q < 0.3 { fix = "Face problems can't be fixed in Photos" }
            else if f.bystanders > 0 {
                fix = f.edgeBystander ? "Bystander near the edge: crop or Clean Up in Photos"
                                      : "Other people in frame: try Clean Up in Photos"
            } else if f.luma < 0.2 || f.luma > 0.8 { fix = "Exposure is an easy fix with Enhance in Photos" }

            let isTop = i == topIndex
            let keep = isTop || asset.isFavorite
            let gap = isTop ? (top - second) : (top - scores[i])
            var rating = Rating(score: Int(scores[i].rounded()), keep: keep,
                                confidence: confidence(gap: gap), notes: notes, fix: fix)
            if let b = f.face {
                rating.face = [Double(b.minX), Double(b.minY), Double(b.width), Double(b.height)]
            }
            rating.f = vectors[i]
            out[asset.localIdentifier] = rating
        }
        return out
    }

    /// A 0-100 score from a feature vector: look, sharpness, faces, exposure, familiar faces, bystanders.
    /// Scaled by the positive weights only, so the bystander penalty can pull a score down but never up.
    static func score(_ v: [Double], weights: [Double]) -> Double {
        let w = weights.count == 6 ? weights : Judge.defaultWeights
        guard v.count == 6 else { return 0 }
        let positive = max(0.01, w[0] + w[1] + w[2] + w[3])
        var sum = 0.0
        for k in 0..<6 { sum += v[k] * w[k] }
        return min(100, max(0, sum / positive * 100))
    }

    /// Index of the keeper: favorites always win; otherwise the top score, earliest on a tie.
    static func pick(scores: [Double], favorites: [Bool]) -> Int {
        var top = 0
        for i in scores.indices {
            let fav = i < favorites.count && favorites[i]
            let topFav = top < favorites.count && favorites[top]
            if fav && !topFav { top = i }
            else if fav == topFav && scores[i] > scores[top] { top = i }
        }
        return top
    }

    /// Confidence (50-97 %) from the score gap to the nearest rival.
    static func confidence(gap: Double) -> Int {
        Int(min(97, max(50, 55 + gap * 3)))
    }
}

// MARK: - Claude judge (optional, uses your API key)

enum ClaudeJudge {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func rate(assets: [PHAsset], local: [String: Rating], apiKey: String, model: String) async throws -> [String: Rating] {
        var content: [[String: Any]] = []
        var hints: [String] = []
        for (i, a) in assets.enumerated() {
            guard let cg = ImageLoader.cgImage(a, side: 768, network: true),
                  let jpeg = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.7])
            else { throw Failure(message: "Couldn't load photo \(i + 1).") }
            content.append(["type": "text", "text": "Photo \(i + 1):"])
            content.append(["type": "image", "source": [
                "type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString(),
            ]])
            if let r = local[a.localIdentifier], !r.notes.isEmpty {
                hints.append("Photo \(i + 1): \(r.notes.joined(separator: "; "))")
            }
        }
        let prompt = """
        These are \(assets.count) near-duplicate photos of one moment, labelled Photo 1 to \(assets.count). \
        I want to keep the best and delete the rest. Rate each from 0 to 100 on how worth keeping it is: \
        sharpness, expressions and open eyes of the main subjects, framing, lighting, and anything distracting \
        (people or objects intruding in the background or at the edges). Normally exactly one photo is kept; \
        keep two only if they are meaningfully different. For each photo also say whether its flaws would be \
        easy to fix in Apple Photos (crop, Enhance, Clean Up) or not fixable.
        Notes from on-device analysis (names were matched on the device; do not try to identify anyone yourself):
        \(hints.isEmpty ? "none" : hints.joined(separator: "\n"))
        Reply with only JSON, no prose: {"photos":[{"n":1,"score":0,"keep":true,"confidence":0,"reason":"at most 12 words","fix":"short phrase, or empty"}]}
        """
        content.append(["type": "text", "text": prompt])

        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model,
            "max_tokens": 1500,
            "messages": [["role": "user", "content": content]],
        ] as [String: Any])

        let (data, _) = try await URLSession.shared.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure(message: "Unexpected reply from Claude.")
        }
        if let err = root["error"] as? [String: Any] {
            throw Failure(message: (err["message"] as? String) ?? "Claude returned an error.")
        }
        let blocks = root["content"] as? [[String: Any]] ?? []
        let text = blocks.compactMap { $0["text"] as? String }.joined()
        guard let lo = text.firstIndex(of: "{"), let hi = text.lastIndex(of: "}"),
              let parsed = try JSONSerialization.jsonObject(with: Data(text[lo...hi].utf8)) as? [String: Any],
              let photos = parsed["photos"] as? [[String: Any]] else {
            throw Failure(message: "Couldn't read Claude's ratings.")
        }

        var out: [String: Rating] = [:]
        for p in photos {
            guard let n = (p["n"] as? NSNumber)?.intValue, assets.indices.contains(n - 1) else { continue }
            let asset = assets[n - 1]
            let score = (p["score"] as? NSNumber)?.intValue ?? 0
            let conf = (p["confidence"] as? NSNumber)?.intValue ?? 50
            let reason = (p["reason"] as? String) ?? ""
            let fix = (p["fix"] as? String) ?? ""
            let keep = ((p["keep"] as? Bool) ?? false) || asset.isFavorite
            out[asset.localIdentifier] = Rating(score: min(100, max(0, score)), keep: keep,
                                                confidence: min(99, max(0, conf)),
                                                notes: reason.isEmpty ? [] : [reason],
                                                fix: fix.isEmpty ? nil : fix, byClaude: true)
        }
        guard out.count == assets.count else { throw Failure(message: "Claude didn't rate every photo.") }
        if !out.values.contains(where: { $0.keep }),
           let best = out.max(by: { $0.value.score < $1.value.score }) {
            out[best.key]?.keep = true
        }
        return out
    }
}

// MARK: - Keychain

enum Keychain {
    /// One Keychain entry per build identity, so a fork with its own bundle ID never reads yours.
    private static let service = Bundle.main.bundleIdentifier ?? "Phototron"
    private static let account = "anthropic-api-key"

    static func get() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let s = String(data: data, encoding: .utf8), !s.isEmpty else { return nil }
        return s
    }

    static func set(_ value: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(trimmed.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}
