import AppKit
import Foundation
import Observation
import Photos
import ServiceManagement
import SwiftUI
import UserNotifications

/// A batch that is paused or in progress: its cards and where you are in them.
struct Stashed {
    var cards: [ReviewCard]
    var index: Int
    var easyCount: Int
    var cursor: Date?
}

@Observable
@MainActor
final class AppState {
    enum Phase { case library, home, scanning, easy, reviewing, summary, done }

    var auth: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    var phase: Phase = .home
    var scope: Scope = .mix
    var progress = ""
    var cards: [ReviewCard] = []
    var index = 0
    var data: Persisted = Persisted.load()
    /// Assets marked for deletion and waiting for the final confirmation.
    var pending: [PHAsset] = []
    var note: String? = nil
    var lastFreed: Int64 = 0
    var lastDeleted = 0
    var deleting = false
    /// A short message that appears for a moment when something can't happen right away,
    /// so a click is never silently ignored.
    var toast: String? = nil
    @ObservationIgnored private var toastID = UUID()
    /// The scan in flight; a newer scan or a cancel makes the old one's result go unused.
    @ObservationIgnored private var scanTask: Task<Void, Never>? = nil
    @ObservationIgnored private var scanID = UUID()
    @ObservationIgnored private var scanReturn: Phase = .home
    /// A refresh asked for while trips and places were still being worked out; runs when that ends.
    @ObservationIgnored private var organizeAgain = false
    var launchAtLogin = (SMAppService.mainApp.status == .enabled)
    var hoveredID: String? = nil

    /// Ratings per card (keyed by card id, then asset id).
    var ratings: [UUID: [String: Rating]] = [:]
    var people: [KnownPerson] = PeopleStore.load()
    var claudeBusy = false
    /// Remembered as a plain flag so launching the app never has to open the Keychain.
    var hasAPIKey = AppState.initialKeyFlag()
    var teaching = false
    /// True when the delete summary was opened from the home screen rather than at the end of a batch.
    var summaryFromHome = false
    /// Where the Trash was opened from, so leaving it goes back there.
    @ObservationIgnored private var summaryReturn: Phase = .home
    /// The sidebar can echo its old selection for a moment after the app navigates by itself;
    /// re-opening the Trash is ignored during that moment so leaving it actually leaves.
    @ObservationIgnored private var ignoreTrashUntil = Date.distantPast
    /// Full-window photo viewer.
    var viewerOpen = false
    /// The viewer only exists on the review and library screens; anywhere else it counts as closed,
    /// so a stale flag can never leave the window disabled with nothing on top of it.
    var viewerShowing: Bool { viewerOpen && (phase == .reviewing || phase == .library) }
    var viewerStart: String? = nil
    /// The first `easyCount` cards are clear picks, shown together for one-step approval.
    var easyCount = 0
    /// Library browsing: which slice is showing, how many items, and what the viewer is paging through.
    var libraryFilter: LibraryFilter = .all
    var libraryCount = 0
    var libraryCard: ReviewCard? = nil
    /// The combined filter applied to the library grid, and the label of a sweep limited to one.
    var query = LibraryQuery()
    var limitLabel: String? = nil
    /// Trips, places and years worked out from the library; `collection` is the one being browsed.
    var trips: [PhotoCollection] = []
    var places: [PhotoCollection] = []
    var years: [PhotoCollection] = []
    var calendar: [YearNode] = []
    /// Bumped whenever the Photos library changes (or on ⌘R) so every view reloads from it.
    var libraryVersion = 0
    @ObservationIgnored private var watcher: LibraryWatcher? = nil
    @ObservationIgnored private var refreshQueued = false
    var collection: PhotoCollection? = nil
    @ObservationIgnored private var organizing = false
    @ObservationIgnored private var tickScheduled = false
    /// Paused batches of the categories that aren't on screen.
    var stash: [Scope: Stashed] = [:]
    /// Cards set aside again while going through the Decide later pile.
    @ObservationIgnored private var skipped: Set<UUID> = []
    @ObservationIgnored private var sessionsRestored = false
    /// Bumped when a background size lookup finishes, so labels showing sizes refresh.
    var sizeTick = 0
    @ObservationIgnored private var sizeRequested: Set<String> = []
    var survey: Survey? = Survey.load()
    var surveying = false
    @ObservationIgnored private var learned: Set<UUID> = []

    var weights: [Double] { (data.weights?.count == 6 ? data.weights : nil) ?? Judge.defaultWeights }
    @ObservationIgnored private var touched: Set<UUID> = []
    @ObservationIgnored private var ratingInFlight: Set<UUID> = []

    var claudeModel: String { data.claudeModel ?? "claude-sonnet-5-5" }
    var faceMatch: Double { data.faceMatch ?? 0.6 }

    @ObservationIgnored private var pendingCursor: Date? = nil

    init() {
        ArrowRouter.active = { [weak self] in
            guard let self else { return nil }
            if self.viewerShowing { return "viewer" }
            switch self.phase {
            case .reviewing: return "review"
            case .library: return "library"
            default: return nil
            }
        }
        // Daily batches went from 25 cards to 10; move existing setups over once.
        if !UserDefaults.standard.bool(forKey: "batch10") {
            UserDefaults.standard.set(true, forKey: "batch10")
            if data.batchSize > 10 {
                data.batchSize = 10
                data.save()
            }
        }
        Reminder.schedule(enabled: data.reminderEnabled, hour: data.reminderHour,
                          minute: data.reminderMinute, batchSize: data.batchSize)
        loadPending()
        restoreSession()
        if hasAccess { phase = .library }
        organize()
    }

    var hasAccess: Bool { auth == .authorized || auth == .limited }
    var doneToday: Bool { data.lastCompletedDay == Fmt.dayKey(Date()) }
    var busy: Bool { phase == .scanning || phase == .easy || phase == .reviewing || phase == .summary }
    var canGoBack: Bool { (phase == .reviewing && index > 0) || (phase == .summary && !summaryFromHome && !cards.isEmpty) }
    /// A batch that was paused (or was open when the app quit) and can be picked up again.
    var hasPausedBatch: Bool { phase == .home && !cards.isEmpty }

    var currentCard: ReviewCard? {
        if phase == .library { return libraryCard }
        return cards.indices.contains(index) ? cards[index] : nil
    }

    func isMarked(_ id: String) -> Bool {
        if phase == .library { return trashIDs.contains(id) }
        return currentCard?.marked.contains(id) ?? false
    }

    /// Everything currently in the trash, by id.
    var trashIDs: Set<String> { Set(pending.map { $0.localIdentifier }) }

