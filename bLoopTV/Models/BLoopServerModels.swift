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
    /// Nguồn dự phòng — không tự chọn khi phải tự tìm nguồn thay thế.
    let backup: Bool?
    /// External tracks attached to this source, separate from response-level subtitles.
    let subtitles: [StremioStreamSubtitle]?

    var id: String { sid }

    var isSubtitleStream: Bool {
        if isSubtitle == true { return true }
        return [filename, name].compactMap { $0 }.contains {
            ["srt", "vtt", "ass", "ssa", "sub"].contains(($0 as NSString).pathExtension.lowercased())
        }
    }

    /// Chiều cao khung hình đoán từ tên ("1080p", "4K"...). Không đoán được thì coi như lớn nhất để khi
    /// chọn "độ phân giải thấp nhất" nó xếp cuối.
    var resolutionHeight: Int {
        let text = [name, filename, description].compactMap { $0 }.joined(separator: " ").lowercased()
        if let match = text.range(of: #"\b(\d{3,4})p\b"#, options: .regularExpression),
           let height = Int(text[match].dropLast()) {
            return height
        }
        if text.contains("4k") || text.contains("uhd") { return 2160 }
        return .max
    }

    func externalSubtitle(url: String) -> StremioStreamSubtitle {
        let label = filename ?? name ?? description ?? addonName
        return StremioStreamSubtitle(id: sid, url: url, lang: StremioSubtitleSelection.languageTag(label), name: label)
    }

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
    /// Phụ đề rời do CHÍNH server dựng (WebVTT, cùng origin), url dạng "/subs/...". Tách khỏi `streams`
    /// để không bị nhầm là nguồn phát. Player tự ký lại "/subs/" bằng base URL + authKey khi phát.
    let subtitles: [BLoopSubtitle]?
    /// Addon nào lỗi thì báo ở đây; các addon còn lại vẫn trả stream bình thường — KHÔNG coi là lỗi toàn cục.
    let errors: [String]?
}

/// 1 phụ đề trong field "subtitles" của /streams — nhãn picker (`name`) làm sẵn, url tương đối "/subs/...".
struct BLoopSubtitle: Decodable {
    let id: String?
    /// ISO 639-2/B (vd "vie"/"eng").
    let lang: String?
    /// Nhãn hiển thị làm sẵn cho danh sách chọn phụ đề (vd "Tiếng Việt").
    let name: String?
    /// Đường dẫn tương đối "/subs/..." trên chính origin của bLoopServer (giữ nguyên, player tự ký lại).
    let url: String

    /// Chuyển sang subtitle dùng chung cho pipeline phát (giữ url "/subs/" tương đối).
    var asStremioSubtitle: StremioStreamSubtitle {
        StremioStreamSubtitle(id: id, url: url, lang: lang, name: name)
    }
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
