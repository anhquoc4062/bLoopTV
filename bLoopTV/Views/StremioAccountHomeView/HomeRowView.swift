//
//  HomeRowView.swift
//  bLoopTV
//
//  1 hàng ngang của Home bLoop/Stremio, vẽ theo HomeRowStyle. Thẻ ở đây cố tình gọn (không @State,
//  không GeometryReader, ảnh giải mã đúng cỡ thẻ) để cuộn mượt với nhiều hàng.
//

import SwiftUI
import SDWebImageSwiftUI

struct HomeRowView: View, Equatable {
    static let horizontalInset: CGFloat = 80
    /// Chừa chỗ trên/dưới cho thẻ phóng to khi focus.
    private static let focusPadding: CGFloat = 28

    let row: HomeRow
    let onSelect: (HomeCardItem) -> Void

    /// Chỉ so dữ liệu — closure không ảnh hưởng nội dung vẽ, nhờ vậy hàng không đổi thì khỏi render lại.
    static func == (lhs: HomeRowView, rhs: HomeRowView) -> Bool {
        lhs.row == rhs.row
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(row.title)
                .font(.system(size: 31, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, Self.horizontalInset)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: row.style.spacing) {
                    ForEach(row.items) { item in
                        card(for: item)
                    }
                }
                .padding(.vertical, Self.focusPadding)
            }
            .contentMargins(.horizontal, Self.horizontalInset, for: .scrollContent)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            // Cao cố định → LazyVStack biết trước chiều cao hàng, cuộn dọc không giật/nhảy.
            .frame(height: row.style.cardHeight + Self.focusPadding * 2)
        }
        .focusSection()
    }

    @ViewBuilder
    private func card(for item: HomeCardItem) -> some View {
        switch row.style {
        case .continueWatching:
            HomeContinueCard(item: item) { onSelect(item) }
        case .top10:
            HomeRankedCard(item: item) { onSelect(item) }
        case .poster:
            HomePosterCard(item: item, size: HomeRowStyle.posterSize, showsRating: false) { onSelect(item) }
        case .featured:
            HomePosterCard(item: item, size: HomeRowStyle.featuredSize, showsRating: true) { onSelect(item) }
        }
    }
}

extension HomeRowStyle {
    static let posterSize = CGSize(width: 230, height: 345)
    static let featuredSize = CGSize(width: 300, height: 450)
    static let landscapeSize = CGSize(width: 440, height: 248)
    /// Chiều cao phần chữ dưới thẻ (tên + dòng phụ).
    static let captionHeight: CGFloat = 78

    var spacing: CGFloat {
        switch self {
        case .continueWatching: return 44
        case .top10: return 30
        case .poster: return 40
        case .featured: return 48
        }
    }

    /// Chiều cao cả thẻ (ảnh + chữ), chưa gồm khoảng chừa cho focus.
    var cardHeight: CGFloat {
        switch self {
        case .continueWatching: return Self.landscapeSize.height + Self.captionHeight
        case .top10: return Self.posterSize.height
        case .poster: return Self.posterSize.height + Self.captionHeight
        case .featured: return Self.featuredSize.height + Self.captionHeight
        }
    }
}

// MARK: - Thành phần dùng chung

/// Ảnh thẻ: giải mã thu nhỏ đúng cỡ hiển thị (tvOS vẽ @2x) thay vì giữ nguyên ảnh gốc trong RAM.
struct HomeCardImage: View {
    let url: URL?
    let size: CGSize

    var body: some View {
        WebImage(
            url: url,
            context: [.imageThumbnailPixelSize: CGSize(width: size.width * 2, height: size.height * 2)]
        ) { image in
            image
                .resizable()
                .aspectRatio(contentMode: .fill)
        } placeholder: {
            Color(red: 0.15, green: 0.17, blue: 0.2)
        }
        .cancelOnDisappear(true)
        .transition(.fade(duration: 0.25))
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}

private struct HomeCardCaption: View {
    let title: String
    let subtitle: String
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.white)
            Text(subtitle)
                .font(.system(size: 21))
                .foregroundStyle(Color(hex: "#a0aab1"))
        }
        .lineLimit(1)
        .frame(width: width, height: HomeRowStyle.captionHeight, alignment: .bottomLeading)
    }
}

// MARK: - Các kiểu thẻ

private struct HomePosterCard: View {
    let item: HomeCardItem
    let size: CGSize
    let showsRating: Bool
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: action) {
                HomeCardImage(url: item.posterURL, size: size)
                    .overlay(alignment: .topTrailing) {
                        if showsRating, let rating = item.rating {
                            Label(String(format: "%.1f", rating), systemImage: "star.fill")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(.black.opacity(0.65)))
                                .padding(12)
                        }
                    }
            }
            .buttonStyle(.card)

            HomeCardCaption(title: item.meta.name, subtitle: item.subtitle, width: size.width)
        }
    }
}

