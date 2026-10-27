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

    /// Hàng "Đề xuất cho bạn" (theo id hoặc title, không phân biệt dấu/hoa thường) → nguồn của hero banner.
    var isRecommended: Bool {
        let haystack = "\(id) \(title ?? "")"
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return ["recommend", "for you", "foryou", "for_you", "for-you", "xuat cho ban", "goi y"].contains { haystack.contains($0) }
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

// MARK: - People

struct BLoopPersonInfo: Decodable {
    let name: String
    let alsoKnownAs: [String]?
    let knownForDepartment: String?
    let birthday: String?
    let deathday: String?
    let placeOfBirth: String?
    let gender: Int?
    let homepage: String?
    let imdbId: String?
    let photo: String?
}

struct BLoopPersonMedia: Decodable, Identifiable, Hashable {
    let id: String
    let imdbId: String?
    let type: String
    let title: String
    let year: Int?
    let poster: String?
    let rating: Double?
    let summary: String?
    let releaseDate: String?

    var detailId: String { imdbId ?? id }

    enum CodingKeys: String, CodingKey {
        case id, imdbId, type, title, year, poster, rating, summary, releaseDate
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexibleString(.id) ?? UUID().uuidString
        imdbId = c.flexibleString(.imdbId)
        type = BLoopType.normalize(try? c.decodeIfPresent(String.self, forKey: .type))
        title = c.flexibleString(.title) ?? ""
        year = c.flexibleInt(.year)
        poster = c.flexibleString(.poster)
        rating = c.flexibleDouble(.rating)
        summary = c.flexibleString(.summary)
        releaseDate = c.flexibleString(.releaseDate)
    }
}

struct BLoopPersonCredit: Decodable, Hashable {
    let role: String?
    let character: String?
    let job: String?
    let department: String?
    let creditId: String?
}

struct BLoopFilmographyItem: Decodable, Identifiable {
    let id: String
    let releaseDate: String?
    let year: Int?
    let roles: [String]?
    let credits: [BLoopPersonCredit]?
    let type: String?
    let title: String?
    let poster: String?
    let imdbId: String?

    enum CodingKeys: String, CodingKey {
        case id, releaseDate, year, roles, credits, type, title, poster, imdbId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexibleString(.id) ?? c.flexibleString(.releaseDate) ?? UUID().uuidString
        releaseDate = c.flexibleString(.releaseDate)
        year = c.flexibleInt(.year)
        roles = try? c.decodeIfPresent([String].self, forKey: .roles)
        credits = try? c.decodeIfPresent([BLoopPersonCredit].self, forKey: .credits)
        type = try? c.decodeIfPresent(String.self, forKey: .type)
        title = c.flexibleString(.title)
        poster = c.flexibleString(.poster)
        imdbId = c.flexibleString(.imdbId)
    }
}

struct BLoopPersonDetail: Decodable, Identifiable {
    let id: Int
    let summary: String?
    let info: BLoopPersonInfo
    let knownFor: [BLoopPersonMedia]
    let filmography: [BLoopFilmographyItem]
}

// MARK: - Search

struct BLoopSearchResponse: Decodable {
    let query: String?
    let aiUsed: Bool?
    let aiAvailable: Bool?
    let movies: [BLoopCard]?
    let series: [BLoopCard]?
}
