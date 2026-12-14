import Foundation

/// Interpret only the documented EasyConn button callback. Never retain its body.
enum EasyConnButtonPacket: Equatable {
    enum Failure: String, Error {
        case empty, oversized, invalidJSON, notObject
        case missingCode, invalidCode, missingType, invalidType
        case codeOutOfRange, typeOutOfRange
    }

    case key(code: Int, type: Int)
    case invalid(Failure)

    private struct Fields: Decodable {
        let code: Int
        let type: Int

        private enum Field: String, CodingKey { case code, type }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: Field.self)
            // The Android receiver reads both fields with JSONObject.optInt. Accept
            // decimal integer strings too, but never coerce fractions or booleans.
            func integer(_ field: Field) -> Int? {
                if let n = try? values.decode(Int.self, forKey: field) { return n }
                guard let text = try? values.decode(String.self, forKey: field),
                      (1...5).contains(text.utf8.count),
                      text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
                return Int(text)
            }
            guard values.contains(.code) else { throw Failure.missingCode }
            guard let code = integer(.code) else { throw Failure.invalidCode }
            guard values.contains(.type) else { throw Failure.missingType }
            guard let type = integer(.type) else { throw Failure.invalidType }
            self.code = code
            self.type = type
        }
    }

    init(_ data: Data) {
        guard !data.isEmpty else { self = .invalid(.empty); return }
        guard data.count <= 4096 else { self = .invalid(.oversized); return }
        do {
            // Int decoding rejects boolean values and fractions instead of truncating them.
            let fields = try JSONDecoder().decode(Fields.self, from: data)
            guard (1...65535).contains(fields.code) else { self = .invalid(.codeOutOfRange); return }
            guard (0...255).contains(fields.type) else { self = .invalid(.typeOutOfRange); return }
            self = .key(code: fields.code, type: fields.type)
        } catch let failure as Failure {
            self = .invalid(failure)
        } catch DecodingError.typeMismatch, DecodingError.valueNotFound {
            self = .invalid(.notObject)
        } catch {
            self = .invalid(.invalidJSON)
        }
    }
}