    var rangeLabel: String {
        guard data.rangeEnabled == true, let s = data.rangeStart, let e = data.rangeEnd else { return "Whole library" }
        let cal = Calendar.current
        let lo = min(s, e), hi = max(s, e)
        if cal.component(.day, from: lo) == 1,
           let nextMonth = cal.date(byAdding: .month, value: 1, to: cal.startOfDay(for: lo)),
           let dayAfter = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: hi)),
           cal.isDate(nextMonth, inSameDayAs: dayAfter) {
            return lo.formatted(.dateTime.month(.wide).year())
        }
        return "\(Fmt.day(lo)) – \(Fmt.day(hi))"
    }

    // MARK: - Access

    func requestAccess() {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            Task { @MainActor in
                self.auth = status
                self.loadPending()
                self.restoreSession()
                if self.hasAccess { self.phase = .library }
                self.organize()
            }
        }
    }

    private func loadPending() {
        guard hasAccess, let ids = data.pendingDelete, !ids.isEmpty else { return }
        var found: [PHAsset] = []
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { a, _, _ in found.append(a) }
        pending = found
        data.pendingDelete = found.map { $0.localIdentifier }
    }

    // MARK: - Saved batches (one per sidebar category)

    private func snapshot() -> Stashed {
        Stashed(cards: cards, index: index, easyCount: easyCount, cursor: pendingCursor)
    }

    private func persist(_ scope: Scope, _ batch: Stashed?) {
        guard let batch, !batch.cards.isEmpty else { SessionStore.clear(scope.rawValue); return }
        let saved = batch.cards.map { c in
            SavedCard(kind: c.kind.rawValue, assetIDs: c.assets.map { $0.localIdentifier },
                      reason: c.reason, marked: Array(c.marked), ratings: ratings[c.id])
        }
        SessionStore.save(SavedSession(cards: saved, index: batch.index, cursor: batch.cursor,
                                       scope: scope.rawValue, easyCount: batch.easyCount))
    }

    /// Writes the batch on screen to disk.
    private func saveSession() {
        persist(scope, cards.isEmpty ? nil : snapshot())
    }

    private func build(_ s: SavedSession) -> Stashed? {
        var byID: [String: PHAsset] = [:]
        PHAsset.fetchAssets(withLocalIdentifiers: s.cards.flatMap { $0.assetIDs }, options: nil)
            .enumerateObjects { a, _, _ in byID[a.localIdentifier] = a }
        var restored: [ReviewCard] = []
        var droppedBefore = 0
        for (i, sc) in s.cards.enumerated() {
            let assets = sc.assetIDs.compactMap { byID[$0] }
            guard !assets.isEmpty, let kind = CardKind(rawValue: sc.kind) else {
                if i < s.index { droppedBefore += 1 }
                continue
            }
            let present = Set(assets.map { $0.localIdentifier })
            let card = ReviewCard(kind: kind, assets: assets, reason: sc.reason,
                                  marked: Set(sc.marked).intersection(present))
            if let r = sc.ratings { ratings[card.id] = r }
            touched.insert(card.id)
            restored.append(card)
        }
        guard !restored.isEmpty else { return nil }
        return Stashed(cards: restored,
                       index: min(max(0, s.index - droppedBefore), restored.count - 1),
                       easyCount: restored.count == s.cards.count ? min(s.easyCount ?? 0, restored.count) : 0,
                       cursor: s.cursor)
    }

    private func restoreSession() {
        guard hasAccess, !sessionsRestored else { return }
        sessionsRestored = true
        var saved = Scope.allCases.compactMap { SessionStore.load($0.rawValue) }
        if let legacy = SessionStore.takeLegacy(), !saved.contains(where: { $0.scope == legacy.scope }) {
            SessionStore.save(legacy)
            saved.append(legacy)
        }
        for s in saved {
            guard let sc = Scope(rawValue: s.scope) else { continue }
            if let batch = build(s) { stash[sc] = batch } else { SessionStore.clear(s.scope) }
        }
        // Duplicate-video batches found by the old, wrong matching are thrown away once.
        if !UserDefaults.standard.bool(forKey: "videoDupsV2") {
            UserDefaults.standard.set(true, forKey: "videoDupsV2")
            stash[.videoDuplicates] = nil
            SessionStore.clear(Scope.videoDuplicates.rawValue)
        }
        if let last = UserDefaults.standard.string(forKey: "lastScope"), let sc = Scope(rawValue: last) {
            scope = sc
        }
        loadActive()
    }

    /// Puts the batch on screen away under its own category.
    private func stashActive() {
        stash[scope] = cards.isEmpty ? nil : snapshot()
        saveSession()
    }

    /// Brings the current category's batch (if it has one) on screen.
    private func loadActive() {
        if let batch = stash[scope] {
            cards = batch.cards
            index = batch.index
            easyCount = batch.easyCount
            pendingCursor = batch.cursor
            stash[scope] = nil
            pruneDecided()
        } else {
            cards = []
            index = 0
            easyCount = 0
            pendingCursor = nil
        }
    }

    /// Drops upcoming cards whose photos were all decided in another category's batch meanwhile.
    private func pruneDecided() {
        guard !cards.isEmpty else { return }
        let decided = data.reviewed.union(data.pendingDelete ?? [])
        var kept: [ReviewCard] = []
        var newEasy = easyCount
        for (i, card) in cards.enumerated() {
            let done = card.assets.allSatisfy { decided.contains($0.localIdentifier) }
            if done && i >= index {
                if i < easyCount { newEasy -= 1 }
                continue
            }
            kept.append(card)
        }
        guard kept.count != cards.count else { return }
        cards = kept
        easyCount = max(0, newEasy)
        index = max(0, min(index, max(0, cards.count - 1)))
        saveSession()
    }

    /// "7/25" for a category with a batch in progress, shown beside it in the sidebar.
    func progress(for s: Scope) -> String? {
        if s == .later {
            // The pile just shows how many cards are waiting.
            let n = s == scope ? (phase == .summary && !summaryFromHome ? cards.count : cards.count - index)
                               : (stash[s]?.cards.count ?? 0)
            return n > 0 ? "\(n)" : nil
        }
        if s == scope {
            if cards.isEmpty || (phase == .summary && !summaryFromHome) || phase == .scanning { return nil }
            return "\(index + 1)/\(cards.count)"
        }
        return stash[s].map { "\($0.index + 1)/\($0.cards.count)" }
    }

    /// Picks this category's paused batch back up at the card you were on.
    func resume() {
        pruneDecided()
        guard !cards.isEmpty else { return }
        note = nil
        withAnimation(.smooth) { phase = easyCount > 0 ? .easy : .reviewing }
    }

    // MARK: - Batch

    /// Sidebar navigation. Each category keeps its own batch, so switching away simply pauses
    /// what you were doing there, and coming back offers to continue it.
    func select(_ newScope: Scope) {
        if phase == .scanning { stopScan() }          // picking somewhere else stops the scan
        if phase == .summary { ignoreTrashUntil = Date().addingTimeInterval(0.5) }
        viewerOpen = false
        note = nil
        limitLabel = nil
        let finished = phase == .summary && !summaryFromHome
        if finished {
            cards = []
            easyCount = 0
        }
        if newScope != scope {
            stashActive()
            scope = newScope
            UserDefaults.standard.set(newScope.rawValue, forKey: "lastScope")
            loadActive()
        } else if !cards.isEmpty {
            saveSession()
        }
        summaryFromHome = false
        withAnimation(.smooth) { phase = .home }
    }

    /// Drops this category's undecided cards. Anything already in the trash stays there.
    func discardBatch() {
        viewerOpen = false
        cards = []
        easyCount = 0
        stash[scope] = nil
        SessionStore.clear(scope.rawValue)
        withAnimation(.smooth) { phase = .home }
    }

    /// Starts a clean-up batch. With `limitedTo`, only that filtered slice of the library is examined.
    func startBatch(limitedTo allowed: Set<String>? = nil, label: String? = nil) {
        guard scope != .later else { flash("Decide later fills up as you set cards aside"); return }
        if phase == .scanning { stopScan() }
        if phase != .scanning { scanReturn = phase == .library ? .library : .home }
        limitLabel = allowed == nil ? nil : label
        cards = []
        easyCount = 0
        SessionStore.clear(scope.rawValue)
        note = nil
        phase = .scanning
        progress = "Starting…"
        // Everything already decided (kept, or marked and waiting) is skipped.
        let decided = data.reviewed.union(data.pendingDelete ?? [])
        // A filtered slice is scanned from its own start and ignores the date-range setting.
        let cursor = allowed == nil ? data.cursor : nil
        let size = data.batchSize
        let threshold = Float(data.similarity)
        let range = allowed == nil ? data.activeRange : nil
        let only = scope.kind
        let id = UUID()
        scanID = id
        scanTask = Task.detached(priority: .userInitiated) {
            let scanner = Scanner(reviewed: decided, cursor: cursor, batchSize: size, threshold: threshold,
                                  range: range, only: only, allowed: allowed) { msg in
                Task { @MainActor in self.progress = msg }
            }
            let result = scanner.run()
            await MainActor.run {
                guard self.scanID == id, self.phase == .scanning else { return }   // stopped or replaced
                self.finishScan(result)
            }
        }
    }

    /// Stops a scan in progress. Nothing it found is kept, and the place-marker doesn't move,
    /// so the next scan simply starts where this one did.
    func stopScan() {
        guard phase == .scanning else { return }
        scanTask?.cancel()
        scanTask = nil
        scanID = UUID()
        if !cards.isEmpty {
            // Stopped while rating similar shots: the batch itself is built and saved, so keep it
            // as a paused batch rather than throwing the scan away.
            withAnimation(.smooth) { phase = .reviewing }
            return
        }
        limitLabel = nil
        withAnimation(.smooth) { phase = scanReturn }
    }

    /// Shows a short message for a couple of seconds.
    func flash(_ message: String) {
        let id = UUID()
        toastID = id
        withAnimation(.snappy) { toast = message }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
            guard self.toastID == id else { return }
            withAnimation(.smooth) { self.toast = nil }
        }
    }

    private func finishScan(_ result: ScanResult) {
        // A filtered slice doesn't move the place-marker used by whole-library sweeps.
        pendingCursor = limitLabel == nil ? result.cursor : data.cursor
        if result.cards.isEmpty {
            data.cursor = pendingCursor
            data.save()
            if result.analyzed >= Tuning.maxPhotosPerPass {
                note = "Checked \(result.analyzed) photos and found nothing to flag. Run it again to keep going."
            } else {
                note = "Nothing left to clean here (\(scope.title), \(limitLabel ?? rangeLabel)). Try another category, filter or date range."
            }
            phase = .home
            return
        }
        cards = result.cards
        index = 0
        easyCount = 0
        summaryFromHome = false
        saveSession()
        let groups = cards.filter { $0.kind == .duplicates }
        if groups.count >= 3 {
            preRate(groups)
        } else {
            withAnimation(.smooth) { phase = .reviewing }
        }
    }

    /// Rates every group of similar shots up front, so the clear picks can be approved together
    /// and only the close calls need a proper look.
    private func preRate(_ groups: [ReviewCard]) {
        progress = "Rating similar shots…"
        let people = self.people
        let threshold = Float(faceMatch)
        let w = weights
        let id = scanID
        scanTask = Task.detached(priority: .userInitiated) {
            var all: [UUID: [String: Rating]] = [:]
            for (i, c) in groups.enumerated() {
                if Task.isCancelled { return }
                let label = "Rating similar shots… \(i + 1) of \(groups.count)"
                Task { @MainActor in self.progress = label }
                all[c.id] = Judge.rate(c.assets, people: people, faceThreshold: threshold, weights: w)
            }
            let done = all
            await MainActor.run {
                guard self.scanID == id else { return }
                self.finishPreRate(done)
            }
        }
    }

    private func finishPreRate(_ all: [UUID: [String: Rating]]) {
        guard phase == .scanning else { return }
        for (id, r) in all {
            ratings[id] = r
            applyRatings(id, force: true)
        }
        let easy = cards.filter { $0.kind == .duplicates && (call(for: $0.id)?.gap ?? 0) >= 12 }
        if easy.count >= 2 {
            let easyIDs = Set(easy.map { $0.id })
            cards = easy + cards.filter { !easyIDs.contains($0.id) }
            easyCount = easy.count
            index = 0
            saveSession()
            withAnimation(.smooth) { phase = .easy }
        } else {
            saveSession()
            withAnimation(.smooth) { phase = .reviewing }
        }
    }

    // MARK: - Clear picks

    /// Moves one group out of the approve-together screen to be judged on its own.
    func pullFromEasy(_ id: UUID) {
        guard let i = cards.firstIndex(where: { $0.id == id }), i < easyCount else { return }
        withAnimation(.snappy) {
            let card = cards.remove(at: i)
            cards.insert(card, at: easyCount - 1)
            easyCount -= 1
            if easyCount == 0 {
                index = 0
                phase = .reviewing
            }
        }
        saveSession()
    }

    /// Accepts every clear pick as suggested, then moves on to the cards that need a look.
    func approveEasy() {
        guard easyCount > 0, easyCount <= cards.count else { return }
        for card in cards.prefix(easyCount) { record(card) }
        cards.removeFirst(easyCount)
        easyCount = 0
        index = 0
        if cards.isEmpty {
            data.cursor = pendingCursor
            data.save()
            SessionStore.clear(scope.rawValue)
            summaryFromHome = false
            withAnimation(.smooth) { phase = .summary }
        } else {
            saveSession()
            withAnimation(.smooth) { phase = .reviewing }
        }
    }

    /// Skips the approve-together screen and reviews every card one by one.
    func skipEasy() {
        easyCount = 0
        index = 0
        saveSession()
        withAnimation(.smooth) { phase = .reviewing }
    }

    // MARK: - Storage map

    func runSurvey() {
        guard hasAccess, !surveying else { return }
        surveying = true
        let range = data.activeRange
        let label = rangeLabel
        let decided = data.reviewed.union(data.pendingDelete ?? [])
        Task.detached(priority: .utility) {
            let result = Surveyor.run(range: range, scopeLabel: label, decided: decided) { _ in }
            await MainActor.run {
                self.surveying = false
                self.survey = result
                result.save()
            }
        }
    }

    /// Share of suggested picks you've accepted, once there are enough to mean something.
    var agreement: (agreed: Int, total: Int)? {
        let a = data.agreeCount ?? 0, o = data.overrideCount ?? 0
        return a + o >= 5 ? (a, a + o) : nil
    }

    /// Learns from a decided group: tracks how often the suggestion held, and when you overrode it,
    /// nudges the scoring weights toward the photo you kept.
    private func learn(from card: ReviewCard) {
        guard card.kind == .duplicates, !learned.contains(card.id),
              let r = ratings[card.id], r.count > 1 else { return }
        learned.insert(card.id)
        let suggested = Set(r.filter { $0.value.keep }.map { $0.key })
        let kept = Set(card.assets.map { $0.localIdentifier }.filter { !card.marked.contains($0) })
        let agreed = suggested == kept

        let confidence = r.values.filter { $0.keep }.map { $0.confidence }.max() ?? 50
        let bucket = String(min(9, confidence / 10))
        var calib = data.calib ?? [:]
        var entry = calib[bucket] ?? [0, 0]
        if entry.count != 2 { entry = [0, 0] }
        entry[1] += 1
        if agreed { entry[0] += 1 }
        calib[bucket] = entry
        data.calib = calib

        if agreed {
            data.agreeCount = (data.agreeCount ?? 0) + 1
            return
        }
        data.overrideCount = (data.overrideCount ?? 0) + 1
        guard !r.values.contains(where: { $0.byClaude }) else { return }
        let preferred = kept.subtracting(suggested).compactMap { r[$0] }.max { $0.score < $1.score }
        let rejected = suggested.subtracting(kept).compactMap { r[$0] }.max { $0.score < $1.score }
        guard let u = preferred?.f, let s = rejected?.f, u.count == 6, s.count == 6 else { return }
        var w = weights
        for k in 0..<6 { w[k] += 0.05 * (u[k] - s[k]) }
        for k in 0..<5 { w[k] = max(0.02, w[k]) }
        w[5] = min(0, w[5])
        let sum = w[0] + w[1] + w[2] + w[3]
        if sum > 0 { for k in 0..<4 { w[k] /= sum } }
        data.weights = w
    }

    func toggle(_ id: String) {
        if phase == .library { setMark(id, delete: !trashIDs.contains(id)); return }
        guard cards.indices.contains(index) else { return }
        touched.insert(cards[index].id)
        if cards[index].marked.contains(id) { cards[index].marked.remove(id) } else { cards[index].marked.insert(id) }
        saveSession()
    }

    // MARK: - Library

    /// Shows the library grid. A batch in progress is simply left paused.
    func showLibrary(_ filter: LibraryFilter) {
        if phase == .scanning { stopScan() }
        if phase == .summary { ignoreTrashUntil = Date().addingTimeInterval(0.5) }
        viewerOpen = false
        note = nil
        if phase == .summary && !summaryFromHome {
            cards = []
            easyCount = 0
        }
        if !cards.isEmpty { saveSession() }
        summaryFromHome = false
        libraryFilter = filter
        collection = nil
        withAnimation(.smooth) { phase = .library }
    }

    /// Shows one trip, place or year in the library grid.
    func showCollection(_ id: String) {
        var found = (trips + places).first(where: { $0.id == id })
        if found == nil {
            // A year, month or day from the sidebar's date tree.
            var count = 0
            for y in calendar {
                if y.id == id { count = y.count }
                for m in y.months {
                    if m.id == id { count = m.count }
                    if let d = m.days.first(where: { $0.id == id }) { count = d.count }
                }
            }
            found = Organizer.dateCollection(id, count: count)
        }
        guard let c = found else { return }
        showLibrary(libraryFilter)
        collection = c
    }

    /// Runs a daily-sweep style batch over exactly the items the library filter is showing.
    func sweepItems(_ ids: Set<String>, label: String) {
        guard !ids.isEmpty else { flash("Nothing here to sweep"); return }
        select(.mix)
        startBatch(limitedTo: ids, label: label)
    }

    /// Runs a clean-up batch over just this trip or year.
    func sweep(_ c: PhotoCollection) {
        guard let start = c.start, let end = c.end else { flash("This one has no dates to sweep"); return }
        let lastDay = Calendar.current.date(byAdding: .day, value: -1, to: end) ?? end
        setRange(enabled: true, start: start, end: lastDay)
        select(.mix)
        startBatch()
    }

    /// Reloads everything from Photos: the grid, trips, places, dates and the storage map.
    func refreshLibrary() {
        guard hasAccess else { flash("Phototron needs access to Photos first"); return }
        libraryVersion += 1
        loadPending()
        survey = nil
        if organizing { organizeAgain = true }
        organize()
        flash("Refreshing library…")
    }

    /// Called when Photos reports a change (new imports, iCloud sync, edits made elsewhere).
    /// Changes arrive in bursts, so wait for them to settle before reloading.
    fileprivate func libraryChanged() {
        guard !refreshQueued else { return }
        refreshQueued = true
        // iCloud sync can report changes for minutes on end. Reload the grid and the trash
        // promptly, but leave the heavier rebuild (trips, places, storage map) to ⌘R.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            self.refreshQueued = false
            guard self.hasAccess else { return }
            self.libraryVersion += 1
            self.loadPending()
        }
    }

    /// Works out trips, places and years in the background, then gives them real place names.
    func organize() {
        guard hasAccess, !organizing else { return }
        if watcher == nil {
            let w = LibraryWatcher { [weak self] in
                Task { @MainActor in self?.libraryChanged() }
            }
            PHPhotoLibrary.shared().register(w)
            watcher = w
        }
        organizing = true
        Task.detached(priority: .utility) {
            let o = Organizer.build()
            await MainActor.run {
                self.trips = o.trips
                self.places = o.places
                self.years = o.years
                self.calendar = o.calendar
            }
            await self.nameCollections(homeLat: o.homeLat, homeLon: o.homeLon)
            await MainActor.run {
                self.organizing = false
                if self.organizeAgain {      // a refresh came in while this was running
                    self.organizeAgain = false
                    self.organize()
                }
            }
        }
    }

    private func nameCollections(homeLat: Double, homeLon: Double) async {
        let defaults = UserDefaults.standard
        var cache = defaults.dictionary(forKey: "geoNames") as? [String: String] ?? [:]
        func key(_ prefix: String, _ lat: Double, _ lon: Double) -> String {
            "\(prefix)\((lat * 20).rounded() / 20),\((lon * 20).rounded() / 20)"
        }
        // Apple's geocoder asks for requests to be spaced out; names are remembered, so this only
        // runs once per spot.
        func lookup(_ k: String, _ work: () async -> String?) async -> String? {
            if let hit = cache[k] { return hit }
            let found = await work()
            try? await Task.sleep(for: .milliseconds(900))
            if let found, !found.isEmpty {
                cache[k] = found
                defaults.set(cache, forKey: "geoNames")
            }
            return found
        }
        let home = await lookup(key("home", homeLat, homeLon)) {
            await Organizer.country(lat: homeLat, lon: homeLon)
        }
        for i in trips.indices {
            let t = trips[i]
            if let n = await lookup(key("t", t.lat, t.lon), {
                await Organizer.name(lat: t.lat, lon: t.lon, trip: true, homeCountry: home)
            }), trips.indices.contains(i), trips[i].id == t.id {
                trips[i].title = "\(n) · \(t.month)"
                if collection?.id == t.id { collection?.title = trips[i].title }
            }
        }
        for i in places.indices {
            let p = places[i]
            if let n = await lookup(key("p", p.lat, p.lon), {
                await Organizer.name(lat: p.lat, lon: p.lon, trip: false, homeCountry: home)
            }), places.indices.contains(i), places[i].id == p.id {
                places[i].title = n
                if collection?.id == p.id { collection?.title = n }
            }
        }
    }

    func openLibraryViewer(_ assets: [PHAsset], start: String) {
        guard phase == .library, !assets.isEmpty else { return }
        libraryCard = ReviewCard(kind: .screenshots, assets: assets, reason: "", marked: [])
        viewerStart = start
        withAnimation(.snappy(duration: 0.2)) { viewerOpen = true }
    }

    /// Moves items into the trash, or takes them back out. Nothing is deleted until wrap-up.
    func setTrash(_ assets: [PHAsset], _ on: Bool) {
        for a in assets {
            let id = a.localIdentifier
            if on {
                if !pending.contains(where: { $0.localIdentifier == id }) { pending.append(a) }
                data.reviewed.remove(id)
            } else {
                pending.removeAll { $0.localIdentifier == id }
            }
        }
        data.pendingDelete = pending.map { $0.localIdentifier }
        data.save()
    }

    /// Marks items as keepers: out of the trash, and not suggested for clean-up again.
    func markKept(_ assets: [PHAsset]) {
        guard !assets.isEmpty else { return }
        let ids = Set(assets.map { $0.localIdentifier })
        pending.removeAll { ids.contains($0.localIdentifier) }
        data.reviewed.formUnion(ids)
        data.pendingDelete = pending.map { $0.localIdentifier }
        data.save()
    }

    func openViewer(_ id: String?) {
        guard phase == .reviewing, currentCard != nil else { return }
        viewerStart = id
        withAnimation(.snappy(duration: 0.2)) { viewerOpen = true }
    }

    func closeViewer() {
        withAnimation(.snappy(duration: 0.2)) { viewerOpen = false }
    }

    /// Marks one photo on the current card to keep or delete.
    func setMark(_ id: String, delete: Bool) {
        if phase == .library {
            guard let asset = libraryCard?.assets.first(where: { $0.localIdentifier == id }) else { return }
            if delete { setTrash([asset], true) } else { markKept([asset]) }
            return
        }
        guard cards.indices.contains(index) else { return }
        touched.insert(cards[index].id)
        if delete { cards[index].marked.insert(id) } else { cards[index].marked.remove(id) }
        saveSession()
    }

    func setAll(marked: Bool) {
        guard cards.indices.contains(index) else { return }
        touched.insert(cards[index].id)
        cards[index].marked = marked ? Set(cards[index].assets.map { $0.localIdentifier }) : []
        saveSession()
    }

    /// Keep or delete the only asset on a single-item card, then move on.
    func decide(delete: Bool) {
        guard let card = currentCard, let a = card.assets.first else { return }
        if phase == .library { setMark(a.localIdentifier, delete: delete); return }
        cards[index].marked = delete ? [a.localIdentifier] : []
        next()
    }

    /// Saves the decision for the current card right away, then advances.
    func next() {
        guard cards.indices.contains(index) else { return }
        record(cards[index])
        skipped.remove(cards[index].id)
        advance()
    }

    /// Sets the current card aside without deciding. Nothing on it is kept or trashed, and it waits
    /// under "Decide later" in the sidebar.
    func decideLater() {
        guard phase == .reviewing, cards.indices.contains(index) else { return }
        let card = cards[index]
        touched.insert(card.id)
        if scope == .later {
            skipped.insert(card.id)
        } else {
            var pile = stash[.later] ?? Stashed(cards: [], index: 0, easyCount: 0, cursor: nil)
            let ids = Set(card.assets.map { $0.localIdentifier })
            if !pile.cards.contains(where: { Set($0.assets.map { $0.localIdentifier }) == ids }) {
                pile.cards.append(card)
            }
            stash[.later] = pile
            persist(.later, pile)
        }
        advance()
    }

    /// After the last card: the trash to review if anything is in it, otherwise straight to "done",
    /// since an empty trash screen is a dead end.
    private func finishBatch() {
        summaryFromHome = false
        summaryReturn = .home
        viewerOpen = false
        if pending.isEmpty {
            if scope != .later { cards = [] }
            easyCount = 0
            lastDeleted = 0
            lastFreed = 0
            // A finished batch counts toward the streak even when everything was kept.
            let today = Fmt.dayKey(Date())
            if data.lastCompletedDay != today {
                let yesterday = Fmt.dayKey(Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date())
                data.streak = (data.lastCompletedDay == yesterday) ? data.streak + 1 : 1
                data.lastCompletedDay = today
                data.save()
            }
            phase = .done
        } else {
            phase = .summary
        }
    }

    /// Moves to the next card, or wraps up the batch after the last one.
    private func advance() {
        withAnimation(.snappy) {
            if index + 1 < cards.count {
                index += 1
                saveSession()
            } else if scope == .later {
                // Cards set aside again stay in the pile for next time.
                let kept = cards.filter { skipped.contains($0.id) }
                skipped = []
                cards = kept
                index = 0
                saveSession()
                finishBatch()
            } else {
                // Every card is decided or set aside; what's marked lives on in the pending list.
                data.cursor = pendingCursor
                data.save()
                SessionStore.clear(scope.rawValue)
                finishBatch()
            }
        }
    }

    /// Steps back one card and reopens its decision.
    func back() {
        withAnimation(.snappy) {
            if phase == .summary {
                if cards.isEmpty || summaryFromHome {
                    ignoreTrashUntil = Date().addingTimeInterval(0.5)
                    summaryFromHome = false
                    phase = summaryReturn
                    return
                }
                phase = .reviewing
                index = cards.count - 1
                unrecord(cards[index])
                saveSession()
            } else if phase == .reviewing, index > 0 {
                index -= 1
                unrecord(cards[index])
                saveSession()
            }
        }
    }

    /// Pauses the batch. Decisions, ratings and your place are saved; continue any time.
    func cancelBatch() {
        viewerOpen = false
        saveSession()
        withAnimation(.smooth) { phase = .home }
    }

    /// Opens the Trash. `fromSidebar` is true only for the sidebar's selection echo, which is
    /// briefly ignored after leaving the Trash; a real click on a button always goes through.
    func openSummary(fromSidebar: Bool = false) {
        guard phase != .summary else { return }
        if fromSidebar && Date() < ignoreTrashUntil { return }
        if phase == .scanning { stopScan() }
        if pending.isEmpty && cards.isEmpty && !fromSidebar { flash("The trash is empty"); return }
        summaryReturn = phase == .library ? .library : .home
        if phase == .reviewing || phase == .easy { saveSession() }
        viewerOpen = false
        summaryFromHome = true
        note = nil
        withAnimation(.smooth) { phase = .summary }
    }

    // MARK: - Where to look

    /// How clear-cut the suggested pick is for a group: the gap between the best two scores.
    func call(for cardID: UUID) -> (close: Bool, gap: Int, confidence: Int)? {
        guard let r = ratings[cardID], r.count > 1 else { return nil }
        let scores = r.values.map { $0.score }.sorted(by: >)
        let gap = scores[0] - scores[1]
        var confidence = r.values.filter { $0.keep }.map { $0.confidence }.max() ?? 50
        // Once there's history, report how often picks this confident actually held up for you.
        if let entry = data.calib?[String(min(9, confidence / 10))], entry.count == 2, entry[1] >= 5 {
            let blended = (Double(entry[0]) + Double(confidence) / 100 * 5) / Double(entry[1] + 5)
            confidence = Int((blended * 100).rounded())
        }
        return (gap < 8, gap, confidence)
    }

    /// Bytes the current card's marked items would free.
    func markedBytes(_ card: ReviewCard) -> Int64 {
        card.assets.filter { card.marked.contains($0.localIdentifier) }
            .reduce(Int64(0)) { $0 + size($1) }
    }

    var pendingBytes: Int64 {
        pending.reduce(Int64(0)) { $0 + size($1) }
    }

    /// Size and format for display, without ever blocking the interface: answers from the cache,
    /// and if it isn't known yet, looks it up in the background and refreshes when it arrives.
    func info(_ asset: PHAsset) -> AssetInfo? {
        _ = sizeTick
        let id = asset.localIdentifier
        if let hit = SizeCache.shared.peek(id) { return hit }
        if !sizeRequested.contains(id) {
            sizeRequested.insert(id)
            Task.detached(priority: .utility) {
                _ = SizeCache.shared.info(asset)
                await MainActor.run { self.scheduleTick() }
            }
        }
        return nil
    }

    func size(_ asset: PHAsset) -> Int64 { info(asset)?.bytes ?? 0 }

    /// Many lookups can finish close together (a whole screen of thumbnails); refresh once for the lot.
    private func scheduleTick() {
        guard !tickScheduled else { return }
        tickScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            self.tickScheduled = false
            self.sizeTick += 1
        }
    }

    // MARK: - Ratings

    func rating(for id: String) -> Rating? {
        guard let card = currentCard else { return nil }
        return ratings[card.id]?[id]
    }

    /// Scores a group of similar photos on this Mac and pre-marks the losers.
    func rateIfNeeded(_ card: ReviewCard) {
        guard card.kind == .duplicates, ratings[card.id] == nil, !ratingInFlight.contains(card.id) else { return }
        ratingInFlight.insert(card.id)
        let assets = card.assets
        let people = self.people
        let threshold = Float(faceMatch)
        let w = weights
        let cardID = card.id
        Task.detached(priority: .userInitiated) {
            let result = Judge.rate(assets, people: people, faceThreshold: threshold, weights: w)
            await MainActor.run {
                self.ratingInFlight.remove(cardID)
                if self.ratings[cardID]?.values.contains(where: { $0.byClaude }) == true { return }
                self.ratings[cardID] = result
                self.applyRatings(cardID, force: false)
                self.saveSession()
                // Close calls are where a second opinion earns its cost.
                if self.data.autoClaude == true, self.hasAPIKey, self.currentCard?.id == cardID,
                   let call = self.call(for: cardID), call.close {
                    self.askClaude()
                }
            }
        }
    }

    private func applyRatings(_ cardID: UUID, force: Bool) {
        guard let i = cards.firstIndex(where: { $0.id == cardID }), let r = ratings[cardID] else { return }
        if !force && touched.contains(cardID) { return }
        withAnimation(.snappy) {
            cards[i].marked = Set(cards[i].assets.map { $0.localIdentifier }.filter { r[$0]?.keep == false })
        }
    }

    /// Sends this group's photos to Claude for a second opinion (needs an API key).
    func askClaude() {
        guard let card = currentCard, !claudeBusy else { return }
        guard let key = Keychain.get() else {
            note = "Claude: couldn't read the API key from your Keychain. Save it again in Settings."
            return
        }
        claudeBusy = true
        note = nil
        let assets = card.assets
        let local = ratings[card.id] ?? [:]
        let model = claudeModel
        let cardID = card.id
        Task.detached(priority: .userInitiated) {
            do {
                let result = try await ClaudeJudge.rate(assets: assets, local: local, apiKey: key, model: model)
                await MainActor.run {
                    self.claudeBusy = false
                    // Keep the on-device notes about people alongside Claude's verdict.
                    var merged = result
                    for (id, r) in local {
                        if let who = r.notes.first(where: { $0.hasPrefix("With ") }) { merged[id]?.notes.append(who) }
                        merged[id]?.face = r.face
                    }
                    self.ratings[cardID] = merged
                    self.applyRatings(cardID, force: true)
                    self.saveSession()
                }
            } catch {
                await MainActor.run {
                    self.claudeBusy = false
                    self.note = "Claude: \(error.localizedDescription)"
                }
            }
        }
    }

    func saveAPIKey(_ key: String) {
        Keychain.set(key)
        hasAPIKey = !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        UserDefaults.standard.set(hasAPIKey, forKey: "hasAPIKey")
    }

    private static func initialKeyFlag() -> Bool {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "hasAPIKey") == nil {
            // First launch of this version: look once, then remember the answer.
            defaults.set(Keychain.get() != nil, forKey: "hasAPIKey")
        }
        return defaults.bool(forKey: "hasAPIKey")
    }

    /// Shows the photo in the Photos app, ready to edit.
    func openInPhotos(_ asset: PHAsset) {
        // Only the characters Photos uses in an identifier, so nothing can break out of the script string.
        let safeID = String(asset.localIdentifier.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == "/" || $0 == "-"
        })
        let source = "tell application \"Photos\"\nactivate\nspotlight media item id \"\(safeID)\"\nend tell"
        // Run off the main thread: talking to Photos can wait seconds (it may be launching, or macOS
        // may be asking for permission), and a recorded freeze showed it stalling the whole app.
        Task.detached(priority: .userInitiated) {
            var error: NSDictionary? = nil
            NSAppleScript(source: source)?.executeAndReturnError(&error)
            if error != nil {
                await MainActor.run {
                    self.note = "Couldn't open it in Photos. Allow Phototron under System Settings → Privacy & Security → Automation."
                }
            }
        }
    }

    // MARK: - Familiar faces

    func addPerson(name: String, assetIDs: [String]) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !assetIDs.isEmpty else { return }
        teaching = true
        Task.detached(priority: .userInitiated) {
            var prints: [Data] = []
            PHAsset.fetchAssets(withLocalIdentifiers: assetIDs, options: nil).enumerateObjects { a, _, _ in
                if let d = Judge.largestFacePrint(of: a) { prints.append(d) }
            }
            let found = prints
            await MainActor.run {
                self.teaching = false
                guard !found.isEmpty else {
                    self.note = "No clear face found in those photos."
                    return
                }
                if let i = self.people.firstIndex(where: { $0.name.lowercased() == trimmed.lowercased() }) {
                    self.people[i].prints.append(contentsOf: found)
                } else {
                    self.people.append(KnownPerson(name: trimmed, prints: found))
                }
                PeopleStore.save(self.people)
                self.ratings = [:]
            }
        }
    }

    func removePerson(_ person: KnownPerson) {
        people.removeAll { $0.id == person.id }
        PeopleStore.save(people)
        ratings = [:]
    }

    // MARK: - Remembering decisions

    private func record(_ card: ReviewCard) {
        learn(from: card)
        for a in card.assets {
            let id = a.localIdentifier
            if card.marked.contains(id) {
                data.reviewed.remove(id)
                if !pending.contains(where: { $0.localIdentifier == id }) { pending.append(a) }
            } else {
                data.reviewed.insert(id)
                pending.removeAll { $0.localIdentifier == id }
            }
        }
        data.pendingDelete = pending.map { $0.localIdentifier }
        data.save()
    }

    private func unrecord(_ card: ReviewCard) {
        let ids = Set(card.assets.map { $0.localIdentifier })
        data.reviewed.subtract(ids)
        pending.removeAll { ids.contains($0.localIdentifier) }
        data.pendingDelete = pending.map { $0.localIdentifier }
        data.save()
    }

    /// Changes a marked item back to "keep" from the summary screen.
    func keepInstead(_ asset: PHAsset) {
        let id = asset.localIdentifier
        pending.removeAll { $0.localIdentifier == id }
        data.reviewed.insert(id)
        data.pendingDelete = pending.map { $0.localIdentifier }
        data.save()
    }

    // MARK: - Commit

    func commit() {
        let toDelete = pending
        if toDelete.isEmpty { complete(deleted: 0, bytes: 0); return }
        let bytes = toDelete.reduce(Int64(0)) { $0 + (SizeCache.shared.peek($1.localIdentifier)?.bytes ?? 0) }
        deleting = true
        note = nil
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.deleteAssets(toDelete as NSArray)
        }) { ok, error in
            Task { @MainActor in
                self.deleting = false
                if ok {
                    self.complete(deleted: toDelete.count, bytes: bytes,
                                  gone: Set(toDelete.map { $0.localIdentifier }))
                } else {
                    self.note = "The trash wasn't emptied" + (error.map { " (\($0.localizedDescription))" } ?? "") + "."
                }
            }
        }
    }

    private func complete(deleted: Int, bytes: Int64, gone: Set<String> = []) {
        pending = []
        data.pendingDelete = []
        data.totalDeleted += deleted
        data.totalFreedBytes += bytes

        let today = Fmt.dayKey(Date())
        if data.lastCompletedDay != today {
            let yesterday = Fmt.dayKey(Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date())
            data.streak = (data.lastCompletedDay == yesterday) ? data.streak + 1 : 1
            data.lastCompletedDay = today
        }
        data.save()

        lastDeleted = deleted
        lastFreed = bytes
        if summaryFromHome {
            // Emptied from the Trash while a batch is paused: keep the batch, minus what's gone.
            summaryFromHome = false
        } else {
            cards = []
            easyCount = 0
            SessionStore.clear(scope.rawValue)
        }
        pruneDeleted(gone)
        ignoreTrashUntil = Date().addingTimeInterval(0.5)
        // Nothing was deleted and you came from the library: just go back there.
        let next: Phase = (deleted == 0 && summaryReturn == .library) ? .library : .done
        withAnimation(.smooth) { phase = next }
    }

    /// Removes just-deleted items from a batch so no card points at something that's gone.
    private func pruned(_ batch: Stashed, removing gone: Set<String>) -> Stashed? {
        var kept: [ReviewCard] = []
        var newIndex = batch.index
        var newEasy = batch.easyCount
        for (i, card) in batch.cards.enumerated() {
            let remaining = card.assets.filter { !gone.contains($0.localIdentifier) }
            if remaining.isEmpty {
                if i < batch.index { newIndex -= 1 }
                if i < batch.easyCount { newEasy -= 1 }
                continue
            }
            if remaining.count == card.assets.count {
                kept.append(card)
            } else {
                let trimmed = ReviewCard(kind: card.kind, assets: remaining, reason: card.reason,
                                         marked: card.marked.subtracting(gone))
                ratings[trimmed.id] = ratings[card.id]
                touched.insert(trimmed.id)
                kept.append(trimmed)
            }
        }
        guard !kept.isEmpty else { return nil }
        return Stashed(cards: kept, index: max(0, min(newIndex, kept.count - 1)),
                       easyCount: max(0, newEasy), cursor: batch.cursor)
    }

    /// After the trash is emptied: tidy the batch on screen and every paused one.
    private func pruneDeleted(_ gone: Set<String>) {
        guard !gone.isEmpty else { return }
        if !cards.isEmpty {
            if let batch = pruned(snapshot(), removing: gone) {
                cards = batch.cards
                index = batch.index
                easyCount = batch.easyCount
            } else {
                cards = []
                index = 0
                easyCount = 0
            }
            saveSession()
        }
        for (sc, batch) in stash {
            let next = pruned(batch, removing: gone)
            stash[sc] = next
            persist(sc, next)
        }
    }

    // MARK: - Settings

    /// Turns the date range on/off or changes it; the scan restarts from the top of the new scope.
    func setRange(enabled: Bool? = nil, start: Date? = nil, end: Date? = nil) {
        if data.rangeStart == nil || data.rangeEnd == nil {
            // Default to January of the current year.
            let cal = Calendar.current
            let year = cal.component(.year, from: Date())
            data.rangeStart = cal.date(from: DateComponents(year: year, month: 1, day: 1))
            data.rangeEnd = cal.date(from: DateComponents(year: year, month: 1, day: 31))
        }
        if let enabled { data.rangeEnabled = enabled }
        if let start { data.rangeStart = start }
        if let end { data.rangeEnd = end }
        data.cursor = nil
        note = nil
        data.save()
        survey = nil
    }

    func setMonth(year: Int, month: Int) {
        let cal = Calendar.current
        guard let first = cal.date(from: DateComponents(year: year, month: month, day: 1)),
              let next = cal.date(byAdding: .month, value: 1, to: first),
              let last = cal.date(byAdding: .day, value: -1, to: next) else { return }
        setRange(enabled: true, start: first, end: last)
    }

    func settingsChanged() {
        data.save()
        Reminder.schedule(enabled: data.reminderEnabled, hour: data.reminderHour,
                          minute: data.reminderMinute, batchSize: data.batchSize)
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            note = "Couldn't change the login item: \(error.localizedDescription)"
        }
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }
}

