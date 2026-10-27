//
//  StremioHomeViewModel.swift
//  bLoopTV
//
//  Dữ liệu Home bLoop/Stremio: hàng "Xem Tiếp" (/continue), các hàng catalog (/home) và hero banner
//  (/meta của vài phim đầu hàng "Đề xuất cho bạn"). Mỗi phần publish riêng để phần này đổi không kéo phần kia vẽ lại.
//

import SwiftUI
import Combine
import SDWebImage

@MainActor
final class StremioHomeViewModel: ObservableObject {
    static let continueWatchingRowId = "continueWatching"
    private static let heroCount = 6
    /// Cỡ giải mã ảnh nền hero — đủ nét cho 4K mà không ngốn RAM như ảnh "original" của TMDB.
    static let heroBackdropPixelSize = CGSize(width: 2560, height: 1440)

    @Published private(set) var continueRow: HomeRow?
    @Published private(set) var catalogRows: [HomeRow] = []
    /// Kênh đang lên sóng (bLoop /rooms, kind "channel").
    @Published private(set) var channels: [BLoopRoom] = []
    @Published private(set) var heroItems: [HomeHeroItem] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    /// Cần để MỞ TRANG CHI TIẾT / tìm kiếm (detail lấy /meta từ addon TMDB/Cinemeta). Không publish vì
    /// không có UI nào vẽ theo nó.
    private(set) var addons: [StremioInstalledAddon] = []

    private var hasLoaded = false
    private lazy var heroPrefetcher: SDWebImagePrefetcher = {
        let prefetcher = SDWebImagePrefetcher(imageManager: .shared)
        prefetcher.context = [.imageThumbnailPixelSize: Self.heroBackdropPixelSize]
        return prefetcher
    }()

    var isEmpty: Bool { continueRow == nil && catalogRows.isEmpty && channels.isEmpty }

    /// Lần đầu: nạp toàn bộ. Quay lại từ detail: giữ nguyên catalog, chỉ nạp lại "Xem Tiếp" cho khớp tiến độ.
    func onAppear() {
        if hasLoaded {
            refreshContinueWatching()
        } else {
            loadHome()
        }
    }

    private func loadHome() {
        guard let authKey = StremioAccountAPI.shared.authKey else {
            errorMessage = "Chưa đăng nhập"
            return
        }
        guard !isLoading else { return }

        isLoading = true
        errorMessage = nil

        refreshContinueWatching()

        Task {
            if let addons = try? await StremioAccountAPI.shared.fetchAddonCollection(authKey: authKey) {
                self.addons = addons
            }
        }

        Task {
            do {
                let home = try await BLoopServerAPI.shared.fetchHome(authKey: authKey)
                let rows = Self.buildCatalogRows(home.rows)
                catalogRows = rows
                hasLoaded = true
                isLoading = false
                if isEmpty { errorMessage = "bLoopServer không trả về mục nào" }

                // Hero lấy từ hàng "Đề xuất cho bạn" (không có thì trending, rồi hàng đầu) — nạp sau, không
                // chặn các hàng.
                let nonEmpty = home.rows.filter { !$0.items.isEmpty }
                let heroSource = nonEmpty.first { $0.isRecommended } ?? nonEmpty.first { $0.isTrending } ?? nonEmpty.first
                if let heroSource {
                    await loadHero(from: heroSource.items, authKey: authKey)
                }
            } catch {
                print("[bLoop] lỗi /home: \(error)")
                errorMessage = (error as? BLoopServerError)?.userMessage ?? error.localizedDescription
                isLoading = false
            }
        }
    }

    /// Mục đang chiếu + số người xem đổi liên tục → Home gọi lại mỗi lần hiện ra, lúc app mở lại từ nền,
    /// và định kỳ khi đang đứng ở Home.
    func refreshChannels() async {
        guard let authKey = StremioAccountAPI.shared.authKey else { return }
        let fetched = await BLoopServerAPI.shared.fetchChannels(authKey: authKey)
        if !Task.isCancelled, fetched != channels { channels = fetched }
    }

    // MARK: - Catalog rows

