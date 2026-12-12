import Foundation

/// The models and colours ZONTES Thailand sells, with the official catalog's artwork mirrored to
/// our Supabase Storage (tools/catalog/sync_thai_catalog.py), which loads far faster here than the
/// catalog's own image host. The app carries the same list for when the network is down.
enum ThaiMotorCatalog {
    static let remoteURL = URL(
        string: "https://hhoccgagqcqzxxajncqw.supabase.co/storage/v1/object/public/motor-images/catalog/th.json"
    )!
    static let bundledName = "ThaiMotorCatalog"

    struct Document: Decodable {
        let version: Int
        let imageBase: URL
        let models: [Model]
    }

    struct Model: Decodable {
        let id: String
        let name: String
        let series: String
        let styles: [Style]
    }

    struct Style: Decodable {
        let itemCode: String
        let name: String
        let sourceIndexFile: String?
        let images: [String: String]
    }

    /// The published list, otherwise the copy in the app.
    static func load(session: URLSession) async throws -> [MotorCategory] {
        var request = URLRequest(url: remoteURL, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 8)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if case let (data, response)? = try? await session.data(for: request),
           let http = response as? HTTPURLResponse, (200 ... 299).contains(http.statusCode),
           let categories = try? categories(from: data), !categories.isEmpty {
            return includingOfflineStyles(in: categories)
        }
        let bundled = bundledCategories()
        guard !bundled.isEmpty else { throw ZontesError.invalidResponse }
        return bundled
    }

    private static let bundled: [MotorCategory] = {
        guard let url = Bundle.main.url(forResource: bundledName, withExtension: "json"),
              let data = try? Data(contentsOf: url)
        else { return [] }
        return (try? categories(from: data)) ?? []
    }()

    static func bundledCategories() -> [MotorCategory] { bundled }

    /// Keep stable catalog URLs in saved choices. Resolve only paths listed in the app's own
    /// catalog so a downloaded document cannot request arbitrary files from the bundle.
    private static let localImages: [URL: URL] = {
        var result: [URL: URL] = [:]
        for style in bundled.flatMap(\.styles) {
            guard let images = style.images else { continue }
            for url in images.values {
                let path = url.pathComponents.suffix(3)
                guard path.count == 3 else { continue }
                let folder = "MotorImages/" + path.dropLast().joined(separator: "/")
                if let file = Bundle.main.url(forResource: url.lastPathComponent, withExtension: nil, subdirectory: folder) {
                    result[url] = file
                }
            }
        }
        return result
    }()

    static func localImage(for url: URL) -> URL? { localImages[url] }

    /// An older online list can have an empty model or only some of its colours.
    static func includingOfflineStyles(in published: [MotorCategory]) -> [MotorCategory] {
        var categories = published
        let publishedCodes = Set(published.flatMap(\.styles).map(\.itemCode))
        for (position, model) in bundled.enumerated() {
            let missing = model.styles.filter { !publishedCodes.contains($0.itemCode) && localImage(for: $0.imageURL) != nil }
            guard !missing.isEmpty else { continue }
            if let index = categories.firstIndex(where: { $0.name == model.name }) {
                categories[index] = MotorCategory(name: model.name, styles: categories[index].styles + missing)
            } else {
                categories.insert(MotorCategory(name: model.name, styles: missing), at: min(position, categories.count))
            }
        }
        return categories
    }

    static func categories(from data: Data) throws -> [MotorCategory] {
        let document = try JSONDecoder().decode(Document.self, from: data)
        return document.models.compactMap { model -> MotorCategory? in
            let styles = model.styles.compactMap { style -> MotorStyle? in
                let images = style.images.compactMapValues { URL(string: $0, relativeTo: document.imageBase)?.absoluteURL }
                guard let index = images["index"] else { return nil }
                return MotorStyle(
                    itemCode: style.itemCode,
                    name: style.name,
                    category: model.series,
                    imageURL: index,
                    thumbnailURL: images["small"],
                    sourceFile: style.sourceIndexFile,
                    images: images
                )
            }
            return styles.isEmpty ? nil : MotorCategory(name: model.name, styles: styles)
        }
    }
}
