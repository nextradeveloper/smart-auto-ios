import Combine
import CoreLocation
import Foundation

/// A ride: from the moment the app sees the phone on the bike's Wi-Fi until it has been off it for
/// a while. Records the trip, also behind the lock screen, and keeps the bike's figures coming.
@MainActor
final class RideSession: NSObject, ObservableObject, CLLocationManagerDelegate {
    /// Fuel stops and red lights are part of the ride.
    static let pause: TimeInterval = 3 * 60

    @Published private(set) var isRiding = false
    let trips = TripRecorder()

    private let location = CLLocationManager()
    private var isLocating = false
    private var keys: DashKeyClient?
    private var ending: Task<Void, Never>?
    private var links: Set<AnyCancellable> = []

    init(network: DashNetwork? = nil) {
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        location.distanceFilter = kCLDistanceFilterNone
        location.activityType = .automotiveNavigation
        location.pausesLocationUpdatesAutomatically = false
        (network ?? DashNetwork.shared).$isOnDash.removeDuplicates().sink { [weak self] on in
            Task { @MainActor in self?.dash(on) }
        }.store(in: &links)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in Task { @MainActor in self?.locate() } }
            .store(in: &links)
    }

    private func dash(_ on: Bool) {
        ending?.cancel()
        ending = nil
        if on {
            begin()
        } else if isRiding {
            ending = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Self.pause * 1_000_000_000))
                if !Task.isCancelled { self?.end() }
            }
        }
    }

    private func begin() {
        guard !isRiding else { return }
        isRiding = true
        trips.begin()
        locate()
        guard HandlebarKeys.isInstalled else { return }
        let client = DashKeyClient()
        let feed = BikeDataFeed()
        client.onMessage = { feed.receive($0) }
        client.start()
        keys = client
    }

    func end() {
        ending?.cancel()
        ending = nil
        guard isRiding else { return }
        isRiding = false
        locate()
        trips.end()
        keys?.stop()
        keys = nil
    }

    /// The rest of the ride is the other bike's. (Also when the app has just found out which it is.)
    func changeBike() {
        guard isRiding else { return }
        let stays = ending == nil
        end()
        if stays { begin() }
    }

    /// GPS only while a trip is being recorded; the rider may turn recording off or on meanwhile.
    private func locate() {
        let on = isRiding && RideSettings.recordTrips
        guard on != isLocating else { return }
        isLocating = on
        if on, location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
        location.allowsBackgroundLocationUpdates = on
        location.showsBackgroundLocationIndicator = on
        if on { location.startUpdatingLocation() } else { location.stopUpdatingLocation() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            guard self.isRiding else { return }
            for location in locations { self.trips.add(location) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        EventLog.record("TRIP", "Location: \(error.localizedDescription)")
    }
}