/// Poster kèm số thứ hạng to nằm lấp sau mép trái poster.
private struct HomeRankedCard: View {
    let item: HomeCardItem
    let action: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: -26) {
            Text("\(item.rank ?? 0)")
                .font(.system(size: 250, weight: .black, design: .rounded))
                .kerning(-14)
                .foregroundStyle(
                    LinearGradient(
                        colors: [.white.opacity(0.75), .white.opacity(0.12)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(height: HomeRowStyle.posterSize.height, alignment: .bottom)
                .padding(.bottom, -34)
                .accessibilityHidden(true)

            Button(action: action) {
                HomeCardImage(url: item.posterURL, size: HomeRowStyle.posterSize)
            }
            .buttonStyle(.card)
            .accessibilityLabel("\(item.rank ?? 0). \(item.meta.name)")
        }
    }
}

/// Thẻ ngang "Xem Tiếp": ảnh nền, logo (hoặc tên) góc dưới, thanh tiến độ sát đáy.
private struct HomeContinueCard: View {
    let item: HomeCardItem
    let action: () -> Void

    private var size: CGSize { HomeRowStyle.landscapeSize }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: action) {
                HomeCardImage(url: item.landscapeURL ?? item.posterURL, size: size)
                    .overlay {
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.75)],
                            startPoint: .center,
                            endPoint: .bottom
                        )
                    }
                    .overlay(alignment: .bottomLeading) {
                        if let logoURL = item.logoURL {
                            WebImage(url: logoURL, context: [.imageThumbnailPixelSize: CGSize(width: 440, height: 160)]) { image in
                                image
                                    .resizable()
                                    .scaledToFit()
                            } placeholder: {
                                Color.clear
                            }
                            .cancelOnDisappear(true)
                            .frame(maxWidth: 220, maxHeight: 80, alignment: .bottomLeading)
                            .padding(.leading, 20)
                            .padding(.bottom, 24)
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if item.progress > 0 {
                            ZStack(alignment: .leading) {
                                Rectangle().fill(.white.opacity(0.25))
                                Rectangle()
                                    .fill(Color("VArtThemeColor"))
                                    .frame(width: size.width * min(item.progress, 1))
                            }
                            .frame(height: 7)
                        }
                    }
            }
            .buttonStyle(.card)

            HomeCardCaption(title: item.meta.name, subtitle: item.subtitle, width: size.width)
        }
    }
}

// MARK: - Kênh trực tiếp

/// Hàng "Kênh": mỗi thẻ là 1 kênh đang lên sóng, hiện luôn mục đang chiếu.
struct HomeChannelRowView: View, Equatable {
    private static let cardSize = CGSize(width: 520, height: 248)

    let channels: [BLoopRoom]
    let onSelect: (BLoopRoom) -> Void

    static func == (lhs: HomeChannelRowView, rhs: HomeChannelRowView) -> Bool {
        lhs.channels == rhs.channels
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Kênh trực tiếp")
                .font(.system(size: 31, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, HomeRowView.horizontalInset)

            ScrollView(.horizontal) {
                LazyHStack(spacing: 44) {
                    ForEach(channels) { channel in
                        Button {
                            onSelect(channel)
                        } label: {
                            card(for: channel)
                        }
                        .buttonStyle(.card)
                    }
                }
                .padding(.vertical, 28)
            }
            .contentMargins(.horizontal, HomeRowView.horizontalInset, for: .scrollContent)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .frame(height: Self.cardSize.height + 56)
        }
        .focusSection()
    }

    private func card(for channel: BLoopRoom) -> some View {
        let posterSize = CGSize(width: Self.cardSize.height * 2 / 3, height: Self.cardSize.height)
        return HStack(spacing: 0) {
            HomeCardImage(url: URL(httpString: channel.playback.media?.poster), size: posterSize)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(.red)
                        .frame(width: 11, height: 11)
                    Text("TRỰC TIẾP")
                        .font(.system(size: 18, weight: .heavy))
                        .kerning(1.2)
                        .foregroundStyle(.white.opacity(0.85))
                }

                Text(channel.name)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)

                if let playing = channel.playback.media?.name, !playing.isEmpty {
                    Text(playing)
                        .font(.system(size: 22))
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(2)
                }

                Spacer(minLength: 0)

                if let viewers = channel.viewers, viewers > 0 {
                    Label("\(viewers) đang xem", systemImage: "eye.fill")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: Self.cardSize.width, height: Self.cardSize.height)
        .background(Color(red: 0.13, green: 0.14, blue: 0.17))
    }
}
