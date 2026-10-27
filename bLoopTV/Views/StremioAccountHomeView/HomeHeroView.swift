//
//  HomeHeroView.swift
//  bLoopTV
//
//  Hero banner kiểu app Apple TV: ảnh nền tràn màn hình, logo + thông tin góc dưới trái, 1 nút chính.
//  Là carousel kéo theo tay: đang focus nút thì rê ngón trên touchpad remote, các trang trượt theo ngón
//  (ảnh nền trượt chậm hơn chữ → hiệu ứng parallax), thả ra thì bật sang trang kế hoặc về chỗ cũ.
//  Không ai đụng thì tự chuyển sau vài giây.
//

import SwiftUI
import SDWebImageSwiftUI

struct HomeHeroView: View {
    static let height: CGFloat = 900
    private static let autoAdvanceSeconds: UInt64 = 9
    /// Ảnh nền chỉ trượt (1 − hệ số) quãng đường của trang → chậm hơn chữ.
    private static let backdropParallax: CGFloat = 0.45
    /// Chữ trượt nhanh hơn trang một chút cho có chiều sâu.
    private static let textParallax: CGFloat = 1.15

    let items: [HomeHeroItem]
    /// false khi hero đã cuộn khỏi màn hình → ngừng tự chuyển trang cho khỏi vẽ vô ích.
    let isActive: Bool
    let onSelect: (HomeHeroItem) -> Void
    /// Nút hero vừa nhận focus — Home dùng để cuộn về đỉnh.
    let onFocus: () -> Void

    @State private var index = 0
    /// Độ lệch ngang đang kéo (pt). 0 = trang hiện tại nằm đúng chỗ.
    @State private var dragOffset: CGFloat = 0
    @State private var isDragging = false
    @State private var isButtonFocused = false
    /// Tăng mỗi lần chuyển trang bằng tay để mũi tên tương ứng nảy lên báo đã nhận lệnh.
    @State private var leftPulse = 0
    @State private var rightPulse = 0

    private let pageWidth = UIScreen.main.bounds.width

    private var current: HomeHeroItem { items[wrapped(index)] }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            backdropLayer
            scrims
            textLayer
                .padding(.leading, 80)
                .padding(.bottom, 120 + 106)
            controls
                .padding(.leading, 80)
                .padding(.bottom, 120)

            if items.count > 1 {
                arrows
            }

