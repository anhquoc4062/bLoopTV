//
//  StremioAccountHomeView.swift
//  bLoopTV
//

import SwiftUI

private struct StremioAccountCatalogRow: Identifiable {
    let id: String
    let title: String
    let items: [StremioMeta]
    /// Chuyển sẵn sang PlexMetaData lúc dựng hàng (không convert lại mỗi lần render) để dùng chung
    /// SectionView/MovieCardView với bên Plex.
    let metadatas: [PlexMetaData]

    init(id: String, title: String, items: [StremioMeta]) {
        self.id = id
        self.title = title
        self.items = items
        self.metadatas = items.map { $0.asPlexMetaData }
    }

    /// Dùng cho Continue Watching: metadatas dựng sẵn kèm viewOffset/duration để có thanh progress.
    init(id: String, title: String, items: [StremioMeta], metadatas: [PlexMetaData]) {
        self.id = id
        self.title = title
        self.items = items
        self.metadatas = metadatas
    }

    /// 1 hàng Home từ bLoop /home. Card dùng detailId (imdbId ?? id) để bấm vô mở đúng trang chi tiết.
    init(bloopRow: BLoopHomeRow) {
        self.id = bloopRow.id
        self.title = bloopRow.title ?? ""
        self.items = bloopRow.items.map {
            StremioMeta(id: $0.detailId, type: $0.type, name: $0.title ?? "", poster: $0.poster, background: nil)
        }
        self.metadatas = bloopRow.items.map {
            PlexMetaData.placeholder(id: $0.detailId, title: $0.title ?? "", poster: $0.poster, background: nil, type: $0.type)
        }
    }

    /// Tìm ngược item Stremio gốc từ thẻ được bấm (PlexMetaData.id giữ nguyên id Stremio).
    func item(forMetadataId id: String) -> StremioMeta? {
        items.first { $0.id == id }
    }
}

struct StremioAccountHomeView: View {
    private static let continueWatchingRowId = "continueWatching"

    @EnvironmentObject var navPathManager: NavigationPathManager

    @State private var rows: [StremioAccountCatalogRow] = []
    @State private var addons: [StremioInstalledAddon] = []
    @State private var isLoadingCatalogs = false
    @State private var errorMessage: String?

