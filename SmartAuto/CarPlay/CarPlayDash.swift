import CoreLocation
import Foundation
import Network
import NetworkExtension
import UIKit

/// Real CarPlay, from this iPhone, on the ZONTES dash.
///
/// The approach is CarWithin's (github.com/xmz28/CarWithin): a virtual CarPlay accessory is
/// published through iOS's private CoreAccessories transport (SameDeviceProbe), the iPhone's own
/// CarPlay connects back to the receiver here (NativeReceiver: RTSP, pairing, MFi auth, the screen
/// stream), and the H.264 it sends goes to the dash over our EasyConn link (DashSession):
///
/// - re-encoded (default): VideoToolbox decode, minih264e Baseline 3.1 at 20 fps (CarPlayTranscoder),
///   the format the 368G is known to paint;
/// - passthrough: CarPlay's own H.264 as it arrives (Go PassthroughMode), no decoding, lighter, but
///   CarPlay's High profile may not play on the dash.
///
/// CarPlay is asked for the dash's own size (1280x528), so neither path scales. The phone shows the
/// same CarPlay and takes the touches (the dash has no touch screen). Silent audio and location
/// updates keep it running behind the lock screen; rides are recorded meanwhile.
///
/// Needs an MFi accessory identity (certificate.p7b, leaf.cer, private.x963) the user imports;
/// none is part of this source.
@MainActor
final class CarPlayDash: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum Phase: Equatable {
        case idle
        case starting(String)
        /// CarPlay is drawing on the phone.
        case running
        case failed(String)
    }

    static let passthroughKey = "carplay.passthrough"
    static let ssidKey = "carplay.ssid"
    /// The dash's video area [width, height] as it last asked for it.
    static let dashAreaKey = "carplay.dashArea"
    static let rhdKey = "carplay.rightHandDrive"
    static let bottomBarKey = "carplay.bottomStatusBar"
    /// Day/night: 0 = follow the phone, 1 = day, 2 = night.
    static let appearanceKey = "carplay.appearance"

    @Published private(set) var phase: Phase = .idle
    /// iOS refused the private CarPlay transport (Apple restricted it in iOS 27.4). The in-app
    /// receiver cannot run then; CarPlay on the dash (DashCarPlay) does not need it.
    @Published private(set) var transportBlocked = false
    @Published private(set) var dashState: BroadcastState = .idle
    @Published private(set) var dashMessage = ""
    @Published private(set) var hasIdentity = false
    @Published private(set) var isInitializingIdentity = false
    @Published private(set) var identityMessage = ""
    @Published private(set) var framesSent = 0
    /// Bumped when the CarPlay vehicle button is tapped, so the full-screen view closes.
    @Published private(set) var exitFullscreenRequests = 0
    @Published var ssid: String = UserDefaults.standard.string(forKey: CarPlayDash.ssidKey) ?? ""
    @Published var password = ""
    private var startCheck: Task<Void, Never>?
    @Published private var wifiJoin: Task<Void, Never>?
    @Published private(set) var wifiRejoin: DashWiFi.Rejoin?
    var isJoiningWiFi: Bool { wifiJoin != nil }
    /// The outcome of the last join, shown under the Wi-Fi fields.
    @Published private(set) var wifiMessage = ""
    /// Whether the joined Wi-Fi uses a password, from NEHotspotNetwork; nil until detected.
    /// The dash's ZT_… network is WPA2, so unknown counts as secured.
    private var wifiIsSecure: Bool?
    /// iOS joins CarPlay to the Wi-Fi named in the session request; with no password it
    /// treats a WPA2 network as open and never connects back.
    private var needsWiFiPassword: Bool { password.isEmpty && wifiIsSecure != false }
    /// Model identifier and iOS version, for telling apart failures that only some phones hit.
    static var deviceDescription: String {
        var info = utsname()
        uname(&info)
        let model = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return "\(model) iOS \(UIDevice.current.systemVersion)"
    }
    static let passwordRequiredMessage = String(localized: "ใส่รหัส Wi-Fi ของรถใน \"ตั้งค่า Wi-Fi เอง\" (ค่าเริ่มต้นของจอรถคือ \(String(describing: DashWiFi.defaultPassword)))")

    var isRunning: Bool {
        switch phase {
        case .idle, .failed: return false
        case .starting, .running: return true
        }
    }

    /// The phone's view of CarPlay. Owned here so it survives the tab being rebuilt.
    let surface = H264Surface()
    let trips = TripRecorder()

    private let receiver = NativeReceiver()
    private let probe = SameDeviceProbe()
    private let keepAlive = BackgroundKeepAlive()
    private let locationManager = CLLocationManager()
    private let identityProvider: MFiIdentityProvider
    private var identity: AccessoryIdentity?
    private var dash: DashSession?
    private var transcoder: CarPlayTranscoder?
    /// The handlebar buttons from zt_keyd on the dash, when the rider installed it.
    private var handlebar: DashKeyClient?
    private let handlebarRouter = HandlebarRouter()
    /// Where the receiver queue sends each access unit.
    private let sink = VideoSink()
    private var statusTimer: Timer?
    private var startupID = UUID()
    private var receiverConfiguration: ReceiverConfiguration?
    private var hasEventChannel = false
    private var recovery = CarPlayLinkRecovery()
    private var appActive = true
    private var observers: [NSObjectProtocol] = []
    /// Every network change, so CarPlay starts as soon as the phone lands on the dash's Wi-Fi.
    private let pathMonitor = NWPathMonitor()
    private var lastWiFiAddress: String?
    /// The rider pressed Stop: a Wi-Fi change alone does not start CarPlay again until they press
    /// Start or the app next comes to the front (which auto-starts, as before).
    private var riderStopped = false
    private static weak var current: CarPlayDash?

    init(identityProvider: MFiIdentityProvider = RemoteMFiIdentityProvider()) {
        self.identityProvider = identityProvider
        super.init()
        Self.current = self
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.activityType = .automotiveNavigation
        locationManager.pausesLocationUpdatesAutomatically = false

        receiver.onLog = { EventLog.record("CARPLAY", $0) }
        receiver.onRemoteState = { [weak self] id, muted in
            self?.hasEventChannel = id != nil
            if #available(iOS 18.0, *) { CarPlayRemoteActivity.shared.connected(id, muted: muted) }
        }
        if #available(iOS 18.0, *) {
            CarPlayRemoteIntent.send = { [weak self] button, id in
                self?.receiver.remotePress(button, session: id)
            }
        }
        probe.onLog = { EventLog.record("ACCESSORY", $0) }
        probe.onStage = { [weak self] text in
            guard let self, case .starting = self.phase else { return }
            self.phase = .starting(text)
        }
        probe.onFinished = { [weak self] text in self?.fail(text) }
        receiver.onControlConnected = { [weak self] in self?.probe.didConnectControl() }
        receiver.onFailure = { [weak self] text in self?.fail(text) }
        let sink = sink, receiver = receiver
        sink.onLocal = { [weak self] data, codec in self?.show(data, codec: codec) }
        sink.onBehind = { receiver.requestKeyFrame(reason: "phone view behind") }
        receiver.onVideo = { data, codec, keyframe in sink.received(data, codec: codec, keyframe: keyframe) }
        surface.onLog = { EventLog.record("CARPLAY", $0) }
        surface.onKeyframeNeeded = { [weak self] reason in
            guard let self, self.appActive else { return }
            self.receiver.requestKeyFrame(reason: reason)
        }
        surface.onTouches = { [weak self] points in self?.receiver.touches(source: "phone", points) }
        receiver.onCarUIRequested = { [weak self] in
            EventLog.record("CARPLAY", "Vehicle button tapped on the CarPlay home screen.")
            self?.exitFullscreenRequests += 1
        }

        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.appActive = true; self?.becameActive() }
            },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.appActive = false }
            },
        ]
        // Read en0's address on each change rather than trusting the path's status: on some
        // dashes iOS calls the Wi-Fi path down while the route to the dash works.
        lastWiFiAddress = ReceiverConfiguration.wifiIPv4Address()
        pathMonitor.pathUpdateHandler = { [weak self] _ in
            let address = ReceiverConfiguration.wifiIPv4Address()
            Task { @MainActor in self?.wifiChanged(address) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "smartauto.carplay.path"))
        loadIdentityFromKeychain()
        if password.isEmpty { password = Self.savedPassword(for: ssid) }
        if ssid.isEmpty { detectWiFi() }
        Task { @MainActor [weak self] in
            await self?.initializeIdentityOnStartup()
        }
    }

    // MARK: Identity

    private func loadIdentityFromKeychain() {
        if let stored = try? AccessoryIdentityStore.load() {
            identity = stored
            hasIdentity = true
            identityMessage = String(localized: "พร้อมใช้งาน")
        } else {
            identity = nil
            hasIdentity = false
            identityMessage = String(localized: "กำลังเตรียมการ…")
        }
    }

    private func initializeIdentityOnStartup() async {
        isInitializingIdentity = true
        defer { isInitializingIdentity = false }
        do {
            let loaded = try await AccessoryIdentityStore.loadOrProvision(using: identityProvider) { message in
                EventLog.record("CARPLAY", message)
            }
            identity = loaded
            hasIdentity = true
            let fingerprint = AccessoryIdentity.leafFingerprintSHA256(loaded.leafCertificate)
            identityMessage = String(localized: "พร้อมใช้งาน")
            EventLog.record("CARPLAY", "MFi authentication initialized (leaf SHA-256: \(fingerprint.prefix(12))…).")
            attemptAutoStart()
        } catch {
            identity = nil
            hasIdentity = false
            identityMessage = String(localized: "ยังไม่พร้อมใช้งาน")
            EventLog.record("CARPLAY", "MFi initialization failed: \(error.localizedDescription)")
        }
    }

    func importIdentity(_ urls: [URL]) {
        do {
            let imported = try AccessoryIdentityStore.importFiles(urls)
            identity = imported
            hasIdentity = true
            let fingerprint = AccessoryIdentity.leafFingerprintSHA256(imported.leafCertificate)
            identityMessage = String(localized: "พร้อมใช้งาน")
            EventLog.record("CARPLAY", "MFi identity imported and verified in Keychain (leaf SHA-256: \(fingerprint.prefix(12))…).")
            attemptAutoStart()
        } catch {
            identityMessage = String(localized: "นำเข้าไฟล์ไม่สำเร็จ")
            EventLog.record("CARPLAY", "MFi identity import failed: \(error.localizedDescription)")
        }
    }

    func forgetIdentity() {
        AccessoryIdentityStore.deleteStoredIdentity()
        loadIdentityFromKeychain()
    }

    // MARK: Wi-Fi

    /// The password kept for `ssid`, else the dash's factory one (the same on every bike).
    private static func savedPassword(for ssid: String) -> String {
        guard !ssid.isEmpty, let saved = try? WiFiCredentials.password(for: ssid), !saved.isEmpty else {
            return DashWiFi.defaultPassword
        }
        return saved
    }

    /// The phone is on a dash's Wi-Fi: use that network and its password from now on.
    private func adopt(_ name: String) {
        guard name != ssid else { return }
        ssid = name
        password = Self.savedPassword(for: name)
        UserDefaults.standard.set(name, forKey: Self.ssidKey)
    }

    /// Fills in the Wi-Fi the phone is on (the dash's), and its saved password.
    func detectWiFi() {
        if locationManager.authorizationStatus == .notDetermined { locationManager.requestWhenInUseAuthorization() }
        NEHotspotNetwork.fetchCurrent { [weak self] network in
            Task { @MainActor in
                // Only the dash's network: home Wi-Fi must never become the CarPlay network. A dash
                // whose Wi-Fi is not named ZT_… is recognised by its answering on the dash's port.
                guard let self, let network, !self.isRunning, !self.isJoiningWiFi else { return }
                if network.ssid != self.ssid, !DashWiFi.isDash(network.ssid) {
                    guard await DashWiFi.gatewayIsDash(), !self.isRunning, !self.isJoiningWiFi else { return }
                    EventLog.record("CARPLAY", "Wi-Fi \(network.ssid) answers as a dash; using it.")
                }
                self.wifiIsSecure = network.isSecure
                self.adopt(network.ssid)
                self.attemptAutoStart()
            }
        }
    }

    /// The phone joined or left a Wi-Fi. Joining one with the app open usually means the bike was
    /// just switched on: start now, not when the app next comes to the front. During a ride it
    /// tells the dash link to look again at once instead of finishing its pause.
    private func wifiChanged(_ address: String?) {
        guard address != lastWiFiAddress else { return }
        lastWiFiAddress = address
        guard let address else { return }
        // The join checks the SSID together with the address, even while apply is pending.
        guard !isJoiningWiFi else { return }
        if isRunning {
            EventLog.record("CARPLAY", "Wi-Fi address now \(address) during the ride; looking for the dash now.")
            dash?.retryNow()
            return
        }
        guard appActive, !riderStopped else { return }
        EventLog.record("CARPLAY", "Wi-Fi address now \(address); checking for the dash.")
        if ssid.isEmpty { detectWiFi() } else { attemptAutoStart() }
    }

    /// The dash's Wi-Fi read from its QR code: fill it in, keep it and join it.
    func useScanned(_ code: DashWiFiCode) {
        guard !isJoiningWiFi, !isRunning else { return }
        ssid = code.ssid
        password = code.password
        UserDefaults.standard.set(code.ssid, forKey: Self.ssidKey)
        if !code.password.isEmpty { try? WiFiCredentials.save(code.password, for: code.ssid) }
        EventLog.record("CARPLAY", "Dash Wi-Fi \(code.ssid) read from QR code (password \(code.password.isEmpty ? "empty" : "\(code.password.utf8.count) chars")).")
        connectWiFi()
    }

    /// Saves the Wi-Fi name and password and has iOS join that network and remember it, so the
    /// rider sets it up once: afterwards the phone rejoins the dash by itself and CarPlay auto-starts.
    /// With `startAfterwards` CarPlay starts as soon as the phone is on the dash.
    func connectWiFi(startAfterwards: Bool = false) {
        guard !isJoiningWiFi, !isRunning else { return }
        let name = ssid.trimmingCharacters(in: .whitespaces)
        guard name.utf8.count <= 32 else { wifiMessage = String(localized: "ชื่อ Wi-Fi ยาวเกินไป"); return }
        if password.isEmpty { password = DashWiFi.defaultPassword }
        guard (8...63).contains(password.utf8.count) else { wifiMessage = String(localized: "รหัส Wi-Fi ต้องยาว 8–63 ตัว"); return }
        let secret = password
        // Once the rider identifies a network, use its exact SSID regardless of its prefix.
        let target: String? = name.isEmpty ? nil : name
        let label = target ?? String(localized: "Wi-Fi ของรถ")
        startCheck?.cancel()
        startCheck = nil
        riderStopped = false
        let connecting = String(localized: "กำลังต่อ \(String(describing: label))")
        wifiMessage = startAfterwards ? "" : connecting
        if startAfterwards { phase = .starting(connecting) }
        EventLog.record("CARPLAY", "Joining dash Wi-Fi \(target ?? "\(DashWiFi.ssidPrefix)*") from the app (password \(secret == DashWiFi.defaultPassword ? "factory" : "\(secret.utf8.count) chars")).")
        wifiJoin = Task { @MainActor [weak self] in
            do {
                let joined = try await DashWiFi.join(ssid: target, password: secret, offerRejoin: { option in
                    self?.wifiRejoin = option
                }) { progress in
                    guard let self, !Task.isCancelled else { return }
                    let text: String
                    switch progress {
                    case .connecting: text = connecting
                    case .waitingForAddress: text = String(localized: "ต่อ Wi-Fi รถแล้ว กำลังรอ IP จากจอรถ")
                    case .retrying: text = String(localized: "กำลังลองต่อ Wi-Fi รถอีกครั้ง")
                    }
                    if startAfterwards { self.phase = .starting(text) }
                    else { self.wifiMessage = text }
                }
                guard let self, !Task.isCancelled else { return }
                self.wifiJoin = nil
                self.wifiRejoin = nil
                self.wifiIsSecure = true
                self.ssid = joined
                self.password = secret
                UserDefaults.standard.set(joined, forKey: Self.ssidKey)
                try? WiFiCredentials.save(secret, for: joined)
                self.wifiMessage = String(localized: "ต่อ \(String(describing: joined)) แล้ว ครั้งต่อไป iPhone จะต่อเองเมื่อเปิดรถ iOS จะบอกว่า Wi-Fi นี้ไม่มีอินเทอร์เน็ต ซึ่งเป็นปกติ เพลงและแผนที่ยังใช้เน็ตมือถือได้")
                EventLog.record("CARPLAY", "Joined dash Wi-Fi \(joined); iOS keeps it for next time.")
                Analytics.signal("carplay.wifiJoined")
                if startAfterwards {
                    self.phase = .idle
                    self.launch(currentSSID: joined)
                } else { self.attemptAutoStart() }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.wifiJoin = nil
                self.wifiRejoin = nil
                if startAfterwards { self.phase = .failed(error.localizedDescription) }
                else { self.wifiMessage = error.localizedDescription }
                EventLog.record("CARPLAY", "Joining dash Wi-Fi \(label) failed: \(error.localizedDescription)")
            }
        }
    }

    /// Automatically starts the CarPlay receiver once MFi identity and vehicle Wi-Fi are both ready.
    func attemptAutoStart() {
        guard !isRunning, !isJoiningWiFi, !riderStopped, startCheck == nil, identity != nil else { return }
        // CarPlay is on the dash itself: started here, it would take the iPhone from it
        guard !DashCarPlay.isInstalled else { return }
        let trimmedSSID = ssid.trimmingCharacters(in: .whitespaces)
        guard !trimmedSSID.isEmpty else {
            EventLog.record("CARPLAY", "MFi identity ready; waiting for vehicle Wi-Fi before auto-starting receiver.")
            return
        }
        guard !needsWiFiPassword else {
            EventLog.record("CARPLAY", "MFi identity ready; waiting for the vehicle Wi-Fi password before auto-starting receiver.")
            return
        }
        // launch verifies the identity once the dash network is ready.
        start(automatic: true)
    }

    private func verifyIdentityBeforeStart(_ identity: AccessoryIdentity) throws {
        try identity.verifyMatchesLeaf(identity.leafCertificate)
        if let bundled = try? AccessoryIdentityStore.loadBundledCertificates() {
            try identity.verifyMatchesLeaf(bundled.leaf)
        }
        let fingerprint = AccessoryIdentity.leafFingerprintSHA256(identity.leafCertificate)
        EventLog.record("CARPLAY", "Verified MFi private key matches leaf certificate (SHA-256: \(fingerprint.prefix(12))…).")
    }

    // MARK: Start and stop

    /// Starts CarPlay once the phone is on the dash's Wi-Fi. On another network (home Wi-Fi, say)
    /// CarPlay can never connect back, so a manual start joins the saved dash network first and an
    /// automatic one waits.
    func start(automatic: Bool = false) {
        guard !isRunning, !isJoiningWiFi else { return }
        transportBlocked = false
        if !automatic {
            riderStopped = false
            startCheck?.cancel()
        }
        startCheck = Task { @MainActor in
            defer { if !Task.isCancelled { startCheck = nil } }
            var current = await DashWiFi.currentSSID()
            let name = ssid.trimmingCharacters(in: .whitespaces)
            // If the app opened between association and DHCP, don't depend on another
            // default-route change (the default route can stay on cellular throughout).
            let deadline = ContinuousClock.now + .seconds(15)
            while automatic, current == name, ReceiverConfiguration.wifiIPv4Address() == nil,
                  !Task.isCancelled, appActive, ContinuousClock.now < deadline {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                current = await DashWiFi.currentSSID()
            }
            guard !Task.isCancelled, !isRunning, !isJoiningWiFi,
                  !automatic || (appActive && name == ssid.trimmingCharacters(in: .whitespaces)) else { return }
            if let current, DashWiFi.matches(current, target: name.isEmpty ? nil : name),
               ReceiverConfiguration.wifiIPv4Address() != nil {
                adopt(current)
                launch(currentSSID: current)
                return
            }
            // A dash whose Wi-Fi has another name (not every bike's is ZT_…): its gateway answers
            // on the dash's port, which home Wi-Fi does not.
            if name.isEmpty || current == nil,
               ReceiverConfiguration.wifiIPv4Address() != nil, await DashWiFi.gatewayIsDash() {
                guard !Task.isCancelled, !isRunning, !isJoiningWiFi else { return }
                EventLog.record("CARPLAY", "Wi-Fi \(current ?? "(name unknown)") answers as a dash; starting on it.")
                if let current { adopt(current) }
                launch(currentSSID: current)
                return
            }
            guard !Task.isCancelled else { return }
            if automatic {
                EventLog.record("CARPLAY", "Not auto-starting: the phone is on \(current.map { "Wi-Fi \($0)" } ?? "no Wi-Fi"), not the dash's.")
                return
            }
            EventLog.record("CARPLAY", "The phone is on \(current.map { "Wi-Fi \($0)" } ?? "no Wi-Fi"); joining the dash first.")
            connectWiFi(startAfterwards: true)
        }
    }

    private func launch(currentSSID: String?) {
        guard !isRunning else { return }
        guard let identity else {
            EventLog.record("CARPLAY", "Cannot start receiver: MFi identity is not available.")
            phase = .failed(identityMessage)
            return
        }
        do {
            try verifyIdentityBeforeStart(identity)
        } catch {
            EventLog.record("CARPLAY", "Receiver start blocked: MFi key does not match leaf certificate (\(error.localizedDescription)).")
            phase = .failed(String(localized: "ไม่สามารถเริ่มการเชื่อมต่อได้"))
            return
        }
        Analytics.signal("carplay.start")
        guard let address = ReceiverConfiguration.wifiIPv4Address() else {
            // Not on any Wi-Fi: with the dash's details saved, join it first, then start.
            if !ssid.trimmingCharacters(in: .whitespaces).isEmpty, !password.isEmpty {
                connectWiFi(startAfterwards: true)
            } else {
                phase = .failed(String(localized: "ต่อ Wi-Fi ของรถก่อน"))
            }
            return
        }
        let defaults = UserDefaults.standard
        let profile = DashProfile.byID(SharedStore.profileID)
        var config = ReceiverConfiguration(address: address, ssid: ssid.trimmingCharacters(in: .whitespaces),
                                           password: password, deviceID: ReceiverConfiguration.persistentDeviceID())
        let sizes = CarPlayPictureSize.plan(dashArea: defaults.array(forKey: Self.dashAreaKey) as? [Int],
                                            fallbackWidth: profile.fallbackWidth, fallbackHeight: profile.fallbackHeight)
        config.width = sizes.carPlay.width
        config.height = sizes.carPlay.height
        config.rightHandDrive = defaults.bool(forKey: Self.rhdKey)
        config.bottomStatusBar = defaults.bool(forKey: Self.bottomBarKey)
        if CarPlayVehicleButton.isEnabled {
            config.oemIconPNG = CarPlayVehicleButton.iconPNG()
            config.oemIconLabel = CarPlayVehicleButton.label
        }
        do { try config.validate() } catch {
            phase = .failed(error.localizedDescription)
            return
        }
        guard !needsWiFiPassword else {
            EventLog.record("CARPLAY", "Start blocked: no password for secured Wi-Fi \(config.ssid).")
            phase = .failed(Self.passwordRequiredMessage)
            return
        }
        defaults.set(config.ssid, forKey: Self.ssidKey)
        if !config.password.isEmpty { try? WiFiCredentials.save(config.password, for: config.ssid) }

        let passthrough = defaults.bool(forKey: Self.passthroughKey)
        EventLog.record("CARPLAY", "Starting: \(config.width)x\(config.height) @ \(config.maxFPS), \(passthrough ? "passthrough" : "re-encoded") to the dash, profile \(profile.id), Wi-Fi \(DashLocator.wifiAddressDescription()), password \(config.password.isEmpty ? "empty" : "\(config.password.utf8.count) chars"), secured \(wifiIsSecure.map(String.init) ?? "unknown"), on Wi-Fi \(currentSSID ?? "unknown") (dash \(config.ssid)), \(Self.deviceDescription).")
        guard startDash(profile: profile, width: config.width, height: config.height,
                        encodeWidth: sizes.dash.width, encodeHeight: sizes.dash.height, passthrough: passthrough) else {
            phase = .failed(String(localized: "เริ่มตัวเข้ารหัสภาพไม่ได้"))
            return
        }

        // Start the silent, mixing keep-alive in the foreground before starting the receiver.
        keepAlive.onLog = { EventLog.record("CARPLAY", $0) }
        keepAlive.start()
        startLocation()
        trips.begin()
        ScreenAwake.hold("carplay")
        startReceiver(config, identity: identity)
        applyAppearance(systemDark: UITraitCollection.current.userInterfaceStyle == .dark)
        statusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateStatus() }
        }
    }

    /// Replace just the iPhone session. EasyConn, the handlebar, keep-alive and trip stay up.
    private func startReceiver(_ config: ReceiverConfiguration, identity: AccessoryIdentity) {
        receiverConfiguration = config
        hasEventChannel = false
        probe.stop()
        surface.reset()
        phase = .starting(String(localized: "กำลังเริ่ม CarPlay"))

        let run = UUID()
        startupID = run
        receiver.onListening = { [weak self] port in
            guard let self, self.startupID == run, self.isRunning else { return }
            var live = config
            live.port = port
            self.probe.start(configuration: live, identity: identity)
        }
        receiver.start(configuration: config, identity: identity)
    }

    /// Day/night on the CarPlay UI. Setting 0 follows the phone's own appearance (`systemDark`),
    /// 1 forces day, 2 forces night. Call again when the setting or the phone's appearance changes.
    func applyAppearance(systemDark: Bool) {
        guard isRunning else { return }
        let night: Bool
        switch UserDefaults.standard.integer(forKey: Self.appearanceKey) {
        case 1: night = false
        case 2: night = true
        default: night = systemDark
        }
        receiver.setNightMode(night)
    }

    /// An iPhone shows CarPlay in one place only: this one ends for CarPlay on the dash itself
    /// (DashCarPlay). True when there was something to end.
    static func makeWay() -> Bool {
        guard let current, current.isRunning || current.isJoiningWiFi || current.startCheck != nil else { return false }
        EventLog.record("CARPLAY", "Making way for CarPlay on the dash itself.")
        current.stop()
        return true
    }

    func stop() {
        guard isRunning || isJoiningWiFi || startCheck != nil else { return }
        riderStopped = true
        startCheck?.cancel()
        startCheck = nil
        if isJoiningWiFi {
            wifiJoin?.cancel()
            wifiJoin = nil
            wifiRejoin = nil
            wifiMessage = ""
            phase = .idle
            EventLog.record("CARPLAY", "Wi-Fi join cancelled by rider.")
            return
        }
        guard isRunning else { return }
        EventLog.record("CARPLAY", "Stopped after \(dash?.framesPushed ?? 0) frames to the dash.")
        tearDown()
        phase = .idle
    }

    /// iOS blocked or removed the private transport the in-app receiver needs, rather than just
    /// failing to connect: Apple did this in iOS 27.4. CarPlay on the dash works regardless.
    private static func isTransportBlocked(_ text: String) -> Bool {
        text.contains("CoreAccessories refused") || text.contains("private transport")
            || text.contains("ACCTransportClient is unavailable")
            || text.contains("transport methods are unavailable")
    }

    private func fail(_ text: String) {
        guard isRunning, !isJoiningWiFi else { return }
        EventLog.record("CARPLAY", "Failed: \(text)")
        tearDown()
        if Self.isTransportBlocked(text) {
            // Apple shut the private CoreAccessories transport in iOS 27.4, so the in-app receiver
            // cannot run. CarPlay on the dash (DashCarPlay) talks to the iPhone as a normal MFi
            // accessory and does not need it.
            transportBlocked = true
            phase = .failed(String(localized: "iOS \(UIDevice.current.systemVersion) ปิดการรับ CarPlay แบบนี้ในแอป ให้ใช้ \"CarPlay บนจอรถ\" ที่รันบนจอโดยตรงแทน"))
            return
        }
        if text.hasPrefix(SameDeviceProbe.unavailableMessage) {
            // iOS itself said no: CarPlay is switched off on this iPhone (Screen Time), not a Wi-Fi problem.
            phase = .failed(String(localized: "iPhone เครื่องนี้ปิด CarPlay ไว้: เปิดที่ ตั้งค่า › เวลาหน้าจอ › การจำกัดเนื้อหาและความเป็นส่วนตัว › แอปและคุณสมบัติที่อนุญาต › CarPlay แล้วลองใหม่"))
            return
        }
        // iOS never connecting back almost always means the Wi-Fi password does not match.
        phase = .failed(text.hasPrefix("No CarPlay control connection")
            ? String(localized: "iPhone ไม่เปิด CarPlay: ตรวจรหัส Wi-Fi ของรถให้ตรงกับที่ใช้ต่อ \(String(describing: ssid)) แล้วลองใหม่")
            : text)
    }

    private func tearDown() {
        startupID = UUID()
        receiverConfiguration = nil
        hasEventChannel = false
        recovery = CarPlayLinkRecovery()
        statusTimer?.invalidate()
        statusTimer = nil
        receiver.onListening = nil
        sink.set(dash: nil, transcoder: nil)
        probe.stop()
        receiver.stop()
        transcoder?.stop()
        transcoder = nil
        dash?.stop()
        dash = nil
        handlebar?.stop()
        handlebar = nil
        handlebarRouter.reset()
        keepAlive.stop()
        locationManager.stopUpdatingLocation()
        locationManager.allowsBackgroundLocationUpdates = false
        trips.end()
        surface.reset()
        ScreenAwake.hold("carplay", false)
        dashState = .idle
        dashMessage = ""
        framesSent = 0
    }

    func press(_ control: CarPlayControl) {
        receiver.press(control)
    }

    // MARK: Dash

    /// `width`x`height` is CarPlay's screen; `encodeWidth`x`encodeHeight` (multiples of 16) the
    /// picture re-encoded for the dash.
    private func startDash(profile: DashProfile, width: Int, height: Int,
                           encodeWidth: Int, encodeHeight: Int, passthrough: Bool) -> Bool {
        let dash: DashSession
        if passthrough {
            dash = DashSession(profile: profile,
                               options: DashSession.Options(passthrough: true, captureWidth: width, captureHeight: height)) {
                EventLog.record("DASH", $0)
            }
        } else {
            let log: (String) -> Void = { EventLog.record("TRANSCODE", $0) }
            guard let transcoder = CarPlayTranscoder(width: encodeWidth, height: encodeHeight, log: log)
                    ?? CarPlayTranscoder(width: profile.fallbackWidth, height: profile.fallbackHeight, log: log) else {
                EventLog.record("TRANSCODE", "Could not start the encoder at \(encodeWidth)x\(encodeHeight) or \(profile.fallbackWidth)x\(profile.fallbackHeight).")
                return false
            }
            dash = DashSession(profile: profile) { EventLog.record("DASH", $0) }
            transcoder.onAccessUnit = { [weak dash] in dash?.push($0) }
            transcoder.onNeedKeyFrame = { [weak self] in self?.receiver.requestKeyFrame(reason: $0) }
            transcoder.start()
            self.transcoder = transcoder
        }
        dash.onEvent = { [weak self, weak dash] event in
            DispatchQueue.main.async { [weak self, weak dash] in
                guard let self, let dash, self.dash === dash else { return }
                switch event {
                case let .state(newState, text):
                    self.dashChanged(newState, text)
                case let .videoArea(width, height):
                    guard let transcoder = self.transcoder else { return }
                    // Next time CarPlay is drawn in the dash's shape, so the picture fills it.
                    UserDefaults.standard.set([width, height], forKey: Self.dashAreaKey)
                    transcoder.resize(width: width, height: height)
                case .linkUp:
                    self.updateStatus()
                    fallthrough
                case .streamStart, .needKeyFrame:
                    if let transcoder = self.transcoder { transcoder.requestKeyFrame() }
                    else { self.receiver.requestKeyFrame(reason: "dash needs a key frame") }
                case let .button(code, type):
                    self.dashButton(code: code, type: type)
                }
            }
        }
        self.dash = dash
        sink.set(dash: dash, transcoder: transcoder)
        dash.start()
        startHandlebar()
        return true
    }

    /// MOD / SET read by zt_keyd (Settings › Handlebar buttons) drive CarPlay as the rider set
    /// them, except while the dash shows its own settings. Every press is logged, used or not.
    private func startHandlebar() {
        handlebar?.stop()
        handlebar = nil
        handlebarRouter.reset()
        guard HandlebarKeys.isInstalled else { return }
        let router = handlebarRouter
        router.onAction = { [weak self] button, gesture, action in
            guard let self else { return }
            guard let control = action.control else {
                EventLog.record("DASH", "Handlebar \(button.rawValue) \(gesture.rawValue): not used in CarPlay.")
                return
            }
            EventLog.record("DASH", "Handlebar \(button.rawValue) \(gesture.rawValue) -> CarPlay \(control.rawValue)")
            self.receiver.press(control)
        }
        router.onIgnored = { key, reason in
            EventLog.record("DASH", "Handlebar \(key.button.rawValue) \(key.press.rawValue) ignored: \(reason).")
        }
        // joystick bikes: the joystick stays the dash's until the rider takes it (OK held)
        router.usesControlMode = HandlebarMapping.joystick
        router.onControlMode = { on in
            EventLog.record("DASH", "Joystick \(on ? "works CarPlay" : "back to the dash").")
        }
        router.onLeftToDash = { button, gesture in
            EventLog.record("DASH", "Handlebar \(button.rawValue) \(gesture.rawValue): left to the dash (CarPlay control off).")
        }
        let client = DashKeyClient()
        let feed = BikeDataFeed()   // the odometer and tyres come along on the same connection
        client.onLink = { link in EventLog.record("DASH", "Handlebar buttons: \(link)") }
        client.onMessage = { message in
            if case let .mode(mode) = message { EventLog.record("DASH", "Dash page \(mode)") }
            feed.receive(message)
            router.receive(message)
        }
        client.start()
        handlebar = client
    }

    /// A handlebar key the dash forwarded (MOD / SET on the 368G) drives CarPlay's knob. Every key
    /// is logged, mapped or not, so a ride log shows which codes this dash really sends.
    private func dashButton(code: Int, type: Int) {
        guard let control = CarPlayControl(dashKey: code, press: type) else {
            EventLog.record("DASH", "Handlebar key \(code) type \(type): no CarPlay action.")
            return
        }
        EventLog.record("DASH", "Handlebar key \(code) type \(type) -> CarPlay \(control.rawValue)")
        receiver.press(control)
    }

    private func dashChanged(_ state: BroadcastState, _ text: String) {
        guard isRunning else { return }
        if state != dashState { EventLog.record("STATE", "\(state.rawValue): \(text)") }
        dashState = state
        dashMessage = text
        if state == .reconnecting, recovery.linkLost() {
            transcoder?.setDashConnected(false)
            // A second power-off during negotiation must not let the probe's timeout end the ride.
            if !hasEventChannel {
                startupID = UUID()
                probe.stop()
                receiver.stop()
            }
        }
    }

    private func updateStatus() {
        guard let dash else { return }
        framesSent = dash.framesPushed
        guard dash.isLinkUp, var config = receiverConfiguration, let identity else { return }
        let action = recovery.linked(hasEventChannel: hasEventChannel, receiverAddress: config.address,
                                     wifiAddress: ReceiverConfiguration.wifiIPv4Address,
                                     keyFrames: sink.sourceKeyFrames, now: ProcessInfo.processInfo.systemUptime)
        switch action {
        case .none:
            break
        case .requestKeyFrame:
            transcoder?.setDashConnected(true)
            receiver.requestKeyFrame(reason: "dash reconnected")
        case let .restartReceiver(address):
            EventLog.record("CARPLAY", "Dash reconnected without live CarPlay video; restarting the receiver.")
            config.address = address
            transcoder?.setDashConnected(true)
            startReceiver(config, identity: identity)
        }
    }

    // MARK: Video

    private func show(_ data: Data, codec: VideoCodec) {
        guard isRunning else { return }
        // In the background nothing is on screen: skip the decoding work (the dash is fed
        // separately and keeps going).
        guard appActive else { return }
        do {
            try surface.enqueue(accessUnit: data, codec: codec)
            if case .starting = phase {
                phase = .running
                EventLog.record("CARPLAY", "CarPlay picture on the phone.")
            }
        } catch {
            EventLog.record("CARPLAY", "Phone view: \(error.localizedDescription)")
        }
    }

    private func becameActive() {
        if #available(iOS 18.0, *) { CarPlayRemoteActivity.shared.startIfNeeded() }
        guard !isJoiningWiFi else { return }
        if !isRunning {
            riderStopped = false
            if ssid.isEmpty { detectWiFi() }
            else { attemptAutoStart() }
            return
        }
        surface.resumeAfterBackground(skippedFrames: true)
        receiver.requestKeyFrame(reason: "app back in front")
    }

    // MARK: Location (rides, and staying alive behind the lock screen)

    private func startLocation() {
        if locationManager.authorizationStatus == .notDetermined { locationManager.requestWhenInUseAuthorization() }
        locationManager.allowsBackgroundLocationUpdates = true
        locationManager.showsBackgroundLocationIndicator = true
        locationManager.startUpdatingLocation()
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            guard self.isRunning else { return }
            for location in locations { self.trips.add(location) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        EventLog.record("CARPLAY", "Location error: \(error.localizedDescription)")
    }
}

