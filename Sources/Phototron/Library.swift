import AppKit
import Photos
import SwiftUI

/// What the Library grid is showing, mirroring the top of the Photos sidebar.
enum LibraryFilter: String, CaseIterable, Identifiable {
    case all, favorites, videos, screenshots, live

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Library"
        case .favorites: return "Favorites"
        case .videos: return "Videos"
        case .screenshots: return "Screenshots"
        case .live: return "Live Photos"
        }
    }

    var symbol: String {
        switch self {
        case .all: return "photo.on.rectangle.angled"
        case .favorites: return "heart"
        case .videos: return "video"
        case .screenshots: return "camera.viewfinder"
        case .live: return "livephoto"
        }
    }

    func fetch() -> PHFetchResult<PHAsset> {
        let o = PHFetchOptions()
        o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        switch self {
        case .all:
            return PHAsset.fetchAssets(with: o)
        case .favorites:
            o.predicate = NSPredicate(format: "favorite == YES")
            return PHAsset.fetchAssets(with: o)
        case .videos:
            return PHAsset.fetchAssets(with: .video, options: o)
        case .screenshots:
            o.predicate = NSPredicate(format: "(mediaSubtypes & %d) != 0",
                                      Int(PHAssetMediaSubtype.photoScreenshot.rawValue))
            return PHAsset.fetchAssets(with: .image, options: o)
        case .live:
            o.predicate = NSPredicate(format: "(mediaSubtypes & %d) != 0",
                                      Int(PHAssetMediaSubtype.photoLive.rawValue))
            return PHAsset.fetchAssets(with: .image, options: o)
        }
    }
}

/// A combination of filters over the library. Each part narrows the others:
/// "videos · April 2026 · Indio · not yet reviewed".
struct LibraryQuery: Hashable {
    enum Kind: String, CaseIterable, Identifiable {
        case all, photos, videos, screenshots, live, favorites
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: return "Photos & videos"
            case .photos: return "Photos"
            case .videos: return "Videos"
            case .screenshots: return "Screenshots"
            case .live: return "Live Photos"
            case .favorites: return "Favorites"
            }
        }
    }

    enum Status: String, CaseIterable, Identifiable {
        case all, undecided, kept, trash
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: return "Any status"
            case .undecided: return "Not reviewed yet"
            case .kept: return "Kept"
            case .trash: return "In the trash"
            }
        }
    }

    enum Place: Hashable {
        case anywhere, located, unlocated
        case trip(String)
        case spot(String)
    }

    var kind: Kind = .all
    var year: Int? = nil
    var month: Int? = nil
    var place: Place = .anywhere
    var status: Status = .all

    var isDefault: Bool { self == LibraryQuery() }

    /// Runs the query. Call off the main thread; a full library takes a moment to walk.
    func run(trips: [PhotoCollection], places: [PhotoCollection],
             reviewed: Set<String>, trash: Set<String>) -> [PHAsset] {
        let o = PHFetchOptions()
        o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        var parts: [NSPredicate] = []
        let cal = Calendar.current

        if let year {
            let s = cal.date(from: DateComponents(year: year, month: month ?? 1, day: 1))
            let e = s.flatMap { cal.date(byAdding: month == nil ? .year : .month, value: 1, to: $0) }
            if let s, let e {
                parts.append(NSPredicate(format: "creationDate >= %@ AND creationDate < %@", s as NSDate, e as NSDate))
            }
        }
        var spotIDs: Set<String>? = nil
        switch place {
        case .trip(let id):
            if let t = trips.first(where: { $0.id == id }), let s = t.start, let e = t.end {
                parts.append(NSPredicate(format: "creationDate >= %@ AND creationDate < %@", s as NSDate, e as NSDate))
            }
        case .spot(let id):
            spotIDs = Set(places.first(where: { $0.id == id })?.ids ?? [])
        default:
            break
        }

        var mediaType: PHAssetMediaType? = nil
        switch kind {
        case .all: break
        case .photos: mediaType = .image
        case .videos: mediaType = .video
        case .screenshots:
            mediaType = .image
            parts.append(NSPredicate(format: "(mediaSubtypes & %d) != 0", Int(PHAssetMediaSubtype.photoScreenshot.rawValue)))
        case .live:
            mediaType = .image
            parts.append(NSPredicate(format: "(mediaSubtypes & %d) != 0", Int(PHAssetMediaSubtype.photoLive.rawValue)))
        case .favorites:
            parts.append(NSPredicate(format: "favorite == YES"))
        }
        if !parts.isEmpty { o.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: parts) }

        let fetched = mediaType.map { PHAsset.fetchAssets(with: $0, options: o) } ?? PHAsset.fetchAssets(with: o)
        var out: [PHAsset] = []
        out.reserveCapacity(fetched.count)
        fetched.enumerateObjects { a, _, _ in
            let id = a.localIdentifier
            if let spotIDs, !spotIDs.contains(id) { return }
            switch self.place {
            case .located: if a.location == nil { return }
            case .unlocated: if a.location != nil { return }
            default: break
            }
            switch self.status {
            case .all: break
            case .undecided: if reviewed.contains(id) || trash.contains(id) { return }
            case .kept: if !reviewed.contains(id) { return }
            case .trash: if !trash.contains(id) { return }
            }
            out.append(a)
        }
        return out
    }
}