/// Listens for changes to the Photos library so the app stays in step without being asked.
final class LibraryWatcher: NSObject, PHPhotoLibraryChangeObserver {
    private let onChange: () -> Void

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        onChange()
    }
}

enum Reminder {
    static let id = "photosweep.daily"

    static func schedule(enabled: Bool, hour: Int, minute: Int, batchSize: Int) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        guard enabled else { return }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Time for today's photo sweep"
            // No card count here: the text is fixed when the reminder is scheduled, so a number
            // can go stale after the batch size changes (it kept saying 25 after the switch to 10).
            content.body = "A few minutes keeps the streak going."
            content.sound = .default
            var when = DateComponents()
            when.hour = hour
            when.minute = minute
            let trigger = UNCalendarNotificationTrigger(dateMatching: when, repeats: true)
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger)) { error in
                DevLog.write("scheduled daily reminder at \(hour):\(minute), error: \(String(describing: error))")
                logState()
            }
        }
    }

    /// Fires one reminder a few seconds from now, to check notifications end to end.
    static func test() {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DevLog.write("test reminder: permission granted = \(granted)")
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Time for today's photo sweep"
            content.body = "Test reminder. Click to open Phototron."
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
            center.add(UNNotificationRequest(identifier: "phototron.test", content: content, trigger: trigger))
        }
    }

    /// Records what macOS has queued for this app, to track down stale reminders.
    static func logState() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { s in
            DevLog.write("settings: authorization=\(s.authorizationStatus.rawValue) alert=\(s.alertSetting.rawValue)")
        }
        center.getPendingNotificationRequests { reqs in
            for r in reqs {
                DevLog.write("pending: id=\(r.identifier) title=\(r.content.title) body=\(r.content.body) trigger=\(String(describing: r.trigger))")
            }
            if reqs.isEmpty { DevLog.write("pending: none") }
        }
        center.getDeliveredNotifications { notes in
            for n in notes.prefix(5) {
                DevLog.write("delivered: id=\(n.request.identifier) body=\(n.request.content.body) date=\(n.date)")
            }
        }
    }
}

