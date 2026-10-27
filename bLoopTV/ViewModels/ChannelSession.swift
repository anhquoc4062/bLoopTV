//
//  ChannelSession.swift
//  bLoopTV
//
//  1 phiên xem KÊNH của bLoopServer. Server không phát video trong phòng — nó chỉ báo "đang chiếu gì,
//  playhead ở đâu tại thời điểm nào" qua SSE, kèm sẵn danh sách nguồn (`sources`). Phiên này chọn nguồn từ
//  danh sách đó (hoặc đúng sid chủ server ghim), nạp vào mpv tại playhead chung (cộng sẵn thời gian nạp). Không tự đồng bộ liên tục; người xem bấm TRỰC TIẾP để khớp lại.
//

import SwiftUI
import Combine

@MainActor
final class ChannelSession: ObservableObject {
    enum Phase: Equatable {
        /// Đang nối SSE / đang nạp file.
        case loading
        /// Chưa có danh sách nguồn của mục đang chiếu — chờ event `room` kế, quá 10 giây thì tự gọi /streams.
        case waitingSource
        /// Mục này chưa tới giờ chiếu — đếm ngược tới `startsAt`, sát giờ mới nạp player.
        case premiere
        case playing
        /// File hết trước giờ (runtime TMDB lệch file thật) → chờ mục kế.
        case upNext
        /// Mục đang chiếu không có nguồn phát được; tự thử lại khi kênh sang mục kế.
        case unavailable(String)
        /// Kênh đóng / không vào được — không nối lại nữa.
        case ended(String)
    }

    let code: String
    let coordinator = MPVMetalPlayerView.Coordinator()

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var media: BLoopRoomMedia?
    @Published private(set) var next: BLoopRoomMedia?
    @Published private(set) var endsAt: Date?
    /// Giờ bắt đầu chiếu (giờ máy) khi mục hiện tại CHƯA tới giờ; nil = đã chiếu rồi.
    @Published private(set) var startsAt: Date?
    @Published private(set) var viewers = 0

    private var playback: BLoopRoomPlayback?
    /// Playback lấy sẵn từ danh sách kênh ở Home — tìm + nạp nguồn ngay lúc vào màn, song song với việc
    /// nối SSE lấy chi tiết kênh.
    private let initialPlayback: BLoopRoomPlayback?
    /// Đã nhận `hello` lần nào chưa. Chưa thì không ngồi chờ danh sách nguồn của kênh mà hỏi /streams luôn.
    private var hasSnapshot = false
    /// Đã nạp theo `initialPlayback` khi chưa biết lệch đồng hồ server; `hello` cho thấy lệch đáng kể thì
    /// khớp lại playhead 1 lần khi đã lên hình.
    private var needsLiveResync = false
    /// Đồng hồ server − đồng hồ máy (ms).
    private var clockOffsetMs: Double = 0
    /// Danh sách nguồn kênh mang sẵn (hello / event `room`).
    private var sources: BLoopRoomSources?
    /// Mục + nguồn đang nạp trong player. Chỉ nạp lại khi media.id đổi (hoặc chủ server ghim sid khác);
    /// danh sách nguồn tới sau khi đang phát thì KHÔNG nạp lại.
    private var loadedMediaId: String?
    private var loadedSid: String?
    /// media.id đang chờ danh sách nguồn (đồng hồ 10 giây trước khi tự gọi /streams).
    private var sourceWaitMediaId: String?
    /// Lúc nạp khoá hiện tại — để phát hiện sid nạp mãi không lên (lỗi) mà chuyển sang nguồn dự phòng.
    private var loadStartedAt: Date?
    private var fallbackTriedKey: String?
    private var warmedUpSid: String?
    /// Thời gian từ lúc nạp tới khung hình đầu (giây), đo lại sau mỗi lần nạp. Nạp file vào thẳng
    /// playhead + khoảng này để lúc lên hình là vừa khớp, khỏi phải seek lần 2 (mỗi lần seek qua mạng lại
    /// buffer thêm vài giây).
    private var expectedStartupDelay: Double = 2
#if DEBUG
    /// Mốc vào màn — log thời gian từng chặng để soi vì sao vào kênh chậm.
    private let openedAt = Date()
    private func logTiming(_ step: String) {
        print("[channel] +\(Int(Date().timeIntervalSince(openedAt) * 1000))ms \(step)")
    }
#else
    private func logTiming(_ step: String) {}
#endif