            remoteControl
        }
        .frame(height: Self.height)
        .clipped()
        // Cả banner là 1 vùng focus: từ hàng bên dưới vuốt lên ở bất kỳ vị trí ngang nào cũng vào nút hero,
        // không bị nhảy lọt lên top bar.
        .focusSection()
        // Đổi trang hoặc đổi trạng thái active/đang kéo đều đếm lại từ đầu.
        .task(id: AutoAdvanceKey(index: index, isActive: isActive, isDragging: isDragging, count: items.count)) {
            guard isActive, !isDragging, items.count > 1 else { return }
            try? await Task.sleep(nanoseconds: Self.autoAdvanceSeconds * 1_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.8)) { index = wrapped(index + 1) }
        }
    }

    private struct AutoAdvanceKey: Equatable {
        let index: Int
        let isActive: Bool
        let isDragging: Bool
        let count: Int
    }

    private func wrapped(_ i: Int) -> Int {
        guard !items.isEmpty else { return 0 }
        return ((i % items.count) + items.count) % items.count
    }

    // MARK: - Trang hiển thị

    private struct VisiblePage: Identifiable {
        let item: HomeHeroItem
        let slot: Int
        var id: String { item.id }
    }

    /// Chỉ dựng trang hiện tại + 2 trang kề (đủ cho lúc kéo). Id theo phim nên khi chuyển trang, trang kề
    /// trượt mượt vào giữa thay vì bị dựng lại.
    private var visiblePages: [VisiblePage] {
        let slots: [Int]
        switch items.count {
        case 0: return []
        case 1: slots = [0]
        case 2: slots = dragOffset > 0 ? [-1, 0] : [0, 1]
        default: slots = [-1, 0, 1]
        }
        return slots.map { VisiblePage(item: items[wrapped(index + $0)], slot: $0) }
    }

    private func position(of page: VisiblePage) -> CGFloat {
        CGFloat(page.slot) * pageWidth + dragOffset
    }

    /// Lúc kéo, mỗi nhịp chỉ đổi các .offset ở đây — phần ảnh/chữ bên trong là view Equatable riêng nên
    /// SwiftUI không dựng lại chúng theo từng chuyển động ngón tay.
    private var backdropLayer: some View {
        ZStack {
            ForEach(visiblePages) { page in
                let x = position(of: page)
                HeroBackdropImage(url: page.item.backdropURL, size: CGSize(width: pageWidth, height: Self.height))
                    .equatable()
                    .offset(x: -x * Self.backdropParallax)
                    .frame(width: pageWidth, height: Self.height)
                    .clipped()
                    .offset(x: x)
            }
        }
        .frame(width: pageWidth, height: Self.height)
    }

    private var scrims: some View {
        ZStack {
            // Đáy: tan dần vào nền để hàng đầu tiên đè lên không bị gắt.
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.45),
                    .init(color: Color("BackgroundColor").opacity(0.75), location: 0.82),
                    .init(color: Color("BackgroundColor"), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            // Trái: giữ chữ đọc được trên ảnh sáng.
            LinearGradient(
                stops: [
                    .init(color: Color("BackgroundColor").opacity(0.85), location: 0),
                    .init(color: Color("BackgroundColor").opacity(0.35), location: 0.35),
                    .init(color: .clear, location: 0.65)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .allowsHitTesting(false)
    }

    private var textLayer: some View {
        ZStack(alignment: .bottomLeading) {
            ForEach(visiblePages) { page in
                let x = position(of: page)
                HeroPageDetails(item: page.item)
                    .equatable()
                    .offset(x: x * Self.textParallax)
                    .opacity(Double(1 - min(abs(x) / (pageWidth * 0.55), CGFloat(1))))
            }
        }
    }

    // MARK: - Nút + chỉ số trang (đứng yên, không trượt theo trang)

    private var controls: some View {
        HStack(spacing: 34) {
            heroButton

            if items.count > 1 {
                pageIndicator
            }
        }
    }

    /// Hình nút vẽ bằng SwiftUI, phần nhận focus/cử chỉ là HeroRemoteControl (UIKit, xem remoteControl) —
    /// SwiftUI trên tvOS không cho đọc từng chuyển động ngón tay trên touchpad.
    private var heroButton: some View {
        Label("Xem ngay", systemImage: "play.fill")
            .font(.system(size: 29, weight: .semibold))
            .foregroundStyle(isButtonFocused ? Color.black : Color.white)
            .padding(.horizontal, 46)
            .padding(.vertical, 20)
            .background(Capsule().fill(isButtonFocused ? Color.white : Color.white.opacity(0.2)))
            .scaleEffect(isButtonFocused ? 1.07 : 1)
            .shadow(color: .black.opacity(isButtonFocused ? 0.35 : 0), radius: 18, y: 10)
            .animation(.easeOut(duration: 0.18), value: isButtonFocused)
    }

    /// Phần nhận focus của nút hero, trải NGANG HẾT banner ngay hàng nút: từ bất kỳ thẻ nào ở hàng bên dưới
    /// vuốt lên cũng gặp nó trước (nằm thẳng phía trên), thay vì focus engine bỏ qua mà nhảy lên top bar khi
    /// thẻ không nằm dưới nút. Hình nút vẫn chỉ là viên thuốc "Xem ngay".
    private var remoteControl: some View {
        HeroRemoteControl(
            onFocusChange: { focused in
                isButtonFocused = focused
                if focused { onFocus() }
            },
            onSelect: { onSelect(current) },
            onStep: { delta in step(delta) },
            onDrag: { translation in drag(translation) },
            onDragEnd: { translation, velocity in endDrag(translation: translation, velocity: velocity) }
        )
        .frame(maxWidth: .infinity)
        .frame(height: 100)
        .padding(.bottom, 110)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Xem ngay \(current.title)")
        .accessibilityAddTraits(.isButton)
    }

    private var pageIndicator: some View {
        HStack(spacing: 10) {
            ForEach(items.indices, id: \.self) { i in
                Capsule()
                    .fill(.white.opacity(i == wrapped(index) ? 0.95 : 0.3))
                    .frame(width: i == wrapped(index) ? 34 : 10, height: 10)
            }
        }
        .animation(.easeOut(duration: 0.25), value: index)
    }

    /// Mũi tên 2 mép báo hero trượt ngang được: sáng lên khi nút đang focus. Chỉ là chỉ dẫn, không nhận
    /// focus — trái/phải luôn đổi trang ngay.
    private var arrows: some View {
        HStack {
            arrow("chevron.left", pulse: leftPulse)
            Spacer()
            arrow("chevron.right", pulse: rightPulse)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(isButtonFocused ? 1 : 0.3)
        .animation(.easeOut(duration: 0.2), value: isButtonFocused)
        .allowsHitTesting(false)
    }

    private func arrow(_ systemName: String, pulse: Int) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 26, weight: .bold))
            .foregroundStyle(.white)
            .symbolEffect(.bounce, value: pulse)
            .frame(width: 56, height: 56)
            .background(Circle().fill(.black.opacity(0.4)))
    }

    // MARK: - Điều khiển trang

    private func step(_ delta: Int) {
        guard items.count > 1 else { return }
        if delta < 0 { leftPulse += 1 } else { rightPulse += 1 }
        withAnimation(.spring(response: 0.5, dampingFraction: 0.88)) {
            index = wrapped(index + delta)
            dragOffset = 0
        }
    }

    private func drag(_ translation: CGFloat) {
        if !isDragging { isDragging = true }
        // 1 trang thì chỉ nhún nhẹ cho biết đã nhận ngón tay.
        let resistance: CGFloat = items.count > 1 ? 1 : 0.2
        let target = max(-pageWidth, min(pageWidth, translation * resistance))
        // Touchpad remote báo vị trí thưa và không đều → nhảy thẳng tới từng mẫu sẽ thấy giật. Lò xo ngắn
        // nội suy mượt giữa các mẫu mà vẫn bám sát ngón tay.
        withAnimation(.interactiveSpring(response: 0.18, dampingFraction: 0.9)) {
            dragOffset = target
        }
    }

    private func endDrag(translation: CGFloat, velocity: CGFloat) {
        isDragging = false
        let passedDistance = abs(dragOffset) > pageWidth * 0.18
        let flicked = abs(velocity) > 900
        if items.count > 1, passedDistance || flicked {
            // Kéo sang trái (offset âm) = xem trang kế.
            let goingForward = (flicked && !passedDistance) ? velocity < 0 : dragOffset < 0
            step(goingForward ? 1 : -1)
        } else {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { dragOffset = 0 }
        }
    }
}

