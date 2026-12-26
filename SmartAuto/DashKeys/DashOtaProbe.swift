import Network
import SwiftUI

// Hidden service tool, reached by tapping the Account footer seven times. It checks, SAFELY,
// whether a dash exposes the factory Wi-Fi OTA receiver on port 8081 and accepts our handshake.
// It sends ONLY the start packet (type 5) with the 2-byte token from the dash's pairing QR, reads
// the one reply, and disconnects. No file is sent, so nothing is written or flashed on the dash.
// Wire format decoded from the official app: [len:2 BE][type:1][payload][jyw:2]; start = 00 01 05 jyw.
// The dash answers reply[2] = 1 (ready), 2 (+ 500 = refused), or stays silent.

enum DashOtaProbe {
    enum Outcome {
        case ready            // channel + token correct: the dash accepted the handshake
        case rejected         // the dash refused the handshake (usually a wrong token)
        case silent           // port open but no reply
        case portClosed       // nothing is listening on 8081 (not in the update screen, or no such door)
        case localNetworkDenied
        case cannotReach      // not on the dash Wi-Fi, or the dash is unreachable
    }

    /// `jyw` is the 2-byte token from the dash pairing QR (machinetype's first two characters).
    static func check(host: String, jyw: [UInt8], port: UInt16 = 8081,
                      timeout: TimeInterval = 8) async -> Outcome {
        guard jyw.count == 2, let nwPort = NWEndpoint.Port(rawValue: port) else { return .cannotReach }
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(timeout)
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort,
                                      using: ClusterShell.parameters(tcp))
        let queue = DispatchQueue(label: "smartauto.ota-probe")      // serial: every handler below runs here
        final class Once { var fired = false }
        let once = Once()

        return await withCheckedContinuation { cont in
            func finish(_ outcome: Outcome) {
                if once.fired { return }
                once.fired = true
                connection.cancel()
                cont.resume(returning: outcome)
            }
            queue.asyncAfter(deadline: .now() + timeout + 1) { finish(.silent) }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let start = Data([0x00, 0x01, 0x05, jyw[0], jyw[1]])   // handshake only; no file data
                    connection.send(content: start, completion: .contentProcessed { error in
                        if error != nil { finish(.cannotReach); return }
                        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { data, _, _, error in
                            guard let data, data.count > 2 else {
                                finish(error == nil ? .silent : .cannotReach); return
                            }
                            let b = [UInt8](data)
                            switch b[2] {
                            case 1: finish(.ready)
                            case 2 where b.count >= 5 && (Int(b[3]) << 8 | Int(b[4])) == 500: finish(.rejected)
                            default: finish(.silent)
                            }
                        }
                    })
                case .waiting(.posix(.ECONNREFUSED)), .failed(.posix(.ECONNREFUSED)):
                    finish(.portClosed)
                case .waiting:
                    // A denied Local Network permission surfaces here as "network down".
                    if connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
                        finish(.localNetworkDenied)
                    }
                case .failed:
                    finish(.cannotReach)
                case .cancelled:
                    finish(.silent)
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }
}

/// The dash pairing QR, parsed exactly as the official app does (& separated fields).
struct DashPairingQR {
    var ssid = ""
    var password = ""
    var machineType = ""
    var jyw: [UInt8]? { machineType.count >= 2 ? Array(machineType.prefix(2).utf8) : nil }

    init?(_ text: String) {
        for part in text.split(separator: "&") {
            let p = String(part)
            if let v = DashPairingQR.after(p, "ssid=") { ssid = v }
            else if let v = DashPairingQR.after(p, "pwd=") { password = v }
            else if let v = DashPairingQR.after(p, "machinetype=") { machineType = v }
        }
        if ssid.isEmpty && machineType.isEmpty { return nil }
    }

    private static func after(_ s: String, _ key: String) -> String? {
        guard let r = s.range(of: key) else { return nil }
        return String(s[r.upperBound...])
    }
}

