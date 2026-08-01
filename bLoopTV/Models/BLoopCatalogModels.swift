//
//  BLoopCatalogModels.swift
//  bLoopTV
//
//  Model cho các endpoint catalog của bLoopServer: /home, /meta, /related, /search.
//  Server có thể trả type "tv" kiểu TMDB, year/rating/id lẫn lộn String/Int → normalize + decode khoan dung.
//

import Foundation

/// Chuẩn hoá type về "movie"/"series". KHÔNG so sánh chuỗi "tv" ở đâu khác — luôn đi qua đây.
enum BLoopType {
    static func normalize(_ raw: String?) -> String {
        switch (raw ?? "").lowercased() {
        case "tv", "show", "tvshow", "tv_series", "tvseries", "series": return "series"
        case "movie", "film": return "movie"
        default: return (raw ?? "movie").lowercased()
        }
    }
}

// Decode khoan dung: server hay trả year/rating/id lẫn lộn String vs số.
extension KeyedDecodingContainer {
    func flexibleString(_ key: Key) -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: key), !s.isEmpty { return s }
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return String(i) }
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return String(d) }
        return nil
    }
    func flexibleDouble(_ key: Key) -> Double? {
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return d }
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return Double(i) }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return Double(s) }
        return nil
    }
    func flexibleInt(_ key: Key) -> Int? {
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return i }
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return Int(d) }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return Int(s) }
        return nil
    }
}

// MARK: - Card (Home / Related / Search dùng chung)

struct BLoopCard: Decodable, Identifiable, Hashable {
    let id: String
    let imdbId: String?
    /// type đã normalize về movie/series.
    let type: String
    let title: String?
    let year: String?
    let poster: String?
    let rating: Double?

    /// Bấm vào mở Detail bằng imdbId nếu có, không thì id (có thể là "tmdb:...").
    var detailId: String { imdbId ?? id }

    enum CodingKeys: String, CodingKey {
        case id, imdbId, type, title, year, poster, rating
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexibleString(.id) ?? UUID().uuidString
        imdbId = c.flexibleString(.imdbId)
        type = BLoopType.normalize(try? c.decodeIfPresent(String.self, forKey: .type))
        title = c.flexibleString(.title)
        year = c.flexibleString(.year)
        poster = c.flexibleString(.poster)
        rating = c.flexibleDouble(.rating)
    }
}

// MARK: - Home

struct BLoopHomeRow: Decodable, Identifiable {
    let id: String
    let title: String?
    let items: [BLoopCard]

    /// Hàng "trending" (theo id hoặc title) → tách ra làm carousel đầu trang.
    var isTrending: Bool {
        id.lowercased().contains("trending") || (title ?? "").lowercased().contains("trending")
    }
}

struct BLoopHomeResponse: Decodable {
    // profile KHÔNG đọc ở Home chính (chỉ dùng ở màn Home cá nhân hoá riêng) — bỏ qua.
    let rows: [BLoopHomeRow]

    var trendingRows: [BLoopHomeRow] { rows.filter { $0.isTrending } }
    var normalRows: [BLoopHomeRow] { rows.filter { !$0.isTrending } }  // giữ đúng thứ tự server trả
}

// MARK: - Meta detail

struct BLoopNamed: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    enum CodingKeys: String, CodingKey { case id, name }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexibleString(.id) ?? UUID().uuidString
        name = c.flexibleString(.name) ?? ""
    }
}

struct BLoopCastMember: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let character: String?
    let photo: String?
    enum CodingKeys: String, CodingKey { case id, name, character, photo }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexibleString(.id) ?? UUID().uuidString
        name = c.flexibleString(.name) ?? ""
        character = c.flexibleString(.character)
        photo = c.flexibleString(.photo)
    }
}

struct BLoopImages: Decodable {
    let poster: String?
    let background: String?
    let logo: String?
    let thumbnail: String?
}

struct BLoopMetaDetail: Decodable {
    let id: String
    let tmdbId: String?
    let imdbId: String?
    let type: String
    let title: String?
    let year: String?
    let rating: Double?
    let runtime: Int?
    let summary: String?
    let genres: [String]?
    let keywords: [BLoopNamed]?
    let images: BLoopImages?
    let cast: [BLoopCastMember]?
    let directors: [BLoopNamed]?
    // related trong /meta chỉ là preview thô, KHÔNG dùng — gọi /related riêng.

    /// Ưu tiên imdbId cho mọi tra cứu tiếp theo (Cinemeta tập, /progress...); id có thể là "tmdb:...".
    var lookupId: String { imdbId ?? id }

    enum CodingKeys: String, CodingKey {
        case id, tmdbId, imdbId, type, title, year, rating, runtime, summary
        case genres, keywords, images, cast, directors
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexibleString(.id) ?? UUID().uuidString
        tmdbId = c.flexibleString(.tmdbId)
        imdbId = c.flexibleString(.imdbId)
        type = BLoopType.normalize(try? c.decodeIfPresent(String.self, forKey: .type))
        title = c.flexibleString(.title)
        year = c.flexibleString(.year)
        rating = c.flexibleDouble(.rating)
        runtime = c.flexibleInt(.runtime)
        summary = c.flexibleString(.summary)
        genres = try? c.decodeIfPresent([String].self, forKey: .genres)
        keywords = try? c.decodeIfPresent([BLoopNamed].self, forKey: .keywords)
        images = try? c.decodeIfPresent(BLoopImages.self, forKey: .images)
        cast = try? c.decodeIfPresent([BLoopCastMember].self, forKey: .cast)
        directors = try? c.decodeIfPresent([BLoopNamed].self, forKey: .directors)
    }
}

struct BLoopRelatedResponse: Decodable {
    let related: [BLoopCard]
}

// MARK: - Search

struct BLoopSearchResponse: Decodable {
    let query: String?
    let aiUsed: Bool?
    let aiAvailable: Bool?
    let movies: [BLoopCard]?
    let series: [BLoopCard]?
}
