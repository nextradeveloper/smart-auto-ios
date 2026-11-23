import CoreLocation
import Foundation
import MapKit

/// A place to navigate to, small enough to keep in the recent list.
struct DashDestination: Codable, Hashable, Identifiable {
    let name: String
    let subtitle: String
    let latitude: Double
    let longitude: Double

    var id: String { String(format: "%.5f,%.5f", latitude, longitude) }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

    init(name: String, subtitle: String, coordinate: CLLocationCoordinate2D) {
        self.name = name
        self.subtitle = subtitle
        latitude = coordinate.latitude
        longitude = coordinate.longitude
    }

    init(_ item: MKMapItem) {
        let placemark = item.placemark
        let parts = [placemark.thoroughfare, placemark.subLocality, placemark.locality, placemark.administrativeArea]
        let subtitle = parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        self.init(name: item.name ?? placemark.title ?? "ปลายทาง", subtitle: subtitle, coordinate: placemark.coordinate)
    }

    var mapItem: MKMapItem {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        item.name = name
        return item
    }
}

/// One way to ride the trip: a route per leg (to each stop, then the destination).
struct DashTrip: Identifiable {
    let id = UUID()
    let legs: [MKRoute]

    var distance: Double { legs.reduce(0) { $0 + $1.distance } }
    var expectedTravelTime: TimeInterval { legs.reduce(0) { $0 + $1.expectedTravelTime } }
    var hasTolls: Bool { legs.contains { $0.hasTolls } }
    var hasHighways: Bool { legs.contains { $0.hasHighways } }
    var turns: Int { legs.reduce(0) { $0 + $1.steps.count } }
    /// Apple's name for the way it goes ("ทล.1"); for one leg only.
    var name: String { legs.count == 1 ? legs[0].name : "" }

    /// What sets this one apart from the others, from Apple's own route data, as Apple Maps labels
    /// its choices: fastest, or how much slower, and no highways, no expressway, fewer turns, shorter.
    static func labels(for trip: DashTrip, among trips: [DashTrip]) -> [String] {
        guard let fastest = trips.min(by: { $0.expectedTravelTime < $1.expectedTravelTime }) else { return [] }
        var labels: [String] = []
        if trip.id == fastest.id {
            labels.append("เร็วที่สุด")
        } else {
            let minutes = Int(((trip.expectedTravelTime - fastest.expectedTravelTime) / 60).rounded())
            if minutes > 0 { labels.append("+\(minutes) นาที") }
        }
        guard trips.count > 1 else { return labels }
        if !trip.hasHighways && trips.contains(where: \.hasHighways) { labels.append("เลี่ยงทางหลวง") }
        if !trip.hasTolls && trips.contains(where: \.hasTolls) { labels.append("ไม่มีทางด่วน") }
        let others = trips.filter { $0.id != trip.id }
        if let fewest = others.map(\.turns).min(), trip.turns < fewest { labels.append("ทางเลี้ยวน้อยกว่า") }
        if trip.id != fastest.id, let shortest = others.map(\.distance).min(), trip.distance < shortest - 500 {
            labels.append("ระยะทางสั้นกว่า")
        }
        return labels
    }
}

/// Turn-by-turn guidance from Apple's routes: progress along the route, stops on the way,
/// rerouting when we leave it, arrival. Fed raw location fixes by DashScreenService.
@MainActor
final class DashNavigator: ObservableObject {
    enum Status: Equatable {
        case idle, guiding, rerouting, arrived
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var destination: DashDestination?
    /// Stops still ahead, in order.
    @Published private(set) var stops: [DashDestination] = []
    @Published private(set) var route: DashRoute?
    @Published private(set) var progress: DashRouteProgress?
    @Published private(set) var guidanceUncertain = false
    @Published private(set) var stopEditError: String?
    @Published private(set) var recents: [DashDestination] = RecentDestinations.load()

    func clearRecents() {
        RecentDestinations.clear()
        recents = []
    }
    /// Stops reached since guidance started, for the voice.
    private(set) var stopsReached = 0

