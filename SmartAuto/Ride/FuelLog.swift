import CoreLocation
import Foundation
import MapKit

/// One fill-up, as the pump and the dash show it.
struct FuelFill: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var liters: Double
    /// Baht paid.
    var total: Double
    /// The dash's odometer, km. Needed (on full fills) for km per litre.
    var odometer: Double?
    /// Filled to the top: the start or end of a km-per-litre measurement.
    var full = true
    var fuel: String
    var station = ""
    /// The pump's brand, picked or read off the station name. Older fills have none.
    var brand: FuelBrand?

    /// The brand picked, else the one in the station name.
    var shownBrand: FuelBrand? { brand ?? FuelBrand.detect(station) }

    var pricePerLiter: Double { liters > 0 ? total / liters : 0 }

    static let fuels = ["95", "91", "E20", "เบนซิน"]
    var fuelName: String { Self.displayName(for: fuel) }

    static func displayName(for fuel: String) -> String {
        Bundle.main.localizedString(forKey: fuel, value: fuel, table: nil)
    }
}

/// Km per litre, the way riders measure it: from one full tank to the next, odometer difference
/// over the litres put in since (the first full fill only sets the start). Without both odometer
/// readings, the distance of the trips recorded in between stands in for it.
struct FuelStats: Equatable {
    /// One closed measurement, for the chart.
    struct Point: Equatable, Identifiable {
        let id: UUID
        let date: Date
        let kmPerLiter: Double
        /// Kilometres and litres of this tank.
        let distance: Double
        let liters: Double
        /// Distance from recorded trips rather than the odometer.
        let fromTrips: Bool
    }

    /// Per full fill that closes a measurement.
    var kmPerLiter: [UUID: Double] = [:]
    var overallKmPerLiter: Double?
    var bahtPerKm: Double?
    /// Oldest first.
    var series: [Point] = []

    init(_ fills: [FuelFill], trips: [TripSummary] = []) {
        var startOdometer: Double?
        var startDate: Date?
        var liters = 0.0
        var baht = 0.0
        var totalDistance = 0.0, totalLiters = 0.0, totalBaht = 0.0
        for fill in fills.sorted(by: { $0.date < $1.date }) {
            liters += fill.liters
            baht += fill.total
            guard fill.full else { continue }
            var distance: Double?
            var fromTrips = false
            if let start = startOdometer, let end = fill.odometer, end > start {
                distance = end - start
            } else if let startDate {
                let kilometres = trips.filter { $0.start > startDate && $0.start <= fill.date }
                    .reduce(0) { $0 + $1.distance } / 1000
                if kilometres >= 1 { distance = kilometres; fromTrips = true }
            }
            if let distance, liters > 0 {
                kmPerLiter[fill.id] = distance / liters
                series.append(Point(id: fill.id, date: fill.date, kmPerLiter: distance / liters,
                                    distance: distance, liters: liters, fromTrips: fromTrips))
                totalDistance += distance
                totalLiters += liters
                totalBaht += baht
            }
            startOdometer = fill.odometer
            startDate = fill.date
            liters = 0
            baht = 0
        }
        if totalLiters > 0 { overallKmPerLiter = totalDistance / totalLiters }
        if totalDistance > 0 { bahtPerKm = totalBaht / totalDistance }
    }
}

/// Baht and litres in one calendar month.
struct FuelMonth: Equatable, Identifiable {
    let month: Date
    var baht: Double
    var liters: Double
    var id: Date { month }

    /// The last `count` months up to `now`'s, oldest first, empty months included.
    static func recent(_ fills: [FuelFill], count: Int = 6, now: Date = Date(), calendar: Calendar = .current) -> [FuelMonth] {
        guard let current = calendar.dateInterval(of: .month, for: now)?.start else { return [] }
        return (0..<count).reversed().compactMap { back -> FuelMonth? in
            guard let month = calendar.date(byAdding: .month, value: -back, to: current) else { return nil }
            let inMonth = fills.filter { calendar.isDate($0.date, equalTo: month, toGranularity: .month) }
            return FuelMonth(month: month, baht: inMonth.reduce(0) { $0 + $1.total }, liters: inMonth.reduce(0) { $0 + $1.liters })
        }
    }
}

/// Fill-ups on disk, newest first. Used from the main thread only (SwiftUI).
final class FuelLog: ObservableObject {
    static let shared = FuelLog()

    @Published private(set) var fills: [FuelFill] = []

    private var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("fuel-log.json")
    }

    private init() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([FuelFill].self, from: data) {
            fills = saved.sorted { $0.date > $1.date }
        }
    }

    var stats: FuelStats { FuelStats(fills) }

    /// Km per litre also from recorded trips where a fill has no odometer reading.
    func statsIncludingTrips(_ trips: [TripSummary]) -> FuelStats { FuelStats(fills, trips: trips) }

    /// The latest odometer entered, to start the next one from.
    var lastOdometer: Double? { fills.first { $0.odometer != nil }?.odometer }
    var lastFuel: String { fills.first?.fuel ?? FuelFill.fuels[0] }

    /// Baht and litres this calendar month.
    func month(containing date: Date = Date()) -> (baht: Double, liters: Double) {
        let calendar = Calendar.current
        let inMonth = fills.filter { calendar.isDate($0.date, equalTo: date, toGranularity: .month) }
        return (inMonth.reduce(0) { $0 + $1.total }, inMonth.reduce(0) { $0 + $1.liters })
    }

    func save(_ fill: FuelFill) {
        fills.removeAll { $0.id == fill.id }
        fills.append(fill)
        fills.sort { $0.date > $1.date }
        persist()
        EventLog.record("FUEL", String(format: "Fill saved: %.2f L, %.0f baht, full %@.", fill.liters, fill.total,
                                       fill.full ? "yes" : "no"))
    }

    func delete(_ ids: Set<UUID>) {
        fills.removeAll { ids.contains($0.id) }
        persist()
    }

    func deleteAll() throws {
        try AppDataFiles.removeIfPresent(file)
        fills = []
    }

    private func persist() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(fills) { try? data.write(to: file, options: .atomic) }
    }

    /// The fuel station we are at, if any: the nearest within 300 m of `location`.
    static func station(near location: CLLocation) async -> String? {
        let request = MKLocalPointsOfInterestRequest(center: location.coordinate, radius: 300)
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.gasStation])
        guard let items = try? await MKLocalSearch(request: request).start().mapItems else { return nil }
        return items.min {
            location.distance(from: CLLocation(latitude: $0.placemark.coordinate.latitude, longitude: $0.placemark.coordinate.longitude))
                < location.distance(from: CLLocation(latitude: $1.placemark.coordinate.latitude, longitude: $1.placemark.coordinate.longitude))
        }?.name
    }
}
