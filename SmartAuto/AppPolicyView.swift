import SwiftUI

struct PolicySection: Identifiable {
    let title: String
    let text: String
    var id: String { title }

    init(_ title: String, _ text: String) {
        self.title = title
        self.text = text
    }
}

/// The same offline documents are available before login and from the account tab.
enum AppPolicy: String, CaseIterable, Identifiable {
    case terms, privacy, security

    var id: String { rawValue }

    var title: String {
        switch self {
        case .terms: return String(localized: "เงื่อนไขการใช้แอป")
        case .privacy: return String(localized: "ความเป็นส่วนตัวและข้อมูล")
        case .security: return String(localized: "ความปลอดภัย")
        }
    }

    var shortTitle: String {
        switch self {
        case .terms: return String(localized: "เงื่อนไข")
        case .privacy: return String(localized: "ความเป็นส่วนตัว")
        case .security: return String(localized: "ความปลอดภัย")
        }
    }

    var symbol: String {
        switch self {
        case .terms: return "doc.text"
        case .privacy: return "hand.raised"
        case .security: return "lock.shield"
        }
    }

    /// Shown in the terms and on the login screen.
    static let affiliationNotice = String(localized: "Smart Auto เป็นแอปอิสระ ไม่ได้เป็นของ ไม่ได้รับการรับรอง และไม่มีความเกี่ยวข้องกับ Apple Inc. หรือ ZONTES หรือบริษัทในเครือ Apple, iPhone, iOS และ CarPlay เป็นเครื่องหมายการค้าของ Apple Inc. ZONTES เป็นเครื่องหมายการค้าของเจ้าของ ชื่อเหล่านี้ใช้เพื่อระบุอุปกรณ์ที่แอปทำงานด้วยเท่านั้น")

    /// Riding warning shown once before the main screen, and again whenever its version is bumped.
    static let ridingWarningVersion = 1
    static let ridingWarningPoints: [(symbol: String, text: String)] = [
        ("eye", String(localized: "มองถนนเสมอ อย่าดูหรือแตะโทรศัพท์ขณะขี่ ตั้งค่าจอรถ เพลง และจุดหมายก่อนออกรถ")),
        ("hand.raised", String(localized: "ถ้าต้องใช้แอป ให้จอดรถในที่ปลอดภัยก่อน")),
        ("exclamationmark.triangle", String(localized: "ความเร็ว ความเร็วจำกัด แผนที่ และการแจ้งเตือนอาจผิดหรือช้า ให้ยึดป้ายจราจร สภาพถนน และเครื่องวัดของรถ")),
        ("lock.open", String(localized: "ตรวจรถและรอบตัวก่อนสั่งล็อก ปลดล็อก หรือเปิดเบาะ และดูผลที่ตัวรถทุกครั้ง")),
        ("checkmark.shield", String(localized: "ปฏิบัติตามกฎหมายจราจรเรื่องการใช้โทรศัพท์และอุปกรณ์ขณะขับขี่ในพื้นที่ของคุณ")),
    ]

