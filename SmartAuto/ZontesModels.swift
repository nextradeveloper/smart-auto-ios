import Foundation
import UIKit

struct ZontesSession: Codable, Equatable {
    let account: String
    let userCode: String
    let signCode: String
    let accessToken: String
    let tokenTime: String
    let carCode: String
    let mcuID: String
    let imsi: String
    let isOwner: Bool
}

struct VehicleLocation: Equatable {
    let latitude: Double
    let longitude: Double
}

struct VehicleSnapshot: Equatable {
    let carCode: String
    let mcuID: String
    let name: String
    let remarkName: String
    let imageURL: URL?
    let isOnline: Bool
    let isLocked: Bool?
    let fuelPercent: Int?
    let rangeKilometers: Int?
    let batteryVoltage: Double?
    let frontTireKPa: Int?
    let rearTireKPa: Int?
    let maintenanceKilometers: Int?
    let satelliteCount: Int?
    let updatedAt: String
    let location: VehicleLocation?
}

/// One model and colour sold in Thailand, with the official catalog's artwork for it.
struct MotorStyle: Identifiable, Equatable, Codable {
    let itemCode: String
    let name: String
    let category: String
    let imageURL: URL
    let thumbnailURL: URL?
    /// The official catalog's file name for `imageURL`, which the account's own artwork uses.
    /// Styles saved by earlier versions point at the catalog itself and leave it out.
    var sourceFile: String?
    /// Every picture the catalog has for this colour, by name: index, small, name, top-view,
    /// car-light, cornering-lamp, pressure-front-alert, pressure-rear-alert, app-component.
    var images: [String: URL]?

    var id: String { itemCode }

    /// The catalog file name to compare with the account's artwork.
    var artworkFile: String { sourceFile ?? imageURL.lastPathComponent }
}

struct MotorCategory: Identifiable, Equatable {
    let name: String
    let styles: [MotorStyle]

    var id: String { name }
}

enum VehicleCommand: String, Identifiable, CaseIterable {
    case lock
    case unlock
    case find
    case seat
    case fuelLid

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lock: return String(localized: "ล็อกรถ")
        case .unlock: return String(localized: "ปลดล็อกรถ")
        case .find: return String(localized: "ค้นหารถ")
        case .seat: return String(localized: "เปิดเบาะ")
        case .fuelLid: return String(localized: "เปิดฝาถังน้ำมัน")
        }
    }

    var systemImage: String {
        switch self {
        case .lock: return "lock.fill"
        case .unlock: return "lock.open.fill"
        case .find: return "location.fill"
        case .seat: return Self.seatSymbol
        case .fuelLid: return "fuelpump.fill"
        }
    }

    /// SF Symbols has no motorcycle seat; the car seat reads closest.
    private static let seatSymbol = UIImage(systemName: "carseat.right.fill") != nil ? "carseat.right.fill" : "chair.fill"
}

enum ZontesError: LocalizedError, Equatable {
    case invalidResponse
    case message(String)
    case missingVehicle
    case authenticationRequired
    case invalidVehicleKey
    case commandTimedOut
    case commandRejected
    case commandConnectionClosed
    case bluetoothPasswordRejected

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return String(localized: "เซิร์ฟเวอร์ตอบกลับในรูปแบบที่ไม่รองรับ")
        case let .message(message):
            return message
        case .missingVehicle:
            return String(localized: "บัญชีนี้ยังไม่มีรถที่พร้อมใช้งาน")
        case .authenticationRequired:
            return String(localized: "เซสชันใช้ไม่ได้ กรุณาเข้าสู่ระบบอีกครั้ง")
        case .invalidVehicleKey:
            return String(localized: "ข้อมูลยืนยันตัวรถไม่ครบ จึงยังส่งคำสั่งไม่ได้")
        case .commandTimedOut:
            return String(localized: "รถไม่ตอบรับคำสั่งภายในเวลาที่กำหนด กรุณาตรวจสัญญาณแล้วลองใหม่")
        case .commandRejected:
            return String(localized: "รถปฏิเสธคำสั่ง กรุณารีเฟรชสถานะรถแล้วลองใหม่")
        case .commandConnectionClosed:
            return String(localized: "การเชื่อมต่อระบบควบคุมรถถูกตัดก่อนรถตอบรับ")
        case .bluetoothPasswordRejected:
            return String(localized: "รถไม่รับรหัส Bluetooth ที่ลองแล้ว กรอกรหัส 6 หลักที่เจ้าของตั้งไว้ตอนผูกรถในแอป ZONTES Smart หรือสแกน QR แชร์รถจากแอปนั้น")
        }
    }
}