    private static func buildCatalogRows(_ rows: [BLoopHomeRow]) -> [HomeRow] {
        var result: [HomeRow] = []
        var hasTop10 = false
        var plainIndex = 0

        for row in rows where !row.items.isEmpty {
            let style: HomeRowStyle
            if row.isTrending && !hasTop10 {
                style = .top10
                hasTop10 = true
            } else {
                // Cứ 3 hàng thường thì hàng giữa dùng poster cỡ lớn.
                style = plainIndex % 3 == 1 ? .featured : .poster
                plainIndex += 1
            }

            var seen = Set<String>()
            var items: [HomeCardItem] = []
            for card in row.items where seen.insert(card.detailId).inserted {
                if style == .top10 && items.count == 10 { break }
                let meta = StremioMeta(id: card.detailId, type: card.type, name: card.title ?? "", poster: card.poster, background: nil)
                items.append(HomeCardItem(
                    id: card.detailId,
                    meta: meta,
                    posterURL: URL(httpString: card.poster),
                    subtitle: [card.year, meta.cardSubtitle].compactMap { $0 }.joined(separator: " · "),
                    rating: card.rating.flatMap { $0 > 0 ? $0 : nil },
                    rank: style == .top10 ? items.count + 1 : nil
                ))
            }

            // Server đặt title dạng "Tên_hậu tố" — chỉ hiện phần tên.
            let title = (row.title ?? "").split(separator: "_").first.map(String.init) ?? ""
            result.append(HomeRow(id: row.id, title: title, style: style, items: items))
        }
        return result
    }

    // MARK: - Hero

    private func loadHero(from cards: [BLoopCard], authKey: String) async {
        let candidates = Array(cards.prefix(Self.heroCount))
        let details = await withTaskGroup(of: (Int, BLoopMetaDetail?).self) { group -> [Int: BLoopMetaDetail] in
            for (index, card) in candidates.enumerated() {
                let (type, id) = (card.type, card.detailId)
                group.addTask {
                    (index, try? await BLoopServerAPI.shared.fetchMeta(type: type, id: id, authKey: authKey))
                }
            }
            var result: [Int: BLoopMetaDetail] = [:]
            for await (index, detail) in group {
                if let detail { result[index] = detail }
            }
            return result
        }

        let items = candidates.enumerated().compactMap { index, card -> HomeHeroItem? in
            // Không có ảnh nền thì không làm hero được.
            guard let detail = details[index],
                  let backdropURL = URL(httpString: detail.images?.background) else { return nil }

            let title = detail.title ?? card.title ?? ""
            let meta = StremioMeta(id: card.detailId, type: card.type, name: title, poster: card.poster, background: detail.images?.background)
            let runtime = detail.runtime.flatMap { minutes -> String? in
                guard minutes > 0 else { return nil }
                return minutes >= 60 ? "\(minutes / 60)g \(minutes % 60)p" : "\(minutes)p"
            }
            let genres = detail.genres?.prefix(3).joined(separator: " • ")

            return HomeHeroItem(
                id: card.detailId,
                meta: meta,
                backdropURL: backdropURL,
                logoURL: URL(httpString: detail.images?.logo),
                title: title,
                summary: detail.summary,
                infoLine: [meta.cardSubtitle, detail.year ?? card.year, runtime].compactMap { $0 }.joined(separator: " · "),
                genres: genres?.isEmpty == false ? genres : nil,
                rating: (detail.rating ?? card.rating).flatMap { $0 > 0 ? $0 : nil }
            )
        }

        // Tải sẵn ảnh nền để chuyển trang hero không bị chớp trống.
        heroPrefetcher.prefetchURLs(items.map(\.backdropURL))
        heroItems = items
    }

    // MARK: - Xem Tiếp

