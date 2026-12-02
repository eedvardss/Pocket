import Cocoa
import Combine
import PocketCore
import SwiftUI

@MainActor
final class TimeZoneModel: ObservableObject {
    @Published var text = "" { didSet { if text != oldValue { selection = 0 } } }
    @Published var selection = 0
    @Published var now = Date()
    @Published private(set) var cities: [ZoneCity]
    @Published private(set) var copied: String?
    private let defaults: UserDefaults
    static let key = "timeZoneCities"

    /// Here first, then a few places most people deal with.
    static var starters: [ZoneCity] {
        let others = [ZoneCity(name: "London", zone: "Europe/London"), ZoneCity(name: "New York", zone: "America/New_York"),
                      ZoneCity(name: "Tokyo", zone: "Asia/Tokyo")]
        // Someone in London doesn't need London twice.
        return [here] + others.filter { $0.zone != here.zone }
    }

    static var here: ZoneCity {
        let zone = TimeZone.current.identifier
        let name = zone.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? zone
        return ZoneCity(name: name, zone: zone)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key), let saved = try? JSONDecoder().decode([ZoneCity].self, from: data), !saved.isEmpty {
            cities = saved
        } else {
            cities = Self.starters
        }
    }

    var defaultsForTests: UserDefaults { defaults }

    private func save() {
        if let data = try? JSONEncoder().encode(cities) { defaults.set(data, forKey: Self.key) }
    }

    var query: ZoneLookup.Query { ZoneLookup.parse(text) }

    /// The moment shown: what was typed, or now.
    var moment: Date { ZoneLookup.moment(query, now: now) }

    /// Typing a place without a time: places to add.
    var searching: Bool {
        let query = query
        return query.hour == nil && query.dayOffset == 0 && !query.rest.isEmpty && !text.lowercased().contains("now")
    }

    static func time(_ date: Date, in zone: TimeZone) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone))
    }

    static func day(_ date: Date, in zone: TimeZone) -> String {
        date.formatted(Date.FormatStyle(timeZone: zone).weekday(.abbreviated).day().month(.abbreviated))
    }

    /// What the rows are about: "Now", or "At 15:00 in Tokyo".
    var heading: String {
        let query = query
        guard query.hour != nil || query.dayOffset != 0 else { return "Now" }
        let zone = query.city?.timeZone ?? .current
        let place = query.city.map { " in \($0.name)" } ?? ""
        return "At \(Self.time(moment, in: zone)), \(Self.day(moment, in: zone))\(place)"
    }

    var items: [SpotlightItem] {
        // A time with a place Pocket doesn't know: say so, rather than quietly using local time.
        let query = query
        if (query.hour != nil || query.dayOffset != 0), !query.rest.isEmpty, query.city == nil {
            let time = text.replacingOccurrences(of: query.rest, with: "", options: [.caseInsensitive, .backwards])
                .trimmingCharacters(in: .whitespaces)
            var rows = [SpotlightItem(id: "unknown", symbol: "questionmark.circle", title: "No place called “\(query.rest)”",
                                      detail: "pick one below, or try a city")]
            for city in ZoneLookup.search(query.rest, limit: 5) {
                rows.append(SpotlightItem(id: "suggest-" + city.name + city.zone, symbol: "mappin", title: city.name,
                                          detail: "\(time) in \(city.name)", section: rows.count == 1 ? "Did you mean" : nil,
                                          action: { [weak self] in self?.text = "\(time) \(city.name)" }))
            }
            return rows
        }
        if searching {
            let found = ZoneLookup.search(query.rest)
            guard !found.isEmpty else {
                return [SpotlightItem(id: "none", symbol: "questionmark.circle", title: "No place called “\(query.rest)”",
                                      detail: "try a city, or a time like 3pm tokyo")]
            }
            return found.enumerated().map { index, city in
                let saved = cities.contains { $0.zone == city.zone && $0.name == city.name }
                return SpotlightItem(id: "add-" + city.name + city.zone, symbol: saved ? "checkmark.circle" : "plus.circle",
                                     title: saved ? city.name : "Add \(city.name)",
                                     detail: "\(Self.time(now, in: city.timeZone)) · \(ZoneLookup.offset(of: city.timeZone, at: now))",
                                     section: index == 0 ? "Places" : nil,
                                     action: saved ? nil : { [weak self] in self?.add(city) })
            }
        }
        let moment = moment
        return cities.enumerated().map { index, city in
            let zone = city.timeZone
            let time = Self.time(moment, in: zone)
            let isHere = city.zone == TimeZone.current.identifier
            let detail = "\(Self.day(moment, in: zone)) · \(isHere ? "here" : ZoneLookup.offset(of: zone, at: moment))"
            return SpotlightItem(
                id: city.name + city.zone, symbol: isHere ? "location" : "globe",
                label: AnyView(ZoneRow(city: city.name, detail: copied == city.zone ? "Copied" : detail, time: time)),
                title: city.name, detail: detail, section: index == 0 ? heading : nil,
                menu: { [weak self] in AnyView(Group {
                    Button("Copy “\(time) \(city.name)”") { self?.copy(city) }
                    Button("Move Up") { self?.move(city, by: -1) }.disabled(index == 0)
                    Button("Move Down") { self?.move(city, by: 1) }.disabled(index == (self?.cities.count ?? 1) - 1)
                    Divider()
                    Button("Remove") { self?.remove(city) }
                }) },
                action: { [weak self] in self?.copy(city) })
        }
    }

    func add(_ city: ZoneCity) {
        if !cities.contains(city) { cities.append(city) }
        save()
        text = ""
        selection = cities.count - 1
    }

    func remove(_ city: ZoneCity) {
        cities.removeAll { $0 == city }
        if cities.isEmpty { cities = [Self.here] }
        save()
    }

    func move(_ city: ZoneCity, by step: Int) {
        guard let index = cities.firstIndex(of: city), cities.indices.contains(index + step) else { return }
        cities.swapAt(index, index + step)
        save()
    }

    /// "15:30 Tokyo, Wed 3 Dec" on the clipboard.
    func copy(_ city: ZoneCity) {
        let zone = city.timeZone
        let line = "\(Self.time(moment, in: zone)) \(city.name), \(Self.day(moment, in: zone))"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(line, forType: .string)
        copied = city.zone
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            if self?.copied == city.zone { self?.copied = nil }
        }
    }

    func handle(_ key: SpotlightKey) -> Bool {
        var selected = selection
        let used = items.handle(key, selection: &selected)
        selection = selected
        return used
    }
}