struct DashOtaProbeView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var host = HandlebarKeys.dashHost
    @State private var token = ""                 // 2 chars (jyw)
    @State private var ssid = ""
    @State private var scanning = false
    @State private var busy = false
    @State private var verdict: (text: String, ok: Bool)?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(verbatim: "ตรวจช่องอัปเดต 8081 ของจอ ส่งแค่สัญญาณจับมือ ไม่ส่งไฟล์ ไม่เขียนอะไรลงจอ ปลอดภัย")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Button { scanning = true } label: {
                        Label { Text(verbatim: "สแกน QR จับคู่ที่จอ") } icon: { Image(systemName: "qrcode.viewfinder") }
                    }
                    if !ssid.isEmpty {
                        LabeledContent { Text(verbatim: ssid) } label: { Text(verbatim: "Wi-Fi จอ") }
                    }
                    HStack {
                        Text(verbatim: "รหัส (jyw)")
                        Spacer()
                        TextField(text: $token, prompt: Text(verbatim: "AB")) { Text(verbatim: "jyw") }
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .frame(maxWidth: 80)
                    }
                    LabeledContent { Text(verbatim: host) } label: { Text(verbatim: "ที่อยู่จอ") }
                } footer: {
                    Text(verbatim: "ต่อ iPhone เข้า Wi-Fi ของจอก่อน แล้วสแกน QR เพื่อดึงรหัส")
                }
                Section {
                    Button {
                        Task { await run() }
                    } label: {
                        HStack {
                            if busy { ProgressView().controlSize(.small) }
                            Text(verbatim: "ตรวจช่อง 8081")
                        }
                    }
                    .disabled(busy || token.count < 2)
                }
                if let verdict {
                    Section {
                        Label { Text(verbatim: verdict.text) } icon: {
                            Image(systemName: verdict.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(verdict.ok ? .green : .orange)
                        }
                    }
                }
            }
            .navigationTitle(Text(verbatim: "ช่าง · OTA 8081"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Text(verbatim: "ปิด") }
                }
            }
            .sheet(isPresented: $scanning) {
                NavigationStack {
                    QRCameraView { code in
                        scanning = false
                        if let qr = DashPairingQR(code) {
                            ssid = qr.ssid
                            if let j = qr.jyw { token = String(decoding: j, as: UTF8.self) }
                        }
                    }
                    .ignoresSafeArea()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button { scanning = false } label: { Text(verbatim: "ยกเลิก") }
                        }
                    }
                }
            }
        }
    }

    private func run() async {
        busy = true; verdict = nil
        let jyw = Array(token.prefix(2).utf8)
        let outcome = await DashOtaProbe.check(host: host, jyw: jyw)
        busy = false
        switch outcome {
        case .ready:
            verdict = ("READY — ช่องทางและรหัสถูก จอรับสัญญาณจับมือแล้ว (ไม่ได้ส่งไฟล์ ปลอดภัย)", true)
        case .rejected:
            verdict = ("จอปฏิเสธ (500) — มักเพราะรหัส jyw ผิด ลองสแกน QR ใหม่", false)
        case .silent:
            verdict = ("พอร์ตเปิดแต่จอเงียบ — มักเพราะรหัสผิด หรือยังไม่ได้เข้าหน้าอัปเดตที่จอ", false)
        case .portClosed:
            verdict = ("8081 ยังไม่เปิด — เข้าเมนูจับคู่/อัปเดตที่จอก่อน", false)
        case .localNetworkDenied:
            verdict = ("เปิดสิทธิ์เครือข่ายภายใน (Local Network) ให้ Smart Auto ในการตั้งค่า iPhone", false)
        case .cannotReach:
            verdict = ("ต่อจอไม่ได้ — เช็กว่า iPhone ต่อ Wi-Fi ของจออยู่", false)
        }
    }
}
