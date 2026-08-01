//
//  StremioMovieDetailView.swift
//  bLoopTV
//

import SwiftUI
import SDWebImage
import SDWebImageSwiftUI

private struct StremioStreamOption: Identifiable {
    let id = UUID()
    let addonBase: String
    let stream: StremioStream
    /// Có giá trị khi nguồn đến từ bLoopServer — giữ sid để phát đúng file và hiện nhãn giàu thông tin.
    var bloop: BLoopStream? = nil

    var isFromBLoop: Bool { bloop != nil }

    var label: String {
        if let bloop { return bloop.displayLabel }
        return stream.title ?? stream.name ?? "Nguồn phát"
    }

    /// Vài addon trộn cả link phụ đề rời vào chung /stream — loại các link đuôi phụ đề khỏi danh sách phát.
    private static let subtitleExtensions: Set<String> = ["srt", "vtt", "ass", "ssa", "sub"]

    var isSubtitleFile: Bool {
        guard let urlString = stream.url,
              let ext = URL(string: urlString)?.pathExtension.lowercased() else { return false }
        return Self.subtitleExtensions.contains(ext)
    }
}

/// Trang detail riêng cho item Stremio, viết mới hoàn toàn (không tái sử dụng MovieDetailView của Plex
/// vì view đó gắn chặt với PlexMetaData/ratingKey thật). Layout hero + nút Phát clone style MovieDetailView,
/// dùng "background" (ảnh ngang thật) từ /meta thay vì kéo giãn poster (ảnh dọc) gây bể hình.
/// Bộ chọn Mùa/Tập cũng viết mới (không dùng lại SeasonSelectorView của Plex vì cần MovieDetailViewModel/
/// ratingKey Plex thật), nhưng đồng bộ style, hiện luôn trên trang thay vì menu (Menu lồng Menu không hoạt
/// động ổn định trên tvOS).
/// Khi phát, đi qua đúng VideoPlayerView/PlaybackData pipeline sẵn có của app (giống hệt luồng Plex).
struct StremioMovieDetailView: View {
    let item: StremioMeta
    let addons: [StremioInstalledAddon]

    /// Base URL của mọi addon — dùng để lấy nguồn phát (stream) từ tất cả addon như cũ.
    private var addonBaseURLs: [String] { addons.baseURLs }

    @EnvironmentObject var navPathManager: NavigationPathManager

    /// Meta chính đã về từ TMDB chưa — để Cinemeta (placeholder) không ghi đè lên bản TMDB.
    @State private var hasPrimaryMeta = false
    /// Meta Cinemeta giữ riêng để lấp overview từng tập khi addon TMDB không trả (dù hero dùng bản TMDB).
    @State private var cinemetaMeta: StremioMetaDetail?

    /// Đánh dấu đã xem lưu local — @ObservedObject để thẻ tập tự cập nhật dấu check ngay khi thoát player về.
    @ObservedObject private var watchedService = StremioWatchedService.shared

    /// 4 màu góc trích từ poster để dựng gradient nền (Stremio không có UltraBlurColors như Plex).
    @StateObject private var cornerColors = PosterCornerColorsModel()

    @State private var metaDetail: StremioMetaDetail?
    @State private var screenWidth: CGFloat = 1920

    @State private var resolvedStreamId: String = ""
    @State private var libraryItemId: String = ""
    @State private var existingLibraryItem: StremioLibraryItem?
    @State private var resumeOffsetMs = 0
    @State private var knownDurationMs = 0
    @State private var selectedSeason: Int?

    @State private var streamOptions: [StremioStreamOption] = []
    @State private var extraSubtitleStreams: [StremioStream] = []
    @State private var isLoadingStreams = true
    @State private var errorMessage: String?

    private var currentVideo: StremioVideoEntry? {
        metaDetail?.videos?.first { $0.id == resolvedStreamId }
    }

    private var seasons: [Int] {
        guard let videos = metaDetail?.videos else { return [] }
        // Mùa 0 (Đặc biệt) xếp cuối thay vì lên đầu.
        return Array(Set(videos.compactMap { $0.season })).sorted { lhs, rhs in
            if lhs == 0 { return false }
            if rhs == 0 { return true }
            return lhs < rhs
        }
    }

    private var activeSeason: Int {
        selectedSeason ?? currentVideo?.season ?? seasons.first ?? 1
    }

    @State private var hasPreparedStreams = false
    /// Người dùng đã tự bấm chọn tập trong phiên này — khi đó không tự nhảy sang tập kế nữa.
    @State private var userPickedEpisode = false
    /// Đổi mỗi lần bắt đầu 1 lượt lấy nguồn phát — kết quả của lượt cũ (đổi tập khi đang tải) bị bỏ qua.
    @State private var streamFetchToken = UUID()
    /// Ghi chú riêng khi bLoopServer lỗi — chỉ báo nhẹ, không chặn nguồn Stremio.
    @State private var bloopNotice: String?

