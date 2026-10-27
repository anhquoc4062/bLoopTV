//
//  ChannelPlayerView.swift
//  bLoopTV
//
//  Màn xem KÊNH (bLoopServer /rooms, kind "channel"). Như xem truyền hình: không có thanh tua, không
//  pause/play — chỉ có nhãn TRỰC TIẾP (kiểu YouTube live), bấm để nhảy về đúng thời điểm đang phát.
//  Thao tác remote giống player xem phim: vuốt xuống = phụ đề/âm thanh; riêng kênh thì vuốt từ phải qua
//  trái = lịch chiếu.
//

import SwiftUI
import SDWebImageSwiftUI

struct ChannelPlayerView: View {
    private enum FocusField {
        case gestureLayer
        case settings
    }

    let name: String

    @EnvironmentObject private var navManager: NavigationPathManager
    @StateObject private var session: ChannelSession
    @FocusState private var focusedField: FocusField?
    @State private var showInfo = true
    @State private var hideInfoWork: DispatchWorkItem?

    // Bảng chọn phụ đề/âm thanh — dùng chung MediaSettingsPanel với player xem phim thường.
    @State private var showSettings = false
    @State private var settingsStreams: [PlexMediaPartStream] = []
    @State private var selectedAudioId: Int? = -1
    @State private var selectedSubtitleId: Int? = -1
    @State private var subtitleDelay: Double = 0

    @State private var showSchedule = false
    @State private var guide: [ChannelGuideEntry] = []
    @State private var isLoadingGuide = false
    /// Hàng đang được chọn trong lịch chiếu (lịch không nhận focus thật, xem gestureLayer).
    @State private var scheduleIndex = 0

    private var isPanelOpen: Bool { showSettings || showSchedule }

    init(code: String, name: String, initialPlayback: BLoopRoomPlayback? = nil) {
        self.name = name
        _session = StateObject(wrappedValue: ChannelSession(code: code, initialPlayback: initialPlayback))
    }

    var body: some View {
        ZStack {
            Color.black

            MPVMetalPlayerView(coordinator: session.coordinator)

            if session.phase != .playing {
                cover
                    .transition(.opacity)
            }

            infoOverlay

            gestureLayer
                .zIndex(2)

            if showSettings {
                settingsPanel
                    .focused($focusedField, equals: .settings)
                    .onExitCommand { handleBack() }
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(10)
            }

            if showSchedule {
                schedulePanel
                    .transition(.move(edge: .trailing))
                    .zIndex(10)
            }
        }
        .ignoresSafeArea()
        .animation(.easeOut(duration: 0.35), value: session.phase)
        .preferredColorScheme(.dark)
        .onAppear {
            session.start()
            focusedField = .gestureLayer
            showInfoTemporarily()
        }
        .onDisappear {
            hideInfoWork?.cancel()
            session.stop()
        }
        // Sang mục mới: danh sách track cũ hết đúng → đóng bảng cài đặt, rồi hiện lại tên phim vài giây.
        .onChange(of: session.media?.id) { _, _ in
            if showSettings { closePanels() }
            subtitleDelay = 0
            showInfoTemporarily()
            // Tải sẵn lịch chiếu để lần vuốt mở bảng có ngay dữ liệu.
            Task { await refreshGuide() }
        }
    }

    // MARK: - Thao tác remote

    /// Lớp nhận focus + cử chỉ (cùng lớp với player xem phim thường). Lịch chiếu KHÔNG nhận focus riêng:
    /// lớp này giữ focus và tự lái lịch (lên/xuống chọn hàng, phải/Back đóng). Nhờ vậy nút Back luôn đi
    /// qua handleBack() — trước đây focus chuyển vào lịch thì Back lọt thẳng ra NavigationStack, thoát kênh.
    private var gestureLayer: some View {
        TVGestureView(
            isScrubbing: { false },
            onSwipeLeft: { if !showSchedule { openSchedule() } },
            onSwipeRight: { showSchedule ? closePanels() : showInfoTemporarily() },
            onSwipeUp: { showSchedule ? moveSchedule(-1) : showInfoTemporarily() },
            onSwipeDown: { showSchedule ? moveSchedule(1) : openSettings() },
            onPressLeft: { if !showSchedule { showInfoTemporarily() } },
            onPressRight: { showSchedule ? closePanels() : showInfoTemporarily() },
            onPressDown: { showSchedule ? moveSchedule(1) : showInfoTemporarily() },
            // Kênh không pause được: Play/Pause và nút bấm giữa chỉ kéo về trực tiếp.
            onPlayPause: { if !showSchedule { jumpToLive() } },
            onTouch: { if !showSchedule { showInfoTemporarily() } },
            onExit: { },
            onMenuPress: { if !showSchedule { jumpToLive() } },
            onScrubChanged: { _ in },
            onScrubEnded: { },
            onPressUp: { showSchedule ? moveSchedule(-1) : showInfoTemporarily() }
        )
        .focused($focusedField, equals: .gestureLayer)
        .onExitCommand { handleBack() }
        // Chỉ bảng phụ đề/âm thanh mới cần focus riêng (có nút bấm thật bên trong).
        .disabled(showSettings)
    }

