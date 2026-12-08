import CoreLocation
import Foundation
import UIKit

/// Where the phone was when the vehicle was last parked. Thai vehicles have no 4G module, so
/// the phone remembers the spot instead of the vehicle reporting it.
struct ParkedSpot: Codable, Equatable {
    enum Source: String, Codable {
        case lock, walkAway, manual

        var title: String {
            switch self {
            case .lock: return String(localized: "บันทึกตอนล็อกรถ")
            case .walkAway: return String(localized: "บันทึกตอนเดินออกจากรถ")
            case .manual: return String(localized: "บันทึกเอง")
            }
        }
    }

    let latitude: Double
    let longitude: Double
    let horizontalAccuracy: Double
    let date: Date
    let source: Source

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    var location: CLLocation { CLLocation(latitude: latitude, longitude: longitude) }

    func distance(to other: ParkedSpot) -> CLLocationDistance { location.distance(from: other.location) }

    /// When Bluetooth drops, the phone is already 20–50 m away. A spot saved at Lock earlier in
    /// the same connection wins while it is still near, since the phone was beside the vehicle;
    /// if it is far, the vehicle was ridden after that lock.
    static func choose(lock: ParkedSpot?, walkAway: ParkedSpot) -> ParkedSpot {
        guard let lock, lock.date <= walkAway.date, lock.distance(to: walkAway) <= 80 else { return walkAway }
        return lock
    }
}

extension ParkedSpot {
    init(location: CLLocation, source: Source) {
        self.init(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            horizontalAccuracy: location.horizontalAccuracy,
            date: location.timestamp,
            source: source
        )
    }
}

/// The last parked spot, per PKE code.
enum ParkedSpotStore {
    private static func key(_ pke: String) -> String { "parkedSpot.\(pke)" }

    static func load(pke: String) -> ParkedSpot? {
        guard let data = UserDefaults.standard.data(forKey: key(pke)) else { return nil }
        return try? JSONDecoder().decode(ParkedSpot.self, from: data)
    }

    static func save(_ spot: ParkedSpot, pke: String) {
        guard let data = try? JSONEncoder().encode(spot) else { return }
        UserDefaults.standard.set(data, forKey: key(pke))
    }

    static func clearAll(defaults: UserDefaults = .standard) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("parkedSpot.") {
            defaults.removeObject(forKey: key)
        }
    }
}

/// Saves the parked spot from Bluetooth events: at Lock (phone beside the vehicle) and when
/// the connection drops as the rider walks away, also while the app is in the background.
@MainActor
final class ParkingSpotTracker: NSObject, ObservableObject {
    enum ManualSaveState: Equatable {
        case idle, saving, saved, failed(String)
    }

    @Published private(set) var spot: ParkedSpot?
    /// Only while the find screen is open.
    @Published private(set) var currentLocation: CLLocation?
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    @Published private(set) var manualSaveState: ManualSaveState = .idle

