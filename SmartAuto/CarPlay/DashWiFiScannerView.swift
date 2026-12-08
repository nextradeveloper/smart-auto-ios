import AVFoundation
import PhotosUI
import SwiftUI
import UIKit

/// Reads the dash's Wi-Fi QR code (name and password) with the camera or from a saved picture.
struct DashWiFiScannerView: View {
    let onScanned: (DashWiFiCode) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var cameraReady: Bool?
    @State private var photo: PhotosPickerItem?
    @State private var error: String?
    @State private var rejected: String?
    @State private var finished = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    viewfinder
                        .frame(maxWidth: .infinity)
                        .aspectRatio(1, contentMode: .fit)
                        .background(AppTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 16))

                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }

                    PhotosPicker(selection: $photo, matching: .images) {
                        Label("เลือกรูป QR Code จากคลังภาพ", systemImage: "photo.on.rectangle")
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(.bordered)
                    .tint(AppTheme.accent)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("สแกน QR Code ของ Wi-Fi ที่จอรถแสดง (หน้าเชื่อมต่อมือถือหรือกล้องรถ) แอปจะอ่านชื่อและรหัส แล้วต่อ Wi-Fi ให้เอง")
                        Text("ทำครั้งเดียว iPhone จะจำ Wi-Fi ของรถไว้ ครั้งต่อไปเปิดรถแล้ว CarPlay จะเริ่มเอง")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(24)
            }
            .background(AppTheme.background.ignoresSafeArea())
            .navigationTitle("สแกน QR Wi-Fi ของรถ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("ปิด") { dismiss() }
                }
            }
            .task { await checkCamera() }
            .onChange(of: photo) { item in
                guard let item else { return }
                photo = nil
                Task { await read(item) }
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var viewfinder: some View {
        switch cameraReady {
        case nil:
            ProgressView()
        case true?:
            QRCameraView { text in handle(text) }
                .overlay {
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(AppTheme.accent, lineWidth: 3)
                        .padding(48)
                        .allowsHitTesting(false)
                }
                .accessibilityLabel("กล้องสำหรับสแกน QR Code")
        case false?:
            VStack(spacing: 12) {
                Image(systemName: "camera.fill").font(.largeTitle).foregroundStyle(.secondary)
                Text("ใช้กล้องไม่ได้ เปิดสิทธิ์กล้องให้ Smart Auto หรือเลือกรูปจากคลังภาพ")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                Button("เปิดการตั้งค่า") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.bordered)
            }
            .padding(24)
        }
    }

    private func checkCamera() async {
        guard AVCaptureDevice.default(for: .video) != nil else { cameraReady = false; return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: cameraReady = true
        case .notDetermined: cameraReady = await AVCaptureDevice.requestAccess(for: .video)
        default: cameraReady = false
        }
    }

    /// The camera reports the same code many times a second; a rejected one is reported once.
    private func handle(_ text: String) {
        guard !finished, text != rejected else { return }
        do {
            finish(try DashWiFiCode.parse(text))
        } catch {
            rejected = text
            self.error = error.localizedDescription
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    private func read(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self),
              let texts = qrCodeTexts(inImage: data)
        else {
            error = String(localized: "เปิดรูปนี้ไม่ได้ กรุณาเลือกรูปอื่น")
            return
        }
        guard !texts.isEmpty else {
            error = String(localized: "ไม่พบ QR Code ในรูปนี้ ลองครอปให้เห็น QR ชัด ๆ แล้วเลือกใหม่")
            return
        }
        if let code = texts.lazy.compactMap({ try? DashWiFiCode.parse($0) }).first {
            finish(code)
        } else {
            error = DashWiFiCode.invalidCode.localizedDescription
        }
    }

    private func finish(_ code: DashWiFiCode) {
        guard !finished else { return }
        finished = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onScanned(code)
        dismiss()
    }
}