    private func moveSchedule(_ delta: Int) {
        guard !guide.isEmpty else { return }
        scheduleIndex = min(max(scheduleIndex + delta, 0), guide.count - 1)
    }

    private func jumpToLive() {
        session.jumpToLive()
        showInfoTemporarily()
    }

    /// Back đóng từng lớp một: bảng đang mở → overlay thông tin → mới thoát kênh.
    private func handleBack() {
        if isPanelOpen {
            closePanels()
        } else if showInfo {
            hideInfoWork?.cancel()
            showInfo = false
        } else {
            navManager.pop()
        }
    }

    private func closePanels() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            showSettings = false
            showSchedule = false
        }
        // Trả focus về lớp cử chỉ sau khi bảng rời cây view.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            focusedField = .gestureLayer
        }
    }

    private func showInfoTemporarily() {
        showInfo = true
        hideInfoWork?.cancel()
        let work = DispatchWorkItem { showInfo = false }
        hideInfoWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    // MARK: - Phụ đề / âm thanh

    private func openSettings() {
        guard !isPanelOpen, session.phase == .playing, let player = session.coordinator.player else { return }
        // Lấy thẳng từ player: gồm cả track nhúng trong file mà mpv tự dò ra sau khi nạp.
        settingsStreams = (player.listAudioTrack ?? []) + (player.listSubtitle ?? [])
        selectedAudioId = player.selectedAudioId ?? -1
        selectedSubtitleId = player.selectedSubtitleId
        hideInfoWork?.cancel()
        showInfo = false
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { showSettings = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            focusedField = .settings
        }
    }

    private var settingsPanel: some View {
        MediaSettingsPanel(
            isPresented: $showSettings,
            selectedAudioId: $selectedAudioId,
            selectedSubtitleId: $selectedSubtitleId,
            streams: settingsStreams,
            onSelectAudio: { track in
                session.coordinator.player?.selectAudioTrack(audioTrack: track)
                session.coordinator.player?.selectedAudioId = track.id
            },
            onSelectSubtitle: { track in
                guard let player = session.coordinator.player else { return }
                // Cả 2 nhánh đều ghi nhớ cho mục này (tắt phụ đề cũng được nhớ).
                if let track {
                    player.selectSubtitle(subtitleTrack: track)
                } else {
                    player.disableSubtitle()
                }
                player.selectedSubtitleId = track?.id
            },
            subtitleDelay: $subtitleDelay,
            onSubtitleDelayChange: { delay in
                session.coordinator.player?.setSubtitleDelay(delay)
            }
        )
    }

    // MARK: - Lịch chiếu

    private func openSchedule() {
        guard !isPanelOpen else { return }
        hideInfoWork?.cancel()
        showInfo = false

        Task {
            // Chưa có lịch (vd vừa vào kênh) thì tải XONG rồi mới trượt bảng ra, để danh sách trượt vào cùng
            // bảng ngay lần đầu thay vì bảng trượt ra rỗng rồi danh sách mới bật lên.
            if guide.isEmpty {
                isLoadingGuide = true
                guide = await session.fetchGuide()
                isLoadingGuide = false
            }
            scheduleIndex = 0
            withAnimation(.easeOut(duration: 0.32)) { showSchedule = true }
            // Đã có lịch cũ: vẫn làm mới ngầm (mục đang chiếu đổi theo giờ, chủ server có thể vừa sửa).
            await refreshGuide()
        }
    }

    private func refreshGuide() async {
        let entries = await session.fetchGuide()
        if !entries.isEmpty, entries != guide { guide = entries }
    }

    private var schedulePanel: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Lịch chiếu")
                        .font(.system(size: 40, weight: .heavy))
                        .foregroundStyle(.white)
                    Text(name)
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }

                if guide.isEmpty {
                    Group {
                        if isLoadingGuide {
                            ProgressView()
                        } else {
                            Text("Chưa có lịch chiếu.")
                                .font(.system(size: 26))
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            // VStack thường (tối đa 20 mục): LazyVStack dựng hàng giữa lúc bảng đang trượt
                            // nên hàng hiện ngay ở vị trí cuối, không trượt theo bảng.
                            VStack(spacing: 14) {
                                ForEach(Array(guide.enumerated()), id: \.element.id) { index, entry in
                                    guideRow(entry, isNowPlaying: index == 0, isSelected: index == scheduleIndex)
                                        .id(entry.id)
                                }
                            }
                            .padding(.vertical, 12)
                            .padding(.horizontal, 10)
                        }
                        .scrollIndicators(.hidden)
                        .onChange(of: scheduleIndex) { _, newIndex in
                            guard guide.indices.contains(newIndex) else { return }
                            withAnimation(.easeOut(duration: 0.25)) {
                                proxy.scrollTo(guide[newIndex].id, anchor: .center)
                            }
                        }
                    }
                }
            }
            .padding(.top, 70)
            .padding(.bottom, 50)
            .padding(.horizontal, 44)
            .frame(width: 720)
            .frame(maxHeight: .infinity)
            // Nền đặc thay vì material: làm mờ trên lớp video 4K rất tốn GPU.
            .background(Color.black.opacity(0.86))
        }
        .allowsHitTesting(false)
        // Gộp cả bảng thành 1 lớp để nền và danh sách trượt cùng nhau.
        .compositingGroup()
    }

    private func guideRow(_ entry: ChannelGuideEntry, isNowPlaying: Bool, isSelected: Bool) -> some View {
        let minutes = max(Int(entry.endsAt.timeIntervalSince(entry.startsAt) / 60), 1)
        return HStack(spacing: 20) {
            Text(entry.startsAt.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 26, weight: .bold).monospacedDigit())
                .frame(width: 110, alignment: .leading)

            HomeCardImage(url: URL(httpString: entry.media.poster), size: CGSize(width: 70, height: 105))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                if isNowPlaying {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(.red)
                            .frame(width: 10, height: 10)
                        Text("ĐANG PHÁT")
                            .font(.system(size: 18, weight: .heavy))
                            .kerning(1.2)
                    }
                }

                Text(entry.media.name ?? "")
                    .font(.system(size: 26, weight: .semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text("\(minutes) phút")
                    .font(.system(size: 21))
                    .opacity(0.6)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .foregroundStyle(isSelected ? Color.black : Color.white)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(isSelected ? Color.white : Color.white.opacity(0.07))
        )
        .scaleEffect(isSelected ? 1.02 : 1)
        .animation(.easeOut(duration: 0.15), value: isSelected)
    }

    // MARK: - Lớp che (đang tải / chờ mục kế / lỗi)

    private var cover: some View {
        ZStack {
            Color.black

            if let poster = URL(httpString: coverMedia?.poster) {
                // Ảnh đặt trong overlay của 1 view co giãn: poster dọc scaledToFill cao gấp mấy lần màn hình,
                // để nó tham gia layout trực tiếp sẽ kéo cả ZStack cao theo và đẩy lệch khung player.
                Color.black
                    .overlay {
                        WebImage(url: poster, context: [.imageThumbnailPixelSize: CGSize(width: 960, height: 540)]) { image in
                            image
                                .resizable()
                                .scaledToFill()
                        } placeholder: {
                            Color.black
                        }
                    }
                    .clipped()
                    .blur(radius: 40)
                    .overlay(Color.black.opacity(0.55))
            }

            VStack(spacing: 22) {
                if let premiereStart {
                    premiereCountdown(startsAt: premiereStart)
                } else {
                switch session.phase {
                case .loading, .playing, .premiere:
                    ProgressView()
                    Text("Đang vào kênh…")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                case .waitingSource:
                    ProgressView()
                    Text("Đang chờ nguồn phát…")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                case .upNext:
                    Text("TIẾP THEO")
                        .font(.system(size: 24, weight: .bold))
                        .kerning(3)
                        .foregroundStyle(.white.opacity(0.6))
                    Text(session.next?.name ?? "Sắp phát mục kế tiếp")
                        .font(.system(size: 56, weight: .heavy))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    if let endsAt = session.endsAt {
                        Text("Bắt đầu lúc \(endsAt.formatted(date: .omitted, time: .shortened))")
                            .font(.system(size: 28))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                case .unavailable(let message), .ended(let message):
                    Image(systemName: "tv.slash")
                        .font(.system(size: 70))
                        .foregroundStyle(.white.opacity(0.6))
                    Text(message)
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                }
                }
            }
            .padding(.horizontal, 200)
        }
    }

    /// Giờ công chiếu khi mục hiện tại chưa tới giờ (kể cả vài giây cuối lúc player đang nạp sẵn).
    private var premiereStart: Date? {
        switch session.phase {
        case .premiere, .loading: return session.startsAt
        default: return nil
        }
    }

    private func premiereCountdown(startsAt: Date) -> some View {
        VStack(spacing: 26) {
            HomeCardImage(url: URL(httpString: session.media?.poster), size: CGSize(width: 240, height: 360))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .shadow(color: .black.opacity(0.5), radius: 30, y: 12)

            Text("SẮP CÔNG CHIẾU")
                .font(.system(size: 24, weight: .bold))
                .kerning(3)
                .foregroundStyle(.white.opacity(0.6))

            Text(session.media?.name ?? name)
                .font(.system(size: 52, weight: .heavy))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)

            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = Int(startsAt.timeIntervalSince(context.date).rounded(.up))
                if remaining > 0 {
                    Text(Self.countdownText(remaining))
                        .font(.system(size: 110, weight: .heavy).monospacedDigit())
                        .foregroundStyle(.white)
                        .contentTransition(.numericText(countsDown: true))
                        .animation(.easeOut(duration: 0.25), value: remaining)
                } else {
                    ProgressView()
                        .frame(height: 130)
                }
            }

            Text("Bắt đầu lúc \(startsAt.formatted(date: Calendar.current.isDateInToday(startsAt) ? .omitted : .abbreviated, time: .shortened))")
                .font(.system(size: 28))
                .foregroundStyle(.white.opacity(0.75))
        }
    }

    /// "05:09", "1:05:09", quá 1 ngày thì "2 ngày 01:05:09".
    private static func countdownText(_ seconds: Int) -> String {
        let days = seconds / 86_400
        let hours = seconds % 86_400 / 3600
        let minutes = seconds % 3600 / 60
        let secs = seconds % 60
        if days > 0 { return String(format: "%d ngày %02d:%02d:%02d", days, hours, minutes, secs) }
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, secs) }
        return String(format: "%02d:%02d", minutes, secs)
    }

    /// Đang chờ mục kế thì che bằng poster của mục kế.
    private var coverMedia: BLoopRoomMedia? {
        session.phase == .upNext ? (session.next ?? session.media) : session.media
    }

    // MARK: - Thông tin kênh

    private var infoOverlay: some View {
        ZStack {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 260)
                Spacer()
            }

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 22) {
                    liveBadge

                    // Tên phim đang chiếu; lúc chưa biết (đang vào kênh) thì tạm hiện tên kênh.
                    Text(session.media?.name ?? name)
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Spacer()

                    if session.viewers > 0 {
                        Label("\(session.viewers)", systemImage: "eye.fill")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }

                Spacer()
            }
            .padding(.horizontal, 80)
            .padding(.vertical, 60)
        }
        .allowsHitTesting(false)
        .opacity(showInfo && !isPanelOpen ? 1 : 0)
        .animation(.easeInOut(duration: 0.25), value: showInfo)
    }

    /// Nhãn kiểu nút LIVE của YouTube. Không tự nhận focus (focus nằm ở lớp cử chỉ) — bấm nút giữa hoặc
    /// Play/Pause trên remote là nhảy về trực tiếp.
    private var liveBadge: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(premiereStart == nil ? .red : .white.opacity(0.6))
                .frame(width: 14, height: 14)
            Text(premiereStart == nil ? "TRỰC TIẾP" : "SẮP CHIẾU")
        }
        .font(.system(size: 24, weight: .heavy))
        .kerning(1.5)
        .foregroundStyle(.white)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(Capsule().fill(.white.opacity(0.18)))
    }
}
