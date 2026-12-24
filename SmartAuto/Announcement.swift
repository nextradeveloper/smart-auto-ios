import SwiftUI
import UIKit

/// News shown once when the app opens, written in our Supabase (supabase/announcements.sql): table
/// `announcements`, pictures in the public bucket of the same name. Only current rows can be read.
struct Announcement: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    var titleEn: String?
    var body: String?
    var bodyEn: String?
    var image: String?
    var link: String?
    var minBuild: Int?
    var maxBuild: Int?

    enum CodingKeys: String, CodingKey {
        case id, title, body, image, link
        case titleEn = "title_en", bodyEn = "body_en"
        case minBuild = "min_build", maxBuild = "max_build"
    }

    // MARK: What the rider sees

    /// Thai for Thai; English for the app's other languages, Thai where there is none.
    static func text(_ thai: String?, _ english: String?, language: String) -> String? {
        let order = language.hasPrefix("th") ? [thai] : [english, thai]
        return order.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }

    var linkURL: URL? {
        guard let link, let url = URL(string: link), url.scheme?.lowercased() == "https", !(url.host ?? "").isEmpty else { return nil }
        return url
    }

    var imageURL: URL? {
        guard let image, !image.isEmpty, !image.contains("/") else { return nil }
        return SupabaseProject.url.appendingPathComponent("storage/v1/object/public/announcements/\(image)")
    }

    // MARK: Which one

    /// The first row for this build that the rider has not closed yet.
    static func next(of rows: [Announcement], build: Int, seen: Set<String>) -> Announcement? {
        rows.first { row in
            !seen.contains(row.id) && build >= row.minBuild ?? .min && build <= row.maxBuild ?? .max
        }
    }

    private static let seenKey = "announcementsSeen"

    static func markSeen(_ id: String) {
        let seen = UserDefaults.standard.stringArray(forKey: seenKey) ?? []
        guard !seen.contains(id) else { return }
        UserDefaults.standard.set(Array((seen + [id]).suffix(50)), forKey: seenKey)
    }

    /// The one to show now. Quiet without internet, as on the bike's Wi-Fi.
    static func fetch() async -> Announcement? {
        var request = SupabaseProject.request("rest/v1/announcements", query: [
            URLQueryItem(name: "select", value: "id,title,title_en,body,body_en,image,link,min_build,max_build"),
            URLQueryItem(name: "order", value: "starts_at.desc"),
            URLQueryItem(name: "limit", value: "10"),
        ])
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let rows = try? JSONDecoder().decode([Announcement].self, from: data)
        else { return nil }
        let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String).flatMap(Int.init) ?? 0
        return next(of: rows, build: build, seen: Set(UserDefaults.standard.stringArray(forKey: seenKey) ?? []))
    }
}

/// Fetches the announcement when the app opens and lays it over the tabs. An overlay, not a sheet:
/// the riding warning and the first-run set-up are covers of the same screen and go first.
struct AnnouncementOverlay: ViewModifier {
    /// Not in front of a rider on the move.
    let isRiding: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var lastCheck = Date.distantPast
    @State private var shown: (news: Announcement, picture: UIImage?)?

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(isVisible)
            .overlay {
                if let shown, !isRiding {
                    AnnouncementCard(news: shown.news, picture: shown.picture) {
                        Announcement.markSeen(shown.news.id)
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { self.shown = nil }
                    }
                    .transition(.opacity)
                }
            }
            // each time the app comes to the front, at most every ten minutes
            .task(id: scenePhase) {
                guard scenePhase == .active, shown == nil, Date().timeIntervalSince(lastCheck) > 600,
                      let news = await Announcement.fetch() else { return }
                // the picture first, so the card does not jump; without it the words still show
                var picture: UIImage?
                if let url = news.imageURL {
                    picture = try? await VehicleArtworkStore.shared.image(url: url, maxPixelSize: 1200)
                }
                guard !Task.isCancelled else { return }
                lastCheck = Date()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { shown = (news, picture) }
            }
    }

    private var isVisible: Bool { shown != nil && !isRiding }
}

private struct AnnouncementCard: View {
    let news: Announcement
    let picture: UIImage?
    let close: () -> Void
    @Environment(\.openURL) private var openURL

    private var language: String { Bundle.main.preferredLocalizations.first ?? "th" }
    private var title: String { Announcement.text(news.title, news.titleEn, language: language) ?? "" }
    private var message: String? { Announcement.text(news.body, news.bodyEn, language: language) }

    var body: some View {
        ZStack {
            Color.black.opacity(0.7).ignoresSafeArea()
            // scrolls only when large text does not fit
            ViewThatFits(in: .vertical) {
                card
                ScrollView { card }
            }
            .frame(maxWidth: 380)
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, close)
    }

    private var card: some View {
        VStack(spacing: 0) {
            if let picture {
                Image(uiImage: picture)
                    .resizable()
                    .scaledToFit()
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: title)
                    .font(.title3.weight(.semibold))
                    .padding(.trailing, picture == nil ? 36 : 0)   // the close button's corner
                    .accessibilityAddTraits(.isHeader)
                if let message {
                    Text(verbatim: message).font(.subheadline).foregroundStyle(.secondary)
                }
                Button {
                    close()
                    if let url = news.linkURL { openURL(url) }
                } label: {
                    if news.linkURL == nil { Text("ตกลง") } else { Text("ดูเพิ่มเติม") }
                }
                .buttonStyle(VehicleActionStyle())
                .padding(.top, 8)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .background(AppTheme.surface)
        .clipShape(AppTheme.panelShape)
        .overlay(alignment: .topTrailing) {
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(.black.opacity(0.55), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("ปิด"))
            .padding(4)
        }
    }
}
