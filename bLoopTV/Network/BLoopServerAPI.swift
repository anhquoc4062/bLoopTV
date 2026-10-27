//
//  BLoopServerAPI.swift
//  bLoopTV
//
//  Client cho bLoopServer — server riêng stream + cache file Google Drive. Addon Drive nằm ở tài khoản
//  Stremio CHỦ nên KHÔNG gọi thẳng addon, mọi thứ đi qua server này.
//
//  Xác thực bằng authKey Stremio của chính người dùng:
//    - Gọi API  -> header "X-Stremio-Auth"
//    - URL phát -> query "?a=" (player không set được header)
//  Tuyệt đối không log/hiển thị authKey ở bất cứ đâu.
//

import Foundation

enum BLoopServerError: Error, Equatable {
    /// 400 — sid sai định dạng.
    case badRequest
    /// 401 — thiếu/sai authKey.
    case unauthorized
    /// 403 — tài khoản chưa được cấp quyền.
    case forbidden
    /// 410 — addon không còn file đó nữa.
    case gone
    /// 502 — không lấy được nội dung từ nguồn.
    case upstream
    /// 503 — chưa xác minh được tài khoản lúc này.
    case unavailable
    case notLoggedIn
    case invalidURL
    case http(Int)
    case transport
    case decoding

    init?(statusCode: Int) {
        switch statusCode {
        case 200...299: return nil
        case 400: self = .badRequest
        case 401: self = .unauthorized
        case 403: self = .forbidden
        case 410: self = .gone
        case 502: self = .upstream
        case 503: self = .unavailable
        default: self = .http(statusCode)
        }
    }

    /// sid không còn dùng được → phải gọi lại /streams cho người dùng chọn lại.
    var needsStreamRefresh: Bool {
        self == .gone || self == .badRequest
    }

    /// Lỗi vĩnh viễn, thử lại vô ích.
    var isPermanent: Bool {
        self == .forbidden
    }

    var userMessage: String {
        switch self {
        case .badRequest, .gone:
            return "Nguồn phát không còn khả dụng, đang tải lại danh sách..."
        case .unauthorized, .notLoggedIn:
            return "Phiên Stremio đã hết hạn, vui lòng đăng nhập lại."
        case .forbidden:
            return "Tài khoản chưa được cấp quyền dùng bLoopServer."
        case .upstream:
            return "Không lấy được nội dung từ nguồn, thử lại giúp mình."
        case .unavailable:
            return "Chưa xác minh được tài khoản lúc này, thử lại sau chút."
        case .invalidURL:
            return "Địa chỉ bLoopServer không hợp lệ."
        case .http(let code):
            return "bLoopServer lỗi (\(code))."
        case .transport:
            return "Không kết nối được bLoopServer."
        case .decoding:
            return "Dữ liệu từ bLoopServer không đọc được."
        }
    }
}

final class BLoopServerAPI {
    static let shared = BLoopServerAPI()
    private init() {}

    /// Cho phép đổi lúc chạy (vd màn cài đặt sau này) mà không cần build lại.
    static let baseURLDefaultsKey = "BLoopServerBaseURL"
    private static let fallbackBaseURL = "http://bloopserver.online:7788"

    /// Thứ tự ưu tiên: UserDefaults (đổi lúc chạy) -> Secrets.plist -> mặc định 127.0.0.1:7788.
    var baseURL: String {
        if let saved = UserDefaults.standard.string(forKey: Self.baseURLDefaultsKey), !saved.isEmpty {
            return Self.normalized(saved)
        }
        if let fromPlist = Self.plistValue(Self.baseURLDefaultsKey), !fromPlist.isEmpty {
            return Self.normalized(fromPlist)
        }
        return Self.fallbackBaseURL
    }

    func setBaseURL(_ value: String) {
        UserDefaults.standard.set(Self.normalized(value), forKey: Self.baseURLDefaultsKey)
    }

