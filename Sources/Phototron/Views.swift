import AVKit
import AppKit
import Photos
import PhotosUI
import SwiftUI

// MARK: - Shell

struct RootView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @State private var showRange = false
    @AppStorage("libTile") private var libTile: Double = 150

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 300)
        } detail: {
            Detail()
                .navigationTitle(state.phase == .summary ? "Trash"
                                 : state.phase == .library ? "Library"
                                 : state.scope.title)
                .navigationSubtitle(state.phase == .library
                                    ? "\(state.libraryCount.formatted()) item\(state.libraryCount == 1 ? "" : "s")"
                                    : (state.limitLabel ?? state.rangeLabel))
                .toolbar(state.viewerShowing ? Visibility.hidden : Visibility.automatic, for: .windowToolbar)
                .toolbar {
                    if state.phase == .library {
                        ToolbarItemGroup(placement: .primaryAction) {
                            Button("Smaller", systemImage: "minus") { libTile = max(70, libTile / 1.35) }
                                .help("Smaller thumbnails (or pinch)")
                            Button("Larger", systemImage: "plus") { libTile = min(420, libTile * 1.35) }
                                .help("Larger thumbnails (or pinch)")
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            showRange.toggle()
                        } label: {
                            // Laid out by hand: a titled Label in a toolbar gets uneven side padding.
                            HStack(spacing: 6) {
                                Image(systemName: "calendar")
                                Text(state.rangeLabel)
                            }
                            .padding(.horizontal, 6)
                            .fixedSize()
                        }
                        .disabled(state.busy || state.phase == .library)
                        .help(state.phase == .library ? "Dates apply to clean-up scans; use the filters to narrow the library"
                              : state.busy ? "Pause or finish this batch to change dates"
                              : "Choose which dates clean-up scans cover")
                        .popover(isPresented: $showRange, arrowEdge: .bottom) {
                            RangePopover().environment(state)
                        }
                    }
                }
        }
        .disabled(state.viewerShowing)
        .overlay {
            if state.viewerShowing {
                ViewerOverlay()
                    .environment(state)
                    .environment(\.colorScheme, .dark)
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
            }
        }
        .onAppear { WindowOpener.action = openWindow }
    }
}

enum SidebarItem: Hashable {
    case library(LibraryFilter)
    case collection(String)
    case scope(Scope)
    case trash
}

struct Sidebar: View {
    @Environment(AppState.self) private var state
    @State private var allTrips = false
    // Each sidebar group remembers whether it is folded away.
    @AppStorage("side.pinned") private var showPinned = true
    @AppStorage("side.cleanup") private var showCleanup = true
    @AppStorage("side.photoSweeps") private var showPhotoSweeps = true
    @AppStorage("side.videoSweeps") private var showVideoSweeps = true
    @AppStorage("side.trips") private var showTrips = true
    @AppStorage("side.places") private var showPlaces = true
    @AppStorage("side.years") private var showYears = false

    /// A category row; shows "7/25" when that category has a batch in progress.
    private func row(_ s: Scope) -> some View {
        Label(s.title, systemImage: s.symbol)
            .badge(state.progress(for: s).map { Text($0) })
            .tag(SidebarItem.scope(s))
    }

    var body: some View {
        // Worked out here, in the body, so the highlight updates whenever the screen changes. Read
        // inside the binding's getter instead, it isn't tracked and the highlight can go stale,
        // which made a click on the stale row do nothing and left you stuck.
        let current: SidebarItem? = {
            if state.phase == .summary { return .trash }
            // The wrap-up screen belongs to no row, so clicking any row (even the category you
            // just finished) takes you there instead of doing nothing.
            if state.phase == .done { return nil }
            if state.phase == .library {
                if let c = state.collection { return .collection(c.id) }
                return .library(state.libraryFilter)
            }
            return .scope(state.scope)
        }()
        List(selection: Binding<SidebarItem?>(
            get: { current },
            set: { item in
                switch item {
                case .library(let f): state.showLibrary(f)
                case .collection(let id): state.showCollection(id)
                case .scope(let s): state.select(s)
                case .trash: state.openSummary(fromSidebar: true)
                case nil: break
                }
            })) {
            Section {
                Label(LibraryFilter.all.title, systemImage: LibraryFilter.all.symbol)
                    .tag(SidebarItem.library(.all))
                Label {
                    Text("Trash")
                } icon: {
                    Image(systemName: state.pending.isEmpty ? "trash" : "trash.fill")
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.bounce, value: state.pending.count)
                }
                .badge(state.pending.count)
                .tag(SidebarItem.trash)
            }
            Section("Clean up", isExpanded: $showCleanup.animation(.snappy(duration: 0.28))) {
                row(.mix)
                row(.later)
            }
            Section("Photos", isExpanded: $showPhotoSweeps.animation(.snappy(duration: 0.28))) {
                row(.duplicates)
                row(.quality)
                row(.screenshots)
            }
            Section("Videos", isExpanded: $showVideoSweeps.animation(.snappy(duration: 0.28))) {
                row(.largeVideo)
                row(.videoDuplicates)
                row(.shortClips)
                row(.recordings)
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "flame.fill")
                    .symbolEffect(.bounce, value: state.data.streak)
                    .symbolEffect(.pulse, value: state.data.totalDeleted)
                    .foregroundStyle(state.data.streak > 0 ? Color.orange : Color.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(state.data.streak) day streak")
                        .foregroundStyle(state.data.streak > 0 ? Color.orange : Color.secondary)
                    Text("\(Fmt.bytes(state.data.totalFreedBytes)) freed · \(state.data.totalDeleted) removed")
                        .font(.caption).foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                        .animation(.snappy, value: state.data.totalDeleted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(.bar)
        }
    }
}

struct Detail: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Group {
            switch state.phase {
            case .home: HomeView()
            case .library: LibraryView()
            case .scanning: ScanningView()
            case .easy: EasyCallsView()
            case .reviewing: ReviewView()
            case .summary: SummaryView()
            case .done: DoneView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if let toast = state.toast {
                Text(toast)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.bottom, 28)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .id(toast)
            }
        }
    }
}

// MARK: - Date range

struct RangePopover: View {
    @Environment(AppState.self) private var state

    private var year: Int { Calendar.current.component(.year, from: state.data.rangeStart ?? Date()) }
    private var month: Int { Calendar.current.component(.month, from: state.data.rangeStart ?? Date()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Scan", selection: Binding(
                get: { state.data.rangeEnabled == true },
                set: { state.setRange(enabled: $0) })) {
                Text("Whole library").tag(false)
                Text("Date range").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if state.data.rangeEnabled == true {
                HStack {
                    Picker("Month", selection: Binding(
                        get: { month },
                        set: { state.setMonth(year: year, month: $0) })) {
                        ForEach(1...12, id: \.self) { m in
                            Text(Calendar.current.monthSymbols[m - 1]).tag(m)
                        }
                    }
                    Picker("Year", selection: Binding(
                        get: { year },
                        set: { state.setMonth(year: $0, month: month) })) {
                        ForEach(Array((2005...Calendar.current.component(.year, from: Date())).reversed()), id: \.self) { y in
                            Text(String(y)).tag(y)
                        }
                    }
                }
                .labelsHidden()

                Divider()

                DatePicker("From", selection: Binding(
                    get: { state.data.rangeStart ?? Date() },
                    set: { state.setRange(start: $0) }), displayedComponents: .date)
                DatePicker("To", selection: Binding(
                    get: { state.data.rangeEnd ?? Date() },
                    set: { state.setRange(end: $0) }), displayedComponents: .date)
            }
        }
        .padding(18)
        .frame(width: 300)
    }
}

// MARK: - Home

struct HomeView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        ScrollView {
        VStack(spacing: 24) {
            Image(systemName: state.scope.symbol)
                .font(.system(size: 42, weight: .medium))
                .foregroundStyle(.tint)
                .frame(width: 88, height: 88)
                .glassEffect(.regular, in: .circle)
                .padding(.top, 24)

            VStack(spacing: 8) {
                Text(state.scope.title).font(.largeTitle.bold())
                Text(state.scope.blurb)
                    .font(.title3).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 460)
                Label(state.rangeLabel, systemImage: "calendar")
                    .font(.callout).foregroundStyle(.secondary)
            }

