//
//  ActorCardView.swift
//  bLoopTV
//
//  Created by Monster on 29/6/26.
//

import SwiftUI
import SDWebImageSwiftUI

/// Thẻ diễn viên kiểu Apple TV: ảnh tròn, tên + vai diễn canh giữa. Không có ảnh thì hiện chữ cái đầu.
struct ActorCardView: View {
    static let avatarSize: CGFloat = 176
    static let width: CGFloat = 200
    static let height: CGFloat = avatarSize + 92

    @EnvironmentObject var navManager: NavigationPathManager
    let role: PlexActor
    var onSelect: (() -> Void)? = nil

    private var photoURL: URL? {
        guard let thumbnail = role.thumbnail, !thumbnail.isEmpty else { return nil }
        return URL(string: thumbnail)
    }

    var body: some View {
        Button(action: {
            if let onSelect {
                onSelect()
            } else {
                navManager.push(.actorDetail(actor: role))
            }
        }) {
            VStack(spacing: 14) {
                avatar

                VStack(spacing: 3) {
                    Text(role.tag)
                        .font(.system(size: 23, weight: .semibold))
                        .foregroundStyle(.white)

                    if let character = role.role, !character.isEmpty {
                        Text(character)
                            .font(.system(size: 20))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .lineLimit(1)
                .frame(width: Self.width)
            }
            .frame(width: Self.width, height: Self.height, alignment: .top)
        }
        .buttonStyle(ActorCardButtonStyle())
    }

    private var avatar: some View {
        ZStack {
            // Nền + chữ cái đầu: vừa là placeholder lúc tải, vừa là ảnh thay thế khi không có ảnh.
            LinearGradient(
                colors: [Color.white.opacity(0.18), Color.white.opacity(0.06)],
                startPoint: .top,
                endPoint: .bottom
            )
            Text(Self.initials(of: role.tag))
                .font(.system(size: 58, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.55))

            if let photoURL {
                WebImage(
                    url: photoURL,
                    context: [.imageThumbnailPixelSize: CGSize(width: Self.avatarSize * 2, height: Self.avatarSize * 2)]
                ) { image in
                    image
                        .resizable()
                        .scaledToFill()
                } placeholder: {
                    Color.clear
                }
                .cancelOnDisappear(true)
                .transition(.fade(duration: 0.25))
                .frame(width: Self.avatarSize, height: Self.avatarSize)
            }
        }
        .frame(width: Self.avatarSize, height: Self.avatarSize)
        .clipShape(Circle())
    }

    private static func initials(of name: String) -> String {
        let words = name.split(separator: " ")
        let letters = [words.first, words.count > 1 ? words.last : nil].compactMap { $0?.first }
        return String(letters).uppercased()
    }
}

/// Focus: ảnh phóng nhẹ + viền trắng quanh ảnh tròn, chữ sáng lên. Không dùng .card vì nó vẽ nền chữ nhật.
private struct ActorCardButtonStyle: ButtonStyle {
    @SwiftUI.Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(alignment: .top) {
                Circle()
                    .strokeBorder(.white, lineWidth: 5)
                    .frame(width: ActorCardView.avatarSize, height: ActorCardView.avatarSize)
                    .opacity(isFocused ? 1 : 0)
            }
            .opacity(isFocused ? 1 : 0.8)
            .scaleEffect(configuration.isPressed ? 1.02 : (isFocused ? 1.1 : 1), anchor: .center)
            .shadow(color: .black.opacity(isFocused ? 0.45 : 0), radius: 22, y: 14)
            .animation(.easeOut(duration: 0.18), value: isFocused)
    }
}