    /// A new route (first or after rerouting), so maps along it can be prepared.
    var onRoute: (@MainActor (DashRoute) -> Void)?
    /// Something to say about the route ("พบเส้นทางที่เร็วกว่า…").
    var onAnnounce: (@MainActor (String) -> Void)?
    private var lastFasterCheck = Date()
    private var checkingFaster = false
    private var routeRequest = UUID()

    private var offRouteSince: Date?
    private var lastReroute = Date.distantPast
    private var arrivedAt: Date?
    private var lastLocation: CLLocation?
    private var lastMatchedAt: Date?
    private var routeOriginAt: Date?

    private func log(_ text: String) {
        EventLog.record("NAV", text)
    }

    var isNavigating: Bool { status != .idle }

    /// Metres to the next stop, or to the destination when no stop is left; nil when not guiding.
    var distanceAhead: Double? {
        guard let route, let progress = guidanceProgress else { return nil }
        let legIndex = route.legEnds.count - 1 - stops.count
        if !stops.isEmpty, legIndex >= 0, legIndex < route.legEnds.count {
            return max(0, route.legEnds[legIndex] - progress.distanceAlong)
        }
        return progress.remainingDistance
    }

    var guidanceProgress: DashRouteProgress? {
        guard status == .guiding, !guidanceUncertain, let lastMatchedAt,
              Date().timeIntervalSince(lastMatchedAt) <= 8 else { return nil }
        return progress
    }

    private static func request(from origin: MKMapItem, to destination: MKMapItem) -> MKDirections.Request {
        let request = MKDirections.Request()
        request.source = origin
        request.destination = destination
        request.transportType = .automobile
        request.highwayPreference = DashSettings.avoidHighways ? .avoid : .any
        request.tollPreference = DashSettings.avoidTolls ? .avoid : .any
        return request
    }

    private static func origin(_ location: CLLocation?) -> MKMapItem {
        location.map { MKMapItem(placemark: MKPlacemark(coordinate: $0.coordinate)) } ?? MKMapItem.forCurrentLocation()
    }

    /// Apple's ways by road from `origin` (or the current location) to `destination`, fastest first,
    /// up to three.
    static func routes(to destination: DashDestination, from origin: CLLocation?) async throws -> [MKRoute] {
        let request = Self.request(from: Self.origin(origin), to: destination.mapItem)
        request.requestsAlternateRoutes = true
        let routes = try await MKDirections(request: request).calculate().routes
            .sorted { $0.expectedTravelTime < $1.expectedTravelTime }
        guard !routes.isEmpty else { throw ZontesError.message("ไม่พบเส้นทางไปยังจุดหมายนี้") }
        return Array(routes.prefix(3))
    }

    /// One route per leg: `origin` to the first place, then on to each next one. Apple routes one
    /// leg at a time, so stops are routed leg by leg, as Apple Maps does.
    static func legs(through places: [DashDestination], from origin: CLLocation?) async throws -> [MKRoute] {
        try await legs(through: places, start: Self.origin(origin))
    }

    private static func legs(through places: [DashDestination], start: MKMapItem) async throws -> [MKRoute] {
        var legs: [MKRoute] = []
        var from = start
        for place in places {
            try Task.checkCancellation()
            let response = try await MKDirections(request: Self.request(from: from, to: place.mapItem)).calculate()
            guard let leg = response.routes.first else { throw ZontesError.message("ไม่พบเส้นทางไป \(place.name)") }
            legs.append(leg)
            from = place.mapItem
        }
        return legs
    }

    /// Whether a route starts by turning back against `course`: its first 80 m head the other way,
    /// or one of its first steps, within 300 m, is a U-turn.
    nonisolated static func startsByTurningBack(_ coordinates: [CLLocationCoordinate2D], instructions: [(text: String, distance: Double)],
                                    course: Double) -> Bool {
        if let bearing = DashRoute.initialBearing(coordinates, over: 80), DashRoute.angle(bearing, course) > 100 {
            return true
        }
        var along = 0.0
        for step in instructions.prefix(3) where along < 300 {
            let text = step.text.lowercased()
            if text.contains("กลับรถ") || text.contains("u-turn") || text.contains("make a u") { return true }
            along += step.distance
        }
        return false
    }