            if state.hasAccess && state.scope == .later && !state.hasPausedBatch {
                Text("Nothing set aside. While reviewing, press L or click Later on any card you're not sure about.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 460)
            } else if state.hasAccess && state.hasPausedBatch {
                Button {
                    state.resume()
                } label: {
                    Label("Continue \(state.scope.title.lowercased()) · card \(state.index + 1) of \(state.cards.count)", systemImage: "play.fill")
                        .font(.title3.weight(.semibold))
                        .padding(.horizontal, 10)
                }
                .buttonStyle(.glassProminent)
                .hoverLift()
                .controlSize(.extraLarge)
                .keyboardShortcut(.defaultAction)

                HStack(spacing: 10) {
                    Button("Discard this batch") { state.discardBatch() }
                        .buttonStyle(.glass)
                        .hoverLift()
                        .help("Drops the undecided cards. Anything already in the trash stays there.")
                    Button("Discard and start a new one") { state.startBatch() }
                        .buttonStyle(.glass)
                        .hoverLift()
                }
            } else if state.hasAccess {
                Button {
                    state.startBatch()
                } label: {
                    Label(state.doneToday ? "Do another batch" : "Start today's batch", systemImage: "play.fill")
                        .font(.title3.weight(.semibold))
                        .padding(.horizontal, 10)
                }
                .buttonStyle(.glassProminent)
                .hoverLift()
                .controlSize(.extraLarge)
                .keyboardShortcut(.defaultAction)

                if state.doneToday {
                    Label("Done for today", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            } else if state.auth == .notDetermined {
                Button("Allow access to Photos") { state.requestAccess() }
                    .buttonStyle(.glassProminent)
                    .hoverLift()
                    .controlSize(.extraLarge)
            } else {
                Text("Phototron doesn't have access to Photos. Turn it on in System Settings → Privacy & Security → Photos, then reopen the app.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 460)
            }

            if !state.pending.isEmpty {
                PendingCard()
            }

            if let note = state.note {
                Text(note).font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 460)
            }

            if state.hasAccess {
                StorageMap()
            }

            if let agreement = state.agreement {
                Text("You've accepted \(agreement.agreed) of \(agreement.total) suggested picks. Overrides adjust how photos are scored.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Text("Every decision is saved as you go. Trashed items stay in your library until you empty the trash at wrap-up, and then sit in Recently Deleted for 30 days.")
                .font(.footnote).foregroundStyle(.tertiary).multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
        }
        .task(id: state.rangeLabel) {
            if state.hasAccess && (state.survey == nil || state.survey?.scopeLabel != state.rangeLabel) {
                state.runSurvey()
            }
        }
    }
}

struct PendingItem: Identifiable {
    let asset: PHAsset
    var id: String { asset.localIdentifier }
}

/// Home-screen preview of everything marked for deletion, so nothing is deleted sight unseen.
struct PendingCard: View {
    @Environment(AppState.self) private var state
    @State private var preview: PendingItem? = nil

    var body: some View {
        let items = state.pending
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Label("In the trash", systemImage: "trash").font(.headline)
                Text("\(items.count) item\(items.count == 1 ? "" : "s") · \(Fmt.bytes(state.pendingBytes))")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Wrap up & empty") { state.openSummary() }
                    .buttonStyle(.glassProminent)
                    .hoverLift()
                    .tint(.red)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(items, id: \.localIdentifier) { a in
                        AssetImage(asset: a, side: 180, fill: true)
                            .frame(width: 96, height: 96)
                            .clipShape(.rect(cornerRadius: 10))
                            .overlay(alignment: .bottomLeading) {
                                if a.mediaType == .video {
                                    Image(systemName: "play.fill").font(.caption2).padding(5)
                                        .foregroundStyle(.white).shadow(radius: 2)
                                }
                            }
                            .contentShape(.rect(cornerRadius: 10))
                            .onTapGesture { preview = PendingItem(asset: a) }
                            .help("Click to look closer")
                    }
                }
            }
            Text("Nothing here is deleted yet. Click any to look closer or take it back out.")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .padding(18)
        .frame(maxWidth: 640)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .sheet(item: $preview) { item in
            PendingPreview(asset: item.asset).environment(state)
        }
    }
}

/// A large look at one marked item, with the chance to change your mind.
struct PendingPreview: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let asset: PHAsset

    var body: some View {
        VStack(spacing: 14) {
            Group {
                if asset.mediaType == .video {
                    VideoPane(asset: asset)
                } else {
                    AssetImage(asset: asset, side: 1024, backdrop: false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black, in: .rect(cornerRadius: 12))
            .clipShape(.rect(cornerRadius: 12))

            HStack {
                Text("\(Fmt.day(asset.creationDate)) · \(asset.pixelWidth)×\(asset.pixelHeight) · \(Fmt.bytes(state.size(asset)))")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Take out of trash", systemImage: "arrow.uturn.backward") {
                    state.keepInstead(asset)
                    dismiss()
                }
                .buttonStyle(.glass)
                .hoverLift()
                Button("Leave in trash") { dismiss() }
                    .buttonStyle(.glassProminent)
                    .hoverLift()
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(18)
        .frame(minWidth: 900, idealWidth: 1100, minHeight: 640, idealHeight: 760)
    }
}

/// Where the reclaimable space is, biggest first. Each row starts a batch focused on that kind.
struct StorageMap: View {
    @Environment(AppState.self) private var state

    private struct Row: Identifiable {
        let scope: Scope
        let bytes: Int64
        let detail: String
        var id: String { scope.rawValue }
    }

    private func rows(_ s: Survey) -> [Row] {
        [
            Row(scope: .largeVideo, bytes: s.largeVideoBytes,
                detail: "\(s.largeVideoCount) video\(s.largeVideoCount == 1 ? "" : "s") over 100 MB"),
            Row(scope: .screenshots, bytes: s.screenshotBytes,
                detail: "about \(s.screenshotCount) screenshots"),
            Row(scope: .recordings, bytes: s.recordingBytes,
                detail: "\(s.recordingCount) recording\(s.recordingCount == 1 ? "" : "s")"),
            Row(scope: .duplicates, bytes: s.burstBytes,
                detail: "about \(s.burstCount) shots taken seconds apart"),
        ]
        .filter { $0.bytes > 0 }
        .sorted { $0.bytes > $1.bytes }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Where your space is").font(.headline)
                Spacer()
                if state.surveying {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Refresh", systemImage: "arrow.clockwise") { state.runSurvey() }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                        .help("Measure again")
                }
            }
            if let s = state.survey {
                let list = rows(s)
                let top = max(1, list.first?.bytes ?? 1)
                if list.isEmpty {
                    Text("Nothing obvious left to clean in \(s.scopeLabel).").foregroundStyle(.secondary)
                }
                ForEach(list) { row in
                    HStack(alignment: .center, spacing: 14) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: row.scope.symbol).frame(width: 20).foregroundStyle(.secondary)
                                Text(row.scope.title).fontWeight(.medium)
                                Text(row.detail).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Text(Fmt.bytes(row.bytes)).monospacedDigit().fontWeight(.semibold)
                            }
                            ProgressView(value: Double(row.bytes), total: Double(top))
                                .controlSize(.small)
                        }
                        Button(state.progress(for: row.scope) == nil ? "Start" : "Continue") {
                            state.select(row.scope)
                            if state.hasPausedBatch { state.resume() } else { state.startBatch() }
                        }
                        .buttonStyle(.glass)
                        .hoverLift()
                    }
                }
                Text("Measured \(s.date.formatted(date: .abbreviated, time: .shortened)) for \(s.scopeLabel). Video sizes are exact; photo figures are estimates, and video sessions overlap with large videos.")
                    .font(.caption).foregroundStyle(.tertiary)
            } else {
                Text(state.surveying ? "Measuring your library…" : "Not measured yet.")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(maxWidth: 640)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }
}

// MARK: - Scanning

struct ScanningView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text("Building your batch").font(.title3.bold())
            Text(state.progress).foregroundStyle(.secondary).monospacedDigit()
            Button("Stop") { state.stopScan() }
                .buttonStyle(.glass)
                .hoverLift()
                .keyboardShortcut(.cancelAction)
                .help("Stop scanning (Esc). You can also pick anything in the sidebar.")
                .padding(.top, 4)
        }
        .padding(40)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }
}

// MARK: - Clear picks

/// Groups where one shot clearly wins, shown together so they can be approved in one step.
struct EasyCallsView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let easy = Array(state.cards.prefix(state.easyCount))
        let count = easy.reduce(0) { $0 + $1.marked.count }
        let bytes = easy.reduce(Int64(0)) { $0 + state.markedBytes($1) }
        let later = state.cards.count - easy.count
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Label("Clear picks", systemImage: "checkmark.seal.fill").font(.title2.bold())
                    Text("\(easy.count) groups").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    Button("Pause", systemImage: "pause.fill") { state.cancelBatch() }
                    .buttonStyle(.glass)
                    .hoverLift()
                    .controlSize(.large)
                }
                Text("One shot clearly wins in each of these. Green stays, red goes in the trash. Pull out any group you'd rather judge yourself"
                     + (later > 0 ? "; \(later) more card\(later == 1 ? "" : "s") follow one by one." : "."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24).padding(.vertical, 16)

            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(easy) { card in EasyRow(card: card) }
                }
                .padding(.horizontal, 24).padding(.bottom, 24)
            }
        }
        .safeAreaInset(edge: .bottom) {
            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    Button("Review all one by one") { state.skipEasy() }
                        .buttonStyle(.glass)
                        .hoverLift()
                        .help("Skip this screen and judge every group yourself")
                    Spacer()
                    Button {
                        state.approveEasy()
                    } label: {
                        Label("Approve all · \(count) photo\(count == 1 ? "" : "s") to trash · frees \(Fmt.bytes(bytes))",
                              systemImage: "checkmark")
                    }
                    .buttonStyle(.glassProminent)
                    .hoverLift()
                    .keyboardShortcut(.defaultAction)
                    .help("Accept every suggestion on this screen (Return). Nothing is deleted until wrap-up.")
                }
                .controlSize(.extraLarge)
            }
            .padding(.horizontal, 24).padding(.vertical, 14)
        }
    }
}

struct EasyRow: View {
    @Environment(AppState.self) private var state
    let card: ReviewCard

    var body: some View {
        let ratings = state.ratings[card.id] ?? [:]
        let ordered = card.assets.sorted {
            (card.marked.contains($0.localIdentifier) ? 0 : 1) > (card.marked.contains($1.localIdentifier) ? 0 : 1)
        }
        HStack(spacing: 16) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ordered, id: \.localIdentifier) { a in
                        let marked = card.marked.contains(a.localIdentifier)
                        AssetImage(asset: a, side: 260, fill: true)
                            .frame(width: 170, height: 120)
                            .clipShape(.rect(cornerRadius: 10))
                            .opacity(marked ? 0.7 : 1)
                            .overlay {
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(marked ? Color.red : Color.green, lineWidth: 3)
                            }
                            .overlay(alignment: .bottomTrailing) {
                                if let r = ratings[a.localIdentifier] {
                                    Text("\(r.score)").font(.callout.bold().monospacedDigit())
                                        .padding(.horizontal, 8).frame(height: 24)
                                        .foregroundStyle(Color.white)
                                        .background(Color.black.opacity(0.62), in: .capsule)
                                        .padding(6)
                                }
                            }
                    }
                }
            }
            VStack(alignment: .trailing, spacing: 6) {
                if let call = state.call(for: card.id) {
                    Text("\(call.confidence)% sure").fontWeight(.semibold).monospacedDigit()
                }
                Text("frees \(Fmt.bytes(state.markedBytes(card)))")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Button("Look closer") { state.pullFromEasy(card.id) }
                    .help("Take this group out and judge it yourself")
            }
            .frame(width: 130, alignment: .trailing)
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 16))
    }
}