/// A small log for development builds only: written when the project folder exists on this Mac,
/// so problems that only show up outside the app (like notifications) can be traced.
enum DevLog {
    private static let url: URL? = {
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Claude/PhotoSweep/diagnostics")
        guard FileManager.default.fileExists(atPath: dir.deletingLastPathComponent().path) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("notifications.log")
    }()

    static func write(_ line: String) {
        guard let url else { return }
        let stamp = Date().formatted(.iso8601)
        let text = "\(stamp) [\(Bundle.main.bundleIdentifier ?? "?") \(Bundle.main.bundlePath)] \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(Data(text.utf8))
            try? h.close()
        } else {
            try? Data(text.utf8).write(to: url)
        }
    }
}

enum WindowOpener {
    static var action: OpenWindowAction? = nil

    /// Brings the main window to the front, reopening it if it was closed.
    static func open() {
        // The older activate(ignoringOtherApps:) is ignored on recent macOS when the request
        // comes from a notification, so use both the current call and a direct window raise.
        NSApp.unhide(nil)
        NSApp.activate()
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" || $0.title == "Phototron" }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else if let action {
            action.callAsFunction(id: "main")
        } else {
            // No window and no way to make one yet: ask AppKit to reopen, as a Dock click would.
            _ = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: false)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            NSApp.activate()
            NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
        }
    }
}
