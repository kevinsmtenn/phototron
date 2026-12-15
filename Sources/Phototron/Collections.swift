import CoreLocation
import Foundation
import Photos

/// A slice of the library with a human name: a trip, a place you shoot a lot, or a year.
struct PhotoCollection: Identifiable {
    enum Kind: String { case trip, place, year, month, day }

    let id: String
    let kind: Kind
    var title: String
    var detail: String
    var start: Date? = nil
    var end: Date? = nil            // exclusive
    var ids: [String]? = nil
    var count: Int
    var lat: Double = 0
    var lon: Double = 0
    var month: String = ""

    func fetch() -> PHFetchResult<PHAsset> {
        let o = PHFetchOptions()
        o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        if let ids {
            return PHAsset.fetchAssets(withLocalIdentifiers: ids, options: o)
        }
        if let start, let end {
            o.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate < %@", start as NSDate, end as NSDate)
        }
        return PHAsset.fetchAssets(with: o)
    }
}

/// The library by date, for the sidebar: years that open into months that open into days.
struct DayNode: Identifiable {
    let id: String
    let title: String
    let count: Int
}

struct MonthNode: Identifiable {
    let id: String
    let title: String
    let count: Int
    let days: [DayNode]
}

struct YearNode: Identifiable {
    let id: String
    let title: String
    let count: Int
    let months: [MonthNode]
}

struct Organized {
    var calendar: [YearNode] = []
    var trips: [PhotoCollection] = []
    var places: [PhotoCollection] = []
    var years: [PhotoCollection] = []
    var homeLat: Double = 0
    var homeLon: Double = 0
}

/// Reads where and when your photos were taken and groups them the way you'd describe them:
/// trips away from home, places you shoot often, and years.
enum Organizer {
    private struct Point {
        let date: Date
        let lat: Double
        let lon: Double
        let id: String
    }