// MARK: - Review

struct ReviewView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openSettings) private var openSettings
    /// 1 = "fit every photo on screen"; larger zooms the grid in.
    @AppStorage("tileZoom") private var tileZoom: Double = 1
    @State private var smartMonitor: Any? = nil

    private let pad: CGFloat = 24
    private let gap: CGFloat = 20
    private let captionHeight: CGFloat = 72

    var body: some View {
        if let card = state.currentCard {
            let single = card.assets.count == 1
            VStack(spacing: 0) {
                header(card, single: single)

                GeometryReader { geo in
                    if single, let a = card.assets.first {
                        // One photo: use all the room there is.
                        let box = CGSize(width: max(200, geo.size.width - pad * 2),
                                         height: max(200, geo.size.height - pad - 36))
                        AssetTile(asset: a, marked: card.marked.contains(a.localIdentifier), box: box, rating: nil,
                                  onOpen: { state.openViewer(a.localIdentifier) },
                                  onSet: { state.decide(delete: $0) })
                            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                    } else {
                        let plan = gridPlan(card, in: geo.size)
                        ScrollView {
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(plan.box.width), spacing: gap, alignment: .top),
                                                     count: plan.columns),
                                      spacing: gap) {
                                ForEach(card.assets, id: \.localIdentifier) { a in
                                    AssetTile(asset: a, marked: card.marked.contains(a.localIdentifier), box: plan.box,
                                              rating: state.rating(for: a.localIdentifier),
                                              onOpen: { state.openViewer(a.localIdentifier) },
                                              onSet: { state.setMark(a.localIdentifier, delete: $0) })
                                }
                            }
                            .padding(.horizontal, pad).padding(.bottom, pad)
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
                .id(card.id)
                .transition(.blurReplace)
            }
            .safeAreaInset(edge: .bottom) { actions(card, single: single) }
            .onAppear {
                guard smartMonitor == nil else { return }
                // Two-finger double-tap on a photo opens it, as in Photos.
                smartMonitor = NSEvent.addLocalMonitorForEvents(matching: .smartMagnify) { event in
                    guard !state.viewerShowing, state.phase == .reviewing, let c = state.currentCard else { return event }
                    var id = c.assets.first?.localIdentifier
                    if let h = state.hoveredID, c.assets.contains(where: { $0.localIdentifier == h }) { id = h }
                    state.openViewer(id)
                    return nil
                }
            }
            .onDisappear {
                if let smartMonitor { NSEvent.removeMonitor(smartMonitor) }
                smartMonitor = nil
            }
            .onAppear {
                ArrowRouter.handlers["review"] = { arrow in
                    switch arrow {
                    case .right:
                        state.next()               // accept the card as it stands
                        return true
                    case .left:
                        state.back()
                        return true
                    case .up, .down:
                        return false               // let the grid scroll
                    }
                }
            }
            .task(id: card.id) {
                state.rateIfNeeded(card)
                // Warm up this card for the viewer and the next card for the grid.
                ImageStore.shared.prefetch(card.assets.filter { $0.mediaType == .image }, pixels: 2048)
                if state.cards.indices.contains(state.index + 1) {
                    let upcoming = state.cards[state.index + 1].assets
                    ImageStore.shared.prefetch(upcoming.filter { $0.mediaType == .image }, pixels: 2048)
                    ImageStore.shared.prefetch(upcoming.filter { $0.mediaType == .video }, pixels: 900)
                }
            }
            .background {
                // Space opens the full-window viewer on the photo under the pointer.
                Button("Full screen") {
                    var id = card.assets.first?.localIdentifier
                    if let h = state.hoveredID, card.assets.contains(where: { $0.localIdentifier == h }) { id = h }
                    state.openViewer(id)
                }
                .keyboardShortcut(.space, modifiers: [])
                .opacity(0)
                .accessibilityHidden(true)

                // F does the same as Space: full screen on the photo under the pointer.
                Button("Full screen (F)") {
                    var id = card.assets.first?.localIdentifier
                    if let h = state.hoveredID, card.assets.contains(where: { $0.localIdentifier == h }) { id = h }
                    state.openViewer(id)
                }
                .keyboardShortcut("f", modifiers: [])
                .opacity(0)
                .accessibilityHidden(true)

                // → accepts the card as it stands (kept, or trashed if already set) and moves on.
                Button("Next card (→)") { state.next() }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .opacity(0)
                    .accessibilityHidden(true)

                // Delete works like T.
                Button("Trash (Delete)") {
                    if single { state.decide(delete: true) } else { markHovered(card, delete: true) }
                }
                .keyboardShortcut(.delete, modifiers: [])
                .opacity(0)
                .accessibilityHidden(true)

                // In a group, K and D act on the photo under the pointer.
                if !single {
                    Button("Keep hovered") { markHovered(card, delete: false) }
                        .keyboardShortcut("k", modifiers: [])
                        .opacity(0)
                        .accessibilityHidden(true)
                    Button("Trash hovered") { markHovered(card, delete: true) }
                        .keyboardShortcut("t", modifiers: [])
                        .opacity(0)
                        .accessibilityHidden(true)
                }
            }
        } else {
            Text("No cards")
        }
    }

    private func markHovered(_ card: ReviewCard, delete: Bool) {
        guard let id = state.hoveredID, card.assets.contains(where: { $0.localIdentifier == id }) else { return }
        state.setMark(id, delete: delete)
    }

    /// Picks the column count that makes the photos as large as possible while all of them
    /// still fit in view, then applies the zoom slider on top.
    private func gridPlan(_ card: ReviewCard, in size: CGSize) -> (columns: Int, box: CGSize) {
        let n = max(1, card.assets.count)
        var ratio: CGFloat = 1.5
        if let first = card.assets.first, first.pixelWidth > 0, first.pixelHeight > 0 {
            ratio = CGFloat(first.pixelWidth) / CGFloat(first.pixelHeight)
        }
        let availW = max(200, size.width - pad * 2)
        let availH = max(200, size.height - pad)
        var bestCols = 1
        var bestW: CGFloat = 0
        for c in 1...min(n, 6) {
            let rows = Int((Double(n) / Double(c)).rounded(.up))
            let byWidth = (availW - CGFloat(c - 1) * gap) / CGFloat(c)
            let rowHeight = (availH - CGFloat(rows - 1) * gap) / CGFloat(rows) - captionHeight
            let w = min(byWidth, max(80, rowHeight) * ratio)
            if w > bestW {
                bestW = w
                bestCols = c
            }
        }
        var w = bestW
        var cols = bestCols
        if abs(tileZoom - 1) > 0.02 {
            w = min(availW, max(140, bestW * CGFloat(tileZoom)))
            cols = max(1, min(n, Int((availW + gap) / (w + gap))))
        }
        return (cols, CGSize(width: w, height: w / ratio))
    }

    @ViewBuilder
    private func header(_ card: ReviewCard, single: Bool) -> some View {
        // Icons sit in one fixed column so every line of text starts at the same edge.
        let iconWidth: CGFloat = 28
        let iconGap: CGFloat = 8
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: iconGap) {
                        Image(systemName: card.kind.symbol).font(.title3.weight(.semibold))
                            .frame(width: iconWidth, alignment: .leading)
                        Text(card.kind.title).font(.title2.bold())
                        Text("\(state.index + 1) of \(state.cards.count)")
                            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Text(card.reason).font(.callout).foregroundStyle(.secondary)
                        .padding(.leading, iconWidth + iconGap)
                }
                Spacer(minLength: 16)
                if !state.pending.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "trash")
                        Text("\(state.pending.count) in trash · \(Fmt.bytes(state.pendingBytes))").monospacedDigit()
                            .contentTransition(.numericText())
                            .animation(.snappy, value: state.pending.count)
                    }
                    .font(.callout).foregroundStyle(.secondary)
                    .help("In the trash so far. Nothing is deleted until you empty it at wrap-up.")
                }
                if !single {
                    HStack(spacing: 8) {
                        Image(systemName: "photo").imageScale(.small)
                        Slider(value: $tileZoom, in: 0.5...3).frame(width: 120)
                        Image(systemName: "photo").imageScale(.large)
                    }
                    .foregroundStyle(.secondary)
                    .help("Photo size")
                    Button("Fit") { tileZoom = 1 }
                        .buttonStyle(.glass)
                        .hoverLift()
                        .controlSize(.large)
                        .disabled(abs(tileZoom - 1) < 0.02)
                        .help("Show every photo at once")
                }
                Button("Pause", systemImage: "pause.fill") { state.cancelBatch() }
                    .buttonStyle(.glass)
                    .hoverLift()
                    .controlSize(.large)
                    .help("Pause this batch. Your place, decisions and ratings are saved.")
            }

            if card.kind == .duplicates {
                if let call = state.call(for: card.id) {
                    HStack(alignment: .firstTextBaseline, spacing: iconGap) {
                        Image(systemName: call.close ? "eye.fill" : "checkmark.seal.fill")
                            .frame(width: iconWidth, alignment: .leading)
                        Text(call.close
                             ? "Close call: the top two are only \(call.gap) point\(call.gap == 1 ? "" : "s") apart. Worth opening full screen (F), where Z zooms to faces."
                             : "Clear pick, \(call.confidence)% sure. Press Return to accept.")
                            .fontWeight(.medium)
                    }
                    .font(.callout)
                    .foregroundStyle(call.close ? Color.orange : Color.green)
                }
                Group {
                    if let r = state.ratings[card.id] {
                        Text(r.values.contains(where: { $0.byClaude })
                             ? "Rated by Claude · score out of 100, then how sure the pick is"
                             : "Rated on this Mac · score out of 100, then how sure the pick is")
                    } else {
                        Text("Rating these shots…")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                .padding(.leading, iconWidth + iconGap)
            }
            if let note = state.note {
                Text(note).font(.caption).foregroundStyle(.red)
                    .padding(.leading, iconWidth + iconGap)
            }
            ProgressView(value: Double(state.index + 1), total: Double(state.cards.count))
                .controlSize(.small)
        }
        .padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 16)
    }

    @ViewBuilder
    private func actions(_ card: ReviewCard, single: Bool) -> some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button("Back", systemImage: "chevron.left") { state.back() }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(state.index == 0)
                    .buttonStyle(.glass)
                    .hoverLift()
                    .help("Previous card, to change its decision (← or ⌘Z)")

                Button("Full screen", systemImage: "arrow.up.left.and.arrow.down.right") {
                    state.openViewer(card.assets.first?.localIdentifier)
                }
                .buttonStyle(.glass)
                .hoverLift()
                .help("Open full screen (F, Space, or click a photo)")

                if card.kind == .duplicates {
                    Button {
                        if state.hasAPIKey { state.askClaude() } else { openSettings() }
                    } label: {
                        if state.claudeBusy {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Ask Claude", systemImage: "sparkles")
                        }
                    }
                    .buttonStyle(.glass)
                    .hoverLift()
                    .disabled(state.claudeBusy)
                    .help(state.hasAPIKey ? "Send these photos to Claude for a second opinion"
                                          : "Add your Claude API key in Settings first")
                }

                Spacer()

                Button("Later", systemImage: "clock.arrow.circlepath") { state.decideLater() }
                    .keyboardShortcut("l", modifiers: [])
                    .buttonStyle(.glass)
                    .hoverLift()
                    .help("Not sure yet: set this card aside under Decide later without keeping or trashing anything (L)")

                if single {
                    Button("Keep", systemImage: "checkmark") { state.decide(delete: false) }
                        .keyboardShortcut("k", modifiers: [])
                        .buttonStyle(.glass)
                        .hoverLift()
                        .help("Keep this and go to the next card (K)")
                    Button("Trash", systemImage: "trash") { state.decide(delete: true) }
                        .keyboardShortcut("t", modifiers: [])
                        .buttonStyle(.glassProminent)
                        .hoverLift()
                        .tint(Palette.delete)
                        .help("Put this in the trash and go to the next card (T or Delete). Nothing is deleted until wrap-up.")
                } else {
                    Text("Point at one: K keeps, T trashes").font(.callout).foregroundStyle(.tertiary)
                    Text(card.marked.isEmpty
                         ? "Keeping all \(card.assets.count)"
                         : "\(card.marked.count) of \(card.assets.count) to trash · frees \(Fmt.bytes(state.markedBytes(card)))")
                        .foregroundStyle(.secondary).monospacedDigit()
                    Button("Keep all") { state.setAll(marked: false) }
                        .keyboardShortcut("k", modifiers: .shift)
                        .buttonStyle(.glass)
                        .hoverLift()
                        .help("Keep every item on this card (Shift-K)")
                    Button("Trash all") { state.setAll(marked: true) }
                        .keyboardShortcut("t", modifiers: .shift)
                        .buttonStyle(.glass)
                        .hoverLift()
                        .help("Put every item on this card in the trash (Shift-T)")
                    Button("Next", systemImage: "chevron.right") { state.next() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.glassProminent)
                        .hoverLift()
                        .help("Accept these choices and go to the next card (Return or →)")
                }
            }
            .controlSize(.extraLarge)
        }
        .padding(.horizontal, 24).padding(.vertical, 14)
    }
}