    private let manager = CLLocationManager()
    private var pke = ""
    private var lockSpot: ParkedSpot?
    private var pending: [(id: UUID, source: ParkedSpot.Source, pke: String)] = []
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var isLive = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        // The app already declares the location background mode; this lets a fix finish
        // after Bluetooth wakes the app in the background.
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = false
        authorization = manager.authorizationStatus
    }

    func configure(pke: String) {
        guard pke != self.pke else { return }
        pending.removeAll()
        endBackgroundTask()
        self.pke = pke
        lockSpot = nil
        manualSaveState = .idle
        spot = pke.isEmpty ? nil : ParkedSpotStore.load(pke: pke)
    }

    func handle(_ event: VehicleBluetoothMonitor.Event) {
        switch event {
        case .connected:
            lockSpot = nil
            requestPermission()
        case .locked:
            capture(.lock)
        case .unlocked:
            lockSpot = nil
        case .disconnected:
            capture(.walkAway)
        }
    }

    func saveCurrentLocation() {
        guard manualSaveState != .saving else { return }
        capture(.manual)
    }

    func clearSavedSpots() {
        pending.removeAll()
        lockSpot = nil
        spot = nil
        manualSaveState = .idle
        endBackgroundTask()
        ParkedSpotStore.clearAll()
    }

    /// iOS asks "While Using" first and offers "Always" once the app uses location in the
    /// background; later calls do nothing.
    func requestPermission() {
        switch manager.authorizationStatus {
        case .notDetermined, .authorizedWhenInUse: manager.requestAlwaysAuthorization()
        default: break
        }
    }

    func startLive() {
        guard !isLive else { return }
        isLive = true
        requestPermission()
        manager.startUpdatingLocation()
    }

    func stopLive() {
        guard isLive else { return }
        isLive = false
        manager.stopUpdatingLocation()
        currentLocation = nil
    }

    private func capture(_ source: ParkedSpot.Source) {
        guard !pke.isEmpty else {
            if source == .manual { manualSaveState = .failed(String(localized: "ยังไม่มีข้อมูลรถ ลองรีเฟรชหน้ารถก่อน")) }
            return
        }
        let status = manager.authorizationStatus
        guard status == .authorizedAlways || status == .authorizedWhenInUse else {
            if source == .manual {
                manualSaveState = .failed(String(localized: "อนุญาตตำแหน่งในตั้งค่า iOS แล้วลองบันทึกอีกครั้ง"))
            }
            EventLog.record("PARK", "No location permission; \(source.rawValue) spot not saved.")
            return
        }
        if source == .manual { manualSaveState = .saving }
        if let recent = manager.location, Self.isSuitableForManualSave(recent) {
            store(ParkedSpot(location: recent, source: source), pke: pke)
            return
        }
        let requestID = UUID()
        pending.append((requestID, source, pke))
        beginBackgroundTask()
        if !isLive { manager.requestLocation() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let self, let request = self.pending.first(where: { $0.id == requestID }) else { return }
            EventLog.record("PARK", "No location fix in time; spot not saved.")
            self.pending.removeAll { $0.id == requestID }
            if request.source == .manual, request.pke == self.pke {
                self.manualSaveState = .failed(String(localized: "ยังหาตำแหน่งที่แม่นยำไม่ได้ ลองในที่โล่งแล้วบันทึกอีกครั้ง"))
            }
            if self.pending.isEmpty { self.endBackgroundTask() }
        }
    }

    static func isSuitableForManualSave(_ location: CLLocation, now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(location.timestamp)
        return location.horizontalAccuracy >= 0 && location.horizontalAccuracy <= 50 && (0...10).contains(age)
    }

    private func store(_ candidate: ParkedSpot, pke: String) {
        let chosen: ParkedSpot
        switch candidate.source {
        case .lock:
            lockSpot = candidate
            chosen = candidate
        case .walkAway:
            chosen = ParkedSpot.choose(lock: lockSpot, walkAway: candidate)
            lockSpot = nil
        case .manual:
            chosen = candidate
        }
        ParkedSpotStore.save(chosen, pke: pke)
        if pke == self.pke {
            spot = chosen
            if candidate.source == .manual { manualSaveState = .saved }
        }
        EventLog.record("PARK", "Saved parking spot (\(chosen.source.rawValue), ±\(Int(chosen.horizontalAccuracy)) m).")
    }

    private func received(_ location: CLLocation) {
        guard location.horizontalAccuracy >= 0 else { return }
        if isLive { currentLocation = location }
        guard !pending.isEmpty else { return }
        let requests = pending
        for request in requests {
            // A live location can be enough to move the map, but not to claim an accurate manual save.
            if request.source == .manual, !Self.isSuitableForManualSave(location) { continue }
            pending.removeAll { $0.id == request.id }
            store(ParkedSpot(location: location, source: request.source), pke: request.pke)
        }
        if pending.isEmpty { endBackgroundTask() }
    }

    private func failed(_ message: String) {
        guard !pending.isEmpty else { return }
        EventLog.record("PARK", "Location failed: \(message)")
        if pending.contains(where: { $0.source == .manual && $0.pke == pke }) {
            manualSaveState = .failed(String(localized: "หาตำแหน่งไม่ได้ ตรวจสิทธิ์ตำแหน่งแล้วลองอีกครั้ง"))
        }
        pending.removeAll()
        endBackgroundTask()
    }

    private func beginBackgroundTask() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "ParkingSpot") { [weak self] in
            Task { @MainActor in self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}

extension ParkingSpotTracker: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        Task { @MainActor [weak self] in self?.received(latest) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor [weak self] in self?.failed(message) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in self?.authorization = status }
    }
}
