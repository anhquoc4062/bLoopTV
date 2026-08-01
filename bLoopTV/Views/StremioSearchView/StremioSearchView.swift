//
//  StremioSearchView.swift
//  bLoopTV
//
//  Tìm kiếm qua bLoopServer /search. Thường (Cinemeta): 1 request tách sẵn movies/series. AI (Gemini):
//  bắn 2 request song song (movie/series), mỗi nhóm tự cập nhật ngay khi xong. Toggle AI do người dùng
//  tự lưu (UserDefaults), KHÔNG dựa vào aiAvailable — server tự lùi về Cinemeta nếu chưa cấu hình key AI.
//

import SwiftUI
import Combine

@MainActor
private final class StremioSearchViewModel: ObservableObject {
    @Published var searchText = ""
    @Published var aiEnabled: Bool {
        didSet {
            UserDefaults.standard.set(aiEnabled, forKey: Self.aiKey)
            // Đổi chế độ thì tìm lại từ khoá hiện tại luôn cho khớp.
            let trimmed = submittedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 2 { performSearch(trimmed) }
        }
    }
    @Published private(set) var submittedQuery = ""
    @Published private(set) var movies: [BLoopCard] = []
    @Published private(set) var series: [BLoopCard] = []
    @Published private(set) var isSearching = false
    @Published private(set) var errorMessage: String?

    private static let aiKey = "StremioAISearchEnabled"
    private var cancellables = Set<AnyCancellable>()
    private var searchTask: Task<Void, Never>?

    init() {
        aiEnabled = UserDefaults.standard.bool(forKey: Self.aiKey)
    }

    func start() {
        guard cancellables.isEmpty else { return }
        $searchText
            .removeDuplicates()
            // Debounce 2s: tvOS không có tín hiệu "đang gõ", chờ ngừng lâu mới tìm (đỡ spam, nhất là AI).
            .debounce(for: .milliseconds(2000), scheduler: RunLoop.main)
            .sink { [weak self] text in
                guard let self else { return }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.count >= 2 {
                    self.performSearch(trimmed)
                } else if trimmed.isEmpty {
                    self.clear()
                }
            }
            .store(in: &cancellables)
    }

    private func clear() {
        searchTask?.cancel()
        submittedQuery = ""
        movies = []
        series = []
        isSearching = false
        errorMessage = nil
    }

    private func performSearch(_ query: String) {
        // Huỷ lượt trước, KỂ CẢ request đang chạy — kết quả cũ về trễ không đè lên từ khoá mới.
        searchTask?.cancel()

        submittedQuery = query
        isSearching = true
        errorMessage = nil
        movies = []
        series = []

        guard let authKey = StremioAccountAPI.shared.authKey else {
            isSearching = false
            errorMessage = "Chưa đăng nhập Stremio"
            return
        }
        let ai = aiEnabled

        searchTask = Task {
            if ai {
                // AI: 2 request song song, mỗi nhóm update ngay khi request của nó xong.
                async let m: Void = fetchAI(query, type: "movie", authKey: authKey)
                async let s: Void = fetchAI(query, type: "series", authKey: authKey)
                _ = await (m, s)
                if !Task.isCancelled { isSearching = false; setNoResultIfEmpty() }
            } else {
                do {
                    let resp = try await BLoopServerAPI.shared.search(query: query, authKey: authKey)
                    if Task.isCancelled { return }
                    movies = resp.movies ?? []
                    series = resp.series ?? []
                    isSearching = false
                    setNoResultIfEmpty()
                } catch is CancellationError {
                    // Bị huỷ do gõ tiếp — KHÔNG phải lỗi, im lặng.
                } catch {
                    if Task.isCancelled { return }
                    errorMessage = (error as? BLoopServerError)?.userMessage ?? "Không tìm được."
                    isSearching = false
                }
            }
        }
    }

    private func fetchAI(_ query: String, type: String, authKey: String) async {
        do {
            let resp = try await BLoopServerAPI.shared.search(query: query, aiSearch: true, type: type, authKey: authKey)
            if Task.isCancelled { return }
            if type == "movie" { movies = resp.movies ?? [] } else { series = resp.series ?? [] }
        } catch is CancellationError {
            // huỷ — im lặng
        } catch {
            print("[bLoop] AI search \(type) lỗi: \(error)")
        }
    }

    private func setNoResultIfEmpty() {
        if movies.isEmpty && series.isEmpty { errorMessage = "Không tìm thấy kết quả nào" }
    }
}

struct StremioSearchView: View {
    let addons: [StremioInstalledAddon]

    @EnvironmentObject var navPathManager: NavigationPathManager
    @StateObject private var viewModel = StremioSearchViewModel()

    var body: some View {
        VStack(spacing: 0) {
            if viewModel.submittedQuery.isEmpty && !viewModel.isSearching {
                initialStateView
            } else {
                resultsView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .searchable(text: $viewModel.searchText, prompt: viewModel.aiEnabled ? "Tìm bằng AI..." : "Tìm phim, series...")
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    viewModel.aiEnabled.toggle()
                } label: {
                    Label(viewModel.aiEnabled ? "AI: Bật" : "AI: Tắt",
                          systemImage: viewModel.aiEnabled ? "sparkles" : "magnifyingglass")
                }
            }
        }
        .onAppear { viewModel.start() }
    }

    private var initialStateView: some View {
        VStack(spacing: 20) {
            Image(systemName: viewModel.aiEnabled ? "sparkles.magnifyingglass" : "magnifyingglass")
                .font(.system(size: 80))
                .foregroundColor(.gray)
            Text(viewModel.aiEnabled ? "Nhập nội dung để tìm bằng AI" : "Nhập tên phim, series để tìm")
                .foregroundColor(.gray)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var resultsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 50) {
                HStack {
                    Text(viewModel.isSearching ? "Đang tìm kiếm..." : "Kết quả cho '\(viewModel.submittedQuery)'")
                    if viewModel.isSearching { ProgressView().controlSize(.small) }
                }
                .font(.headline)
                .padding(.horizontal, 60)

                if let errorMessage = viewModel.errorMessage, !viewModel.isSearching {
                    Text(errorMessage)
                        .foregroundColor(.red)
                        .padding(.horizontal, 60)
                }

                // 2 mục cuộn ngang (Phim Lẻ / Phim Bộ) — dùng lại SectionView như Home.
                cardSection(title: "Phim Lẻ", cards: viewModel.movies)
                cardSection(title: "Phim Bộ", cards: viewModel.series)
            }
            .padding(.vertical, 40)
        }
    }

    @ViewBuilder
    private func cardSection(title: String, cards: [BLoopCard]) -> some View {
        if !cards.isEmpty {
            SectionView(
                sectionTitle: title,
                hubKey: "bloop-search-\(title)",
                metadatas: cards.map {
                    PlexMetaData.placeholder(id: $0.detailId, title: $0.title ?? "", poster: $0.poster, background: nil, type: $0.type)
                },
                isLandscapeSection: false,
                isDiscover: false,
                onSelectItem: { metadata in
                    guard let card = cards.first(where: { $0.detailId == metadata.id }) else { return }
                    let item = StremioMeta(id: card.detailId, type: card.type, name: card.title ?? "", poster: card.poster, background: nil)
                    navPathManager.push(.stremioMovieDetail(item: item, addons: addons))
                },
                subtitleProvider: { _ in title == "Phim Bộ" ? "Phim bộ" : "Phim lẻ" }
            )
            .focusSection()
        }
    }
}