    /// Prefer routes that follow the rider's heading while starting from the actual GPS fix.
    private static func ridingLegs(through places: [DashDestination], from location: CLLocation?) async throws -> [MKRoute] {
        guard let location, let first = places.first, let course = Self.course(for: location) else {
            return try await legs(through: places, from: location)
        }
        let candidates = try await routes(to: first, from: location)
        var best = candidates[0]
        var bestCost = TimeInterval.infinity
        for route in candidates {
            var cost = route.expectedTravelTime
            if startsByTurningBack(route.polyline.allCoordinates,
                                   instructions: route.steps.map { ($0.instructions, $0.distance) }, course: course) {
                cost += 300
            }
            if cost < bestCost {
                best = route
                bestCost = cost
            }
        }
        let rest = try await legs(through: Array(places.dropFirst()), start: first.mapItem)
        return [best] + rest
    }

    private static func course(for location: CLLocation) -> Double? {
        guard location.speed >= 4, location.course >= 0, location.courseAccuracy <= 45 else { return nil }
        return location.course
    }

    func start(_ destination: DashDestination, stops: [DashDestination], legs: [MKRoute]) {
        routeRequest = UUID()
        self.destination = destination
        self.stops = stops
        stopsReached = 0
        let built = DashRoute(legs: legs)
        self.route = built
        progress = nil
        lastMatchedAt = nil
        routeOriginAt = nil
        guidanceUncertain = false
        stopEditError = nil
        offRouteSince = nil
        arrivedAt = nil
        lastReroute = .distantPast
        lastFasterCheck = Date()
        status = .guiding
        RecentDestinations.add(destination)
        recents = RecentDestinations.load()
        log("Guidance to \"\(destination.name)\" with \(stops.count) stops: \(Int(built.distance)) m, " +
            "\(Int(built.expectedTravelTime / 60)) min, \(built.steps.count) steps, avoid highways " +
            "\(DashSettings.avoidHighways), tolls \(DashSettings.avoidTolls).")
        onRoute?(built)
    }

    func stop() {
        if status != .idle { log("Guidance ended.") }
        routeRequest = UUID()
        status = .idle
        destination = nil
        stops = []
        route = nil
        progress = nil
        lastMatchedAt = nil
        guidanceUncertain = false
        stopEditError = nil
    }

    /// New stops go at the end of the queue, before the destination.
    func addStop(_ place: DashDestination) {
        guard status == .guiding else {
            if status == .rerouting { stopEditError = "กำลังหาเส้นทางใหม่ ลองเพิ่มจุดแวะอีกครั้งเมื่อเส้นทางพร้อม" }
            return
        }
        guard place.id != destination?.id, !stops.contains(where: { $0.id == place.id }) else { return }
        reroute("stop added: \(place.name)", revisedStops: stops + [place])
    }

    func reorderStops(_ order: [DashDestination]) {
        guard order != stops else { return }
        guard status == .guiding, order.count == stops.count, Set(order) == Set(stops) else {
            stopEditError = "รายการจุดแวะเปลี่ยนแล้ว ลองจัดลำดับอีกครั้ง"
            return
        }
        reroute("stops reordered", revisedStops: order)
    }

    /// Leaves out the next stop and goes on to the one after (or the destination).
    func skipStop() {
        guard status == .guiding, let skipped = stops.first else { return }
        reroute("stop skipped: \(skipped.name)", revisedStops: Array(stops.dropFirst()))
    }