    private var eventsTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var premiereTask: Task<Void, Never>?
    private var sourceWaitTask: Task<Void, Never>?

    init(code: String, initialPlayback: BLoopRoomPlayback? = nil) {
        self.code = code
        self.initialPlayback = initialPlayback
    }

    func start() {
        guard eventsTask == nil else { return }
        // Không chờ `hello`: lo nguồn cho mục đã biết từ Home ngay. `hello` tới sau thay state — cùng mục
        // thì không nạp lại, khác mục (Home cũ) thì nạp mục mới.
        if let initialPlayback { apply(initialPlayback, force: true) }
        eventsTask = Task { await runEvents() }
        syncTask = Task { await runSync() }
    }

    /// Rời kênh = đóng kết nối SSE (server không có endpoint "leave").
    func stop() {
        [eventsTask, syncTask, loadTask, premiereTask, sourceWaitTask].forEach { $0?.cancel() }
        eventsTask = nil
        syncTask = nil
        loadTask = nil
        premiereTask = nil
        sourceWaitTask = nil
        coordinator.destroyPlayer()
    }

    // MARK: - Đồng hồ

    private var serverNowMs: Double {
        Date().timeIntervalSince1970 * 1000 + clockOffsetMs
    }

    /// Mẫu đo = lệch thật − độ trễ mạng, nên mẫu LỚN nhất là mẫu gần đúng nhất.
    private func updateClock(serverNow: Double, reset: Bool = false) {
        let sample = serverNow - Date().timeIntervalSince1970 * 1000
        clockOffsetMs = reset ? sample : max(clockOffsetMs, sample)
    }

    /// Playhead chung ngay lúc này (giây).
    private func target(_ playback: BLoopRoomPlayback) -> Double {
        let moved = playback.paused ? 0 : (serverNowMs - playback.at) / 1000
        let position = max(playback.position + moved, 0)
        if let duration = playback.media?.duration, duration > 0 {
            return min(position, duration)
        }
        return position
    }

    /// Giây còn lại tới lúc mục này bắt đầu chiếu (playhead ở 0); ≤ 0 = đã chiếu.
    private func lead(_ playback: BLoopRoomPlayback) -> Double {
        guard !playback.paused else { return 0 }
        return (playback.at - serverNowMs) / 1000 - playback.position
    }

    /// Lịch phát sắp tới, đã đổi mốc giờ server sang giờ máy.
    func fetchGuide() async -> [ChannelGuideEntry] {
        guard let authKey = StremioAccountAPI.shared.authKey else { return [] }
        let items = await BLoopServerAPI.shared.fetchChannelGuide(code: code, count: 20, authKey: authKey)
        return items.map {
            ChannelGuideEntry(
                id: $0.startsAt,
                startsAt: Date(timeIntervalSince1970: ($0.startsAt - clockOffsetMs) / 1000),
                endsAt: Date(timeIntervalSince1970: ($0.endsAt - clockOffsetMs) / 1000),
                media: $0.media
            )
        }
    }

    // MARK: - SSE

