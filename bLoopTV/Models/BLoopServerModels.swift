//
//  BLoopServerModels.swift
//  bLoopTV
//
//  Model cho bLoopServer — server riêng stream + cache file Google Drive. Addon Drive nằm ở tài khoản
//  Stremio CHỦ, không phải tài khoản người dùng, nên nội dung này chỉ lấy được qua bLoopServer.
//

import Foundation

struct BLoopStream: Decodable, Identifiable {
    /// Định danh ổn định của đúng file đó (không phải vị trí trong mảng) — luôn phát bằng sid này.
    let sid: String
    let play: String?
    let addonId: String?
    let addonName: String?
    let name: String?
    let description: String?
    let filename: String?
    /// Số byte chính xác — dùng để hiện dung lượng, KHÔNG parse từ description.
    let size: Int64?
    /// Addon liệt kê cả file phụ đề lẫn trong danh sách stream — không được tự phát mấy cái này.
    let isSubtitle: Bool?
    let fileKey: String?
    /// Tỉ lệ đã cache sẵn trên đĩa server (0..1), nil = không rõ.
    let cached: Double?

    var id: String { sid }

    var isSubtitleStream: Bool { isSubtitle == true }

    /// Dung lượng dạng đọc được, lấy từ `size` (byte chính xác).
    var readableSize: String? {
        guard let size, size > 0 else { return nil }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useGB, .useMB]
        return formatter.string(fromByteCount: size)
    }

    /// Nhãn hiện trong danh sách chọn nguồn: tên + dung lượng + mức cache (để biết cái nào mở là chạy ngay).
    var displayLabel: String {
        var parts: [String] = []
        parts.append(name ?? filename ?? addonName ?? "Nguồn bLoop")
        if let readableSize { parts.append(readableSize) }
        if let cached, cached > 0 {
            parts.append(cached >= 0.999 ? "⚡ sẵn sàng" : "⚡ \(Int(cached * 100))%")
        }
        return parts.joined(separator: " • ")
    }
}

struct BLoopStreamsResponse: Decodable {
    let type: String?
    let id: String?
    let streams: [BLoopStream]
    /// Addon nào lỗi thì báo ở đây; các addon còn lại vẫn trả stream bình thường — KHÔNG coi là lỗi toàn cục.
    let errors: [String]?
}

// MARK: - Tiến độ xem (bLoopServer là sink thứ 3, cạnh Stremio/Plex)

/// Tiến độ 1 phim/tập từ bLoopServer. currentTime/completion tính theo GIÂY (khác Stremio dùng ms).
struct BLoopProgress: Decodable {
    let position: Double?    // giây
    let completion: Double?  // 0..1
    let watched: Bool?
}

/// Tập server tự chọn để phát tiếp (nguồn chính xác — client KHÔNG tự dò tập nữa).
struct BLoopOnDeck: Decodable {
    let playId: String?
    let season: Int?
    let episode: Int?
    let position: Double?   // giây
    let duration: Double?   // giây
    let completion: Double?
    let resume: Bool?
}

/// GET /progress/{type}/{imdb}. Series: progress.episodes["s:e"] + onDeck; movie: field phẳng trong progress.
/// Decode khoan dung — thiếu field nào coi như không có tiến độ, không crash.
struct BLoopProgressResponse: Decodable {
    let progress: Progress?
    /// Tập cần phát tiếp do server quyết (dùng thẳng, đừng tự tính).
    let onDeck: BLoopOnDeck?

    struct Progress: Decodable {
        /// Series: khoá "season:episode" (vd "1:5").
        let episodes: [String: BLoopProgress]?
        // Movie (server chưa có sample chính thức) — đọc phẳng ở gốc progress.
        let position: Double?
        let completion: Double?
        let watched: Bool?

        var flatProgress: BLoopProgress? {
            guard position != nil || completion != nil || watched != nil else { return nil }
            return BLoopProgress(position: position, completion: completion, watched: watched)
        }
    }

    /// Tiến độ cho 1 tập cụ thể ("s:e") hoặc phim lẻ (nil).
    func progress(episodeKey: String?) -> BLoopProgress? {
        guard let progress else { return nil }
        if let key = episodeKey {
            return progress.episodes?[key]
        }
        // Phim lẻ: thử phẳng; nếu server lại trả kiểu episodes thì lấy phần tử đầu cho chắc.
        return progress.flatProgress ?? progress.episodes?.values.first
    }
}

/// 1 item của hàng "Xem Tiếp" — GET /continue, đã kèm ảnh.
struct BLoopContinueItem: Decodable, Identifiable {
    let imdb: String
    let type: String
    /// id đầy đủ để phát/định vị tập ("tt:1:6"). Dùng để resolve tập khi mở detail.
    let playId: String?
    let season: Int?
    let episode: Int?
    let position: Double?     // giây
    /// true = có chỗ xem dở cần tua tới position; false = tập mới/chưa xem, xem từ đầu.
    let resume: Bool?
    let title: String?
    let poster: String?
    let background: String?
    let logo: String?

    var id: String { playId ?? imdb }
}

struct BLoopContinueResponse: Decodable {
    let items: [BLoopContinueItem]
}

/// GET /intro/{id} — mốc intro để hiện nút "Bỏ qua giới thiệu". start/end tính GIÂY.
struct BLoopIntroMarker: Decodable {
    let season: Int?
    let episode: Int?
    let start: Double?
    let end: Double?
    let method: String?
}

struct BLoopIntroResponse: Decodable {
    let marker: BLoopIntroMarker?
}