    /// Meta chi tiết từ bLoopServer /meta (hero + cast + directors). Cinemeta chỉ còn lo danh sách tập.
    @State private var bloopMeta: BLoopMetaDetail?
    /// Phim liên quan từ bLoop /related (gọi song song, không chặn hero).
    @State private var bloopRelated: [BLoopCard] = []

    /// Tiến độ xem từ bLoopServer (nguồn chính xác hơn thư viện Stremio cho watched/resume).
    @State private var bloopProgress: BLoopProgressResponse?
    /// Ghi đè watched cục bộ (optimistic) khi tick tay, key = video.id ("tt:s:e" hoặc "tt" phim lẻ).
    @State private var watchedOverrides: [String: Bool] = [:]

    /// IMDb id trần (bỏ :season:episode) — dùng cho các endpoint bLoop /progress.
    private var imdbId: String { item.id.split(separator: ":").first.map(String.init) ?? item.id }

    /// TẠM ẨN nguồn phát từ addon Stremio — chỉ dùng stream bLoopServer trả về. Đổi thành true để bật lại.
    private let showAddonStreams = false

    var body: some View {
        detailContent
            .onAppear {
                cornerColors.load(urlString: item.poster)
                loadBloopMeta()
                loadMetaDetail()
                loadBloopProgress()
                if hasPreparedStreams {
                    // Quay lại từ player: KHÔNG lấy lại danh sách nguồn, nhưng phải đọc lại tiến độ mới để
                    // bấm Phát lần nữa resume đúng chỗ vừa tua (trước đây giữ offset cũ nên phát lại từ đầu).
                    refreshResumePosition()
                } else {
                    hasPreparedStreams = true
                    prepareStreamOptions()
                }
            }
    }