    func update(with location: CLLocation) {
        let now = Date()
        guard (lastLocation?.timestamp ?? .distantPast) < location.timestamp else { return }
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 35,
              abs(location.timestamp.timeIntervalSince(now)) <= 8 else {
            if status == .guiding { guidanceUncertain = true }
            offRouteSince = nil
            return
        }
        lastLocation = location
        if status == .arrived {
            if let arrivedAt, now.timeIntervalSince(arrivedAt) > 20 { stop() }
            return
        }
        guard status == .guiding, let route, let destination, route.coordinates.count >= 2 else { return }

        // Match only the reachable part of the active leg. Other legs can overlap this road.
        let legIndex = route.legEnds.count - 1 - stops.count
        guard route.legEnds.indices.contains(legIndex) else { return }
        let legStart = legIndex > 0 ? route.legEnds[legIndex - 1] : 0
        let legEnd = route.legEnds[legIndex]
        let previous = max(legStart, progress?.distanceAlong ?? legStart)
        let seconds = min(20, max(0, (lastMatchedAt ?? routeOriginAt).map {
            location.timestamp.timeIntervalSince($0)
        } ?? 0))
        let forward = (progress == nil ? 120.0 : 35.0) + (max(0, location.speed) + 8) * seconds
        let limits = max(legStart, previous - 15) ... min(legEnd, previous + forward)
        let course = Self.course(for: location)
        let match = route.progress(at: location.coordinate, hint: nil, course: course, within: limits)
        let wrongWay = course.map { DashRoute.angle($0, route.bearing(atSegment: match.segment)) > 100 } ?? false
        if match.offRoute > max(24, location.horizontalAccuracy * 1.4) || wrongWay {
            guidanceUncertain = true
            if offRouteSince == nil { offRouteSince = now }
            let needed: TimeInterval = match.offRoute > 50 ? 4 : 8
            if let since = offRouteSince, now.timeIntervalSince(since) >= needed,
               now.timeIntervalSince(lastReroute) > 8 {
                reroute(wrongWay ? "heading away from the route" : "off the route by \(Int(match.offRoute)) m")
            }
            return
        }

        lastMatchedAt = location.timestamp
        guidanceUncertain = false
        offRouteSince = nil
        if match.distanceAlong >= (progress?.distanceAlong ?? 0) { progress = match }

        let endpoint = route.coordinate(at: legEnd)
        let closeToEnd = legEnd - match.distanceAlong <= 25 && match.offRoute <= 25
            && DashRoute.meters(location.coordinate, endpoint) <= 30
        if let next = stops.first, closeToEnd {
            stops.removeFirst()
            stopsReached += 1
            log("Reached stop \"\(next.name)\".")
        } else if stops.isEmpty, closeToEnd {
            status = .arrived
            arrivedAt = now
            log("Arrived at \"\(destination.name)\".")
            return
        }

        // On the route: every 5 minutes, whether there is now a quicker way.
        if !checkingFaster, location.speed >= 3,
           now.timeIntervalSince(lastFasterCheck) > 300, now.timeIntervalSince(lastReroute) > 120 {
            checkForFaster(from: location)
        }
    }

    /// Switches to a route found while riding: quicker by 3 minutes and a tenth at least, and not
    /// the same road with a new time. Said aloud, as the rider cannot tap anything.
    private func checkForFaster(from location: CLLocation) {
        guard let destination, let progress else { return }
        checkingFaster = true
        lastFasterCheck = Date()
        let places = stops + [destination]
        let remaining = progress.remainingTime
        let request = routeRequest
        let routeID = route?.id
        Task {
            defer { self.checkingFaster = false }
            guard let found = try? await Self.ridingLegs(through: places, from: location),
                  self.guidanceProgress != nil, self.routeRequest == request, self.route?.id == routeID,
                  self.destination == destination, self.stops + [destination] == places,
                  let current = self.route else { return }
            let saving = remaining - found.reduce(0) { $0 + $1.expectedTravelTime }
            guard saving >= max(180, remaining * 0.1) else { return }
            let candidate = DashRoute(legs: found)
            if current.sharesRoad(with: candidate, over: 5000) {
                self.log("Quicker estimate on the same road (\(Int(saving / 60)) min); route kept.")
                return
            }
            let minutes = Int((saving / 60).rounded())
            self.use(candidate, origin: location)
            self.log("Faster route: \(minutes) min sooner, \(Int(candidate.distance)) m.")
            self.onAnnounce?("พบเส้นทางที่เร็วกว่า ประหยัด \(minutes) นาที")
        }
    }