    var sections: [PolicySection] {
        switch self {
        case .terms:
            return [
                .init(String(localized: "แอปนี้ไม่ใช่แอปทางการ"), AppPolicy.affiliationNotice),
                .init(String(localized: "การเชื่อมต่อบัญชี"), String(localized: "ใช้บัญชี ZONTES Smart ของคุณ หรือบัญชีที่คุณได้รับอนุญาตให้ใช้งาน การเข้าสู่ระบบจะส่งข้อมูลยืนยันบัญชีไปยังบริการของ ZONTES เพื่อดึงข้อมูลรถ โดยบริการของ ZONTES มีเงื่อนไขและนโยบายของตนเอง หากเชื่อมรถด้วย QR Code แอปจะเก็บรหัสรถจาก QR (PKE Code และ MCU ID) ไว้ใน iOS Keychain เพื่อสั่งรถผ่าน Bluetooth โดยไม่ส่งรหัสนี้ไปยังเซิร์ฟเวอร์ใด")),
                .init(String(localized: "การควบคุมรถ"), String(localized: "ส่งคำสั่งเฉพาะรถที่คุณมีสิทธิ์ควบคุม ตรวจสอบรถและบริเวณโดยรอบก่อนล็อก ปลดล็อก เปิดเบาะ หรือเปิดฝาถังน้ำมัน")),
                .init(String(localized: "ระหว่างขับขี่"), String(localized: "ตั้งค่าแอปและจุดหมายก่อนออกรถ หยุดรถในที่ปลอดภัยก่อนใช้โทรศัพท์ ข้อมูลแผนที่ ความเร็วจำกัด และการแจ้งเตือนอาจคลาดเคลื่อน ให้ยึดป้ายจราจรและสภาพถนนจริง")),
                .init(String(localized: "ความพร้อมของบริการ"), String(localized: "การทำงานขึ้นอยู่กับรถ สิทธิ์ของ iOS สัญญาณ Bluetooth, Wi-Fi และบริการภายนอก คำสั่งหรือข้อมูลอาจล่าช้าหรือไม่สำเร็จ ตรวจสอบผลที่ตัวรถเสมอ")),
                .init(String(localized: "การรับประกันและความรับผิด"), String(localized: "แอปให้บริการตามสภาพที่เป็นอยู่ (as is) โดยไม่มีการรับประกันใด ๆ ฟังก์ชันจอรถและ CarPlay ใช้ช่องทางที่ไม่ได้รับรองจากผู้ผลิต อาจหยุดทำงานเมื่อ iOS หรือซอฟต์แวร์รถอัปเดต ผู้พัฒนาไม่รับผิดชอบต่ออุบัติเหตุ ความเสียหายต่อรถหรืออุปกรณ์ การเสียสิทธิ์รับประกันจากผู้ผลิต หรือค่าปรับจราจรที่เกิดจากการใช้งาน")),
            ]
        case .privacy:
            return [
                .init(String(localized: "บัญชีและข้อมูลรถ"), String(localized: "แอปใช้บัญชีและข้อมูลยืนยันตัวตนเพื่อเชื่อมต่อ ZONTES แล้วแสดงข้อมูลรถ เช่น รหัสรถ สถานะล็อก น้ำมัน และแบตเตอรี่ แอปไม่บันทึกรหัสผ่านที่คุณกรอก ส่วนเซสชันสำหรับเข้าใช้งานต่อเก็บใน iOS Keychain")),
                .init(String(localized: "ข้อมูลที่เก็บในเครื่อง"), String(localized: "แอปเก็บการตั้งค่า รุ่นและสีรถที่เลือก สถานที่ล่าสุด จุดจอด ประวัติทริปพร้อมพิกัด เวลาและความเร็ว และบันทึกเติมน้ำมันตามการใช้งาน นอกจากนี้ยังมีภาพรถและแผนที่ที่แคชไว้ รวมถึงบันทึกการทำงานเพื่อช่วยตรวจปัญหา ภาพจากกล้องรถที่เปิดดูใช้แคชในหน่วยความจำ ส่วนไฟล์กล้องที่เลือกดาวน์โหลดเก็บในพื้นที่ชั่วคราวก่อนแชร์ สำเนาที่บันทึกหรือแชร์จะอยู่ในปลายทางที่คุณเลือก")),
                .init(String(localized: "ข้อมูลที่ส่งให้บริการภายนอก"), String(localized: "การเข้าสู่ระบบและดึงข้อมูลรถติดต่อบริการ ZONTES การค้นหาสถานที่ แผนที่ และเส้นทางใช้บริการ Apple Maps เมื่อใช้การค้นหาถนนที่ผ่านหรือกล้องความเร็ว แอปส่งพิกัดบางจุดของทริป เส้นทาง หรือจุดที่ค้นหาไปยัง Overpass (ข้อมูล OpenStreetMap) หากเปิดนำทางด้วยแอปแผนที่อื่น จุดหมายจะถูกส่งให้แอปนั้น")),
                .init(String(localized: "ไฟล์และผลตรวจจอรถ"), String(localized: "เมื่อคุณกดส่งไฟล์จอรถหรือผลตรวจ แอปส่งธีม โปรแกรม และข้อมูลระบบของจอ พร้อมรุ่นรถ รุ่นเครื่อง และเวอร์ชันแอป ไปยังที่เก็บข้อมูลของทีม Smart Auto (Supabase) เพื่อพัฒนาให้รองรับรุ่นนั้น ไม่รวมรหัส Wi-Fi วิดีโอ หรือบัญชีของคุณ")),
                .init(String(localized: "สถิติการใช้งาน"), String(localized: "แอปส่งสถิติแบบไม่ระบุตัวตนไปยัง TelemetryDeck เช่น การเปิดแอป การเริ่มจอรถ และชนิดคำสั่งรถที่ใช้พร้อมผลสำเร็จหรือไม่ รวมถึงรุ่น iOS รุ่นเครื่อง และเวอร์ชันแอป ไม่ส่งบัญชี รหัสรถ ตำแหน่ง หรือเส้นทาง TelemetryDeck แปลงรหัสอุปกรณ์เป็นค่าแฮชและไม่เก็บ IP ปิดได้ที่ บัญชี › ส่งสถิติการใช้งาน")),
                .init(String(localized: "ตำแหน่งและการทำงานเบื้องหลัง"), String(localized: "ตำแหน่งใช้สำหรับแผนที่ การนำทาง บันทึกทริป และจำจุดจอด บางฟังก์ชันใช้ตำแหน่งหรือ Bluetooth ขณะล็อกหน้าจอหรืออยู่เบื้องหลัง คุณเปลี่ยนสิทธิ์ได้ในตั้งค่า iOS และปิดการบันทึกทริปได้ในหน้าทริป")),
                .init(String(localized: "การส่งภาพขึ้นจอรถ"), String(localized: "ภาพจากจอรถของแอปหรือการแชร์หน้าจอจะส่งไปยังจอรถผ่านเครือข่ายภายใน เมื่อเริ่มแชร์หน้าจอ เนื้อหาที่ปรากฏบนโทรศัพท์อาจแสดงบนจอรถด้วย")),
                .init(String(localized: "การเก็บรักษา"), String(localized: "เซสชันเก็บไว้จนกว่าจะออกจากระบบ ส่วนทริป จุดจอด การเติมน้ำมัน และการตั้งค่ายังคงอยู่หลังออกจากระบบ ภาพรถและแผนที่ใช้พื้นที่แคชที่อาจถูกแทนที่หรือล้างโดยระบบ แอปกับส่วนแชร์หน้าจอใช้พื้นที่ร่วมกันสำหรับการตั้งค่าจอ สถานะ และ log")),
                .init(String(localized: "การลบและส่งออกข้อมูล"), String(localized: "ไปที่ บัญชี › จัดการข้อมูล เพื่อส่งออกทริปและการเติมน้ำมัน ล้างแคช หรือลบทริป จุดจอด สถานที่ล่าสุด การเติมน้ำมัน และ log ข้อมูลเหล่านี้อาจมาจากหลายบัญชีในเครื่อง ไฟล์ส่งออกมีพิกัดและเวลาเดินทาง การลบในแอปไม่ลบไฟล์ที่ส่งออกไว้ การออกจากระบบลบเซสชันใน Keychain แต่ไม่ได้ล้างประวัติ ควรออกจากระบบก่อนลบแอปหรือส่งต่อเครื่อง สำหรับการลบบัญชีหรือข้อมูลที่ ZONTES เก็บไว้ ต้องดำเนินการกับ ZONTES แยกต่างหาก")),
            ]
        case .security:
            return [
                .init(String(localized: "ข้อมูลเข้าสู่ระบบ"), String(localized: "แอปส่งข้อมูลยืนยันการเข้าสู่ระบบไปยัง ZONTES ผ่าน HTTPS และเก็บเซสชันใน iOS Keychain แทนการเก็บรหัสผ่านที่กรอก เซสชันยังเป็นข้อมูลสำคัญ ควรตั้งรหัสล็อกเครื่องและออกจากระบบก่อนให้ผู้อื่นใช้เครื่อง")),
                .init(String(localized: "สิทธิ์ของแอป"), String(localized: "แอปขอสิทธิ์ตำแหน่ง Bluetooth และเครือข่ายภายในตามฟังก์ชันที่ใช้ การติ๊กยอมรับเงื่อนไขไม่ได้เปิดสิทธิ์เหล่านี้แทนคุณ คุณยังเลือกอนุญาตหรือปฏิเสธผ่าน iOS ได้")),
                .init(String(localized: "การเชื่อมต่อกับรถ"), String(localized: "ใช้ Wi-Fi ของรถหรือเครือข่ายที่คุณเชื่อถือ และตรวจสอบผลคำสั่งที่ตัวรถ การเชื่อมต่อเครือข่ายภายในไม่ได้หมายความว่าข้อมูลทุกช่องทางเข้ารหัสแบบเดียวกับ HTTPS")),
                .init(String(localized: "การแชร์ข้อมูลตรวจปัญหา"), String(localized: "log อาจมีข้อมูลการเชื่อมต่อ สถานะรถ และรายละเอียดอุปกรณ์ ตรวจเนื้อหาก่อนแชร์ เช่นเดียวกับไฟล์ทริปที่มีเส้นทางและเวลาเดินทาง แชร์เฉพาะกับผู้ที่คุณเชื่อถือ")),
            ]
        }
    }
}

struct AppPolicyView: View {
    let policy: AppPolicy

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Text(policy.title)
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                ForEach(policy.sections) { section in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(section.title)
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        Text(section.text)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .textSelection(.enabled)
        .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
        .navigationTitle(policy.shortTitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Full-screen riding warning the rider must acknowledge once per warning version.
struct RidingWarningView: View {
    let onAccept: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text("ความปลอดภัยมาก่อน")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                ForEach(AppPolicy.ridingWarningPoints, id: \.text) { point in
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: point.symbol)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .frame(width: 28)
                            .accessibilityHidden(true)
                        Text(point.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text(AppPolicy.affiliationNotice)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: onAccept) {
                    Text("เข้าใจแล้ว")
                }
                .buttonStyle(VehicleActionStyle())
            }
            .frame(maxWidth: 440, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
        .interactiveDismissDisabled()
    }
}