    private static func normalized(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    private static func plistValue(_ key: String) -> String? {
        guard let url = Bundle.main.url(forResource: "Secrets", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return (plist[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - API

    /// Liệt kê stream cho 1 phim/tập. `id` đúng định dạng Stremio ("tt123" hoặc "tt123:1:5").
    /// `refresh` = bắt server hỏi lại addon thay vì trả bản đã cache (dùng khi sid cũ phát lỗi).
    func fetchStreams(type: String, id: String, refresh: Bool = false, authKey: String) async throws -> BLoopStreamsResponse {
        let encodedId = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        guard let url = URL(string: "\(baseURL)/streams/\(type)/\(encodedId)\(refresh ? "?refresh=1" : "")") else {
            throw BLoopServerError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        // Gọi API thì dùng header, không nhét authKey vào URL.
        request.setValue(authKey, forHTTPHeaderField: "X-Stremio-Auth")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw BLoopServerError.transport
        }

        if let http = response as? HTTPURLResponse, let error = BLoopServerError(statusCode: http.statusCode) {
            print("[bLoop] /streams/\(type)/\(id) lỗi HTTP \(http.statusCode)")
            throw error
        }

        do {
            return try JSONDecoder().decode(BLoopStreamsResponse.self, from: data)
        } catch {
            throw BLoopServerError.decoding
        }
    }

    // MARK: - Catalog (home / meta / related / search)

    /// GET có decode, nhận biết HUỶ (Task cancel) tách khỏi lỗi mạng thật để không báo nhầm.
    /// Ném CancellationError khi bị huỷ; BLoopServerError cho lỗi HTTP/mạng/decode.
    private func getDecoded<T: Decodable>(path: String, query: [URLQueryItem] = [], authKey: String) async throws -> T {
        var comps = URLComponents(string: "\(baseURL)\(path)")
        if !query.isEmpty { comps?.queryItems = query }
        guard let url = comps?.url else { throw BLoopServerError.invalidURL }

        var request = URLRequest(url: url)
        request.setValue(authKey, forHTTPHeaderField: "X-Stremio-Auth")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch {
            throw BLoopServerError.transport
        }

        if let http = response as? HTTPURLResponse, let error = BLoopServerError(statusCode: http.statusCode) {
            throw error
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw BLoopServerError.decoding
        }
    }

    /// GET /home — chỉ dùng rows. refresh=1 (tính lại nhanh, giữ gu) HOẶC rebuild=1 (xoá gu, tính lại). Không cả hai.
    func fetchHome(refresh: Bool = false, rebuild: Bool = false, authKey: String) async throws -> BLoopHomeResponse {
        var query: [URLQueryItem] = []
        if rebuild { query.append(URLQueryItem(name: "rebuild", value: "1")) }
        else if refresh { query.append(URLQueryItem(name: "refresh", value: "1")) }
        return try await getDecoded(path: "/home", query: query, authKey: authKey)
    }

    /// GET /meta/{type}/{id}. type nên là "movie"/"series" (normalize trước khi gọi).
    func fetchMeta(type: String, id: String, authKey: String) async throws -> BLoopMetaDetail {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        return try await getDecoded(path: "/meta/\(type)/\(encoded)", authKey: authKey)
    }

    /// GET /meta/{type}/{id}/related — gọi SONG SONG với /meta, không chặn detail. Lỗi/huỷ trả [].
    func fetchRelated(type: String, id: String, authKey: String) async -> [BLoopCard] {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let response: BLoopRelatedResponse? = try? await getDecoded(path: "/meta/\(type)/\(encoded)/related", authKey: authKey)
        return response?.related ?? []
    }

    /// GET /people/{tmdb-id} — hồ sơ, phim nổi bật và filmography của diễn viên.
    func fetchPerson(tmdbId: String, authKey: String) async throws -> BLoopPersonDetail {
        let encoded = tmdbId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tmdbId
        return try await getDecoded(path: "/people/\(encoded)", authKey: authKey)
    }

    /// GET /search. aiSearch=true + type để lọc riêng (AI bắn 2 request movie/series song song).
    /// Ném lỗi để nơi gọi phân biệt huỷ (CancellationError) với lỗi mạng thật.
    func search(query: String, aiSearch: Bool = false, type: String? = nil, authKey: String) async throws -> BLoopSearchResponse {
        var items = [URLQueryItem(name: "q", value: query)]
        if aiSearch { items.append(URLQueryItem(name: "ai_search", value: "true")) }
        if let type { items.append(URLQueryItem(name: "type", value: type)) }
        return try await getDecoded(path: "/search", query: items, authKey: authKey)
    }

    // MARK: - Tiến độ xem (sink thứ 3)

    private func authedRequest(path: String, method: String, authKey: String, jsonBody: [String: Any]? = nil) -> URLRequest? {
        guard let url = URL(string: "\(baseURL)\(path)") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(authKey, forHTTPHeaderField: "X-Stremio-Auth")
        if let jsonBody {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: jsonBody)
        }
        return request
    }

    /// Báo tiến độ — fire-and-forget, lỗi chỉ nuốt, KHÔNG được chặn playback.
    /// currentTime/duration tính bằng GIÂY (server dùng giây, khác Stremio dùng ms → nơi gọi tự convert).
    func reportProgress(id: String, type: String, name: String, currentTimeSec: Int, durationSec: Int, authKey: String) async {
        let body: [String: Any] = [
            "id": id, "type": type, "name": name,
            "currentTime": currentTimeSec, "duration": durationSec
        ]
        guard let request = authedRequest(path: "/progress", method: "POST", authKey: authKey, jsonBody: body) else { return }
        _ = try? await URLSession.shared.data(for: request)
    }

    /// GET /progress/{type}/{imdb} — tiến độ để vẽ UI. Lỗi trả nil (không có tiến độ), không throw.
    func fetchProgress(type: String, imdb: String, authKey: String) async -> BLoopProgressResponse? {
        let encoded = imdb.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? imdb
        guard let request = authedRequest(path: "/progress/\(type)/\(encoded)", method: "GET", authKey: authKey) else { return nil }
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return try? JSONDecoder().decode(BLoopProgressResponse.self, from: data)
    }

    /// POST /progress/watched — tick tay đã xem/chưa xem. Trả về true nếu server nhận (2xx).
    @discardableResult
    func setWatched(id: String, type: String, watched: Bool, authKey: String) async -> Bool {
        let body: [String: Any] = ["id": id, "type": type, "watched": watched]
        guard let request = authedRequest(path: "/progress/watched", method: "POST", authKey: authKey, jsonBody: body) else { return false }
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse).map { (200...299).contains($0.statusCode) } ?? false
    }

    /// GET /continue — hàng "Xem Tiếp" của Home (kèm ảnh sẵn). Lỗi trả [].
    func fetchContinue(authKey: String) async -> [BLoopContinueItem] {
        guard let request = authedRequest(path: "/continue", method: "GET", authKey: authKey) else { return [] }
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return [] }
        return (try? JSONDecoder().decode(BLoopContinueResponse.self, from: data))?.items ?? []
    }

    /// GET /intro/{id} — mốc intro (start/end giây) cho đúng tập. Lỗi/không có trả nil.
    func fetchIntro(id: String, authKey: String) async -> BLoopIntroMarker? {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        guard let request = authedRequest(path: "/intro/\(encoded)", method: "GET", authKey: authKey) else { return nil }
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return (try? JSONDecoder().decode(BLoopIntroResponse.self, from: data))?.marker
    }

    /// URL phát cho player. Player không set được header nên authKey đi qua query "?a=".
    /// LUÔN dựng từ `sid` lấy ở /streams — không tự ghép từ type/id, không dùng chỉ số mảng.
    func playURL(sid: String, authKey: String) -> URL? {
        var components = URLComponents(string: "\(baseURL)/f/\(sid)")
        components?.queryItems = [URLQueryItem(name: "a", value: authKey)]
        return components?.url
    }

    func subURL(subUrlString: String, authKey: String) -> String? {
        var components = URLComponents(string: "\(baseURL)\(subUrlString)")
        components?.queryItems = [URLQueryItem(name: "a", value: authKey)]
        return components?.string
    }

    /// Kiểm tra nhanh sid còn dùng được không (HEAD) trước khi đưa cho player — bắt sớm 410/401/403 để
    /// báo tử tế, thay vì để player chết với lỗi khó hiểu. Dùng header nên authKey không lọt vào URL.
    func preflight(sid: String, authKey: String) async throws {
        guard let url = URL(string: "\(baseURL)/f/\(sid)") else { throw BLoopServerError.invalidURL }

        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.setValue(authKey, forHTTPHeaderField: "X-Stremio-Auth")
        request.timeoutInterval = 8

        let response: URLResponse
        do {
            (_, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw BLoopServerError.transport
        }

        if let http = response as? HTTPURLResponse, let error = BLoopServerError(statusCode: http.statusCode) {
            print("[bLoop] preflight lỗi HTTP \(http.statusCode)")
            throw error
        }
    }
}
