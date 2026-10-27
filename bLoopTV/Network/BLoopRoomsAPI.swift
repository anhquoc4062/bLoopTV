//
//  BLoopRoomsAPI.swift
//  bLoopTV
//
//  Phần /rooms (Xem chung) của bLoopServer. Ngoài authKey, mọi request của tính năng này gửi kèm id thiết
//  bị + tên hiển thị để server phân biệt từng người khi không bật allowlist.
//

import Foundation

extension BLoopServerAPI {
    private static let clientIdDefaultsKey = "BLoopClientId"

    /// Id thiết bị [A-Za-z0-9_-]{1,64} — sinh 1 lần rồi lưu lại.
    private var clientId: String {
        if let saved = UserDefaults.standard.string(forKey: Self.clientIdDefaultsKey), !saved.isEmpty {
            return saved
        }
        let created = UUID().uuidString
        UserDefaults.standard.set(created, forKey: Self.clientIdDefaultsKey)
        return created
    }

    /// Tên hiển thị trong phòng: phần trước "@" của email (không lộ email đầy đủ), không có thì "Apple TV".
    private var clientName: String {
        let prefix = StremioAccountAPI.shared.accountEmail?.split(separator: "@").first.map(String.init)
        return prefix?.isEmpty == false ? prefix! : "Apple TV"
    }

    func roomRequest(path: String, authKey: String) -> URLRequest? {
        guard let url = URL(string: "\(baseURL)\(path)") else { return nil }
        var request = URLRequest(url: url)
        request.setValue(authKey, forHTTPHeaderField: "X-Stremio-Auth")
        request.setValue(clientId, forHTTPHeaderField: "X-Client-Id")
        request.setValue(
            clientName.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "Apple%20TV",
            forHTTPHeaderField: "X-Client-Name"
        )
        return request
    }

    /// GET /probe/<sid> — gọi trước cho mục KẾ TIẾP của kênh để server chuẩn bị sẵn nguồn. Không cần kết quả.
    func warmUpSource(sid: String, authKey: String) async {
        guard var request = roomRequest(path: "/probe/\(sid)", authKey: authKey) else { return }
        request.timeoutInterval = 20
        _ = try? await URLSession.shared.data(for: request)
    }

    /// GET /rooms/<code>/guide — lịch phát nối tiếp nhau của kênh, mục đầu là mục đang chiếu. Lỗi trả [].
    func fetchChannelGuide(code: String, count: Int, authKey: String) async -> [BLoopGuideItem] {
        guard let request = roomRequest(path: "/rooms/\(code)/guide?count=\(count)", authKey: authKey),
              let (data, _) = try? await URLSession.shared.data(for: request),
              let response = try? JSONDecoder().decode(BLoopGuideResponse.self, from: data) else { return [] }
        return response.schedule
    }

    /// GET /rooms — chỉ lấy KÊNH (luôn lên sóng). Lỗi trả [].
    func fetchChannels(authKey: String) async -> [BLoopRoom] {
        guard let request = roomRequest(path: "/rooms", authKey: authKey),
              let (data, _) = try? await URLSession.shared.data(for: request),
              let response = try? JSONDecoder().decode(BLoopRoomsResponse.self, from: data) else { return [] }
        return response.rooms.filter(\.isChannel)
    }
}