    private static func km(_ aLat: Double, _ aLon: Double, _ bLat: Double, _ bLon: Double) -> Double {
        let r = 6371.0
        let dLat = (bLat - aLat) * .pi / 180, dLon = (bLon - aLon) * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2)
            + cos(aLat * .pi / 180) * cos(bLat * .pi / 180) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }

    static func build() -> Organized {
        var out = Organized()
        let o = PHFetchOptions()
        o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let all = PHAsset.fetchAssets(with: o)
        let cal = Calendar.current

        var points: [Point] = []
        var yearCounts: [Int: Int] = [:]
        var dayCounts: [Int: Int] = [:]       // keyed year*10000 + month*100 + day
        all.enumerateObjects { a, _, _ in
            guard let d = a.creationDate else { return }
            let dc = cal.dateComponents([.year, .month, .day], from: d)
            guard let y = dc.year, let mo = dc.month, let dy = dc.day else { return }
            yearCounts[y, default: 0] += 1
            dayCounts[y * 10000 + mo * 100 + dy, default: 0] += 1
            if let c = a.location?.coordinate, c.latitude != 0 || c.longitude != 0 {
                points.append(Point(date: d, lat: c.latitude, lon: c.longitude, id: a.localIdentifier))
            }
        }

        // Years, newest first.
        for (y, n) in yearCounts.sorted(by: { $0.key > $1.key }) {
            guard let s = cal.date(from: DateComponents(year: y, month: 1, day: 1)),
                  let e = cal.date(from: DateComponents(year: y + 1, month: 1, day: 1)) else { continue }
            out.years.append(PhotoCollection(id: "year-\(y)", kind: .year, title: String(y),
                                             detail: "\(n.formatted()) items", start: s, end: e, count: n))
        }
        // Years ▸ months ▸ days, newest first, listing only dates that have something.
        var byYear: [Int: [Int: [(day: Int, n: Int)]]] = [:]
        for (key, n) in dayCounts {
            byYear[key / 10000, default: [:]][(key / 100) % 100, default: []].append((key % 100, n))
        }
        for y in byYear.keys.sorted(by: >) {
            var months: [MonthNode] = []
            for mo in (byYear[y] ?? [:]).keys.sorted(by: >) {
                let days = (byYear[y]?[mo] ?? []).sorted { $0.day > $1.day }
                let nodes: [DayNode] = days.map { d in
                    let date = cal.date(from: DateComponents(year: y, month: mo, day: d.day)) ?? Date()
                    return DayNode(id: "day-\(y)-\(mo)-\(d.day)",
                                   title: date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()),
                                   count: d.n)
                }
                months.append(MonthNode(id: "month-\(y)-\(mo)", title: cal.monthSymbols[max(0, min(11, mo - 1))],
                                        count: days.reduce(0) { $0 + $1.n }, days: nodes))
            }
            out.calendar.append(YearNode(id: "year-\(y)", title: String(y),
                                         count: months.reduce(0) { $0 + $1.count }, months: months))
        }
        guard !points.isEmpty else { return out }

        // Home: the half-degree cell with the most photos.
        var cells: [String: (n: Int, lat: Double, lon: Double)] = [:]
        for p in points {
            let key = "\(Int((p.lat * 2).rounded(.down))),\(Int((p.lon * 2).rounded(.down)))"
            let c = cells[key] ?? (0, 0, 0)
            cells[key] = (c.n + 1, c.lat + p.lat, c.lon + p.lon)
        }
        if let home = cells.values.max(by: { $0.n < $1.n }) {
            out.homeLat = home.lat / Double(home.n)
            out.homeLon = home.lon / Double(home.n)
        }

        // Trips: unbroken stretches of photos taken well away from home.
        var run: [Point] = []
        func close() {
            defer { run = [] }
            guard run.count >= 12, let first = run.first, let last = run.last else { return }
            var local: [String: (n: Int, lat: Double, lon: Double)] = [:]
            for p in run {
                let key = "\(Int((p.lat * 2).rounded(.down))),\(Int((p.lon * 2).rounded(.down)))"
                let c = local[key] ?? (0, 0, 0)
                local[key] = (c.n + 1, c.lat + p.lat, c.lon + p.lon)
            }
            guard let main = local.values.max(by: { $0.n < $1.n }) else { return }
            let start = cal.startOfDay(for: first.date)
            let end = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: last.date)) ?? last.date
            let count = PHAsset.fetchAssets(with: {
                let f = PHFetchOptions()
                f.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate < %@", start as NSDate, end as NSDate)
                return f
            }()).count
            let sameDay = cal.isDate(first.date, inSameDayAs: last.date)
            let span = sameDay ? Fmt.day(first.date) : "\(Fmt.day(first.date)) – \(Fmt.day(last.date))"
            let month = first.date.formatted(.dateTime.month(.abbreviated).year())
            out.trips.append(PhotoCollection(
                id: "trip-\(Int(start.timeIntervalSince1970))", kind: .trip,
                title: "Trip · \(month)", detail: "\(span) · \(count.formatted()) items",
                start: start, end: end, count: count,
                lat: main.lat / Double(main.n), lon: main.lon / Double(main.n), month: month))
        }
        for p in points {
            let away = km(p.lat, p.lon, out.homeLat, out.homeLon) > 120
            if away {
                if let last = run.last, p.date.timeIntervalSince(last.date) > 3 * 86400 { close() }
                run.append(p)
            } else {
                close()
            }
        }
        close()
        out.trips.reverse()   // newest first

        // Places: the spots you've shot the most, in cells of about five kilometres.
        var spots: [String: (ids: [String], lat: Double, lon: Double)] = [:]
        for p in points {
            let key = "\(Int((p.lat * 20).rounded(.down))),\(Int((p.lon * 20).rounded(.down)))"
            var s = spots[key] ?? ([], 0, 0)
            s.ids.append(p.id)
            s.lat += p.lat
            s.lon += p.lon
            spots[key] = s
        }
        let top = spots.filter { $0.value.ids.count >= 40 }.sorted { $0.value.ids.count > $1.value.ids.count }.prefix(12)
        for (key, s) in top {
            let n = s.ids.count
            out.places.append(PhotoCollection(
                id: "place-\(key)", kind: .place, title: "Place", detail: "\(n.formatted()) items",
                ids: s.ids, count: n, lat: s.lat / Double(n), lon: s.lon / Double(n)))
        }
        return out
    }

    /// Builds the collection for a sidebar date row from its id: "year-2019", "month-2019-3", "day-2019-3-12".
    static func dateCollection(_ id: String, count: Int) -> PhotoCollection? {
        let parts = id.split(separator: "-").map(String.init)
        guard parts.count >= 2, let y = Int(parts[1]) else { return nil }
        let cal = Calendar.current
        let detail = "\(count.formatted()) item\(count == 1 ? "" : "s")"
        switch parts[0] {
        case "year":
            guard let s = cal.date(from: DateComponents(year: y, month: 1, day: 1)),
                  let e = cal.date(byAdding: .year, value: 1, to: s) else { return nil }
            return PhotoCollection(id: id, kind: .year, title: String(y), detail: detail, start: s, end: e, count: count)
        case "month":
            guard parts.count >= 3, let mo = Int(parts[2]),
                  let s = cal.date(from: DateComponents(year: y, month: mo, day: 1)),
                  let e = cal.date(byAdding: .month, value: 1, to: s) else { return nil }
            return PhotoCollection(id: id, kind: .month, title: s.formatted(.dateTime.month(.wide).year()),
                                   detail: detail, start: s, end: e, count: count)
        case "day":
            guard parts.count >= 4, let mo = Int(parts[2]), let d = Int(parts[3]),
                  let s = cal.date(from: DateComponents(year: y, month: mo, day: d)),
                  let e = cal.date(byAdding: .day, value: 1, to: s) else { return nil }
            return PhotoCollection(id: id, kind: .day, title: s.formatted(date: .complete, time: .omitted),
                                   detail: detail, start: s, end: e, count: count)
        default:
            return nil
        }
    }

    /// Country code of a coordinate, used to tell trips abroad from trips at home.
    static func country(lat: Double, lon: Double) async -> String? {
        let marks = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: lat, longitude: lon))
        return marks?.first?.isoCountryCode
    }

    /// A name a person would use: "Mexico City, Mexico" for a trip abroad, "Indio, CA" for one at home,
    /// "Venice" for a neighbourhood.
    static func name(lat: Double, lon: Double, trip: Bool, homeCountry: String?) async -> String? {
        guard let m = (try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: lat, longitude: lon)))?.first
        else { return nil }
        if trip {
            let city = m.locality ?? m.subAdministrativeArea ?? m.administrativeArea ?? m.name
            let abroad = m.isoCountryCode != nil && m.isoCountryCode != homeCountry
            let region = abroad ? m.country : m.administrativeArea
            return [city, region].compactMap { $0 }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                .joined(separator: ", ")
        }
        return m.subLocality ?? m.locality ?? m.name
    }
}