/// The library as a dense grid, behaving like Photos: click selects, double-click or Space opens,
/// arrows move, pinch or −/+ resizes. A row of filters along the top combines type, date, place and
/// status, and whatever they leave can be cleaned up as one batch.
struct LibraryView: View {
    @Environment(AppState.self) private var state
    @AppStorage("libTile") private var tile: Double = 150
    @State private var items: [PHAsset] = []
    @State private var loading = false
    @State private var selection: Set<Int> = []
    @State private var anchor: Int? = nil
    @State private var lastQuery = LibraryQuery()
    @State private var showWhere = false

    private let spacing: CGFloat = 2

    private struct LoadKey: Hashable {
        let query: LibraryQuery
        let version: Int
        let deleted: Int
    }

    var body: some View {
        GeometryReader { geo in
            let cols = max(1, Int((geo.size.width + spacing) / (CGFloat(tile) + spacing)))
            let side = max(40, (geo.size.width - CGFloat(cols - 1) * spacing) / CGFloat(cols))
            let trash = state.trashIDs
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: spacing), count: cols),
                              spacing: spacing) {
                        ForEach(0..<items.count, id: \.self) { i in
                            let asset = items[i]
                            LibraryTile(asset: asset, side: side, selected: selection.contains(i),
                                        trashed: trash.contains(asset.localIdentifier))
                                .onTapGesture { click(i) }
                                .simultaneousGesture(TapGesture(count: 2).onEnded { open(i) })
                        }
                    }
                }
                .simultaneousGesture(MagnifyGesture().onEnded { v in
                    tile = min(420, max(70, tile * Double(v.magnification)))
                })
                .background { keys(cols: cols, proxy: proxy) }
                .onAppear { registerArrows(cols: cols, proxy: proxy) }
                .onChange(of: cols) { _, c in registerArrows(cols: c, proxy: proxy) }
            }
        }
        .overlay {
            if items.isEmpty && !loading {
                ContentUnavailableView("Nothing matches", systemImage: "line.3.horizontal.decrease.circle",
                                       description: Text("Loosen or clear the filters above."))
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { filters }
        .safeAreaInset(edge: .bottom) {
            bar
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .animation(.snappy(duration: 0.25), value: selection.isEmpty)
        }
        .task(id: LoadKey(query: state.query, version: state.libraryVersion, deleted: state.data.totalDeleted)) {
            await load()
        }
    }

    private func load() async {
        loading = true
        let q = state.query
        let trips = state.trips, places = state.places
        let reviewed = state.data.reviewed, trash = state.trashIDs
        let found = await Task.detached(priority: .userInitiated) {
            q.run(trips: trips, places: places, reviewed: reviewed, trash: trash)
        }.value
        guard !Task.isCancelled else { return }
        // A refresh that didn't change what's shown keeps your selection.
        let unchanged = q == lastQuery && found.count == items.count
        lastQuery = q
        items = found
        state.libraryCount = found.count
        if !unchanged {
            selection = []
            anchor = nil
        }
        loading = false
    }

    private var selectedAssets: [PHAsset] {
        selection.sorted().filter { $0 < items.count }.map { items[$0] }
    }

    // MARK: Filters

    /// What the filters add up to, in words: "Videos · April 2026 · Indio, CA".
    private var summary: String {
        let q = state.query
        var parts: [String] = []
        if q.kind != .all { parts.append(q.kind.title) }
        if let y = q.year {
            if let m = q.month { parts.append("\(Calendar.current.monthSymbols[max(0, min(11, m - 1))]) \(y)") }
            else { parts.append(String(y)) }
        }
        switch q.place {
        case .anywhere: break
        case .located: parts.append("With a location")
        case .unlocated: parts.append("No location")
        case .trip(let id): parts.append(state.trips.first { $0.id == id }?.title ?? "Trip")
        case .spot(let id): parts.append(state.places.first { $0.id == id }?.title ?? "Place")
        }
        if q.status != .all { parts.append(q.status.title) }
        return parts.isEmpty ? "Whole library" : parts.joined(separator: " · ")
    }

    private func chip(_ text: String, symbol: String, active: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
            Text(text).lineLimit(1)
            Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
        }
        .fixedSize()
        .font(.callout.weight(active ? .semibold : .regular))
        .foregroundStyle(active ? Color.accentColor : Color.primary)
    }

    @ViewBuilder
    private func choice(_ title: String, count: Int = 0, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if on { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
        // Counts go in the menu's own trailing slot: right-aligned and muted.
        .badge(count)
    }

    private var whenText: String {
        guard let y = state.query.year else { return "Any time" }
        if let m = state.query.month { return "\(Calendar.current.shortMonthSymbols[max(0, min(11, m - 1))]) \(y)" }
        return String(y)
    }

    private var whereText: String {
        switch state.query.place {
        case .anywhere: return "Anywhere"
        case .located: return "With a location"
        case .unlocated: return "No location"
        case .trip(let id): return state.trips.first { $0.id == id }?.title ?? "Trip"
        case .spot(let id): return state.places.first { $0.id == id }?.title ?? "Place"
        }
    }

    private var filters: some View {
        let q = state.query
        return HStack(spacing: 8) {
            Menu {
                ForEach(LibraryQuery.Kind.allCases) { k in
                    choice(k.title, on: q.kind == k) { state.query.kind = k }
                }
            } label: { chip(q.kind.title, symbol: "photo.on.rectangle", active: q.kind != .all) }

            Menu {
                choice("Any time", on: q.year == nil) { state.query.year = nil; state.query.month = nil }
                Divider()
                ForEach(state.calendar) { y in
                    let year = Int(y.title) ?? 0
                    Menu(y.title) {
                        choice("All of \(y.title)", count: y.count, on: q.year == year && q.month == nil) {
                            state.query.year = year
                            state.query.month = nil
                        }
                        Divider()
                        ForEach(y.months) { m in
                            let month = Int(m.id.split(separator: "-").last ?? "") ?? 1
                            choice(m.title, count: m.count, on: q.year == year && q.month == month) {
                                state.query.year = year
                                state.query.month = month
                            }
                        }
                    }
                }
            } label: { chip(whenText, symbol: "calendar", active: q.year != nil) }

            Button { showWhere.toggle() } label: {
                chip(whereText, symbol: "mappin.and.ellipse", active: q.place != .anywhere)
            }
            .popover(isPresented: $showWhere, arrowEdge: .bottom) {
                WherePicker(close: { showWhere = false }).environment(state)
            }

            Menu {
                ForEach(LibraryQuery.Status.allCases) { s in
                    choice(s.title, on: q.status == s) { state.query.status = s }
                }
            } label: { chip(q.status.title, symbol: "checklist", active: q.status != .all) }

            if !q.isDefault {
                Button("Clear", systemImage: "xmark.circle.fill") {
                    withAnimation(.snappy) { state.query = LibraryQuery() }
                }
                .help("Remove every filter")
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }

            Spacer(minLength: 12)

            if loading {
                ProgressView().controlSize(.small)
            } else {
                Text("\(items.count.formatted()) item\(items.count == 1 ? "" : "s")")
                    .contentTransition(.numericText())
                    .animation(.snappy, value: items.count)
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            Button("Clean up these", systemImage: "sparkles") {
                state.sweepItems(Set(items.map { $0.localIdentifier }), label: summary)
            }
            .buttonStyle(.glassProminent)
            .disabled(items.isEmpty || loading)
            .help("Look for similar shots, weak photos, screenshots and heavy videos in exactly what's showing")
        }
        .menuStyle(.button)
        // The chip draws its own chevron right after the text; the system one sits too far away.
        .menuIndicator(.hidden)
        .buttonStyle(.glass)
        .controlSize(.large)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: Interaction

    private func click(_ i: Int) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if selection.contains(i) { selection.remove(i) } else { selection.insert(i) }
            anchor = i
        } else if flags.contains(.shift), let a = anchor {
            selection = Set(min(a, i)...max(a, i))
        } else {
            selection = [i]
            anchor = i
        }
    }

    private func open(_ i: Int) {
        guard i < items.count else { return }
        // Hand the viewer a window of the grid around this photo, so the arrows keep going.
        let lo = max(0, i - 150), hi = min(items.count - 1, i + 150)
        state.openLibraryViewer(Array(items[lo...hi]), start: items[i].localIdentifier)
    }

    private func registerArrows(cols: Int, proxy: ScrollViewProxy) {
        ArrowRouter.handlers["library"] = { arrow in
            guard !items.isEmpty else { return false }
            switch arrow {
            case .left: move(-1, proxy: proxy)
            case .right: move(1, proxy: proxy)
            case .up: move(-cols, proxy: proxy)
            case .down: move(cols, proxy: proxy)
            }
            return true
        }
    }

    private func move(_ delta: Int, proxy: ScrollViewProxy) {
        guard !items.isEmpty else { return }
        let current = (delta > 0 ? selection.max() : selection.min()) ?? (delta > 0 ? -1 : 0)
        let next = min(items.count - 1, max(0, current + delta))
        selection = [next]
        anchor = next
        withAnimation(.snappy(duration: 0.15)) { proxy.scrollTo(next) }
    }

    private func trashSelection() {
        let assets = selectedAssets
        guard !assets.isEmpty else { return }
        let ids = state.trashIDs
        let allTrashed = assets.allSatisfy { ids.contains($0.localIdentifier) }
        state.setTrash(assets, !allTrashed)
    }

    /// Invisible buttons that carry the keyboard shortcuts.
    @ViewBuilder
    private func keys(cols: Int, proxy: ScrollViewProxy) -> some View {
        Group {
            Button("Open") { if let i = selection.min() { open(i) } }
                .keyboardShortcut(.space, modifiers: [])
            Button("Open (Return)") { if let i = selection.min() { open(i) } }
                .keyboardShortcut(.return, modifiers: [])
            Button("Trash") { trashSelection() }
                .keyboardShortcut("t", modifiers: [])
            Button("Trash (Delete)") { trashSelection() }
                .keyboardShortcut(.delete, modifiers: [])
            Button("Keep") { state.markKept(selectedAssets) }
                .keyboardShortcut("k", modifiers: [])
            Button("Left") { move(-1, proxy: proxy) }
                .keyboardShortcut(.leftArrow, modifiers: [])
            Button("Right") { move(1, proxy: proxy) }
                .keyboardShortcut(.rightArrow, modifiers: [])
            Button("Up") { move(-cols, proxy: proxy) }
                .keyboardShortcut(.upArrow, modifiers: [])
            Button("Down") { move(cols, proxy: proxy) }
                .keyboardShortcut(.downArrow, modifiers: [])
            Button("Deselect") { selection = [] }
                .keyboardShortcut(.escape, modifiers: [])
            Button("Select All") { selection = Set(0..<items.count) }
                .keyboardShortcut("a", modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    // MARK: Selection bar

    @ViewBuilder
    private var bar: some View {
        if selection.isEmpty {
            Text("Click to select · double-click or Space to open · T moves to trash · K keeps")
                .font(.callout).foregroundStyle(Color.white.opacity(0.9))
                .padding(.horizontal, 16).frame(height: 36)
                .background(Color.black.opacity(0.62), in: .capsule)
                .glassEffect(.clear, in: .capsule)
                .padding(.bottom, 12)
        } else {
            let assets = selectedAssets
            let bytes = assets.reduce(Int64(0)) { $0 + state.size($1) }
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Text("\(assets.count) selected" + (bytes > 0 ? " · \(Fmt.bytes(bytes))" : ""))
                        .font(.callout.weight(.medium)).monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(.snappy, value: assets.count)
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 16).frame(height: 40)
                        .background(Color.black.opacity(0.62), in: .capsule)
                        .glassEffect(.clear, in: .capsule)
                    Button("Open", systemImage: "arrow.up.left.and.arrow.down.right") {
                        if let i = selection.min() { open(i) }
                    }
                    .hoverLift()
                    .help("Open full screen (Space or double-click)")
                    Button("Keep", systemImage: "checkmark") { state.markKept(assets) }
                        .hoverLift()
                        .help("Keep, and don't suggest these for clean-up again (K)")
                    Button("Trash", systemImage: "trash") { trashSelection() }
                        .buttonStyle(.glassProminent)
                        .hoverLift()
                        .tint(Palette.delete)
                        .help("Move to the trash, or take back out (T or Delete). Nothing is deleted until wrap-up.")
                }
                .buttonStyle(.glass)
                .controlSize(.large)
            }
            .padding(.bottom, 12)
        }
    }
}