// MARK: - Phần tĩnh của 1 trang (Equatable: không dựng lại khi chỉ đổi vị trí kéo)

private struct HeroBackdropImage: View, Equatable {
    let url: URL
    let size: CGSize

    var body: some View {
        WebImage(url: url, context: [.imageThumbnailPixelSize: StremioHomeViewModel.heroBackdropPixelSize]) { image in
            image
                .resizable()
                .scaledToFill()
        } placeholder: {
            Color.clear
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .clipped()
    }
}

private struct HeroPageDetails: View, Equatable {
    let item: HomeHeroItem

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            titleView

            HStack(spacing: 14) {
                if let rating = item.rating {
                    Label(String(format: "%.1f", rating), systemImage: "star.fill")
                        .foregroundStyle(.yellow)
                }
                Text(item.infoLine)
                if let genres = item.genres {
                    Text("·")
                    Text(genres)
                }
            }
            .font(.system(size: 25, weight: .semibold))
            .foregroundStyle(.white.opacity(0.85))
            .lineLimit(1)

            if let summary = item.summary, !summary.isEmpty {
                Text(summary)
                    .font(.system(size: 27))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(3)
                    .frame(maxWidth: 820, alignment: .leading)
            }
        }
        .frame(maxWidth: 1000, alignment: .bottomLeading)
        // Gộp cả khối thành 1 lớp: lúc trượt chỉ di chuyển/mờ 1 lớp thay vì từng chữ.
        .compositingGroup()
    }

    // Không dùng .shadow: bóng đổ trên lớp đang trượt phải vẽ lại mỗi khung hình (đã có scrim trái lo
    // độ tương phản).
    @ViewBuilder
    private var titleView: some View {
        if let logoURL = item.logoURL {
            WebImage(url: logoURL, context: [.imageThumbnailPixelSize: CGSize(width: 1200, height: 440)]) { image in
                image
                    .resizable()
                    .scaledToFit()
            } placeholder: {
                Color.clear
            }
            .frame(maxWidth: 600, maxHeight: 220, alignment: .bottomLeading)
        } else {
            Text(item.title)
                .font(.system(size: 76, weight: .heavy))
                .foregroundStyle(.white)
                .lineLimit(2)
                .frame(maxWidth: 900, alignment: .leading)
        }
    }
}