    private var detailContent: some View {
        ZStack(alignment: .topLeading) {
            Group {
                if cornerColors.colors.count == 4 {
                    CornerGradientBackground(colors: cornerColors.colors)
                } else {
                    Color("BackgroundColor")
                }
            }
            .ignoresSafeArea()

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    heroSection.focusSection()

                    if item.type == "series" && !seasons.isEmpty {
                        seasonEpisodeSection.focusSection()
                    }

                    VStack(alignment: .leading, spacing: 48) {
                        if !castActors.isEmpty {
                            ActorSectionView(listRole: castActors)
                                .padding(.horizontal, 60)
                        }
                        if !bloopRelated.isEmpty {
                            relatedSection
                        }
                    }
                    .padding(.top, 40)
                    .padding(.bottom, 80)
                }
            }
        }
        .ignoresSafeArea(edges: .top)
    }

    private var heroSection: some View {
        ZStack(alignment: .bottomLeading) {
            bannerView.edgesIgnoringSafeArea(.trailing)

            VStack(alignment: .leading, spacing: 16) {
                Spacer()

                if let logoUrlString = bloopMeta?.images?.logo ?? metaDetail?.logo, let logoURL = URL(string: logoUrlString) {
                    FadeInWebImage(url: logoURL) { image in
                        image.resizable().scaledToFit().frame(maxWidth: 300, maxHeight: 130)
                    }
                    .frame(maxWidth: 300, maxHeight: 130)
                } else {
                    titleView
                }

                metaInfoView

                if let genres = bloopMeta?.genres ?? metaDetail?.genres, !genres.isEmpty {
                    Text(genres.joined(separator: " • "))
                        .font(.system(size: 20))
                        .foregroundStyle(.white.opacity(0.6))
                }

                summaryView

                if let errorMessage {
                    Text(errorMessage)
                        .foregroundColor(.red)
                }

                // bLoopServer lỗi thì chỉ báo nhẹ — nguồn Stremio bên dưới vẫn dùng bình thường.
                if let bloopNotice {
                    Text(bloopNotice)
                        .font(.system(size: 20))
                        .foregroundStyle(.orange.opacity(0.9))
                }

                actionButtons
            }
            .padding(.bottom, 60)
            .frame(maxWidth: 900, alignment: .leading)
        }
        .frame(height: 880)
        .background(
            GeometryReader { geo in
                Color.clear.onAppear { screenWidth = geo.size.width }
            }
        )
    }

    @ViewBuilder
    private var bannerView: some View {
        let bannerUrlString = bloopMeta?.images?.background ?? metaDetail?.background ?? item.poster ?? ""

        DetailHeroBanner(imageURL: URL(string: bannerUrlString), screenWidth: screenWidth)
    }

    private var watchedBadge: some View {
        ZStack {
            Circle()
                .fill(Color("VArtThemeColor"))
                .frame(width: 32, height: 32)
            Image(systemName: "checkmark")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Color("ButtonText"))
        }
    }

    private var titleView: some View {
        Text(bloopMeta?.title ?? item.name)
            .font(.system(size: 48, weight: .bold))
            .foregroundStyle(.white)
            .lineLimit(2)
            .shadow(color: .black.opacity(0.6), radius: 8, y: 4)
    }

    private var metaInfoView: some View {
        // Ưu tiên dữ liệu bLoop; thiếu thì lùi về Cinemeta.
        let year = bloopMeta?.year ?? metaDetail?.releaseInfo
        let rating = bloopMeta?.rating.map { String(format: "⭐ %.1f", $0) } ?? metaDetail?.imdbRating.map { "IMDb \($0)" }
        let runtime = bloopMeta?.runtime.map { "\($0) phút" }
        let parts = [year, rating, runtime, item.type == "series" ? "Phim bộ" : "Phim lẻ"].compactMap { $0 }

        return Text(parts.joined(separator: " • "))
            .font(.system(size: 24, weight: .medium))
            .foregroundStyle(.white.opacity(0.65))
    }

    private var summaryView: some View {
        Text(bloopMeta?.summary ?? metaDetail?.description ?? "Chưa có mô tả.")
            .font(.system(size: 20))
            .foregroundStyle(.white.opacity(0.8))
            .lineLimit(4)
            .frame(maxWidth: 700, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var actionButtons: some View {
        HStack(spacing: 20) {
            playButton
        }
        .padding(.top, 8)
        .focusSection()
    }

    @ViewBuilder
    private var playButton: some View {
        // Không dùng .disabled() lúc loading — disabled khiến nút mất khả năng nhận focus, focus engine
        // sẽ nhảy lung tung ra chỗ khác. Thay vào đó vẫn giữ focus được, chỉ chặn hành động bên trong.
        if streamOptions.count == 1, let onlyOption = streamOptions.first {
            // Chỉ có đúng 1 nguồn phát thì phát luôn, khỏi bắt chọn thêm 1 bước thừa.
            Button {
                guard !isLoadingStreams else { return }
                play(with: onlyOption)
            } label: {
                playButtonLabelContent
                    .padding(.vertical, 18)
            }
            .frame(height: 80)
            .buttonStyle(.plain)
            .background(Color("VArtThemeColor"), in: RoundedRectangle(cornerRadius: 14))
            .hoverEffect()
        } else {
            Menu {
                if streamOptions.isEmpty {
                    Text("Không có nguồn phát")
                } else {
                    ForEach(streamOptions) { option in
                        Button(option.label) {
                            play(with: option)
                        }
                    }
                }
            } label: {
                playButtonLabelContent
            }
            .frame(height: 80)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .background(Color("VArtThemeColor"), in: RoundedRectangle(cornerRadius: 14))
            .hoverEffect()
        }
    }

    private var playButtonLabelContent: some View {
        HStack(spacing: 20) {
            Group {
                if isLoadingStreams {
                    ProgressView()
                        .tint(Color("ButtonText"))
                } else {
                    Image(systemName: "play.fill")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(Color("ButtonText"))
                }
            }
            .frame(width: 30, height: 30)

            Text(playLabel)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Color("ButtonText"))
        }
        .padding(.horizontal, 36)
        .frame(height: 80)
    }

    private var playLabel: String {
        let prefix = resumeOffsetMs > 0 ? "Tiếp tục" : "Phát"
        guard item.type == "series", let video = currentVideo, let season = video.season, let episode = video.episode else {
            return prefix
        }
        return "\(prefix) - Mùa \(season) Tập \(episode)"
    }

    // MARK: - Bộ chọn Mùa/Tập (hiện luôn trên trang, chỉ với series)

    private var seasonEpisodeSection: some View {
        VStack(alignment: .leading, spacing: 24) {
            seasonTabBar
            episodeRow
        }
        // .padding(.vertical, 32)
    }

    private var seasonTabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                ForEach(seasons, id: \.self) { season in
                    Button {
                        selectedSeason = season
                    } label: {
                        Text(season == 0 ? "Đặc biệt" : "Mùa \(season)")
                            .font(.system(size: 24, weight: activeSeason == season ? .bold : .regular))
                            .foregroundStyle(activeSeason == season ? Color("VArtThemeColor") : .secondary)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.card)
                }
            }
            // Chừa khoảng trống 2 bên + trên dưới để thẻ không bị clip khi zoom focus (tvOS)
            .padding(.horizontal, 40)
            .padding(.vertical, 20)
        }
    }

    private var episodeRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 40) {
                ForEach(episodes(forSeason: activeSeason)) { video in
                    episodeCard(video)
                }
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 20)
        }
    }

    // Đồng bộ kích thước/style với EpisodeCard trong SeasonSelectorView bên Plex (420x236 16:9, bo góc 14,
    // gradient dưới ảnh, viền màu khi đang là tập đang chọn).
    private func episodeCard(_ video: StremioVideoEntry) -> some View {
        let cardWidth: CGFloat = 420
        let cardHeight: CGFloat = 236
        let isCurrent = video.id == resolvedStreamId

        return VStack {
            Button {
                selectEpisode(video)
            } label: {
                ZStack(alignment: .topTrailing) {
                    WebImage(url: URL(string: video.thumbnail ?? ""), options: [.scaleDownLargeImages]) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                            .overlay {
                                Image(systemName: "film")
                                    .font(.system(size: 40))
                                    .foregroundStyle(.tertiary)
                            }
                    }
                    .frame(width: cardWidth, height: cardHeight)
                    .clipped()
                    .cornerRadius(14)

                    if isCurrent {
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(Color("VArtThemeColor"), lineWidth: 4)
                            .frame(width: cardWidth, height: cardHeight)
                    }

                    VStack {
                        Spacer()
                        LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 70)
                            .cornerRadius(14)
                    }
                    .frame(width: cardWidth, height: cardHeight)

                    // Đã xem: badge tròn ở góc (cùng style SeasonSelectorView bên Plex).
                    if isEpisodeWatched(video) {
                        watchedBadge
                            .offset(x: -10, y: 10)
                    } else if let completion = episodeCompletion(video) {
                        // Đang xem dở → thanh progress theo completion của bLoop (không cần duration thật).
                        VStack {
                            Spacer()
                            GeometryReader { geo in
                                Rectangle()
                                    .fill(Color("VArtThemeColor"))
                                    .frame(width: geo.size.width * completion, height: 6)
                                    .position(x: geo.size.width * completion / 2, y: geo.size.height - 3)
                            }
                        }
                        .frame(width: cardWidth, height: cardHeight)
                    }

                    if isCurrent {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 14, weight: .bold))
                            Text("Đang phát")
                                .font(.system(size: 18, weight: .semibold))
                        }
                        .foregroundColor(Color("ButtonText"))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Color("VArtThemeColor"), in: Capsule())
                        .offset(x: -10, y: cardHeight - 40)
                    }
                }
                .frame(width: cardWidth)
            }
            .buttonStyle(.card)
            .contextMenu {
                let watched = isEpisodeWatched(video)
                Button {
                    toggleWatched(video, to: !watched)
                } label: {
                    Label(watched ? "Đánh dấu chưa xem" : "Đánh dấu đã xem",
                          systemImage: watched ? "eye.slash" : "checkmark.circle")
                }
            }

            metadataView(video, cardWidth: cardWidth)
                .padding(.top, 12)
        }
    }

    /// Tick tay đã xem/chưa xem: cập nhật lạc quan ngay (khỏi round-trip GET), rồi POST lên bLoopServer.
    private func toggleWatched(_ video: StremioVideoEntry, to watched: Bool) {
        watchedOverrides[video.id] = watched
        guard let authKey = StremioAccountAPI.shared.authKey else { return }
        let id = video.id
        let type = item.type
        Task {
            await BLoopServerAPI.shared.setWatched(id: id, type: type, watched: watched, authKey: authKey)
        }
    }

    private func metadataView(_ video: StremioVideoEntry, cardWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Mùa \(video.season ?? 0) • Tập \(video.episode ?? 0)")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Color("VArtThemeColor"))

            if let name = video.name {
                Text(name)
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .frame(width: cardWidth, alignment: .leading)
            }

            if let overview = episodeOverview(video) {
                Text(overview)
                    .font(.system(size: 24))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .frame(width: cardWidth, alignment: .leading)
            }
        }
    }

    /// Overview của tập: ưu tiên bản đang dùng (thường TMDB), thiếu thì lấy của Cinemeta cho tập cùng id.
    private func episodeOverview(_ video: StremioVideoEntry) -> String? {
        if let o = video.overview, !o.isEmpty { return o }
        if let o = cinemetaMeta?.videos?.first(where: { $0.id == video.id })?.overview, !o.isEmpty { return o }
        return nil
    }

    private func episodes(forSeason season: Int) -> [StremioVideoEntry] {
        (metaDetail?.videos ?? [])
            .filter { $0.season == season }
            .sorted { ($0.episode ?? 0) < ($1.episode ?? 0) }
    }

    /// Toàn bộ tập theo đúng thứ tự xem: mùa tăng dần, mùa 0 (Đặc biệt) xếp cuối — khớp thứ tự tab mùa.
    private var orderedEpisodes: [StremioVideoEntry] {
        (metaDetail?.videos ?? []).sorted { lhs, rhs in
            let lhsSeason = lhs.season ?? 0
            let rhsSeason = rhs.season ?? 0
            if lhsSeason != rhsSeason {
                if lhsSeason == 0 { return false }
                if rhsSeason == 0 { return true }
                return lhsSeason < rhsSeason
            }
            return (lhs.episode ?? 0) < (rhs.episode ?? 0)
        }
    }

    /// Xem xong tập hiện tại (>=95%) thì nút Phát phải mời tập KẾ chứ không mời xem lại tập cũ — vì
    /// state library Stremio chỉ nhớ "tập xem gần nhất", quay về detail sẽ luôn trỏ lại đúng tập đó.
    /// Nhảy liên tiếp qua các tập đã xem để về đúng tập chưa xem đầu tiên (xem liền mấy tập cũng đúng).
    /// - Returns: true nếu có đổi tập (và đã tự nạp lại nguồn phát cho tập mới).
    @discardableResult
    private func advanceToNextUnwatchedEpisode() -> Bool {
        guard item.type == "series", !resolvedStreamId.isEmpty else { return false }
        // Người dùng tự bấm chọn tập thì tôn trọng lựa chọn đó, không tự nhảy đi chỗ khác.
        guard !userPickedEpisode else { return false }

        let list = orderedEpisodes
        guard var index = list.firstIndex(where: { $0.id == resolvedStreamId }) else { return false }

        var moved = false
        while isEpisodeWatched(list[index]), index + 1 < list.count {
            index += 1
            moved = true
        }
        guard moved else { return false }

        let next = list[index]
        print("[Stremio] Tập \(resolvedStreamId) đã xem xong → nút Phát chuyển sang \(next.id)")

        resolvedStreamId = next.id
        resumeOffsetMs = 0
        knownDurationMs = 0
        selectedSeason = next.season
        fetchStreamOptions(for: next.id)
        return true
    }

    private func selectEpisode(_ video: StremioVideoEntry) {
        print("[Stremio] Chọn tập: \(video.id)")
        userPickedEpisode = true
        resolvedStreamId = video.id

        if video.id == existingLibraryItem?.state?.videoId {
            resumeOffsetMs = Int(existingLibraryItem?.state?.timeOffset ?? 0)
            knownDurationMs = Int(existingLibraryItem?.state?.duration ?? 0)
        } else {
            resumeOffsetMs = 0
            knownDurationMs = 0
        }

        fetchStreamOptions(for: video.id)
    }

    // MARK: - Load meta chi tiết cho hero (banner/logo/mô tả/thể loại/danh sách tập)

    /// bLoop /meta (hero + cast + directors) và /related — gọi SONG SONG, không chặn nhau, không chặn hero.
    private func loadBloopMeta() {
        guard let authKey = StremioAccountAPI.shared.authKey else { return }
        let type = item.type
        let id = imdbId
        Task {
            if let meta = try? await BLoopServerAPI.shared.fetchMeta(type: type, id: id, authKey: authKey) {
                await MainActor.run { bloopMeta = meta }
            }
        }
        Task {
            let related = await BLoopServerAPI.shared.fetchRelated(type: type, id: id, authKey: authKey)
            if !related.isEmpty {
                await MainActor.run { bloopRelated = related }
            }
        }
    }

    /// Diễn viên map sang PlexActor để dùng lại ActorSectionView y như Plex.
    private var castActors: [PlexActor] {
        (bloopMeta?.cast ?? []).map {
            PlexActor(id: $0.id, tagKey: "", role: $0.character ?? "", tag: $0.name, thumbnail: $0.photo ?? "")
        }
    }

    @ViewBuilder
    private var relatedSection: some View {
        SectionView(
            sectionTitle: "Liên quan",
            hubKey: "bloop-related",
            metadatas: bloopRelated.map {
                PlexMetaData.placeholder(id: $0.detailId, title: $0.title ?? "", poster: $0.poster, background: nil, type: $0.type)
            },
            isLandscapeSection: false,
            isDiscover: false,
            onSelectItem: { metadata in
                guard let card = bloopRelated.first(where: { $0.detailId == metadata.id }) else { return }
                let newItem = StremioMeta(id: card.detailId, type: card.type, name: card.title ?? "", poster: card.poster, background: nil)
                navPathManager.push(.stremioMovieDetail(item: newItem, addons: addons))
            },
            subtitleProvider: { metadata in
                bloopRelated.first(where: { $0.detailId == metadata.id })?.type == "series" ? "Phim bộ" : "Phim lẻ"
            }
        )
        .focusSection()
    }

    private func loadMetaDetail() {
        // Placeholder nhanh từ Cinemeta để hero không trống trong lúc chờ TMDB (thường TMDB chậm hơn vì
        // đi qua server addon + localize). Cinemeta chỉ set nếu bản TMDB chính chưa về.
        if let cinemetaBase = addons.cinemeta?.baseURL {
            Task {
                guard let detail = try? await StremioAPI.shared.fetchMetaDetail(baseURL: cinemetaBase, type: item.type, id: item.id) else { return }
                await MainActor.run {
                    cinemetaMeta = detail // luôn giữ để fallback overview từng tập, kể cả khi hero dùng TMDB
                    guard !hasPrimaryMeta else { return }
                    applyMeta(detail)
                }
            }
        }

        // Nguồn chính: TMDB addon (title/summary tiếng Việt). Không có TMDB thì fallback duyệt mọi addon.
        Task {
            let primaryBases = addons.tmdb.map { [$0.baseURL] } ?? addonBaseURLs
            for base in primaryBases {
                guard let detail = try? await StremioAPI.shared.fetchMetaDetail(baseURL: base, type: item.type, id: item.id) else { continue }
                await MainActor.run {
                    hasPrimaryMeta = true
                    applyMeta(detail)
                }
                return
            }
        }
    }

    private func applyMeta(_ detail: StremioMetaDetail) {
        metaDetail = detail
        // Có danh sách tập rồi mới biết tập kế là tập nào. Danh sách tập và tiến độ bLoop về theo 2 luồng
        // song song không đảm bảo thứ tự → áp lại resume/advance ở đây (đề phòng progress về trước).
        applyBloopResume()
    }

    // MARK: - Chuẩn bị vị trí resume + danh sách nguồn phát để chọn khi bấm Phát

    /// Đọc lại tiến độ resume từ library cho stream ĐANG chọn — gọi khi quay lại từ player (tiến độ vừa
    /// xem/tua đã lưu lên server). Chỉ cập nhật offset/duration, không đụng danh sách nguồn.
    // MARK: - Tiến độ xem từ bLoopServer

    /// Khoá episode "season:episode" cho 1 tập (bLoop dùng key này); phim lẻ trả nil.
    private func episodeKey(_ video: StremioVideoEntry) -> String? {
        guard let s = video.season, let e = video.episode else { return nil }
        return "\(s):\(e)"
    }

    /// Khoá episode suy từ streamId "tt:s:e"; phim lẻ / id trần trả nil.
    private func episodeKey(forStreamId streamId: String) -> String? {
        let parts = streamId.split(separator: ":")
        guard parts.count >= 3 else { return nil }
        return "\(parts[1]):\(parts[2])"
    }

    /// Đã xem chưa: ưu tiên tick tay (optimistic) → bLoopServer → cuối cùng mới tới watched cục bộ (95%).
    private func isEpisodeWatched(_ video: StremioVideoEntry) -> Bool {
        if let o = watchedOverrides[video.id] { return o }
        if let w = bloopProgress?.progress(episodeKey: episodeKey(video))?.watched { return w }
        return watchedService.isWatched(video.id)
    }

    /// Tỉ lệ xem dở (0..1) từ bLoop để vẽ progress bar — không cần biết duration thật.
    private func episodeCompletion(_ video: StremioVideoEntry) -> Double? {
        guard let p = bloopProgress?.progress(episodeKey: episodeKey(video)) else { return nil }
        if p.watched == true { return nil }
        guard let c = p.completion, c > 0.01, c < 0.99 else { return nil }
        return c
    }

    private func loadBloopProgress() {
        guard let authKey = StremioAccountAPI.shared.authKey else { return }
        let type = item.type
        let imdb = imdbId
        Task {
            let response = await BLoopServerAPI.shared.fetchProgress(type: type, imdb: imdb, authKey: authKey)
            guard let response else { return }
            await MainActor.run {
                bloopProgress = response
                // Race-safe: progress có thể về trước/sau danh sách tập — áp lại resume/advance khi nó về.
                applyBloopResume()
            }
        }
    }

    /// Áp tiến độ bLoop lên stream đang chọn: xem xong thì nhảy tập kế, chưa thì set vị trí resume.
    private func applyBloopResume() {
        guard !resolvedStreamId.isEmpty else { return }
        // Tập đang trỏ đã xem xong → nhảy sang tập chưa xem kế tiếp (advance tự dùng isEpisodeWatched).
        if advanceToNextUnwatchedEpisode() { return }
        // Chưa xem xong: bLoop là nguồn chính xác hơn thư viện → đè vị trí resume.
        let key = episodeKey(forStreamId: resolvedStreamId)
        if let p = bloopProgress?.progress(episodeKey: key), p.watched != true, let pos = p.position, pos > 0 {
            resumeOffsetMs = Int(pos * 1000)
        }
    }

    private func refreshResumePosition() {
        guard !libraryItemId.isEmpty, let authKey = StremioAccountAPI.shared.authKey else { return }
        Task {
            guard let items = try? await StremioAccountAPI.shared.fetchLibraryItems(authKey: authKey),
                  let existing = items.first(where: { $0.id == libraryItemId }) else { return }
            await MainActor.run {
                existingLibraryItem = existing
                // Chỉ resume khi state đang trỏ đúng stream hiện tại (tập vừa xem, hoặc phim lẻ). Nếu vừa
                // nhảy sang tập kế (advance) thì stateVideoId khác resolvedStreamId → giữ offset 0 cho tập mới.
                if item.type == "movie" || existing.state?.videoId == resolvedStreamId {
                    resumeOffsetMs = Int(existing.state?.timeOffset ?? 0)
                    knownDurationMs = Int(existing.state?.duration ?? 0)
                }
            }
        }
    }

    private func prepareStreamOptions() {
        Task {
            let resolvedLibraryItemId = item.id.split(separator: ":").first.map(String.init) ?? item.id

            var existing: StremioLibraryItem?
            var offsetMs = 0
            var durationMs = 0

            if let authKey = StremioAccountAPI.shared.authKey,
               let libraryItems = try? await StremioAccountAPI.shared.fetchLibraryItems(authKey: authKey) {
                existing = libraryItems.first { $0.id == resolvedLibraryItemId }
                offsetMs = Int(existing?.state?.timeOffset ?? 0)
                durationMs = Int(existing?.state?.duration ?? 0)
            }

            // Series bấm từ danh mục chưa có season/episode trong id. Tự chọn: tập đang xem dở nếu có,
            // chưa xem bao giờ thì mặc định Mùa 1 Tập 1 (giống Plex tự vào tập đầu khi chưa có lịch sử).
            var streamId = item.id
            if item.type == "series" && !item.id.contains(":") {
                if let resumeVideoId = existing?.state?.videoId, !resumeVideoId.isEmpty {
                    streamId = resumeVideoId
                } else {
                    streamId = "\(item.id):1:1"
                    offsetMs = 0
                    durationMs = 0
                }
            }

            let advanced = await MainActor.run { () -> Bool in
                libraryItemId = resolvedLibraryItemId
                existingLibraryItem = existing
                resumeOffsetMs = offsetMs
                knownDurationMs = durationMs
                resolvedStreamId = streamId

                // Tập vừa resolve từ library có thể đã xem xong rồi (vào lại app sau khi xem hết tập cũ)
                // — nhảy luôn sang tập kế, và chính nó tự nạp nguồn phát cho tập mới.
                return advanceToNextUnwatchedEpisode()
            }

            if !advanced {
                fetchStreamOptions(for: streamId)
            }
        }
    }

    private func fetchStreamOptions(for streamId: String) {
        let token = UUID()
        streamFetchToken = token

        isLoadingStreams = true
        streamOptions = []
        extraSubtitleStreams = []
        errorMessage = nil
        bloopNotice = nil

        let type = item.type
        let bases = addonBaseURLs

        // bLoopServer: nguồn riêng (addon Drive nằm ở tài khoản chủ), luôn xếp TRƯỚC nguồn Stremio.
        // Chạy song song với addon, lỗi bên này không được làm hỏng danh sách bên kia.
        if let authKey = StremioAccountAPI.shared.authKey {
            Task {
                do {
                    let response = try await BLoopServerAPI.shared.fetchStreams(type: type, id: streamId, authKey: authKey)
                    // errors không rỗng CHỈ nghĩa là vài addon lỗi — phần còn lại vẫn dùng được.
                    if let errors = response.errors, !errors.isEmpty {
                        print("[bLoop] \(errors.count) addon lỗi, vẫn dùng các nguồn còn lại")
                    }

                    var options: [StremioStreamOption] = []
                    var subs: [StremioStream] = []
                    for bloopStream in response.streams {
                        guard let playURL = BLoopServerAPI.shared.playURL(sid: bloopStream.sid, authKey: authKey) else { continue }
                        let asStremioStream = StremioStream(
                            url: playURL.absoluteString,
                            title: bloopStream.displayLabel,
                            name: bloopStream.addonName,
                            subtitles: nil
                        )
                        if bloopStream.isSubtitleStream {
                            // Không bao giờ tự phát file phụ đề — tách sang danh sách phụ đề.
                            subs.append(asStremioStream)
                        } else {
                            options.append(StremioStreamOption(addonBase: BLoopServerAPI.shared.baseURL, stream: asStremioStream, bloop: bloopStream))
                        }
                    }

                    await MainActor.run {
                        guard streamFetchToken == token else { return }
                        print("[bLoop] \(options.count) nguồn phát, \(subs.count) phụ đề cho \(streamId)")
                        // Chèn đầu danh sách để bLoop luôn đứng trước nguồn Stremio.
                        streamOptions.insert(contentsOf: options, at: 0)
                        extraSubtitleStreams.append(contentsOf: subs)
                        if !options.isEmpty { isLoadingStreams = false }
                        // Đang ẩn addon → bLoop là nguồn duy nhất: tự tắt loading + báo rỗng nếu không có gì.
                        if !showAddonStreams {
                            isLoadingStreams = false
                            if streamOptions.isEmpty { errorMessage = "Không tìm được nguồn phát cho mục này" }
                        }
                    }
                } catch {
                    let message = (error as? BLoopServerError)?.userMessage ?? "Không lấy được nguồn từ bLoopServer."
                    print("[bLoop] lỗi lấy /streams: \(message)")
                    await MainActor.run {
                        guard streamFetchToken == token else { return }
                        bloopNotice = message
                        // Ẩn addon → bLoop là nguồn duy nhất, lỗi thì phải tắt loading, không để quay mãi.
                        if !showAddonStreams { isLoadingStreams = false }
                    }
                }
            }
        }

        // Đang tạm ẩn nguồn addon → chỉ dùng bLoop, bỏ hẳn luồng hỏi addon bên dưới.
        guard showAddonStreams else { return }

        Task {
            // Hỏi tất cả addon SONG SONG, không chờ nhau. Addon nào trả về trước thì gom nguồn của nó vào
            // ngay và tắt loading — khỏi phải đợi mấy addon chậm.
            await withTaskGroup(of: (options: [StremioStreamOption], subs: [StremioStream]).self) { group in
                for base in bases {
                    group.addTask {
                        guard let streams = try? await StremioAPI.shared.fetchStreams(baseURL: base, type: type, id: streamId) else {
                            return ([], [])
                        }
                        var opts: [StremioStreamOption] = []
                        // Một số addon trả lẫn link phụ đề rời ngay trong /stream — gom riêng, không bỏ.
                        var subs: [StremioStream] = []
                        for stream in streams where stream.url != nil {
                            let option = StremioStreamOption(addonBase: base, stream: stream)
                            if option.isSubtitleFile {
                                subs.append(stream)
                            } else {
                                opts.append(option)
                            }
                        }
                        return (opts, subs)
                    }
                }

                for await result in group {
                    await MainActor.run {
                        // Đổi tập khi đang tải → token khác, bỏ kết quả của lượt cũ.
                        guard streamFetchToken == token else { return }
                        streamOptions.append(contentsOf: result.options)
                        extraSubtitleStreams.append(contentsOf: result.subs)
                        // Có nguồn phát đầu tiên là bỏ loading ngay; addon về sau vẫn append thêm vào danh sách.
                        if !result.options.isEmpty {
                            isLoadingStreams = false
                        }
                    }
                }
            }

            await MainActor.run {
                guard streamFetchToken == token else { return }
                print("[Stremio] Có \(streamOptions.count) nguồn phát, \(extraSubtitleStreams.count) sub rời riêng cho \(streamId)")
                isLoadingStreams = false
                if streamOptions.isEmpty {
                    errorMessage = "Không tìm được nguồn phát cho mục này"
                }
            }
        }
    }

    private func play(with option: StremioStreamOption) {
        // Nguồn bLoopServer: kiểm tra sid còn sống không TRƯỚC khi giao cho player, để bắt 410 (file đã bị
        // đổi tên/gỡ khỏi Drive) mà tự tải lại danh sách, thay vì để player chết với lỗi khó hiểu.
        guard let bloop = option.bloop, let authKey = StremioAccountAPI.shared.authKey else {
            startPlayback(with: option)
            return
        }

        Task {
            do {
                try await BLoopServerAPI.shared.preflight(sid: bloop.sid, authKey: authKey)
                await MainActor.run { startPlayback(with: option) }
            } catch {
                let bloopError = (error as? BLoopServerError) ?? .transport
                await MainActor.run {
                    errorMessage = bloopError.userMessage
                    // 410/400: sid hỏng → tự lấy danh sách mới rồi mời chọn lại.
                    if bloopError.needsStreamRefresh {
                        fetchStreamOptions(for: resolvedStreamId)
                    }
                }
            }
        }
    }

    private func startPlayback(with option: StremioStreamOption) {
        print("[Stremio] Chọn nguồn: \(option.label)")

        // Gộp sub rời tìm thấy riêng trong /stream (không nằm trong "subtitles" của bản được chọn) vào chung.
        let mergedSubtitles = (option.stream.subtitles ?? []) + extraSubtitleStreams.compactMap { stream -> StremioStreamSubtitle? in
            guard let url = stream.url else { return nil }
            return StremioStreamSubtitle(id: nil, url: url, lang: stream.title ?? stream.name)
        }
        let streamForPlayback = StremioStream(url: option.stream.url, title: option.stream.title, name: option.stream.name, subtitles: mergedSubtitles)

        let streamItem = StremioMeta(id: resolvedStreamId, type: item.type, name: item.name, poster: item.poster, background: item.background)
        // Ảnh ngang cho lớp che khi load: ưu tiên still của tập → background phim → cuối cùng mới poster dọc.
        let coverImage = metaDetail?.background ?? item.poster
        guard let playbackData = StremioPlaybackConverter.buildPlaybackData(
            item: streamItem,
            stream: streamForPlayback,
            resumeOffsetMs: resumeOffsetMs,
            knownDurationMs: knownDurationMs,
            libraryItemId: StremioAccountAPI.shared.authKey != nil ? libraryItemId : nil,
            existing: existingLibraryItem,
            coverImageUrl: coverImage,
            logoUrl: metaDetail?.logo
        ) else {
            errorMessage = "Nguồn phát không hợp lệ"
            return
        }

        // Đã bấm Phát = chốt xem tập này, không còn là "đang chọn tập tay" nữa. Bỏ cờ để khi xem xong
        // quay về, advanceToNextUnwatchedEpisode được phép nhảy sang tập kế (nếu tập này đã đạt 95%).
        userPickedEpisode = false

        navPathManager.push(.videoPlayer(playbackData: playbackData))
    }
}