/// Place filter with search: type "vegas" or "2025" to narrow your places and trips.
struct WherePicker: View {
    @Environment(AppState.self) private var state
    let close: () -> Void
    @State private var search = ""
    @FocusState private var focused: Bool

    private func matches(_ text: String) -> Bool {
        let words = search.lowercased().split(separator: " ")
        let t = text.lowercased()
        return words.allSatisfy { t.contains($0) }
    }

    private func pick(_ place: LibraryQuery.Place) {
        state.query.place = place
        close()
    }

    var body: some View {
        let q = state.query
        let searching = !search.trimmingCharacters(in: .whitespaces).isEmpty
        let spots = state.places.filter { matches($0.title) }
        let trips = state.trips.filter { matches($0.title) }
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search places and trips", text: $search)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit {
                        if let s = spots.first { pick(.spot(s.id)) } else if let t = trips.first { pick(.trip(t.id)) }
                    }
                if searching {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14).frame(height: 44)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !searching {
                        PickRow(title: "Anywhere", on: q.place == .anywhere) { pick(.anywhere) }
                        PickRow(title: "With a location", on: q.place == .located) { pick(.located) }
                        PickRow(title: "No location", on: q.place == .unlocated) { pick(.unlocated) }
                    }
                    if !spots.isEmpty {
                        PickHeader(title: "Places you shoot most")
                        ForEach(spots) { p in
                            PickRow(title: p.title, count: p.count, on: q.place == .spot(p.id)) { pick(.spot(p.id)) }
                        }
                    }
                    if !trips.isEmpty {
                        PickHeader(title: "Trips")
                        ForEach(trips) { t in
                            PickRow(title: t.title, count: t.count, on: q.place == .trip(t.id)) { pick(.trip(t.id)) }
                        }
                    }
                    if searching && spots.isEmpty && trips.isEmpty {
                        Text("No places or trips match “\(search)”")
                            .foregroundStyle(.secondary)
                            .padding(16)
                    }
                }
                .padding(6)
            }
            .frame(height: 420)
        }
        .frame(width: 360)
        .onAppear { focused = true }
    }
}

