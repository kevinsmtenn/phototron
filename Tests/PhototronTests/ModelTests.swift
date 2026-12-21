import Foundation
import Testing
@testable import Phototron

@Suite("Saved state and formatting")
struct ModelTests {
    @Test func oldStateFilesStillLoad() throws {
        // A state file from an early version, before most optional settings existed.
        let json = #"{"reviewed":["a","b"],"totalFreedBytes":1024,"totalDeleted":3,"streak":2,"#
            + #""reminderEnabled":true,"reminderHour":18,"reminderMinute":0,"batchSize":10,"similarity":0.4}"#
        let p = try JSONDecoder().decode(Persisted.self, from: Data(json.utf8))
        #expect(p.reviewed == ["a", "b"])
        #expect(p.totalDeleted == 3)
        #expect(p.pendingDelete == nil)
        #expect(p.weights == nil)
    }

    @Test func stateRoundTrips() throws {
        var p = Persisted()
        p.reviewed = ["x"]
        p.pendingDelete = ["y"]
        p.weights = Judge.defaultWeights
        let back = try JSONDecoder().decode(Persisted.self, from: JSONEncoder().encode(p))
        #expect(back.reviewed == ["x"])
        #expect(back.pendingDelete == ["y"])
        #expect(back.weights == Judge.defaultWeights)
    }

    @Test func rangeIsOffUnlessEnabled() {
        var p = Persisted()
        p.rangeStart = Date()
        p.rangeEnd = Date()
        #expect(p.activeRange == nil)
    }

    @Test func rangeCoversWholeDaysEvenWhenReversed() throws {
        let cal = Calendar.current
        let a = try #require(cal.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 15)))
        let b = try #require(cal.date(from: DateComponents(year: 2026, month: 3, day: 12, hour: 9)))
        var p = Persisted()
        p.rangeEnabled = true
        p.rangeStart = b
        p.rangeEnd = a
        let r = try #require(p.activeRange)
        #expect(r.start == cal.date(from: DateComponents(year: 2026, month: 3, day: 10)))
        #expect(r.end == cal.date(from: DateComponents(year: 2026, month: 3, day: 13)))
    }

    @Test(arguments: [(0.0, "0:00"), (4.4, "0:04"), (65, "1:05"), (3600, "1:00:00"), (3725, "1:02:05")])
    func durations(seconds: Double, text: String) {
        #expect(Fmt.duration(seconds) == text)
    }

    @Test func dayKeyIsSortable() throws {
        let d = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 5)))
        #expect(Fmt.dayKey(d) == "2026-01-05")
    }

    @Test func everyCardScopeMapsToItsKind() {
        for scope in Scope.allCases where scope != .mix && scope != .later {
            #expect(scope.kind != nil, "\(scope) has no card kind")
            #expect(scope.title == scope.kind?.title)
        }
        #expect(Scope.mix.kind == nil)
        #expect(Scope.later.title == "Decide later")
    }
}

@Suite("Sidebar date rows")
struct DateCollectionTests {
    let cal = Calendar.current

    @Test func year() throws {
        let c = try #require(Organizer.dateCollection("year-2019", count: 1))
        #expect(c.kind == .year)
        #expect(c.start == cal.date(from: DateComponents(year: 2019, month: 1, day: 1)))
        #expect(c.end == cal.date(from: DateComponents(year: 2020, month: 1, day: 1)))
        #expect(c.detail == "1 item")
    }

    @Test func month() throws {
        let c = try #require(Organizer.dateCollection("month-2019-12", count: 5))
        #expect(c.kind == .month)
        #expect(c.end == cal.date(from: DateComponents(year: 2020, month: 1, day: 1)))
        #expect(c.detail == "5 items")
    }

    @Test func day() throws {
        let c = try #require(Organizer.dateCollection("day-2024-2-29", count: 2))
        #expect(c.kind == .day)
        #expect(c.end == cal.date(from: DateComponents(year: 2024, month: 3, day: 1)))
    }

    @Test(arguments: ["", "year", "year-abc", "month-2019", "day-2019-3", "week-2019-1"])
    func malformedIDsGiveNothing(id: String) {
        #expect(Organizer.dateCollection(id, count: 1) == nil)
    }
}