    var body: some View {
        content
            .onAppear {
                if rows.isEmpty && !isLoadingCatalogs {
                    loadHome()
                } else {
                    // Quay lại từ detail: giữ nguyên các mục Watchly, chỉ nạp lại "Xem Tiếp" cho khớp tiến độ.
                    refreshContinueWatching()
                }
            }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                topBar

                if rows.isEmpty && isLoadingCatalogs {
                    ProgressView()
                        .padding(.top, 40)
                }

                if let errorMessage, rows.isEmpty {
                    Text(errorMessage)
                        .foregroundColor(.red)
                }

                ForEach(rows) { row in
                    SectionView(
                        sectionTitle: row.title,
                        hubKey: row.id,
                        metadatas: row.metadatas,
                        isLandscapeSection: row.id == Self.continueWatchingRowId ? true : false,
                        isDiscover: false,
                        onSelectItem: { metadata in
                            guard let item = row.item(forMetadataId: metadata.id) else { return }
                            navPathManager.push(.stremioMovieDetail(item: item, addons: addons))
                        },
                        subtitleProvider: { metadata in
                            row.item(forMetadataId: metadata.id)?.cardSubtitle
                        }
                    )
                    .focusSection()
                }
            }
        }
        .background(Color("BackgroundColor"))
        .edgesIgnoringSafeArea(.top)
    }

    // MARK: - Top bar riêng của "Home" Stremio, avatar = tài khoản Stremio đang đăng nhập
    private var topBar: some View {
        HomeTopBar {
            ServerSwitcherMenu()

            Button {
                navPathManager.push(.stremioSearch(addons: addons))
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                    Text("Tìm kiếm")
                }
                .padding(.horizontal, 25)
                .padding(.vertical, 12)
            }
            .buttonStyle(.card)
        } trailing: {
            Menu {
                Button("Đăng xuất") {
                    StremioAccountAPI.shared.logout()
                    HomeSourcePreference.shared.current = .plex
                    navPathManager.reset()
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.title2)
                    if let email = StremioAccountAPI.shared.accountEmail {
                        Text(email)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .menuStyle(.button)
            .buttonStyle(.card)
        }
    }

    private func loadHome() {
        guard let authKey = StremioAccountAPI.shared.authKey else {
            errorMessage = "Chưa đăng nhập"
            return
        }

        isLoadingCatalogs = true
        errorMessage = nil

        // Hàng "Xem Tiếp" từ bLoop /continue — chạy ngay, không phụ thuộc addons.
        refreshContinueWatching()

        // Addons vẫn cần để MỞ TRANG CHI TIẾT (detail lấy /meta từ addon TMDB/Cinemeta). Fetch song song,
        // không chặn Home.
        Task {
            if let addons = try? await StremioAccountAPI.shared.fetchAddonCollection(authKey: authKey) {
                await MainActor.run { self.addons = addons }
            }
        }

        // Các hàng Home lấy thẳng từ bLoop /home (thay cho catalog Watchly). Tạm bỏ carousel: render mọi
        // row theo đúng thứ tự server, kể cả "trending".
        Task {
            do {
                let home = try await BLoopServerAPI.shared.fetchHome(authKey: authKey)
                let fetched = home.rows.compactMap { row -> StremioAccountCatalogRow? in
                    row.items.isEmpty ? nil : StremioAccountCatalogRow(bloopRow: row)
                }
                await MainActor.run {
                    // Giữ lại mục "Xem Tiếp" (đã/đang insert riêng), thay toàn bộ hàng còn lại bằng /home.
                    rows.removeAll { $0.id != Self.continueWatchingRowId }
                    rows.append(contentsOf: fetched)
                    isLoadingCatalogs = false
                    if rows.isEmpty { errorMessage = "bLoopServer không trả về mục nào" }
                }
            } catch {
                print("[bLoop] lỗi /home: \(error)")
                await MainActor.run {
                    errorMessage = (error as? BLoopServerError)?.userMessage ?? error.localizedDescription
                    isLoadingCatalogs = false
                }
            }
        }
    }

    /// Làm mới riêng mục "Xem Tiếp" — gọi lúc vào home lần đầu và mỗi lần quay lại từ detail (tiến độ đã đổi).
    private func refreshContinueWatching() {
        guard let authKey = StremioAccountAPI.shared.authKey else { return }
        Task {
            // Hàng "Xem Tiếp" lấy thẳng từ bLoopServer /continue (đã kèm ảnh + tự đề xuất tập kế),
            // thay cho việc dò thư viện Stremio + tra ảnh nền từng item như trước.
            let items = await BLoopServerAPI.shared.fetchContinue(authKey: authKey)
            guard !items.isEmpty else {
                await MainActor.run { rows.removeAll { $0.id == Self.continueWatchingRowId } }
                return
            }

            // Item resume=true có vị trí xem dở → tra completion để vẽ progress bar (position không kèm
            // duration nên không tự tính % được). Song song.
            let completions = await fetchContinueCompletions(items: items, authKey: authKey)

            let metas = items.map { item -> StremioMeta in
                // Dùng imdb (id series/phim trần) để bấm vô mở đúng trang series; resume đúng tập đã xử lý
                // ở StremioMovieDetailView qua /progress.
                StremioMeta(id: item.imdb, type: item.type, name: item.title ?? "", poster: item.poster, background: item.background)
            }
            let metadatas = items.map { item -> PlexMetaData in
                // completion 0..1 → nhồi vào viewOffset/duration (tỉ lệ) để MovieCardView vẽ thanh progress.
                let c = completions[item.imdb] ?? 0
                return PlexMetaData.placeholder(
                    id: item.imdb,
                    title: item.title ?? "",
                    poster: item.poster,
                    background: item.background,
                    type: item.type,
                    viewOffset: Int(c * 1000),
                    duration: c > 0 ? 1000 : 0
                )
            }

            await MainActor.run {
                syncContinueWatchingToTopShelf(metas)
                let row = StremioAccountCatalogRow(id: Self.continueWatchingRowId, title: "Xem Tiếp", items: metas, metadatas: metadatas)
                rows.removeAll { $0.id == Self.continueWatchingRowId }
                rows.insert(row, at: 0)
            }
        }
    }

    /// Tra completion (0..1) cho các item resume=true — chạy song song, dùng để vẽ progress bar.
    private func fetchContinueCompletions(items: [BLoopContinueItem], authKey: String) async -> [String: Double] {
        await withTaskGroup(of: (String, Double?).self) { group in
            for item in items where item.resume == true {
                group.addTask {
                    let resp = await BLoopServerAPI.shared.fetchProgress(type: item.type, imdb: item.imdb, authKey: authKey)
                    let key: String? = (item.season != nil && item.episode != nil) ? "\(item.season!):\(item.episode!)" : nil
                    return (item.imdb, resp?.progress(episodeKey: key)?.completion)
                }
            }
            var result: [String: Double] = [:]
            for await (imdb, c) in group {
                if let c, c > 0 { result[imdb] = c }
            }
            return result
        }
    }

    /// Đưa Continue Watching của Stremio ra Top Shelf ngoài Home Screen — chỉ khi Stremio đang là nguồn
    /// đang dùng (tránh đè lên Top Shelf khi người dùng đang ở Plex).
    private func syncContinueWatchingToTopShelf(_ metas: [StremioMeta]) {
        guard HomeSourcePreference.shared.current == .stremio else { return }

        let items: [SharedContinueWatchingItem] = metas.prefix(10).map { meta in
            var deepLink = URLComponents(string: "blooptv://continueWatching")!
            deepLink.queryItems = [
                URLQueryItem(name: "source", value: "stremio"),
                URLQueryItem(name: "id", value: meta.id),
                URLQueryItem(name: "title", value: meta.name),
                URLQueryItem(name: "poster", value: meta.poster ?? ""),
                URLQueryItem(name: "type", value: meta.type)
            ]

            return SharedContinueWatchingItem(
                id: "stremio-\(meta.id)",
                title: meta.name,
                subtitle: nil,
                posterURLString: meta.poster,
                deepLinkURLString: deepLink.url?.absoluteString ?? ""
            )
        }

        ContinueWatchingSync.write(items)
    }
}