/// The receiver queue's side of CarPlayDash: hands each CarPlay access unit to the dash and, with
/// at most 12 waiting, to the phone's view (then it skips to the next key frame).
private final class VideoSink {
    var onLocal: ((Data, VideoCodec) -> Void)?
    var onBehind: (() -> Void)?

    private let lock = NSLock()
    private var dash: DashSession? // guarded by `lock`
    private var transcoder: CarPlayTranscoder? // guarded by `lock`
    private var localInFlight = 0 // guarded by `lock`
    private var localSkipping = false // guarded by `lock`

    private var keyFrames = 0 // guarded by the lock

    /// Count actual iPhone IDRs even when the phone is locked. The encoder's 20 fps
    /// output and the dash's frame counter both advance on a still picture.
    var sourceKeyFrames: Int {
        lock.lock(); defer { lock.unlock() }
        return keyFrames
    }

    func set(dash: DashSession?, transcoder: CarPlayTranscoder?) {
        lock.lock()
        self.dash = dash
        self.transcoder = transcoder
        localInFlight = 0
        localSkipping = false
        keyFrames = 0
        lock.unlock()
    }

    /// Receiver queue.
    func received(_ data: Data, codec: VideoCodec, keyframe: Bool) {
        lock.lock()
        let dash = dash, transcoder = transcoder
        if keyframe { keyFrames += 1 }
        var show = true
        var behind = false
        if dash == nil {
            show = false
        } else if localSkipping {
            if keyframe, localInFlight < 6 { localSkipping = false } else { show = false }
        } else if localInFlight >= 12, !keyframe {
            localSkipping = true
            show = false
            behind = true
        }
        if show { localInFlight += 1 }
        lock.unlock()

        if let transcoder { transcoder.append(data, keyframe: keyframe) }
        else { dash?.push(data) }
        if behind { onBehind?() }
        guard show else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.localInFlight = max(0, self.localInFlight - 1); self.lock.unlock()
            self.onLocal?(data, codec)
        }
    }
}
