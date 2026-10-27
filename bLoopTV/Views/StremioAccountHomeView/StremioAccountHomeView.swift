//
//  StremioAccountHomeView.swift
//  bLoopTV
//

import SwiftUI

struct StremioAccountHomeView: View {
    private static let topAnchorId = "homeTop"

    @EnvironmentObject var navPathManager: NavigationPathManager
    @StateObject private var viewModel = StremioHomeViewModel()
    /// Hero còn nằm trong màn hình không — cuộn khỏi thì ngừng tự chuyển trang.
    @State private var isHeroVisible = true
    @SwiftUI.Environment(\.scenePhase) private var scenePhase

    private var hasHero: Bool { !viewModel.heroItems.isEmpty }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header(proxy: proxy)
                        .id(Self.topAnchorId)

                    LazyVStack(alignment: .leading, spacing: 34) {
                        statusView

                        if let continueRow = viewModel.continueRow {
                            HomeRowView(row: continueRow, onSelect: open)
                                .equatable()
                        }

                        if !viewModel.channels.isEmpty {
                            HomeChannelRowView(channels: viewModel.channels) { channel in
                                navPathManager.push(.bloopChannel(code: channel.code, name: channel.name, playback: channel.playback))
                            }
                            .equatable()
                        }

                        ForEach(viewModel.catalogRows) { row in
                            HomeRowView(row: row, onSelect: open)
                                .equatable()
                        }
                    }
                    // Hàng đầu đè lên phần đáy đã tan vào nền của hero, lấp ló cuối màn hình như app Apple TV.
                    .padding(.top, hasHero ? -70 : 30)
                    .padding(.bottom, 80)
                }
            }
            .scrollIndicators(.hidden)
        }
        .background(Color("BackgroundColor"))
        .ignoresSafeArea()
        .onAppear { viewModel.onAppear() }
        // Chạy lại mỗi lần Home hiện ra (kể cả quay về từ kênh/detail) và khi app mở lại từ nền; rời Home
        // hoặc app xuống nền thì tự dừng.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await viewModel.refreshChannels()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }

    @ViewBuilder
    private func header(proxy: ScrollViewProxy) -> some View {
        ZStack(alignment: .top) {
            if hasHero {
                HomeHeroView(
                    items: viewModel.heroItems,
                    isActive: isHeroVisible,
                    onSelect: { open($0.meta) },
                    onFocus: {
                        // Focus engine chỉ cuộn vừa đủ lộ nút → ép về hẳn đỉnh để thấy trọn hero + top bar.
                        withAnimation(.easeOut(duration: 0.35)) {
                            proxy.scrollTo(Self.topAnchorId, anchor: .top)
                        }
                    }
                )
                .onScrollVisibilityChange(threshold: 0.4) { isHeroVisible = $0 }
                .transition(.opacity)
            } else {
                // Giữ chỗ cho top bar khi chưa/không có hero.
                Color.clear.frame(height: 170)
            }

            topBar
                .focusSection()
        }
        .animation(.easeInOut(duration: 0.4), value: hasHero)
    }

    @ViewBuilder
    private var statusView: some View {
        if viewModel.isEmpty {
            if viewModel.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 200)
            } else if let errorMessage = viewModel.errorMessage {
                Text(errorMessage)
                    .foregroundColor(.red)
                    .padding(.horizontal, HomeRowView.horizontalInset)
            }
        }
    }

    private func open(_ card: HomeCardItem) {
        open(card.meta)
    }

    private func open(_ meta: StremioMeta) {
        navPathManager.push(.stremioMovieDetail(item: meta, addons: viewModel.addons))
    }

    // MARK: - Top bar riêng của "Home" Stremio, avatar = tài khoản Stremio đang đăng nhập
    private var topBar: some View {
        HomeTopBar {
            ServerSwitcherMenu()

            Button {
                navPathManager.push(.stremioSearch(addons: viewModel.addons))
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
}
