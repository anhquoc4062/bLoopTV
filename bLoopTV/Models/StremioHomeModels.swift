//
//  StremioHomeModels.swift
//  bLoopTV
//
//  Model hiển thị của Home bLoop/Stremio. Dựng sẵn 1 lần lúc nhận dữ liệu (URL ảnh, dòng phụ, thứ hạng...)
//  và Equatable để hàng nào không đổi thì SwiftUI bỏ qua, không render lại.
//

import Foundation

/// Kiểu trình bày của 1 hàng — mỗi hàng 1 kiểu cho Home đỡ đơn điệu.
enum HomeRowStyle: Equatable {
    /// Thẻ ngang 16:9 có logo + thanh tiến độ.
    case continueWatching
    /// Poster kèm số thứ hạng to (hàng trending).
    case top10
    /// Poster dọc chuẩn.
    case poster
    /// Poster dọc cỡ lớn kèm điểm đánh giá.
    case featured
}

struct HomeCardItem: Identifiable, Equatable {
    /// Duy nhất trong 1 hàng (đã khử trùng lúc dựng).
    let id: String
    /// Item gốc để mở trang chi tiết.
    let meta: StremioMeta
    let posterURL: URL?
    /// Ảnh ngang + logo: chỉ hàng "Xem Tiếp" có.
    var landscapeURL: URL? = nil
    var logoURL: URL? = nil
    let subtitle: String
    var rating: Double? = nil
    /// 1...10 cho hàng top10.
    var rank: Int? = nil
    /// 0...1, 0 = không vẽ thanh tiến độ.
    var progress: Double = 0
}

struct HomeRow: Identifiable, Equatable {
    let id: String
    let title: String
    let style: HomeRowStyle
    let items: [HomeCardItem]
}

/// 1 trang của hero banner — cần /meta mới có ảnh nền, logo, mô tả.
struct HomeHeroItem: Identifiable, Equatable {
    let id: String
    let meta: StremioMeta
    let backdropURL: URL
    let logoURL: URL?
    let title: String
    let summary: String?
    /// "Phim bộ · 2024 · 1g 52p" — ghép sẵn.
    let infoLine: String
    let genres: String?
    let rating: Double?
}

extension URL {
    /// Chỉ nhận URL tuyệt đối http(s) — ảnh bLoop/addon luôn là URL đầy đủ.
    init?(httpString: String?) {
        guard let httpString, httpString.hasPrefix("http") else { return nil }
        self.init(string: httpString)
    }
}