/// Two explicit choices, with the current one filled in. Each side says what clicking it does,
/// so there is no guessing whether a label is the state or the action.
/// Visible hover feedback for buttons: they lighten under the pointer.
struct HoverLift: ViewModifier {
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        // A soft highlight laid over the button. Scaling or filtering a glass button makes its
        // glass layer separate from its content, which looks like a ghost outline.
        content
            .overlay {
                Capsule()
                    .fill(Color.white.opacity(hovering && enabled ? 0.12 : 0))
                    .allowsHitTesting(false)
            }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { hovering = $0 }
    }
}

extension View {
    func hoverLift() -> some View { modifier(HoverLift()) }
}

/// Keep/delete colours dark enough for white text (both pass 4.5:1).
enum Palette {
    static let keep = Color(red: 0.09, green: 0.50, blue: 0.22)
    static let delete = Color(red: 0.78, green: 0.14, blue: 0.16)
}

struct DecisionPicker: View {
    let marked: Bool
    let onSet: (Bool) -> Void

    var body: some View {
        HStack(spacing: 2) {
            segment("Keep", symbol: "checkmark", active: !marked, color: Palette.keep) { onSet(false) }
            segment("Trash", symbol: "trash", active: marked, color: Palette.delete) { onSet(true) }
        }
        .padding(3)
        // A plain dark backing: readable over bright photos, and far cheaper to draw than
        // a live glass layer on every photo in a grid.
        .background(Color.black.opacity(0.62), in: .capsule)
        .animation(.snappy(duration: 0.15), value: marked)
    }

    private func segment(_ title: String, symbol: String, active: Bool, color: Color,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.callout.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(height: 28)
                .foregroundStyle(Color.white.opacity(active ? 1 : 0.85))
                .background(active ? color : Color.clear, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .hoverLift()
        .help(title == "Keep" ? "Keep this one (K while pointing at it)"
                              : "Put this one in the trash (T while pointing at it)")
    }
}

/// One photo in the review area. Clicking the photo opens it full-window; Keep / Delete sit on its corner.
struct AssetTile: View {
    @Environment(AppState.self) private var state
    let asset: PHAsset
    let marked: Bool
    /// The space this photo may use; it is drawn as large as fits, at its own shape.
    let box: CGSize
    let rating: Rating?
    let onOpen: () -> Void
    /// Called with true for delete, false for keep.
    let onSet: (Bool) -> Void
    @State private var hovering = false
    @State private var previewing = false

    private let corner: CGFloat = 14
    private let inset: CGFloat = 10

    private var ratio: CGFloat {
        guard asset.pixelWidth > 0, asset.pixelHeight > 0 else { return 1.5 }
        return CGFloat(asset.pixelWidth) / CGFloat(asset.pixelHeight)
    }

    private var fitted: CGSize {
        let w = max(60, min(box.width, box.height * ratio))
        return CGSize(width: w, height: w / ratio)
    }

    private var meta: String {
        var parts: [String] = [Fmt.day(asset.creationDate)]
        if asset.mediaType == .video { parts.append(Fmt.duration(asset.duration)) }
        parts.append("\(asset.pixelWidth)×\(asset.pixelHeight)")
        if let info = state.info(asset) {
            if let f = info.format, !f.isEmpty, !f.hasPrefix("RAW") { parts.append(f) }
            if info.bytes > 0 { parts.append(Fmt.bytes(info.bytes)) }
        }
        return parts.joined(separator: " · ")
    }

