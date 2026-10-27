import Foundation
import SwiftUI
import SDWebImageSwiftUI

/// Trang hồ sơ diễn viên/đoàn phim (bLoop /people): chân dung + thông tin + tiểu sử ở đầu, bên dưới là các
/// hàng phim dùng chung HomeRowView với Home (cùng kiểu thẻ, cùng tối ưu cuộn).
struct BLoopActorDetailView: View {
    private static let portraitSize = CGSize(width: 300, height: 400)

    let tmdbId: String
    let addons: [StremioInstalledAddon]

    @EnvironmentObject private var navManager: NavigationPathManager
    @State private var person: BLoopPersonDetail?
    /// Dựng 1 lần lúc tải xong, không tính lại trong body.
    @State private var rows: [HomeRow] = []
    @State private var facts: [PersonFact] = []
    @State private var isBioExpanded = false
    @State private var isLoading = true
    @State private var errorMessage: String?

    private struct PersonFact: Identifiable {
        let id: String
        let icon: String
        let text: String
    }

    var body: some View {
        ZStack {
            Color("BackgroundColor").ignoresSafeArea()

            if let person {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 40) {
                        header(person)
                            .padding(.horizontal, HomeRowView.horizontalInset)
                            .focusSection()

                        LazyVStack(alignment: .leading, spacing: 34) {
                            ForEach(rows) { row in
                                HomeRowView(row: row, onSelect: { open($0.meta) })
                                    .equatable()
                            }
                        }
                    }
                    .padding(.top, 90)
                    .padding(.bottom, 80)
                }
                .scrollIndicators(.hidden)
                .ignoresSafeArea()
            } else if isLoading {
                ProgressView("Đang tải thông tin diễn viên…")
                    .foregroundStyle(.white)
            } else {
                VStack(spacing: 18) {
                    Text(errorMessage ?? "Không tải được thông tin diễn viên.")
                        .foregroundStyle(.white.opacity(0.8))
                    Button("Thử lại") { Task { await load() } }
                }
            }
        }
        .task(id: tmdbId) { await load() }
    }

    // MARK: - Header

    private func header(_ person: BLoopPersonDetail) -> some View {
        HStack(alignment: .top, spacing: 56) {
            portrait(person)

            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    if let department = Self.departmentLabel(person.info.knownForDepartment) {
                        Text(department.uppercased())
                            .font(.system(size: 22, weight: .bold))
                            .kerning(2)
                            .foregroundStyle(Color("VArtThemeColor"))
                    }

                    Text(person.info.name)
                        .font(.system(size: 68, weight: .heavy))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                }

                if !facts.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(facts) { fact in
                            Label(fact.text, systemImage: fact.icon)
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                }

                if let summary = person.summary, !summary.isEmpty {
                    biography(summary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func portrait(_ person: BLoopPersonDetail) -> some View {
        let size = Self.portraitSize
        return ZStack {
            Color.white.opacity(0.08)
            Image(systemName: "person.fill")
                .font(.system(size: 120))
                .foregroundStyle(.white.opacity(0.2))

            if let url = URL(httpString: person.info.photo) {
                WebImage(url: url, context: [.imageThumbnailPixelSize: CGSize(width: size.width * 2, height: size.height * 2)]) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.clear
                }
                .transition(.fade(duration: 0.25))
                .frame(width: size.width, height: size.height)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: .black.opacity(0.45), radius: 30, y: 18)
    }

    /// Tiểu sử là 1 nút: vừa cho header có chỗ nhận focus (không thì tvOS không cuộn lên đầu trang được),
    /// vừa để bấm mở rộng/thu gọn đoạn dài.
    private func biography(_ summary: String) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.25)) { isBioExpanded.toggle() }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                Text(summary)
                    .font(.system(size: 25))
                    .lineSpacing(5)
                    .lineLimit(isBioExpanded ? nil : 4)
                    .multilineTextAlignment(.leading)

                Text(isBioExpanded ? "Thu gọn" : "Xem thêm")
                    .font(.system(size: 22, weight: .bold))
                    .opacity(0.9)
            }
            .frame(maxWidth: 1100, alignment: .leading)
        }
        .buttonStyle(BiographyButtonStyle())
    }

    // MARK: - Dữ liệu hiển thị

    private static func departmentLabel(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "acting": return "Diễn viên"
        case "directing": return "Đạo diễn"
        case "writing": return "Biên kịch"
        case "production": return "Sản xuất"
        case "sound": return "Âm nhạc"
        case "camera": return "Quay phim"
        default: return raw
        }
    }

    private static func buildFacts(_ person: BLoopPersonDetail) -> [PersonFact] {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        let printer = DateFormatter()
        printer.dateFormat = "dd/MM/yyyy"

        var facts: [PersonFact] = []
        let born = person.info.birthday.flatMap { parser.date(from: String($0.prefix(10))) }
        let died = person.info.deathday.flatMap { parser.date(from: String($0.prefix(10))) }

        if let born {
            let age = Calendar.current.dateComponents([.year], from: born, to: died ?? Date()).year
            var text = printer.string(from: born)
            if let died {
                text += " – " + printer.string(from: died)
                if let age { text += " (hưởng thọ \(age) tuổi)" }
            } else if let age {
                text += " · \(age) tuổi"
            }
            facts.append(PersonFact(id: "born", icon: "birthday.cake", text: text))
        } else if let birthday = person.info.birthday, !birthday.isEmpty {
            facts.append(PersonFact(id: "born", icon: "birthday.cake", text: birthday))
        }

        if let place = person.info.placeOfBirth, !place.isEmpty {
            facts.append(PersonFact(id: "place", icon: "mappin.and.ellipse", text: place))
        }

        let titles = person.filmography.filter { $0.title?.isEmpty == false }
        let series = titles.filter { BLoopType.normalize($0.type) == "series" }.count
        let movies = titles.count - series
        let counts = [movies > 0 ? "\(movies) phim lẻ" : nil, series > 0 ? "\(series) phim bộ" : nil].compactMap { $0 }
        if !counts.isEmpty {
            facts.append(PersonFact(id: "credits", icon: "film.stack", text: counts.joined(separator: " · ")))
        }
        return facts
    }

    private static func buildRows(_ person: BLoopPersonDetail) -> [HomeRow] {
        var rows: [HomeRow] = []

        var seen = Set<String>()
        let knownFor = person.knownFor.filter { seen.insert($0.detailId).inserted }.map { item -> HomeCardItem in
            let meta = StremioMeta(id: item.detailId, type: item.type, name: item.title, poster: item.poster, background: nil)
            return HomeCardItem(
                id: item.detailId,
                meta: meta,
                posterURL: URL(httpString: item.poster),
                subtitle: [item.year.map(String.init), meta.cardSubtitle].compactMap { $0 }.joined(separator: " · "),
                rating: item.rating.flatMap { $0 > 0 ? $0 : nil }
            )
        }
        if !knownFor.isEmpty {
            rows.append(HomeRow(id: "knownFor", title: "Nổi bật", style: .featured, items: knownFor))
        }

        // Filmography: mới nhất trước, tách phim lẻ / phim bộ. Dòng phụ là năm + vai diễn/công việc.
        let sorted = person.filmography
            .filter { $0.title?.isEmpty == false }
            .sorted { ($0.year ?? 0) > ($1.year ?? 0) }
        for (type, title) in [("movie", "Phim lẻ"), ("series", "Phim bộ")] {
            var seen = Set<String>()
            let items = sorted.compactMap { item -> HomeCardItem? in
                guard BLoopType.normalize(item.type) == type else { return nil }
                let detailId = item.imdbId ?? item.id
                guard seen.insert(detailId).inserted else { return nil }

                let credit = item.credits?.first
                let part = [credit?.character, credit?.job, item.roles?.first?.capitalized]
                    .compactMap { $0 }.first { !$0.isEmpty }
                return HomeCardItem(
                    id: detailId,
                    meta: StremioMeta(id: detailId, type: type, name: item.title ?? "", poster: item.poster, background: nil),
                    posterURL: URL(httpString: item.poster),
                    subtitle: [item.year.map(String.init), part].compactMap { $0 }.joined(separator: " · ")
                )
            }
            if !items.isEmpty {
                rows.append(HomeRow(id: "filmography-\(type)", title: "\(title) (\(items.count))", style: .poster, items: items))
            }
        }
        return rows
    }

    private func open(_ meta: StremioMeta) {
        navManager.push(.stremioMovieDetail(item: meta, addons: addons))
    }

    @MainActor
    private func load() async {
        guard let authKey = StremioAccountAPI.shared.authKey else {
            isLoading = false
            errorMessage = "Vui lòng đăng nhập Stremio để xem thông tin diễn viên."
            return
        }
        // Quay lại từ trang phim: giữ nguyên dữ liệu đang hiện, không tải lại.
        guard person == nil else { return }
        isLoading = true
        errorMessage = nil
        do {
            let result = try await BLoopServerAPI.shared.fetchPerson(tmdbId: tmdbId, authKey: authKey)
            rows = Self.buildRows(result)
            facts = Self.buildFacts(result)
            person = result
            isLoading = false
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "Không tải được thông tin diễn viên."
            isLoading = false
        }
    }
}

private struct BiographyButtonStyle: ButtonStyle {
    @SwiftUI.Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white.opacity(isFocused ? 1 : 0.72))
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.white.opacity(isFocused ? 0.14 : 0))
            )
            // Bù lại padding để chữ vẫn thẳng hàng với tên phía trên khi chưa focus.
            .padding(.leading, -22)
            .scaleEffect(configuration.isPressed ? 0.99 : 1)
            .animation(.easeOut(duration: 0.18), value: isFocused)
    }
}