struct PickHeader: View {
    let title: String
    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 4)
    }
}

/// One row of a picker: check, title, and a right-aligned muted count, highlighted under the pointer.
struct PickRow: View {
    let title: String
    var count: Int? = nil
    let on: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.bold))
                    .frame(width: 12)
                    .opacity(on ? 1 : 0)
                Text(title).lineLimit(1)
                Spacer(minLength: 12)
                if let count {
                    Text(count.formatted())
                        .foregroundStyle(hovering ? Color.white.opacity(0.8) : Color.secondary)
                        .monospacedDigit()
                }
            }
            .foregroundStyle(hovering ? Color.white : Color.primary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(hovering ? Color.accentColor : Color.clear, in: .rect(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct LibraryTile: View {
    @Environment(AppState.self) private var state
    let asset: PHAsset
    let side: CGFloat
    let selected: Bool
    let trashed: Bool

    var body: some View {
        AssetImage(asset: asset, side: min(side, 260), fill: true)
            .frame(width: side, height: side)
            .clipped()
            .overlay(alignment: .topLeading) {
                if let f = state.info(asset)?.format, f.hasPrefix("RAW") {
                    Text(f)
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5).frame(height: 16)
                        .foregroundStyle(Color.black.opacity(0.8))
                        .background(Color.white.opacity(0.85), in: .rect(cornerRadius: 4))
                        .padding(5)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if asset.mediaType == .video {
                    Text(Fmt.duration(asset.duration))
                        .font(.caption.weight(.bold)).monospacedDigit()
                        .foregroundStyle(Color.white)
                        .shadow(color: .black.opacity(0.7), radius: 2)
                        .padding(5)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if asset.isFavorite {
                    Image(systemName: "heart.fill")
                        .font(.caption)
                        .foregroundStyle(Color.white)
                        .shadow(color: .black.opacity(0.7), radius: 2)
                        .padding(5)
                }
            }
            .overlay {
                if trashed {
                    ZStack {
                        Color.black.opacity(0.5)
                            .transition(.opacity)
                        Image(systemName: "trash.fill")
                            .font(.callout.weight(.bold))
                            .foregroundStyle(Color.white)
                            .frame(width: 30, height: 30)
                            .background(Palette.delete, in: .circle)
                            .transition(.scale(scale: 0.4).combined(with: .opacity))
                    }
                }
            }
            .overlay {
                if selected {
                    Rectangle().strokeBorder(Color.accentColor, lineWidth: 3)
                        .transition(.opacity)
                }
            }
            .animation(.snappy(duration: 0.18), value: trashed)
            .animation(.easeOut(duration: 0.12), value: selected)
            .contentShape(Rectangle())
    }
}