    private var photo: some View {
        AssetImage(asset: asset, side: min(1400, max(600, max(fitted.width, fitted.height))))
            .frame(width: fitted.width, height: fitted.height)
            .clipShape(.rect(cornerRadius: corner))
            .overlay {
                RoundedRectangle(cornerRadius: corner)
                    .strokeBorder(marked ? Palette.delete : Color.primary.opacity(0.12), lineWidth: marked ? 3 : 1)
            }
            .overlay {
                // Rest the pointer on a video and it plays right here, silently.
                if previewing && asset.mediaType == .video {
                    InlineVideo(asset: asset)
                        .clipShape(.rect(cornerRadius: corner))
                        .allowsHitTesting(false)
                }
            }
            .task(id: hovering) {
                guard asset.mediaType == .video else { return }
                if hovering {
                    try? await Task.sleep(for: .milliseconds(350))
                    if !Task.isCancelled { previewing = true }
                } else {
                    previewing = false
                }
            }
            .contentShape(.rect(cornerRadius: corner))
            .onTapGesture { onOpen() }
            // Pinching out on a photo opens it, the same way pinching in closes the viewer.
            .simultaneousGesture(MagnifyGesture().onEnded { v in if v.magnification > 1.15 { onOpen() } })
            .overlay(alignment: .bottomLeading) {
                if asset.mediaType == .video || hovering {
                    Image(systemName: asset.mediaType == .video ? "play.fill" : "arrow.up.left.and.arrow.down.right")
                        .font(.caption.weight(.semibold))
                        .frame(width: 30, height: 30)
                        .foregroundStyle(Color.white)
                        .background(Color.black.opacity(0.62), in: .circle)
                        .padding(inset)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let rating {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(rating.score)").font(.headline.monospacedDigit())
                        Text("\(rating.keep ? "keep" : "trash") \(rating.confidence)%")
                            .font(.caption.weight(.medium)).monospacedDigit()
                            .foregroundStyle(Color.white.opacity(0.85))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(Color.black.opacity(0.62), in: .capsule)
                    .padding(inset)
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topLeading) {
                // What kind of item this is: RAW, Live Photo, burst, slo-mo…
                let tags = MediaTags.tags(asset, format: state.info(asset)?.format)
                if !tags.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(tags.prefix(3), id: \.self) { tag in
                            Text(tag)
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 7).frame(height: 20)
                                .foregroundStyle(Color.white)
                                .background(Color.black.opacity(0.62), in: .capsule)
                        }
                    }
                    .padding(inset)
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
                DecisionPicker(marked: marked, onSet: onSet)
                    .padding(inset)
            }
            .animation(.snappy(duration: 0.15), value: marked)
            .onHover { inside in
                hovering = inside
                if inside {
                    state.hoveredID = asset.localIdentifier
                } else if state.hoveredID == asset.localIdentifier {
                    state.hoveredID = nil
                }
            }
            .help(asset.mediaType == .video ? "Rest here to preview. Click to play full screen with sound." : "Click to view full screen")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            photo
            VStack(alignment: .leading, spacing: 3) {
                Text(meta).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let rating {
                    if !rating.notes.isEmpty {
                        Text(rating.notes.joined(separator: " · "))
                            .font(.caption).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    if let fix = rating.fix {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Image(systemName: "wrench.adjustable").font(.caption2)
                            Text(fix).font(.caption).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(.orange)
                    }
                }
            }
        }
        .frame(width: fitted.width, alignment: .leading)
        .frame(width: box.width, alignment: .top)
    }
}

struct AssetImage: View {
    let asset: PHAsset
    /// Longest side, in points, to load the image for.
    let side: CGFloat
    var backdrop: Bool = true
    /// Crop to fill the frame instead of fitting inside it.
    var fill: Bool = false
    /// Fetch the original once the viewer is zoomed in far enough to need it.
    var wantsFull: Bool = false
    @State private var image: NSImage? = nil
    @State private var degraded = false
    @State private var progress: Double? = nil
    @State private var fullRequested = false
    @State private var requestID: PHImageRequestID? = nil
    @State private var loadedID = ""

    /// Sizes up to this come from a ready-made preview; anything larger means downloading
    /// the original from iCloud, which for big camera files is 100 MB or more per photo.
    private static let previewCap: CGFloat = 2048

    var body: some View {
        ZStack {
            if backdrop { Rectangle().fill(.quaternary) }
            if let image {
                if fill {
                    Color.clear.overlay { Image(nsImage: image).resizable().scaledToFill() }.clipped()
                } else {
                    Image(nsImage: image).resizable().scaledToFit()
                }
            } else {
                ProgressView()
            }
        }
        .overlay(alignment: .bottom) {
            if side >= 1000, image != nil, progress != nil || degraded {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(progress.map { "Downloading original \(Int($0 * 100))%" } ?? "Sharpening…").font(.callout)
                }
                .padding(.horizontal, 12).frame(height: 32)
                .background(Color.black.opacity(0.55), in: .capsule)
                .foregroundStyle(Color.white)
                .padding(.bottom, 84)
            }
        }
        // Keyed to the photo, not the grid position: when a tile is handed a different photo
        // (switching to another trip, say) it must drop the old picture and load the new one.
        .task(id: asset.localIdentifier) {
            if loadedID != asset.localIdentifier {
                loadedID = asset.localIdentifier
                image = nil
                degraded = false
                progress = nil
                fullRequested = false
            }
            load()
            if wantsFull { loadFull() }
        }
        .onDisappear {
            // Scrolled away before the sharp version arrived: stop working on it.
            if let requestID, image == nil || degraded {
                PHImageManager.default().cancelImageRequest(requestID)
            }
            requestID = nil
        }
        .onChange(of: wantsFull) { _, on in if on { loadFull() } }
    }

    private func load() {
        guard image == nil || degraded else { return }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        // A video's poster frame only needs to be thumbnail-sharp; asking for more can pull the
        // whole video down from iCloud.
        let cap: CGFloat = asset.mediaType == .video ? 900 : AssetImage.previewCap
        let target = min(side * scale, cap)
        // Show whatever is already in memory at once; only fetch if it isn't sharp enough.
        if let hit = ImageStore.shared.best(asset.localIdentifier) {
            image = hit.image
            if hit.pixels >= target * 0.85 { return }
        }
        request(pixels: target, full: false)
    }

    private func loadFull() {
        guard !fullRequested else { return }
        if let image, max(image.size.width, image.size.height) >= 3600 { return }
        fullRequested = true
        progress = 0
        request(pixels: 5000, full: true)
    }

    private func request(pixels: CGFloat, full: Bool) {
        let id = asset.localIdentifier
        let opts = PHImageRequestOptions()
        opts.deliveryMode = full ? .highQualityFormat : .opportunistic
        opts.resizeMode = .fast
        opts.isNetworkAccessAllowed = true
        if full {
            opts.progressHandler = { p, _, _, _ in
                DispatchQueue.main.async { self.progress = p }
            }
        }
        let rid = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: pixels, height: pixels),
                                              contentMode: .aspectFit, options: opts) { img, info in
            let low = (info?[PHImageResultIsDegradedKey] as? NSNumber)?.boolValue ?? false
            DispatchQueue.main.async {
                guard self.asset.localIdentifier == id else { return }
                guard let img else {
                    if full { self.progress = nil }
                    return
                }
                let px = max(img.size.width, img.size.height)
                let current = self.image.map { max($0.size.width, $0.size.height) } ?? 0
                // Never swap a sharper picture for a blurrier one.
                if px >= current { self.image = img }
                if !low {
                    ImageStore.shared.store(id, img, pixels: px)
                    self.degraded = false
                    if full { self.progress = nil }
                } else if px >= current {
                    self.degraded = true
                }
            }
        }
        if !full { requestID = rid }
    }
}

// MARK: - Full-window viewer

/// Fills the whole window with the photo. Works through the current card without leaving:
/// arrows flip between its photos (zoom and pan are kept, so you can compare the same detail),
/// C puts two side by side, K / D decide, Return moves to the next card.
struct ViewerOverlay: View {
    @Environment(AppState.self) private var state

    @State private var focus = 0
    @State private var reference = 0
    @State private var split = false
    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    @State private var monitor: Any? = nil
    @State private var paneSize: CGSize = .zero
    @State private var swipe: CGFloat = 0
    @State private var swipeY: CGFloat = 0
    @State private var swiped = false
    @State private var video = VideoControl()
    @State private var pointer: CGPoint? = nil
    /// Set when going back a card, so the viewer lands on that card's last photo.
    @State private var enterAtEnd = false
    @State private var smartMonitor: Any? = nil