// MARK: - Nhận focus + cử chỉ touchpad cho nút hero

/// View UIKit trong suốt phủ lên nút hero: nhận focus, bấm chọn, bấm cạnh trái/phải, và rê ngang trên
/// touchpad (UIPanGestureRecognizer với touch gián tiếp) để kéo carousel theo ngón tay.
private struct HeroRemoteControl: UIViewRepresentable {
    var onFocusChange: (Bool) -> Void
    var onSelect: () -> Void
    var onStep: (Int) -> Void
    var onDrag: (CGFloat) -> Void
    var onDragEnd: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

    func makeUIView(context: Context) -> HeroRemoteControlView {
        let view = HeroRemoteControlView()
        update(view)
        return view
    }

    func updateUIView(_ uiView: HeroRemoteControlView, context: Context) {
        update(uiView)
    }

    private func update(_ view: HeroRemoteControlView) {
        view.onFocusChange = onFocusChange
        view.onSelect = onSelect
        view.onStep = onStep
        view.onDrag = onDrag
        view.onDragEnd = onDragEnd
    }
}

private final class HeroRemoteControlView: UIView, UIGestureRecognizerDelegate {
    var onFocusChange: ((Bool) -> Void)?
    var onSelect: (() -> Void)?
    var onStep: ((Int) -> Void)?
    var onDrag: ((CGFloat) -> Void)?
    var onDragEnd: ((CGFloat, CGFloat) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        pan.delegate = self
        addGestureRecognizer(pan)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeFocused: Bool { true }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        onFocusChange?(isFocused)
    }

    /// Chỉ bắt đầu khi rê NGANG — rê dọc để nguyên cho focus engine đưa focus lên top bar/xuống các hàng.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        // Đảo chiều: vuốt sang PHẢI = sang trang kế (cùng chiều với bấm cạnh phải), trang trượt ngược ngón tay.
        let translation = -pan.translation(in: self).x
        switch pan.state {
        case .changed:
            onDrag?(translation)
        case .ended:
            onDragEnd?(translation, -pan.velocity(in: self).x)
        case .cancelled, .failed:
            onDragEnd?(0, 0)
        default:
            break
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        switch presses.first?.type {
        case .select:
            onSelect?()
        case .leftArrow:
            onStep?(-1)
        case .rightArrow:
            onStep?(1)
        default:
            super.pressesEnded(presses, with: event)
        }
    }
}
