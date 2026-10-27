//
//  ActorSectionView.swift
//  bLoopTV
//
//  Created by Monster on 29/6/26.
//

import SwiftUI

struct ActorSectionView: View {
    let listRole: [PlexActor]
    var title: String = "Diễn viên"
    var onSelectActor: ((PlexActor) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(title)
                    .font(.system(size: 31, weight: .bold))
                    .foregroundStyle(.white)

                Text("\(listRole.count)")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))
            }

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 34) {
                    ForEach(listRole) { role in
                        ActorCardView(role: role, onSelect: onSelectActor.map { action in
                            { action(role) }
                        })
                    }
                }
                // Chừa chỗ cho ảnh phóng to + viền khi focus.
                .padding(.vertical, 26)
                .padding(.horizontal, 12)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .frame(height: ActorCardView.height + 52)
        }
        .focusSection()
    }
}
