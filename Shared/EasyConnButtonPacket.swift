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
            guard values.contains(.code) else { throw Failure.missingCode }
            guard let code = try? values.decode(Int.self, forKey: .code) else { throw Failure.invalidCode }
            guard values.contains(.type) else { throw Failure.missingType }
            guard let type = try? values.decode(Int.self, forKey: .type) else { throw Failure.invalidType }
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
