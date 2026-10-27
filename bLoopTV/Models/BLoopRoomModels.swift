//
//  BLoopRoomModels.swift
//  bLoopTV
//
//  Model cho tính năng Xem chung của bLoopServer (/rooms). Hiện client chỉ dùng phần KÊNH (kind "channel":
//  phát theo đồng hồ như truyền hình, không ai điều khiển). Mọi mốc thời gian `at`/`now`/`endsAt` là đồng
//  hồ SERVER tính bằng ms epoch; `position`/`duration` tính bằng giây.
//

import Foundation

struct BLoopRoomMedia: Decodable, Hashable {
    /// "tt0111161" (phim) | "tt0903747:1:3" (tập) — đúng id dùng cho /streams.
    let id: String
    let type: String
    let name: String?
    let poster: String?
    let duration: Double?
    /// Nguồn chủ server GHIM — khác nil thì PHẢI phát đúng /f/<sid>. nil = tự chọn từ `sources` của phòng.
    let sid: String?
}

/// Danh sách nguồn kênh mang sẵn — mỗi danh sách cùng dạng câu trả lời /streams, `id` là media.id nó thuộc về.
/// Phòng xem chung (party) không có (null).
struct BLoopRoomSources: Decodable {
    let current: BLoopStreamsResponse?
    /// Danh sách của mục kế tiếp — để chuẩn bị trước.
    let next: BLoopStreamsResponse?
}

struct BLoopRoomPlayback: Decodable, Hashable {
    let media: BLoopRoomMedia?
    let paused: Bool
    /// Giây, ĐÚNG tại thời điểm `at`.
    let position: Double
    let at: Double
    /// Tăng mỗi lần đổi — event có seq ≤ seq đang giữ thì bỏ.
    let seq: Int
    /// Chỉ kênh: lúc mục này hết + mục kế tiếp.
    let endsAt: Double?
    let next: BLoopRoomMedia?
}

struct BLoopRoom: Decodable, Identifiable, Hashable {
    let code: String
    let kind: String
    let name: String
    let viewers: Int?
    let playback: BLoopRoomPlayback

    var id: String { code }
    var isChannel: Bool { kind == "channel" }
}

struct BLoopRoomsResponse: Decodable {
    let rooms: [BLoopRoom]
}

/// Event `hello` của SSE (RoomSnapshot) — chỉ lấy phần client kênh cần.
struct BLoopRoomSnapshot: Decodable {
    let name: String
    let viewers: Int?
    let playback: BLoopRoomPlayback
    let sources: BLoopRoomSources?
    let now: Double
}

/// Event `room` của SSE — phòng đổi (vd danh sách nguồn vừa tới). Nhận cả dạng bọc `{"room": {...}}` lẫn phẳng.
struct BLoopRoomEvent: Decodable {
    let playback: BLoopRoomPlayback?
    let sources: BLoopRoomSources?

    private enum CodingKeys: String, CodingKey { case room, playback, sources }

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: CodingKeys.self)
        let container = root.contains(.room) ? try root.nestedContainer(keyedBy: CodingKeys.self, forKey: .room) : root
        playback = try container.decodeIfPresent(BLoopRoomPlayback.self, forKey: .playback)
        sources = try container.decodeIfPresent(BLoopRoomSources.self, forKey: .sources)
    }
}

struct BLoopRoomPlaybackEvent: Decodable {
    let playback: BLoopRoomPlayback
}

struct BLoopRoomMembersEvent: Decodable {
    let viewers: Int?
}

struct BLoopRoomPingEvent: Decodable {
    let now: Double
}

/// 1 mục trong lịch phát của kênh — GET /rooms/<code>/guide. startsAt/endsAt là đồng hồ server (ms).
struct BLoopGuideItem: Decodable {
    let startsAt: Double
    let endsAt: Double
    let media: BLoopRoomMedia
}

struct BLoopGuideResponse: Decodable {
    let schedule: [BLoopGuideItem]
}

/// Mục lịch phát đã đổi sang giờ máy, sẵn để hiển thị.
struct ChannelGuideEntry: Identifiable, Equatable {
    let id: Double
    let startsAt: Date
    let endsAt: Date
    let media: BLoopRoomMedia
}