/// A city, its day and offset, and the time large on the right.
struct ZoneRow: View {
    var city: String
    var detail: String
    var time: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(city).font(.system(size: Spot.rowFont)).lineLimit(1)
            Text(detail).font(.system(size: Spot.detailFont)).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            Text(time).font(.system(size: 20, weight: .medium)).monospacedDigit()
        }
    }
}

/// Time Zones as Spotlight: type a time or a place; the rows are your cities at that moment.
struct TimeZoneView: View {
    @ObservedObject var model: TimeZoneModel
    @FocusState private var focused: Bool
    private let tick = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: Spot.gap) {
            SpotlightBar(symbol: "globe") {
                SpotlightField(placeholder: "A time or a place: 3pm tokyo", text: $model.text, focused: $focused)
            }
            SpotlightList {
                SpotlightScrollingItems(items: model.items, selection: $model.selection, visibleRows: 7)
            }
            .spotlightTransition(.panel)
        }
        .spotlightMotion(model.items.map(\.id))
        .spotlightMotion(model.selection)
        .onReceive(tick) { model.now = $0 }
        .onAppear {
            model.now = Date()
            focused = true
        }
    }
}

final class TimeZonePanel: SpotlightPanel {
    let model = TimeZoneModel()

    init() {
        super.init(TimeZoneView(model: model))
        onKey = { [weak self] key in self?.model.handle(key) ?? false }
    }

    override func present() {
        model.now = Date()
        super.present()
    }
}