    var body: some View {
        ZStack {
            // Fades as you pinch the photo smaller than the window, on the way to closing.
            Color.black.opacity(zoom < 1 ? max(0.3, (zoom - 0.6) / 0.4) : 1)
            if let card = state.currentCard, !card.assets.isEmpty {
                let assets = card.assets
                HStack(spacing: 2) {
                    if split && assets.count > 1 {
                        pane(assets[min(reference, assets.count - 1)], tag: "Reference")
                    }
                    pane(assets[min(focus, assets.count - 1)], tag: assets.count > 1 ? "\(min(focus, assets.count - 1) + 1) of \(assets.count)" : nil)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let card = state.currentCard, !card.assets.isEmpty { controls(card) }
        }
        .ignoresSafeArea()
        .background {
            // Space plays or pauses a video; on a photo it closes the viewer.
            Button("Play or close") {
                if let card = state.currentCard, !card.assets.isEmpty,
                   card.assets[min(focus, card.assets.count - 1)].mediaType == .video {
                    video.toggle()
                } else {
                    state.closeViewer()
                }
            }
            .keyboardShortcut(.space, modifiers: [])
            .opacity(0)
            .accessibilityHidden(true)
            // F toggles full screen, so it also leaves it.
            Button("Exit full screen") { state.closeViewer() }
                .keyboardShortcut("f", modifiers: [])
                .opacity(0).accessibilityHidden(true)
            // Delete works like T.
            Button("Trash (Delete)") {
                if let card = state.currentCard, !card.assets.isEmpty { decide(delete: true, card: card) }
            }
            .keyboardShortcut(.delete, modifiers: [])
            .opacity(0).accessibilityHidden(true)
            Button("Back 5 seconds") { video.skip(-5) }
                .keyboardShortcut(.leftArrow, modifiers: .shift)
                .opacity(0).accessibilityHidden(true)
            Button("Forward 5 seconds") { video.skip(5) }
                .keyboardShortcut(.rightArrow, modifiers: .shift)
                .opacity(0).accessibilityHidden(true)
        }
        .onAppear {
            ArrowRouter.handlers["viewer"] = { arrow in
                let n = state.currentCard?.assets.count ?? 0
                guard n > 0 else { return false }
                switch arrow {
                case .left: step(-1, count: n)
                case .right: step(1, count: n)
                case .up, .down: return false
                }
                return true
            }
            let assets = state.currentCard?.assets ?? []
            focus = assets.firstIndex { $0.localIdentifier == state.viewerStart } ?? 0
            reference = 0
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                if event.hasPreciseScrollingDeltas {
                    // Trackpad: two fingers pan when zoomed in, and swipe between photos when not.
                    if event.phase.contains(.began) {
                        swipe = 0
                        swipeY = 0
                        swiped = false
                    }
                    if zoom > 1.01 {
                        offset = CGSize(width: offset.width + event.scrollingDeltaX,
                                        height: offset.height + event.scrollingDeltaY)
                        baseOffset = offset
                    } else if event.momentumPhase.isEmpty {
                        swipe += event.scrollingDeltaX
                        swipeY += event.scrollingDeltaY
                        if !swiped, abs(swipe) > 70, abs(swipe) > abs(swipeY) {
                            swiped = true
                            step(swipe < 0 ? 1 : -1, count: state.currentCard?.assets.count ?? 1)
                        } else if !swiped, abs(swipeY) > 90, abs(swipeY) > abs(swipe) * 1.5 {
                            // A two-finger swipe down (or up) puts the photo away, as on iPhone.
                            swiped = true
                            state.closeViewer()
                        }
                    }
                } else {
                    // Mouse wheel: zoom, and zooming out past "fit" closes the viewer.
                    let dy = event.scrollingDeltaY
                    if dy < 0 && zoom <= 1.001 {
                        state.closeViewer()
                    } else if dy != 0 {
                        setZoom(zoom * (1 + dy * 0.08))
                    }
                }
                return nil
            }
        }
        .onAppear {
            // Two-finger double-tap, as in Photos.
            smartMonitor = NSEvent.addLocalMonitorForEvents(matching: .smartMagnify) { _ in
                toggleZoom()
                return nil
            }
        }
        .onDisappear {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let smartMonitor { NSEvent.removeMonitor(smartMonitor) }
            smartMonitor = nil
        }
        .onChange(of: state.currentCard?.id) { _, _ in
            let n = state.currentCard?.assets.count ?? 1
            reference = 0
            if enterAtEnd {
                focus = max(0, n - 1)
                enterAtEnd = false
            } else {
                focus = (split && n > 1) ? 1 : 0
            }
            setZoom(1)
        }
        .onChange(of: split) { _, on in
            let n = state.currentCard?.assets.count ?? 1
            if on && n > 1 && focus == reference { focus = (reference + 1) % n }
        }
    }

    /// "RAW + JPEG · LIVE · " and the like, for the info line.
    private func kindLine(_ asset: PHAsset) -> String {
        let format = state.info(asset)?.format
        var parts = MediaTags.tags(asset, format: format)
        if let f = format, !f.isEmpty, !f.hasPrefix("RAW") { parts.insert(f, at: 0) }
        return parts.isEmpty ? "" : parts.joined(separator: " · ") + " · "
    }

    /// Double-click or a two-finger double-tap: zoom in on the spot under the pointer, or back out.
    private func toggleZoom() {
        withAnimation(.snappy) {
            if zoom > 1.01 {
                zoom = 1
                offset = .zero
            } else {
                let z: CGFloat = 2.5
                zoom = z
                if let p = pointer, paneSize.width > 0 {
                    offset = CGSize(width: (p.x - paneSize.width / 2) * (1 - z),
                                    height: (p.y - paneSize.height / 2) * (1 - z))
                } else {
                    offset = .zero
                }
            }
            baseZoom = zoom
            baseOffset = offset
        }
    }

    private func setZoom(_ z: CGFloat) {
        zoom = min(12, max(1, z))
        baseZoom = zoom
        if zoom == 1 {
            offset = .zero
            baseOffset = .zero
        }
    }

    /// Zooms to the main face. Zoom and pan carry over as you flip, so the same face stays in view.
    private func focusFace(_ asset: PHAsset) {
        guard let box = state.rating(for: asset.localIdentifier)?.face, box.count == 4,
              paneSize.width > 0, paneSize.height > 0, asset.pixelWidth > 0, asset.pixelHeight > 0 else { return }
        let ratio = CGFloat(asset.pixelWidth) / CGFloat(asset.pixelHeight)
        let fw = min(paneSize.width, paneSize.height * ratio)
        let fh = fw / ratio
        let cx = CGFloat(box[0] + box[2] / 2), cy = CGFloat(box[1] + box[3] / 2)
        let faceHeight = max(1, CGFloat(box[3]) * fh)
        let z = min(8, max(1.5, 0.5 * paneSize.height / faceHeight))
        withAnimation(.snappy) {
            zoom = z
            baseZoom = z
            offset = CGSize(width: -(cx - 0.5) * fw * z, height: (cy - 0.5) * fh * z)
            baseOffset = offset
        }
    }

    /// Arrows and swipes. Within a card they move between its photos; past the last photo they
    /// accept the card as it stands and go to the next one, and before the first they go back a card.
    private func step(_ by: Int, count n: Int) {
        if split && n > 1 {
            // Side by side cycles the right-hand photo against the pinned reference.
            var next = focus
            repeat {
                next = (next + by + n) % n
            } while n > 2 && next == reference
            if n == 2 && next == reference { return }
            focus = next
            return
        }
        let next = focus + by
        if next >= 0 && next < n {
            focus = next
            return
        }
        guard state.phase == .reviewing else {
            if n > 1 { focus = (next + n) % n }    // library browsing just wraps
            return
        }
        if next >= n {
            state.next()
        } else if state.index > 0 {
            enterAtEnd = true
            state.back()
        }
    }

    private func decide(delete: Bool, card: ReviewCard) {
        let n = card.assets.count
        if n == 1 {
            state.decide(delete: delete)   // moves to the next card; the viewer stays open
        } else {
            let f = min(focus, n - 1)
            state.setMark(card.assets[f].localIdentifier, delete: delete)
            if f + 1 < n { step(1, count: n) }
        }
    }

    @ViewBuilder
    private func pane(_ asset: PHAsset, tag: String?) -> some View {
        let id = asset.localIdentifier
        let marked = state.isMarked(id)
        Group {
            if asset.mediaType == .video {
                // In side by side only the right-hand video starts by itself, so two don't talk over each other.
                VideoPane(asset: asset, control: tag == "Reference" ? nil : video, autoplay: tag != "Reference")
            } else {
                ZoomPane(asset: asset, zoom: $zoom, baseZoom: $baseZoom, offset: $offset, baseOffset: $baseOffset,
                         paneSize: $paneSize, pointer: $pointer, marked: marked,
                         onToggleZoom: { toggleZoom() }, onDismiss: { state.closeViewer() })
            }
        }
        .id(id)
        .overlay {
            // Photos draw their own outline around the picture itself; videos fill the pane.
            if asset.mediaType == .video && marked {
                RoundedRectangle(cornerRadius: 22)
                    .strokeBorder(Palette.delete, lineWidth: 3)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    if let tag { Text(tag).fontWeight(.semibold) }
                    Text(kindLine(asset) + "\(asset.pixelWidth)×\(asset.pixelHeight) · \(Fmt.bytes(state.size(asset))) · \(Fmt.day(asset.creationDate))")
                        .foregroundStyle(.secondary)
                }
                if let r = state.rating(for: id) {
                    Text("Score \(r.score) · \(r.keep ? "keep" : "trash") \(r.confidence)%"
                         + (r.notes.isEmpty ? "" : " · " + r.notes.joined(separator: " · ")))
                    if let fix = r.fix { Text(fix).foregroundStyle(.orange) }
                }
            }
            .font(.callout).monospacedDigit()
            .padding(.horizontal, 12).padding(.vertical, 8)
            .glassEffect(.regular, in: .rect(cornerRadius: 12))
            .padding(.leading, 20).padding(.top, 56)
            .allowsHitTesting(false)
        }
        .overlay(alignment: .topTrailing) {
            DecisionPicker(marked: marked) { delete in
                if state.currentCard?.assets.count == 1 {
                    state.decide(delete: delete)
                } else {
                    state.setMark(id, delete: delete)
                }
            }
            .padding(.trailing, 20).padding(.top, 56)
        }
    }