    /// Làm mới riêng mục "Xem Tiếp" — gọi lúc vào home lần đầu và mỗi lần quay lại từ detail (tiến độ đã đổi).
    private func refreshContinueWatching() {
        guard let authKey = StremioAccountAPI.shared.authKey else { return }
        Task {
            // Lấy thẳng từ bLoopServer /continue (đã kèm ảnh + tự đề xuất tập kế).
            let items = await BLoopServerAPI.shared.fetchContinue(authKey: authKey)
            guard !items.isEmpty else {
                if continueRow != nil { continueRow = nil }
                return
            }

            syncContinueWatchingToTopShelf(items)

            // Lần đầu: hiện hàng ngay, thanh tiến độ bổ sung sau. Các lần sau đã có hàng cũ trên màn hình
            // nên đợi đủ completion rồi mới thay, tránh thanh tiến độ nháy về 0.
            if continueRow == nil {
                setContinueRow(items: items, completions: [:])
            }

            // Item resume=true có vị trí xem dở → tra completion để vẽ progress bar (position không kèm
            // duration nên không tự tính % được).
            let completions = await fetchContinueCompletions(items: items, authKey: authKey)
            setContinueRow(items: items, completions: completions)
        }
    }

    private func setContinueRow(items: [BLoopContinueItem], completions: [String: Double]) {
        var seen = Set<String>()
        let cards = items.filter { seen.insert($0.id).inserted }.map { item -> HomeCardItem in
            // Dùng imdb (id series/phim trần) để bấm vô mở đúng trang series; resume đúng tập đã xử lý ở
            // StremioMovieDetailView qua /progress.
            let meta = StremioMeta(id: item.imdb, type: item.type, name: item.title ?? "", poster: item.poster, background: item.background)
            let episode: String? = {
                guard let season = item.season, let episode = item.episode else { return nil }
                return "M\(season) · T\(episode)"
            }()
            return HomeCardItem(
                id: item.id,
                meta: meta,
                posterURL: URL(httpString: item.poster),
                landscapeURL: URL(httpString: item.background),
                logoURL: URL(httpString: item.logo),
                subtitle: [episode, item.resume == true ? "Xem tiếp" : meta.cardSubtitle].compactMap { $0 }.joined(separator: " · "),
                progress: completions[item.id] ?? 0
            )
        }

        let row = HomeRow(id: Self.continueWatchingRowId, title: "Xem Tiếp", style: .continueWatching, items: cards)
        if row != continueRow { continueRow = row }
    }

    /// Tra completion (0..1) cho các item resume=true — chạy song song. Khoá theo item.id.
    private func fetchContinueCompletions(items: [BLoopContinueItem], authKey: String) async -> [String: Double] {
        await withTaskGroup(of: (String, Double?).self) { group in
            for item in items where item.resume == true {
                let (id, type, imdb) = (item.id, item.type, item.imdb)
                let key: String? = (item.season != nil && item.episode != nil) ? "\(item.season!):\(item.episode!)" : nil
                group.addTask {
                    let resp = await BLoopServerAPI.shared.fetchProgress(type: type, imdb: imdb, authKey: authKey)
                    return (id, await resp?.progress(episodeKey: key)?.completion)
                }
            }
            var result: [String: Double] = [:]
            for await (id, completion) in group {
                if let completion, completion > 0 { result[id] = completion }
            }
            return result
        }
    }

    /// Đưa Continue Watching của Stremio ra Top Shelf ngoài Home Screen — chỉ khi Stremio đang là nguồn
    /// đang dùng (tránh đè lên Top Shelf khi người dùng đang ở Plex).
    private func syncContinueWatchingToTopShelf(_ items: [BLoopContinueItem]) {
        guard HomeSourcePreference.shared.current == .stremio else { return }

        let shelfItems: [SharedContinueWatchingItem] = items.prefix(10).map { item in
            var deepLink = URLComponents(string: "blooptv://continueWatching")!
            deepLink.queryItems = [
                URLQueryItem(name: "source", value: "stremio"),
                URLQueryItem(name: "id", value: item.imdb),
                URLQueryItem(name: "title", value: item.title ?? ""),
                URLQueryItem(name: "poster", value: item.poster ?? ""),
                URLQueryItem(name: "type", value: item.type)
            ]

            return SharedContinueWatchingItem(
                id: "stremio-\(item.imdb)",
                title: item.title ?? "",
                subtitle: nil,
                posterURLString: item.poster,
                deepLinkURLString: deepLink.url?.absoluteString ?? ""
            )
        }

        ContinueWatchingSync.write(shelfItems)
    }
}