    private func use(_ built: DashRoute, origin: CLLocation?) {
        route = built
        routeOriginAt = origin?.timestamp
        lastMatchedAt = nil
        progress = nil
        guidanceUncertain = false
        offRouteSince = nil
        onRoute?(built)
    }

    /// A new route from here through the stops still ahead.
    private func reroute(_ reason: String, revisedStops: [DashDestination]? = nil) {
        guard let destination else { return }
        let request = UUID()
        routeRequest = request
        stopEditError = nil
        status = .rerouting
        lastReroute = Date()
        log("Rerouting: \(reason).")
        let places = (revisedStops ?? stops) + [destination]
        let location = lastLocation.flatMap { abs($0.timestamp.timeIntervalSinceNow) <= 8 ? $0 : nil }
        Task {
            do {
                let found = try await Self.ridingLegs(through: places, from: location)
                guard self.routeRequest == request, self.status == .rerouting else { return }
                let built = DashRoute(legs: found)
                if let revisedStops { self.stops = revisedStops }
                self.use(built, origin: location)
                self.status = .guiding
                self.log("New route: \(Int(built.distance)) m, \(Int(built.expectedTravelTime / 60)) min.")
            } catch {
                guard self.routeRequest == request else { return }
                self.log("Rerouting failed: \(error.localizedDescription)")
                if revisedStops != nil { self.stopEditError = "ปรับจุดแวะไม่สำเร็จ ลองอีกครั้ง" }
                if self.status == .rerouting { self.status = .guiding }
            }
        }
    }

    /// What the dash shows for the current guidance, or nil when not navigating.
    func sceneNavigation() -> DashScene.Navigation? {
        guard let destination, status != .idle else { return nil }
        if status == .arrived {
            return DashScene.Navigation(maneuver: .arrive, distanceToManeuver: nil, instruction: destination.name,
                                        arrival: nil, remainingDistance: nil, remainingTime: nil, upcoming: [],
                                        status: status, destinationName: destination.name)
        }
        guard let route, let progress = guidanceProgress else {
            let instruction = status == .rerouting ? "กำลังหาเส้นทางใหม่" : "กำลังตรวจสอบตำแหน่งบนเส้นทาง"
            return DashScene.Navigation(maneuver: .straight, distanceToManeuver: nil, instruction: instruction,
                                        arrival: nil, remainingDistance: nil, remainingTime: nil, upcoming: [],
                                        status: status, destinationName: destination.name)
        }
        let step = progress.nextStep.map { route.steps[$0] }
        let instruction = step.flatMap { $0.instruction.isEmpty ? nil : $0.instruction }
            ?? (stops.first.map { "ไปยังจุดแวะ \($0.name)" } ?? "ไปยัง \(destination.name)")
        var then: DashManeuver?
        if status == .guiding, let next = progress.nextStep, next + 1 < route.steps.count,
           route.steps[next + 1].startDistance - route.steps[next].startDistance < 150 {
            then = route.steps[next + 1].maneuver
        }
        return DashScene.Navigation(
            maneuver: step?.maneuver ?? .arrive,
            distanceToManeuver: progress.distanceToNextStep,
            instruction: instruction,
            arrival: Date().addingTimeInterval(progress.remainingTime),
            remainingDistance: progress.remainingDistance,
            remainingTime: progress.remainingTime,
            upcoming: route.upcoming(from: progress.distanceAlong, length: 3000),
            status: status,
            destinationName: destination.name,
            then: then
        )
    }
}

/// The last few destinations, newest first.
enum RecentDestinations {
    private static let key = "dash.recentDestinations"
    private static let limit = 8

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }

    static func load() -> [DashDestination] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([DashDestination].self, from: data)
        else { return [] }
        return list
    }

    static func add(_ destination: DashDestination) {
        var list = load().filter { $0.id != destination.id }
        list.insert(destination, at: 0)
        if let data = try? JSONEncoder().encode(Array(list.prefix(limit))) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