    @ViewBuilder
    private func controls(_ card: ReviewCard) -> some View {
        let n = card.assets.count
        let current = card.assets[min(focus, n - 1)]
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 16) {
                // Left: leaving and moving around.
                HStack(spacing: 10) {
                    Button("Close", systemImage: "xmark") { state.closeViewer() }
                        .keyboardShortcut(.cancelAction)
                        .hoverLift()
                        .help("Esc or F (Space plays or pauses a video; Shift-← and Shift-→ skip 5 seconds)")
                    if n > 1 || state.phase == .reviewing {
                        Button("Previous", systemImage: "chevron.left") { step(-1, count: n) }
                            .keyboardShortcut(.leftArrow, modifiers: [])
                            .labelStyle(.iconOnly)
                            .hoverLift()
                            .help(state.phase == .reviewing
                                  ? "Previous photo; from the first one, back a card (←)"
                                  : "Previous (←)")
                        Button("Next", systemImage: "chevron.right") { step(1, count: n) }
                            .keyboardShortcut(.rightArrow, modifiers: [])
                            .labelStyle(.iconOnly)
                            .hoverLift()
                            .help(state.phase == .reviewing
                                  ? "Next photo; after the last one, accept this card as it stands and go to the next (→)"
                                  : "Next (→)")
                    }
                    if n > 1 {
                        Toggle(isOn: $split) {
                            Label("Side by side", systemImage: "rectangle.split.2x1")
                        }
                        .toggleStyle(.button)
                        .keyboardShortcut("c", modifiers: [])
                        .help("Compare against a reference photo (C)")
                        if split {
                            Button("Use as reference", systemImage: "pin") {
                                let old = reference
                                reference = min(focus, n - 1)
                                focus = old
                            }
                            .labelStyle(.iconOnly)
                            .help("Pin this photo on the left as the reference")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Centre: zoom.
                HStack(spacing: 10) {
                    Button("Zoom out", systemImage: "minus.magnifyingglass") {
                        if zoom <= 1.001 { state.closeViewer() } else { setZoom(zoom / 1.5) }
                    }
                    .keyboardShortcut("-", modifiers: .command)
                    .labelStyle(.iconOnly)
                    .help("Zoom out; at normal size this closes full screen (⌘−)")
                    Slider(value: Binding(get: { zoom }, set: { setZoom($0) }), in: 1...12).frame(width: 140)
                    Button("Zoom in", systemImage: "plus.magnifyingglass") { setZoom(zoom * 1.5) }
                        .keyboardShortcut("=", modifiers: .command)
                        .labelStyle(.iconOnly)
                        .help("Zoom in (⌘+)")
                    Button("Fit") { setZoom(1) }
                        .keyboardShortcut("0", modifiers: .command)
                        .help("Back to normal size (⌘0)")
                    if state.rating(for: current.localIdentifier)?.face != nil {
                        Button("Faces", systemImage: "face.smiling") { focusFace(current) }
                            .keyboardShortcut("z", modifiers: [])
                            .help("Zoom to the main face (Z). Flip with the arrows to compare expressions.")
                    }
                }
                .fixedSize()

                // Right: the decision.
                HStack(spacing: 10) {
                    if current.mediaType == .image {
                        Button("Edit in Photos", systemImage: "slider.horizontal.3") { state.openInPhotos(current) }
                            .labelStyle(.iconOnly)
                            .help("Show this photo in the Photos app to crop, Enhance or Clean Up")
                    }
                    // The buttons say what state this item is in, not just what they do.
                    let trashed = state.isMarked(current.localIdentifier)
                    Button(trashed ? "Keep" : "Keeping", systemImage: "checkmark") { decide(delete: false, card: card) }
                        .keyboardShortcut("k", modifiers: [])
                        .hoverLift()
                        .help(trashed ? "Take it out of the trash and keep it (K)" : "Keeping this one (K confirms and moves on)")
                    Button(trashed ? "In trash" : "Trash", systemImage: trashed ? "trash.fill" : "trash") {
                        decide(delete: true, card: card)
                    }
                        .keyboardShortcut("t", modifiers: [])
                        .buttonStyle(.glassProminent)
                        .hoverLift()
                        .tint(trashed ? Palette.delete : Palette.delete.opacity(0.55))
                        .help(trashed ? "Already in the trash. Nothing is deleted until wrap-up."
                                      : "Put this one in the trash (T or Delete). Nothing is deleted until wrap-up.")
                    if state.phase == .reviewing {
                        Button("Later", systemImage: "clock.arrow.circlepath") { state.decideLater() }
                            .keyboardShortcut("l", modifiers: [])
                            .hoverLift()
                            .help("Set this card aside under Decide later (L)")
                    }
                    if n > 1 && state.phase != .library {
                        Button("Next card", systemImage: "arrow.right") { state.next() }
                            .keyboardShortcut(.defaultAction)
                            .buttonStyle(.glassProminent)
                            .hoverLift()
                            .help("Accept these choices and go to the next card (Return)")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .buttonStyle(.glass)
            .controlSize(.extraLarge)
        }
        .padding(.horizontal, 24).padding(.bottom, 20)
    }
}

struct ZoomPane: View {
    let asset: PHAsset
    @Binding var zoom: CGFloat
    @Binding var baseZoom: CGFloat
    @Binding var offset: CGSize
    @Binding var baseOffset: CGSize
    @Binding var paneSize: CGSize
    @Binding var pointer: CGPoint?
    let marked: Bool
    let onToggleZoom: () -> Void
    /// Called when the photo is pinched well below "fit".
    let onDismiss: () -> Void

    /// The part of the pane the photo actually covers, at the current zoom and pan.
    private func visibleRect(in size: CGSize) -> CGRect {
        guard asset.pixelWidth > 0, asset.pixelHeight > 0, size.width > 0, size.height > 0 else {
            return CGRect(origin: .zero, size: size)
        }
        let ratio = CGFloat(asset.pixelWidth) / CGFloat(asset.pixelHeight)
        let w = min(size.width, size.height * ratio) * zoom
        let h = w / ratio
        let photo = CGRect(x: size.width / 2 + offset.width - w / 2, y: size.height / 2 + offset.height - h / 2,
                           width: w, height: h)
        return photo.intersection(CGRect(origin: .zero, size: size))
    }

    var body: some View {
        GeometryReader { geo in
            // Opens on the ready-made preview; the original is only fetched once you zoom past 2x.
            AssetImage(asset: asset, side: 1024, backdrop: false, wantsFull: zoom > 2)
                .onAppear { paneSize = geo.size }
                .onChange(of: geo.size) { _, s in paneSize = s }
                .scaleEffect(zoom)
                .offset(offset)
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .clipped()
                .gesture(
                    DragGesture()
                        .onChanged { v in
                            offset = CGSize(width: baseOffset.width + v.translation.width,
                                            height: baseOffset.height + v.translation.height)
                        }
                        .onEnded { _ in baseOffset = offset }
                )
                .simultaneousGesture(
                    MagnifyGesture()
                        .onChanged { v in
                            // Allow shrinking a little past "fit" so pinching in can close the viewer.
                            zoom = min(12, max(0.6, baseZoom * v.magnification))
                            if zoom < 1 { offset = .zero }
                        }
                        .onEnded { _ in
                            if zoom < 0.85 {
                                onDismiss()
                            } else if zoom < 1 {
                                withAnimation(.snappy) { zoom = 1 }
                            }
                            if zoom <= 1 { offset = .zero; baseOffset = .zero }
                            baseZoom = max(1, zoom)
                        }
                )
                .onContinuousHover { phase in
                    if case .active(let p) = phase { pointer = p }
                }
                .simultaneousGesture(
                    SpatialTapGesture(count: 2).onEnded { v in
                        pointer = v.location
                        onToggleZoom()
                    }
                )
                .overlay {
                    // The "marked" outline hugs the photo, wherever it sits and however far it's zoomed.
                    if marked {
                        let r = visibleRect(in: geo.size)
                        let fillsPane = r.width >= geo.size.width - 1 && r.height >= geo.size.height - 1
                        if r.width > 8 && r.height > 8 {
                            RoundedRectangle(cornerRadius: fillsPane ? 22 : 4)
                                .strokeBorder(Palette.delete, lineWidth: 3)
                                .frame(width: r.width, height: r.height)
                                .position(x: r.midX, y: r.midY)
                                .allowsHitTesting(false)
                        }
                    }
                }
        }
    }
}

struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    var controls: AVPlayerViewControlsStyle = .floating

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = player
        v.controlsStyle = controls
        v.videoGravity = .resizeAspect
        return v
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player { nsView.player = player }
    }
}

/// Lets the viewer's keyboard shortcuts reach whichever video is on screen.
final class VideoControl {
    weak var player: AVPlayer?

    func toggle() {
        guard let player else { return }
        if player.rate == 0 {
            if let item = player.currentItem, item.duration.isNumeric, player.currentTime() >= item.duration {
                player.seek(to: .zero)
            }
            player.play()
        } else {
            player.pause()
        }
    }

    func skip(_ seconds: Double) {
        guard let player else { return }
        let t = CMTimeAdd(player.currentTime(), CMTime(seconds: seconds, preferredTimescale: 600))
        player.seek(to: t)
    }
}

/// A real player: starts playing as soon as it's ready, with scrubber, volume and full controls.
struct VideoPane: View {
    let asset: PHAsset
    var control: VideoControl? = nil
    var autoplay: Bool = true
    @State private var player: AVPlayer? = nil
    @State private var failed = false
    @State private var progress: Double? = nil

    var body: some View {
        ZStack {
            Color.black
            if let player {
                PlayerView(player: player)
            } else if failed {
                Text("Couldn't load this video.").foregroundStyle(.white)
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(progress.map { "Downloading from iCloud \(Int($0 * 100))%" } ?? "Loading video…")
                        .font(.callout).foregroundStyle(.white.opacity(0.85))
                }
            }
        }
        .onAppear {
            let opts = PHVideoRequestOptions()
            opts.isNetworkAccessAllowed = true
            opts.deliveryMode = .automatic
            opts.progressHandler = { p, _, _, _ in
                DispatchQueue.main.async { self.progress = p }
            }
            PHImageManager.default().requestPlayerItem(forVideo: asset, options: opts) { item, _ in
                DispatchQueue.main.async {
                    if let item {
                        let p = AVPlayer(playerItem: item)
                        self.player = p
                        self.control?.player = p
                        if self.autoplay { p.play() }
                    } else {
                        self.failed = true
                    }
                }
            }
        }
        .onDisappear { player?.pause() }
    }
}

/// Silent preview that plays inside a grid tile while the pointer rests on it.
struct InlineVideo: View {
    let asset: PHAsset
    @State private var player: AVPlayer? = nil

    var body: some View {
        ZStack {
            if let player {
                PlayerView(player: player, controls: .none)
            }
        }
        .onAppear {
            let opts = PHVideoRequestOptions()
            opts.isNetworkAccessAllowed = true
            opts.deliveryMode = .fastFormat
            PHImageManager.default().requestPlayerItem(forVideo: asset, options: opts) { item, _ in
                DispatchQueue.main.async {
                    guard let item else { return }
                    let p = AVPlayer(playerItem: item)
                    p.isMuted = true
                    self.player = p
                    p.play()
                }
            }
        }
        .onDisappear { player?.pause() }
    }
}

// MARK: - Summary & done

struct SummaryView: View {
    @Environment(AppState.self) private var state
    @State private var preview: PendingItem? = nil