    private func runEvents() async {
        while !Task.isCancelled {
            guard let authKey = StremioAccountAPI.shared.authKey,
                  var request = BLoopServerAPI.shared.roomRequest(path: "/rooms/\(code)/events", authKey: authKey) else {
                phase = .ended("Phiên Stremio đã hết hạn, vui lòng đăng nhập lại.")
                return
            }
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            // Server ping 15 giây/lần; quá 40 giây im lặng coi như đứt → nối lại.
            request.timeoutInterval = 40

            do {
                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    switch http.statusCode {
                    case 404:
                        phase = .ended("Kênh này không còn phát nữa.")
                        return
                    case 401, 403:
                        phase = .ended("Tài khoản không vào được kênh này.")
                        return
                    default:
                        throw URLError(.badServerResponse)
                    }
                }

                // `lines` bỏ qua dòng trống nên không dựa vào dòng trống để tách event: mỗi event của
                // server là 1 dòng "event:" rồi 1 dòng "data:" (JSON 1 dòng) → gặp "data:" là xử lý luôn.
                var eventName = ""
                for try await line in bytes.lines {
                    if line.hasPrefix("event:") {
                        eventName = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                    } else if line.hasPrefix("data:") {
                        let data = Data(line.dropFirst(5).trimmingCharacters(in: .whitespaces).utf8)
                        if handle(event: eventName, data: data) == false { return }
                        eventName = ""
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                print("[channel] mất kết nối sự kiện: \(error.localizedDescription)")
            }

            // Rớt mạng: cứ nối lại, server giữ chỗ 15 giây.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    /// Trả false khi kênh đã đóng (không nối lại nữa).
    private func handle(event: String, data: Data) -> Bool {
        let decoder = JSONDecoder()
        switch event {
        case "hello":
            guard let snapshot = try? decoder.decode(BLoopRoomSnapshot.self, from: data) else { break }
            logTiming("hello")
            let previousOffset = clockOffsetMs
            updateClock(serverNow: snapshot.now, reset: true)
            hasSnapshot = true
            if loadedMediaId != nil, abs(clockOffsetMs - previousOffset) > 1000 { needsLiveResync = true }
            if let count = snapshot.viewers, count != viewers { viewers = count }
            // hello (kể cả khi nối lại) thay toàn bộ state, không so seq.
            sources = snapshot.sources
            apply(snapshot.playback, force: true)
        case "room":
            guard let room = try? decoder.decode(BLoopRoomEvent.self, from: data) else { break }
            logTiming("room sources=\(room.sources?.current?.id ?? "nil")")
            sources = room.sources
            // Danh sách nguồn có thể tới mà seq không đổi → luôn áp lại playback mới nhất đang giữ.
            var latest = playback
            if let new = room.playback, new.seq >= (latest?.seq ?? .min) { latest = new }
            if let latest { apply(latest, force: true) }
        case "playback":
            guard let payload = try? decoder.decode(BLoopRoomPlaybackEvent.self, from: data) else { break }
            apply(payload.playback, force: false)
        case "members":
            if let count = (try? decoder.decode(BLoopRoomMembersEvent.self, from: data))?.viewers, count != viewers {
                viewers = count
            }
        case "ping":
            if let ping = try? decoder.decode(BLoopRoomPingEvent.self, from: data) {
                updateClock(serverNow: ping.now)
            }
        case "closed":
            phase = .ended("Kênh đã đóng.")
            return false
        default:
            break
        }
        return true
    }

    // MARK: - Áp dụng playback

    private static func key(_ media: BLoopRoomMedia, sid: String) -> String { "\(media.id)|\(sid)" }

    /// Danh sách nguồn của đúng mục này (so id), lấy ở `current` rồi tới `next` (kênh vừa sang mục kế mà
    /// `current` mới chưa tới thì `next` cũ chính là nó).
    private func sourceList(for media: BLoopRoomMedia) -> BLoopStreamsResponse? {
        [sources?.current, sources?.next].compactMap { $0 }.first { $0.id == media.id }
    }

    /// Nguồn phải phát cho mục này: sid chủ server ghim, không thì nguồn đầu tiên không phải phụ đề của
    /// danh sách (dòng suggested) — đúng cách chọn đang dùng cho /streams.
    private func sourceSid(for media: BLoopRoomMedia) -> String? {
        if let sid = media.sid, !sid.isEmpty { return sid }
        return sourceList(for: media)?.streams.first { !$0.isSubtitleStream }?.sid
    }

    private func cancelSourceWait() {
        sourceWaitTask?.cancel()
        sourceWaitTask = nil
        sourceWaitMediaId = nil
    }

    /// Chưa có danh sách nguồn: chờ event `room`; quá 10 giây thì gọi /streams như cũ. `immediately` (vừa
    /// vào màn, chưa có `hello`): gọi /streams luôn, bên nào về trước thì phát bên đó.
    private func waitForSources(_ media: BLoopRoomMedia, immediately: Bool) {
        guard sourceWaitMediaId != media.id else { return }
        sourceWaitTask?.cancel()
        sourceWaitMediaId = media.id
        sourceWaitTask = Task { [weak self] in
            if !immediately { try? await Task.sleep(nanoseconds: 10_000_000_000) }
            guard !Task.isCancelled, let authKey = StremioAccountAPI.shared.authKey else { return }
            let type = BLoopType.normalize(media.type)
            let streams = try? await BLoopServerAPI.shared.fetchStreams(type: type, id: media.id, authKey: authKey)
            guard !Task.isCancelled, let self,
                  self.playback?.media?.id == media.id, self.loadedMediaId != media.id else { return }
            self.logTiming(immediately ? "/streams về trước danh sách nguồn của kênh" : "hết 10 giây chờ nguồn → /streams")
            guard let streams, let source = streams.streams.first(where: { !$0.isSubtitleStream }) else {
                self.phase = .unavailable("Chưa tìm được nguồn cho mục này.")
                return
            }
            self.load(media, sid: source.sid, list: streams)
        }
    }

    private func apply(_ new: BLoopRoomPlayback, force: Bool) {
        if !force, let current = playback, new.seq <= current.seq { return }
        playback = new
        logTiming("playback seq \(new.seq) sid=\(new.media?.sid ?? "nil")")

        if media != new.media { media = new.media }
        if next != new.next { next = new.next }
        let newEndsAt = new.endsAt.map { Date(timeIntervalSince1970: ($0 - clockOffsetMs) / 1000) }
        if endsAt != newEndsAt { endsAt = newEndsAt }

        warmUpNext(new.next)
        premiereTask?.cancel()
        premiereTask = nil
        if new.media?.id != sourceWaitMediaId { cancelSourceWait() }

        guard let media = new.media else {
            if startsAt != nil { startsAt = nil }
            stopPlayback()
            phase = .upNext
            return
        }

        // Chưa tới giờ chiếu: đếm ngược, tới sát giờ (trừ sẵn thời gian nạp) mới nạp player.
        let lead = lead(new)
        let newStartsAt = lead > 0 ? Date().addingTimeInterval(lead) : nil
        // Đồng hồ đếm theo giây: lệch dưới nửa giây (do đo lại đồng hồ server) thì giữ mốc cũ cho khỏi giật.
        let isSameMoment = zip([newStartsAt].compactMap { $0 }, [startsAt].compactMap { $0 })
            .contains { abs($0.timeIntervalSince($1)) < 0.5 }
        if !isSameMoment, startsAt != newStartsAt { startsAt = newStartsAt }
        if lead > expectedStartupDelay {
            stopPlayback()
            phase = .premiere
            warmUpNext(media)
            let wait = lead - expectedStartupDelay
            premiereTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard !Task.isCancelled, let self, let playback = self.playback else { return }
                self.apply(playback, force: true)
            }
            return
        }
        let pinnedSid = media.sid.flatMap { $0.isEmpty ? nil : $0 }
        // Đang phát đúng mục này: không nạp lại chỉ vì danh sách nguồn vừa tới — trừ khi chủ server ghim sid khác.
        if loadedMediaId == media.id, pinnedSid == nil || pinnedSid == loadedSid {
            cancelSourceWait()
            return
        }
        // Chưa có danh sách nguồn của mục này: đứng chờ event `room` kế tiếp.
        guard let sid = sourceSid(for: media) else {
            stopPlayback()
            phase = .waitingSource
            waitForSources(media, immediately: !hasSnapshot)
            return
        }
        cancelSourceWait()
        load(media, sid: sid, list: pinnedSid == nil ? sourceList(for: media) : nil)
    }

    private func stopPlayback() {
        loadTask?.cancel()
        loadedMediaId = nil
        loadedSid = nil
        loadStartedAt = nil
        coordinator.player?.command("stop")
    }

    /// Mục kế (hoặc mục đang chờ công chiếu) đã biết nguồn (sid ghim hoặc `sources.next`) → gọi /probe
    /// trước để server chuẩn bị, CHƯA phát.
    private func warmUpNext(_ next: BLoopRoomMedia?) {
        guard let next, let sid = sourceSid(for: next), sid != warmedUpSid,
              let authKey = StremioAccountAPI.shared.authKey else { return }
        warmedUpSid = sid
        Task { await BLoopServerAPI.shared.warmUpSource(sid: sid, authKey: authKey) }
    }

    /// Phát NGAY /f/<sid>. Phụ đề lấy từ `list` (danh sách kênh mang sẵn); không có (sid ghim) thì hỏi
    /// /streams song song rồi gắn sau, không chặn việc phát.
    private func load(_ media: BLoopRoomMedia, sid: String, list: BLoopStreamsResponse?) {
        loadTask?.cancel()
        loadedMediaId = media.id
        loadedSid = sid
        loadStartedAt = nil
        needsLiveResync = false
        phase = .loading

        loadTask = Task {
            guard let authKey = StremioAccountAPI.shared.authKey,
                  let playURL = BLoopServerAPI.shared.playURL(sid: sid, authKey: authKey) else { return }
            guard await startPlayer(media: media, playURL: playURL) else { return }
            if let list = list ?? sourceList(for: media) {
                let playing = list.streams.first { $0.sid == sid }
                await attachWhenLoaded(Self.subtitleTracks(from: list, playing: playing, media: media, authKey: authKey))
            } else {
                await attachSubtitles(media: media, playingSid: sid, authKey: authKey)
            }
        }
    }

    /// Nạp URL vào mpv tại playhead chung. Trả false nếu bị huỷ giữa chừng.
    private func startPlayer(media: BLoopRoomMedia, playURL: URL) async -> Bool {
        // Chờ controller của player dựng xong (lần đầu vào màn).
        var waited = 0
        while coordinator.player == nil, waited < 30, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
            waited += 1
        }
        guard !Task.isCancelled, let player = coordinator.player, let playback else { return false }

        let type = BLoopType.normalize(media.type)
        let item = StremioMeta(id: media.id, type: type, name: media.name ?? "", poster: media.poster, background: nil)
        let stream = StremioStream(url: playURL.absoluteString, title: media.name, name: nil, subtitles: [])
        // Vào thẳng playhead chung, tính đúng lúc nạp (không dùng giá trị cũ), cộng sẵn thời gian nạp dự kiến.
        // Mục chưa tới giờ chiếu (nạp sớm trước công chiếu) thì trừ phần còn thiếu, không vượt quá đầu phim.
        var startAt = max(target(playback) + (playback.paused ? 0 : expectedStartupDelay) - max(lead(playback), 0), 0)
        if let duration = media.duration, duration > 0 { startAt = min(startAt, max(duration - 5, 0)) }
        guard let data = StremioPlaybackConverter.buildPlaybackData(
            item: item,
            stream: stream,
            resumeOffsetMs: Int(startAt * 1000),
            knownDurationMs: Int((media.duration ?? 0) * 1000),
            coverImageUrl: media.poster
        ) else { return false }

        // Kênh không lưu tiến độ xem: vào giữa chừng, không phải mình tự chọn xem.
        player.reportsProgress = false
        // Lựa chọn track của mục trước không còn đúng với file mới.
        player.selectedSubtitleId = nil
        player.selectedAudioId = nil
        player.initPlayer(playbackData: data, shouldSetupMpv: player.mpv == nil)
        loadStartedAt = Date()
        logTiming("loadfile \(media.id)")
        return true
    }

    /// Không có danh sách mang sẵn: phụ đề lấy từ /streams (file phụ đề rời + phụ đề kèm nguồn + /subs/)
    /// nhưng KHÔNG chặn việc phát: video đã chạy, phụ đề tới đâu gắn tới đó.
    private func attachSubtitles(media: BLoopRoomMedia, playingSid: String, authKey: String) async {
        let type = BLoopType.normalize(media.type)
        guard let streams = try? await BLoopServerAPI.shared.fetchStreams(type: type, id: media.id, authKey: authKey),
              !Task.isCancelled else { return }
        logTiming("streams (phụ đề) xong")

        let playing = streams.streams.first { $0.sid == playingSid }
        let tracks = Self.subtitleTracks(from: streams, playing: playing, media: media, authKey: authKey)
        await attachWhenLoaded(tracks)
    }

    /// Chờ mpv nạp xong file (có thời lượng) rồi mới gắn track — server cache sẵn thì /streams thường về
    /// TRƯỚC khi file mở xong, gắn sớm là mất lựa chọn phụ đề đã lưu.
    private func attachWhenLoaded(_ subtitles: [PlexMediaPartStream]) async {
        for _ in 0..<60 {
            guard !Task.isCancelled, let player = coordinator.player else { return }
            if !player.isIdle, player.getDuration() > 0 {
                player.attachTracksAfterLoad(externalSubtitles: subtitles)
                logTiming("gắn \(subtitles.count) phụ đề rời")
                return
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    private static func subtitleTracks(
        from streams: BLoopStreamsResponse,
        playing: BLoopStream?,
        media: BLoopRoomMedia,
        authKey: String
    ) -> [PlexMediaPartStream] {
        let sourceSubtitles = streams.streams.filter(\.isSubtitleStream).compactMap { sub -> StremioStreamSubtitle? in
            guard let url = BLoopServerAPI.shared.playURL(sid: sub.sid, authKey: authKey) else { return nil }
            return sub.externalSubtitle(url: url.absoluteString)
        }
        let subtitles = StremioSubtitleSelection.merge(
            source: sourceSubtitles,
            other: (playing?.subtitles ?? [])
                + StremioSubtitleSelection.supplemental((streams.subtitles ?? []).map(\.asStremioSubtitle))
        )
        // Mượn bộ chuyển sẵn có để ra đúng định dạng track (id, codec, languageTag) như lúc xem thường.
        let item = StremioMeta(id: media.id, type: media.type, name: media.name ?? "", poster: nil, background: nil)
        let stream = StremioStream(url: "", title: nil, name: nil, subtitles: subtitles)
        return StremioPlaybackConverter.buildPlaybackData(item: item, stream: stream)?
            .mediaPartStreams.filter { $0.streamType == 3 } ?? []
    }

    /// sid đang nạp phát lỗi → hỏi lại /streams (refresh), bỏ nguồn dự phòng/phụ đề, chọn độ phân
    /// giải thấp nhất rồi dung lượng nhỏ nhất (cùng quy tắc server dùng).
    private func fallBack(media: BLoopRoomMedia, failedSid: String, key: String) {
        fallbackTriedKey = key
        loadTask?.cancel()
        phase = .loading
        logTiming("sid \(failedSid) lỗi → tự chọn nguồn khác")

        loadTask = Task {
            guard let authKey = StremioAccountAPI.shared.authKey else { return }
            let type = BLoopType.normalize(media.type)
            let streams = try? await BLoopServerAPI.shared.fetchStreams(type: type, id: media.id, refresh: true, authKey: authKey)
            guard !Task.isCancelled else { return }

            let candidates = (streams?.streams ?? []).filter { !$0.isSubtitleStream && $0.backup != true && $0.sid != failedSid }
            let source = candidates.min { lhs, rhs in
                if lhs.resolutionHeight != rhs.resolutionHeight { return lhs.resolutionHeight < rhs.resolutionHeight }
                return (lhs.size ?? .max) < (rhs.size ?? .max)
            }
            guard let streams, let source,
                  let playURL = BLoopServerAPI.shared.playURL(sid: source.sid, authKey: authKey) else {
                phase = .unavailable("Nguồn của mục này đang lỗi.")
                return
            }
            guard await startPlayer(media: media, playURL: playURL) else { return }
            await attachWhenLoaded(Self.subtitleTracks(from: streams, playing: source, media: media, authKey: authKey))
        }
    }

    // MARK: - Giữ đồng bộ

    /// Chỉ theo dõi trạng thái (lên hình / hết file / nguồn lỗi) — KHÔNG tự kéo playhead về trực tiếp.
    /// Độ lệch chỉ được bù 1 lần lúc nạp (cộng sẵn thời gian nạp dự kiến); muốn khớp lại thì người xem bấm
    /// TRỰC TIẾP.
    private func runSync() async {
        while !Task.isCancelled {
            // Đang nạp thì soi dày hơn để gỡ lớp che ngay khi có hình; phát rồi thì 2 giây/lần là đủ.
            try? await Task.sleep(nanoseconds: phase == .loading ? 500_000_000 : 2_000_000_000)
            guard !Task.isCancelled else { return }
            checkPlayerState()
        }
    }

    /// Người xem bấm nút TRỰC TIẾP: nhảy về playhead chung nếu đang lệch quá nửa giây.
    func jumpToLive() {
        guard checkPlayerState() else { return }
        seekToLive()
    }

    private func seekToLive() {
        guard let playback, let player = coordinator.player else { return }
        let wanted = target(playback)
        let fileDuration = player.getDuration()
        // File ngắn hơn khung giờ: đừng seek ra ngoài file.
        if fileDuration > 0, wanted >= fileDuration - 1 { return }
        if abs(wanted - player.getTimePos()) > 0.5 {
            // Seek qua mạng mất chừng 1 giây mới lên hình → nhắm trước 1 giây cho khớp.
            player.seekToSeconds(seconds: wanted + 1)
        }
    }

    /// Cập nhật phase theo player. Trả true khi đang phát bình thường (có thể seek được).
    @discardableResult
    private func checkPlayerState() -> Bool {
        guard let playback, let media = playback.media, let sid = loadedSid, loadedMediaId == media.id,
              let player = coordinator.player, let loadStartedAt else { return false }
        let key = Self.key(media, sid: sid)

        if player.isIdle {
            if phase == .playing {
                // Đã phát rồi mà về idle = file hết trước giờ.
                phase = .upNext
            } else if Date().timeIntervalSince(loadStartedAt) > 3 {
                // Nạp xong lệnh mà mpv vẫn idle, chưa lên khung nào = mở sid lỗi.
                if fallbackTriedKey != key {
                    fallBack(media: media, failedSid: sid, key: key)
                } else if case .loading = phase, Date().timeIntervalSince(loadStartedAt) > 8 {
                    phase = .unavailable("Nguồn của mục này đang lỗi.")
                }
            }
            return false
        }
        // Đang buffer/seek.
        if player.isCoreIdle { return false }
        if phase != .playing {
            phase = .playing
            let startup = Date().timeIntervalSince(loadStartedAt)
            expectedStartupDelay = min(max(startup, 0.5), 8)
            logTiming("khung hình đầu tiên (nạp mất \(String(format: "%.1f", startup))s)")
        }
        if needsLiveResync {
            needsLiveResync = false
            seekToLive()
        }
        return true
    }
}
