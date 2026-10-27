//
//  StremioPlaybackConverter.swift
//  bLoopTV
//

import Foundation

/// Convert dữ liệu Stremio (StremioMeta + StremioStream) sang PlaybackData để dùng chung
/// VideoPlayerView/mpv pipeline sẵn có (giống hệt luồng Plex). Những gì Stremio không cung cấp
/// trước khi phát (audio track thật nhúng trong file, duration...) được placeholder tối thiểu;
/// riêng subtitle rời addon cung cấp thật (field "subtitles" trong response /stream) được convert
/// thành external subtitle track thật, không phải placeholder.
enum StremioPlaybackConverter {
    /// - Parameters:
    ///   - resumeOffsetMs: vị trí xem dở lần trước (ms), lấy từ library account nếu có, mặc định 0 (xem từ đầu).
    ///   - knownDurationMs: tổng thời lượng đã biết trước đó (ms) từ library, mặc định 0 (mpv sẽ tự cập nhật khi phát).
    ///   - libraryItemId: id item trong library account (nil = không lưu tiến độ, dùng cho chế độ nhập URL thủ công không đăng nhập).
    ///   - existing: item library cũ (nếu có) để giữ nguyên field housekeeping khi ghi lại tiến độ mới.
    /// - coverImageUrl: ảnh ngang (background/episode thumbnail ở màn detail) dùng cho lớp che khi load —
    ///   đẹp hơn poster dọc bị kéo giãn. nil thì lùi về poster.
    static func buildPlaybackData(
        item: StremioMeta,
        stream: StremioStream,
        resumeOffsetMs: Int = 0,
        knownDurationMs: Int = 0,
        libraryItemId: String? = nil,
        existing: StremioLibraryItem? = nil,
        coverImageUrl: String? = nil,
        logoUrl: String? = nil,
        markers: [PlexMarker]? = nil
    ) -> PlaybackData? {
        guard let videoUrlString = stream.url else { return nil }

        var mediaStreams: [PlexMediaPartStream] = [
            // Placeholder: audio nhúng sẵn trong file, không biết trước ff-index nên mpv sẽ tự phát
            // track audio mặc định của file (không cần chọn track này để phát được).
            PlexMediaPartStream(
                id: 1,
                streamType: 2,
                title: "Mặc định",
                displayTitle: "Âm thanh mặc định",
                extendedDisplayTitle: "Âm thanh mặc định",
                codec: "",
                index: 0,
                url: "",
                selected: true,
                languageTag: ""
            )
        ]

        // Supplemental tracks were filtered before merging. Never discard source tracks here,
        // especially standalone subtitle files whose language is not supplied by the addon.
        let subtitlesToUse = StremioSubtitleSelection.unique(stream.subtitles ?? [])

        var nextId = 2
        for sub in subtitlesToUse {
            let languageTag = StremioSubtitleSelection.languageTag(for: sub)
            let displayName = sub.name ?? sub.lang?.uppercased() ?? "Phụ đề"
            var track = PlexMediaPartStream(
                id: nextId,
                streamType: 3,
                title: displayName,
                displayTitle: displayName,
                extendedDisplayTitle: displayName,
                codec: subtitleCodec(from: sub.url),
                index: nil,
                url: sub.url,
                selected: false,
                languageTag: languageTag
            )
            track.isSourceSubtitle = sub.isSourceSubtitle
            mediaStreams.append(track)
            nextId += 1
        }

        let context: StremioPlaybackContext? = libraryItemId.map { id in
            StremioPlaybackContext(
                libraryItemId: id,
                videoId: item.id,
                type: item.type,
                name: item.name,
                poster: item.poster,
                existingCtime: existing?.ctime,
                existingTemp: existing?.temp,
                existingRemoved: existing?.removed
            )
        }

        return PlaybackData(
            videoUrl: videoUrlString,
            videoTitle: item.name,
            grandVideoTitle: item.name,
            viewOffset: resumeOffsetMs,
            duration: knownDurationMs,
            videoID: stableVideoId(item.id),
            grandVideoID: 0,
            ratingKey: item.id,
            thumbnailUrl: coverImageUrl ?? item.asPlexMetaData.thumbnail ?? "",
            logoUrl: logoUrl,
            mediaPartStreams: mediaStreams,
            currentIndex: 0,
            playlist: [],
            ultraBlurColors: PlexUltraBlurColors(topLeft: "000000", topRight: "000000", bottomRight: "000000", bottomLeft: "000000"),
            markers: markers,
            versions: [],
            selectedMediaId: 0,
            stremioContext: context
        )
    }

    private static func stableVideoId(_ id: String) -> Int {
        var hash = 5381
        for scalar in id.unicodeScalars {
            hash = ((hash << 5) &+ hash) &+ Int(scalar.value)
        }
        return abs(hash)
    }

    private static func subtitleCodec(from urlString: String) -> String {
        let ext = URL(string: urlString)?.pathExtension.lowercased() ?? ""
        return ext.isEmpty ? "srt" : ext
    }

}