    private func section(_ title: String, _ items: [PHAsset]) -> some View {
        let bytes = items.reduce(Int64(0)) { $0 + state.size($1) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.headline)
                Text("\(items.count) · \(Fmt.bytes(bytes))").font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 12)], spacing: 12) {
                ForEach(items, id: \.localIdentifier) { a in
                    AssetImage(asset: a, side: 320, fill: true)
                        .aspectRatio(1, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: 10))
                        .contentShape(.rect(cornerRadius: 10))
                        .onTapGesture { preview = PendingItem(asset: a) }
                        .help("Click to look closer")
                        .overlay(alignment: .bottomLeading) {
                            HStack(spacing: 4) {
                                if a.mediaType == .video {
                                    Image(systemName: "play.fill")
                                    Text(Fmt.duration(a.duration))
                                    Text("·")
                                }
                                Text(Fmt.bytes(state.size(a)))
                            }
                            .font(.caption.weight(.medium)).monospacedDigit()
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 8).frame(height: 22)
                            .background(Color.black.opacity(0.6), in: .capsule)
                            .padding(6)
                            .allowsHitTesting(false)
                        }
                        .overlay(alignment: .topTrailing) {
                            Button {
                                withAnimation(.snappy) { state.keepInstead(a) }
                            } label: {
                                Image(systemName: "arrow.uturn.backward")
                                    .font(.caption.weight(.semibold))
                                    .frame(width: 24, height: 24)
                                    .foregroundStyle(Color.white)
                                    .background(Color.black.opacity(0.62), in: .circle)
                            }
                            .buttonStyle(.plain)
                            .padding(5)
                            .help("Take out of trash")
                        }
                }
            }
        }
    }

    var body: some View {
        let marked = state.pending
        let bytes = marked.reduce(Int64(0)) { $0 + state.size($1) }
        VStack(spacing: 18) {
            Text(marked.isEmpty ? "The trash is empty" : "Wrap-up: empty the trash").font(.largeTitle.bold())
            if marked.isEmpty {
                Text("Nothing is waiting to be deleted. Your keep choices are saved, so those won't come up again.")
                    .foregroundStyle(.secondary)
            } else {
                Text("\(marked.count) item\(marked.count == 1 ? "" : "s") · \(Fmt.bytes(bytes))")
                    .font(.title3).monospacedDigit()
                Text("Everything you've trashed so far, from every batch and category. This is the only step that deletes anything.")
                    .font(.callout).foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        let videos = marked.filter { $0.mediaType == .video }
                        let photos = marked.filter { $0.mediaType != .video }
                        if !videos.isEmpty { section("Videos", videos) }
                        if !photos.isEmpty { section("Photos", photos) }
                    }
                    .padding(.horizontal, 28)
                }
                .frame(maxHeight: .infinity)
                Text("Click any item to look closer or take it back out. macOS will ask you to confirm, and items then sit in Recently Deleted for 30 days.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if state.deleting {
                Label("Confirm in the macOS dialog to finish emptying the trash.", systemImage: "hand.raised")
                    .font(.callout).foregroundStyle(.secondary)
            } else if let note = state.note {
                Text(note).foregroundStyle(.red)
            }
            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    Button(state.cards.isEmpty || state.summaryFromHome ? (marked.isEmpty ? "Back" : "Not now") : "Back to review") {
                        state.back()
                    }
                        .buttonStyle(.glass)
                        .hoverLift()
                    if !marked.isEmpty || !(state.cards.isEmpty || state.summaryFromHome) {
                        Button(marked.isEmpty ? "Finish" : "Empty trash · delete \(marked.count) item\(marked.count == 1 ? "" : "s")") {
                            state.commit()
                        }
                        .buttonStyle(.glassProminent)
                        .hoverLift()
                        .tint(marked.isEmpty ? Color.accentColor : Color.red)
                        .keyboardShortcut(.defaultAction)
                        .disabled(state.deleting)
                    }
                }
                .controlSize(.large)
            }
        }
        .padding(32)
        .sheet(item: $preview) { item in
            PendingPreview(asset: item.asset).environment(state)
        }
    }
}

struct DoneView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 60)).foregroundStyle(.green)
                .symbolEffect(.bounce, value: state.data.totalDeleted)
            Text("Done for today").font(.largeTitle.bold())
            Text(state.lastDeleted > 0
                 ? "Removed \(state.lastDeleted) item\(state.lastDeleted == 1 ? "" : "s") · \(Fmt.bytes(state.lastFreed)) freed"
                 : "Nothing removed this time.")
                .font(.title3).foregroundStyle(.secondary)

            GlassEffectContainer(spacing: 14) {
                HStack(spacing: 14) {
                    StatTile(value: "\(state.data.streak)", label: "day streak")
                    StatTile(value: Fmt.bytes(state.data.totalFreedBytes), label: "freed in total")
                    StatTile(value: "\(state.data.totalDeleted)", label: "items removed")
                }
            }

            HStack(spacing: 12) {
                Button("Home") { state.phase = .home }.buttonStyle(.glass)
                Button("Do another batch") { state.startBatch() }.buttonStyle(.glassProminent)
            }
            .controlSize(.large)
            .padding(.top, 6)
        }
        .padding(32)
    }
}

struct StatTile: View {
    let value: String
    let label: String

    var body: some View {
        VStack(spacing: 2) {
            Text(value).font(.title2.bold().monospacedDigit())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: 150, height: 68)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
}

// MARK: - Settings

struct SettingsView: View {
    @Environment(AppState.self) private var state
    @State private var newName = ""
    @State private var picked: [PhotosPickerItem] = []
    @State private var apiKey = ""

    private var reminderTime: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: state.data.reminderHour,
                                      minute: state.data.reminderMinute, second: 0, of: Date()) ?? Date()
            },
            set: { d in
                let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                state.data.reminderHour = c.hour ?? 18
                state.data.reminderMinute = c.minute ?? 0
                state.settingsChanged()
            })
    }

    var body: some View {
        Form {
            Section("Daily reminder") {
                Toggle("Daily reminder notification", isOn: Binding(
                    get: { state.data.reminderEnabled },
                    set: { state.data.reminderEnabled = $0; state.settingsChanged() }))
                DatePicker("Time", selection: reminderTime, displayedComponents: .hourAndMinute)
                    .disabled(!state.data.reminderEnabled)
                Button("Send a test reminder") { Reminder.test() }
                    .help("Shows the reminder in 5 seconds, so you can check it opens the app")
            }
            Section("Batches") {
                // 1 to 50 cards. Steps of 1 up to 10, then 5, so small and large sizes are both quick to reach.
                LabeledContent("Cards per batch") {
                    HStack(spacing: 10) {
                        Text("\(state.data.batchSize)").monospacedDigit().frame(minWidth: 24, alignment: .trailing)
                        Stepper("Cards per batch", onIncrement: {
                            let n = state.data.batchSize
                            state.data.batchSize = min(50, n < 10 ? n + 1 : n + 5 - n % 5)
                            state.settingsChanged()
                        }, onDecrement: {
                            let n = state.data.batchSize
                            state.data.batchSize = max(1, n <= 10 ? n - 1 : (n % 5 == 0 ? n - 5 : n - n % 5))
                            state.settingsChanged()
                        })
                        .labelsHidden()
                        Button("Default") { state.data.batchSize = 10; state.settingsChanged() }
                            .disabled(state.data.batchSize == 10)
                            .help("Back to 10")
                    }
                }
                LabeledContent("Similar shots") {
                    HStack {
                        Text("strict").font(.caption).foregroundStyle(.secondary)
                        Slider(value: Binding(
                            get: { state.data.similarity },
                            set: { state.data.similarity = $0; state.data.save() }), in: 0.15...0.8)
                        Text("loose").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Familiar faces") {
                ForEach(state.people) { person in
                    HStack {
                        Label("\(person.name) · \(person.prints.count) sample\(person.prints.count == 1 ? "" : "s")",
                              systemImage: "person.crop.circle")
                        Spacer()
                        Button("Remove", role: .destructive) { state.removePerson(person) }
                    }
                }
                HStack {
                    TextField("Name", text: $newName).frame(width: 140)
                    PhotosPicker(selection: $picked, maxSelectionCount: 8, matching: .images, photoLibrary: .shared()) {
                        Label("Choose photos of them…", systemImage: "photo.on.rectangle")
                    }
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || state.teaching)
                    if state.teaching { ProgressView().controlSize(.small) }
                }
                LabeledContent("Face matching") {
                    HStack {
                        Text("strict").font(.caption).foregroundStyle(.secondary)
                        Slider(value: Binding(
                            get: { state.faceMatch },
                            set: { state.data.faceMatch = $0; state.data.save(); state.ratings = [:] }), in: 0.3...0.9)
                        Text("loose").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Pick 3–8 photos where that person is the biggest face. Shots with familiar faces score higher. Matching is approximate and stays on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Claude (optional)") {
                HStack {
                    SecureField("API key", text: $apiKey, prompt: Text(state.hasAPIKey ? "Saved in Keychain" : "sk-ant-…"))
                    Button("Save") { state.saveAPIKey(apiKey); apiKey = "" }
                        .disabled(apiKey.isEmpty)
                    if state.hasAPIKey {
                        Button("Remove", role: .destructive) { state.saveAPIKey("") }
                    }
                }
                Toggle("Ask automatically on close calls", isOn: Binding(
                    get: { state.data.autoClaude == true },
                    set: { state.data.autoClaude = $0; state.data.save() }))
                    .disabled(!state.hasAPIKey)
                TextField("Model", text: Binding(
                    get: { state.claudeModel },
                    set: { state.data.claudeModel = $0; state.data.save() }))
                Text("Used when you click Ask Claude on a group of similar shots, or automatically on close calls if switched on. Those photos are sent to Anthropic, downsized, and billed to your API key.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("General") {
                Toggle("Open at login", isOn: Binding(
                    get: { state.launchAtLogin },
                    set: { state.setLaunchAtLogin($0) }))
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: picked) { _, items in
            let ids = items.compactMap { $0.itemIdentifier }
            guard !ids.isEmpty else { return }
            state.addPerson(name: newName, assetIDs: ids)
            newName = ""
            picked = []
        }
    }
}
