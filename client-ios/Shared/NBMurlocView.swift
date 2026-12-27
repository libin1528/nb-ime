import UIKit

/// The file is mapped read-only. Decode one pose ahead, never a whole sequence.
/// See design/azeroth/murloc/plush/bake.sh for the camera, crop and offset table.
private enum MurlocArt: String {
    case light = "Murloc"
    case dark = "Murloc/Dark"
    // bake.sh appends four 18-frame clips after the original 264 frames.
    static let swipeStart = 264
    static let swipeLength = 18
    static let frameCount = swipeStart + 4 * swipeLength

    static func swipeFrames(for gesture: NBGestureKind) -> Range<Int>? {
        let clip: Int
        switch gesture {
        case .swipeLeft: clip = 0
        case .swipeRight: clip = 1
        case .swipeUp: clip = 2
        case .swipeDown: clip = 3
        default: return nil
        }
        let start = swipeStart + clip * swipeLength
        return start..<(start + swipeLength)
    }

    private func mapFrames() -> Data? {
        guard let url = Bundle.nbKeyboardArt.url(forResource: "Poses", withExtension: "bin", subdirectory: rawValue) else { return nil }
        return try? Data(contentsOf: url, options: .alwaysMapped)
    }
    private static let lightData = light.mapFrames()
    private static let darkData = dark.mapFrames()
    static let decoder = DispatchQueue(label: "nb.murloc.decode", qos: .userInitiated)

    func frame(_ index: Int) -> UIImage? {
        guard let data = self == .dark ? Self.darkData : Self.lightData,
              (0..<Self.frameCount).contains(index), data.count >= (Self.frameCount + 1) * 4 else { return nil }
        func offset(_ n: Int) -> Int {
            data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4 * n, as: UInt32.self))) }
        }
        let start = offset(index), end = offset(index + 1)
        guard start < end, end <= data.count,
              let image = UIImage(data: data.subdata(in: start..<end), scale: 2) else { return nil }
        return image.preparingForDisplay() ?? image
    }

    func floorImage() -> UIImage? {
        guard let path = Bundle.nbKeyboardArt.path(forResource: "Grid", ofType: "png", inDirectory: rawValue),
              let image = UIImage(contentsOfFile: path) else { return nil }
        return image.preparingForDisplay() ?? image
    }
}

/// A fixed camera keeps the pose and the grid registered even in a wider keyboard.
final class NBMurlocView: UIView {
    private let floorView = UIImageView()
    private let pet = UIImageView()
    private let edgeFadeMask = CAGradientLayer()
    private var art: MurlocArt { traitCollection.userInterfaceStyle == .dark ? .dark : .light }
    private var mood: NBDragonView.Mood = .resting
    private var pose = 0
    private var requestedPose = 0
    private var inhaling = true
    private var generation = 0
    private var pendingDecode: DispatchWorkItem?
    private var pendingFloor: DispatchWorkItem?
    private var awake = false
    private var cheering = false
    private var idleLoopsRemaining = 1
    private var swipe: Range<Int>?
    private var active: Bool { awake && window != nil }
    private var reduced: Bool { UIAccessibility.isReduceMotionEnabled || ProcessInfo.processInfo.isLowPowerModeEnabled }

    /// 键盘扩展内启用上下边缘渐隐，使画布自然融入 iOS 26 系统键盘上下灰底容器。
    var fadesVerticalEdges: Bool = false {
        didSet {
            guard oldValue != fadesVerticalEdges else { return }
            layer.mask = fadesVerticalEdges ? edgeFadeMask : nil
            setNeedsLayout()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(red: 28/255, green: 29/255, blue: 31/255, alpha: 1) : .white
        }
        edgeFadeMask.startPoint = CGPoint(x: 0.5, y: 0)
        edgeFadeMask.endPoint = CGPoint(x: 0.5, y: 1)
        edgeFadeMask.colors = [
            UIColor.clear.cgColor,
            UIColor.black.withAlphaComponent(0.35).cgColor,
            UIColor.black.withAlphaComponent(0.82).cgColor,
            UIColor.black.cgColor,
            UIColor.black.cgColor,
            UIColor.black.withAlphaComponent(0.82).cgColor,
            UIColor.black.withAlphaComponent(0.35).cgColor,
            UIColor.clear.cgColor,
        ]
        addSubview(floorView)
        addSubview(pet)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: NBMurlocView, _) in
            view.switchAppearance()
        }
        for name in [UIAccessibility.reduceMotionStatusDidChangeNotification, .NSProcessInfoPowerStateDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: name, object: nil)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = bounds.height / 248
        // The 2x frame starts 553 pixels from the left edge of the 2x floor.
        floorView.frame = CGRect(x: bounds.midX - 393 * scale, y: 0, width: 786 * scale, height: bounds.height)
        pet.frame = CGRect(x: bounds.midX - 116.5 * scale, y: 0, width: 240 * scale, height: 184 * scale)
        if fadesVerticalEdges, bounds.height > 0 {
            let topFade = min(28 / bounds.height, 0.14)
            let bottomFade = min(24 / bounds.height, 0.12)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            edgeFadeMask.frame = bounds
            edgeFadeMask.locations = [
                0,
                NSNumber(value: Double(topFade * 0.35)),
                NSNumber(value: Double(topFade * 0.72)),
                NSNumber(value: Double(topFade)),
                NSNumber(value: Double(1 - bottomFade)),
                NSNumber(value: Double(1 - bottomFade * 0.72)),
                NSNumber(value: Double(1 - bottomFade * 0.35)),
                1,
            ]
            CATransaction.commit()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refresh()
    }

    private func switchAppearance() {
        guard active else { return }
        // 同步原子替换新外观的地板与当前帧，避免先清空再异步解码导致的闪白。
        pendingFloor?.cancel()
        pendingFloor = nil
        if !reduced || swipe == nil { generation += 1 }
        let art = self.art
        let floor = art.floorImage()
        let first = art.frame(requestedPose)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        floorView.image = floor
        if let first { pet.image = first }
        CATransaction.commit()
        display(requestedPose)
    }

    private func loadFloor() {
        pendingFloor?.cancel()
        pendingFloor = nil
        let art = self.art
        // 首帧同步解码轻量 Grid.png，避免键盘弹出或换肤时先露出一帧裸底色。
        if floorView.image == nil, let floor = art.floorImage() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            floorView.image = floor
            CATransaction.commit()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let floor = art.floorImage() else { return }
            DispatchQueue.main.async {
                guard let self, self.active, self.art == art else { return }
                self.floorView.image = floor
                self.pendingFloor = nil
            }
        }
        pendingFloor = work
        MurlocArt.decoder.async(execute: work)
    }

    func show(_ value: Bool) {
        guard awake != value else { return }
        awake = value
        refresh()
    }

    @objc private func refresh() {
        invalidate()
        cheering = false
        idleLoopsRemaining = 1
        guard active else {
            pendingFloor?.cancel()
            pendingFloor = nil
            floorView.image = nil
            pet.image = nil
            pose = 0
            return
        }
        if floorView.image == nil && pendingFloor == nil { loadFloor() }
        play()
    }

    private func invalidate() {
        pendingDecode?.cancel()
        pendingDecode = nil
        generation += 1
        swipe = nil
    }

    func react(to gesture: NBGestureKind) {
        guard active, mood == .resting || mood == .searching || mood == .offline,
              let frames = MurlocArt.swipeFrames(for: gesture) else { return }
        invalidate()
        cheering = false
        idleLoopsRemaining = 1
        swipe = frames
        if reduced {
            // A single directional pose, with no bounce or looping.
            let ticket = generation
            display(frames.lowerBound + 6)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
                guard let self, ticket == self.generation, self.active else { return }
                self.invalidate()
                self.play()
            }
        } else {
            display(frames.lowerBound)
        }
    }

    func setMood(_ newMood: NBDragonView.Mood, completed: Bool = false) {
        guard mood != newMood || completed else { return }
        let finishing = mood == .thinking && newMood == .resting
        mood = newMood
        cheering = completed && mood == .resting
        idleLoopsRemaining = 1
        // A fast recognition result may arrive halfway through the blink. Finish the
        // frames already in flight. Text delivery never waits for the animation.
        if finishing && active && !reduced { return }
        invalidate()
        if active { play() }
    }

    // 0–60 looks around, 61–159 listens, 160–173 lowers the hand,
    // 174–207 celebrates, 208–251 winks, 252–263 breathes while waiting.
    private func play() {
        if reduced {
            let still: Int
            switch mood {
            case .listening: still = 86
            case .thinking, .searching: still = 222
            case .offline, .cancelling: still = 168
            case .resting: still = 3
            }
            display(still)
            return
        }
        switch mood {
        case .listening:
            display((61...159).contains(pose) ? pose : (160...171).contains(pose) ? 158 : 61)
        case .thinking:
            inhaling = true
            display((61...159).contains(pose) ? 159 : 170)
        case .cancelling, .offline:
            display((61...159).contains(pose) ? 159 : 168)
        case .searching:
            display(20)
        case .resting:
            if cheering { display(173) }
            else if (61...159).contains(pose) { display(159) }
            else if (160...171).contains(pose) { display(pose) }
            else { display(0) }
        }
    }

    private func nextFrame() -> Int? {
        if let swipe {
            if swipe.contains(pose + 1) { return pose + 1 }
            self.swipe = nil
            switch mood {
            case .offline: return 168
            case .searching: return 20
            default: return 0
            }
        }
        switch mood {
        case .listening:
            return pose >= 158 ? 80 : pose + 1
        case .thinking:
            if pose < 172 { return pose + 1 }
            if pose == 172 { inhaling = true; return 252 }
            if pose == 263 { inhaling = false }
            if pose == 252 && !inhaling { return 172 }
            return pose + (inhaling ? 1 : -1)
        case .offline, .cancelling:
            return pose < 168 ? pose + 1 : nil
        case .searching:
            return nil
        case .resting:
            // Return through the nearest poses before takeoff, even on a slow response.
            if pose >= 252 { return pose > 254 ? pose - 3 : 172 }
            if pose == 172 { return cheering ? 173 : 0 }
            if pose == 60 || pose == 251 {
                cheering = false
                return 0
            }
            if pose == 0 && Bool.random() { return 208 }
            return pose + 1
        }
    }

    private func display(_ frame: Int, at deadline: DispatchTime = .now()) {
        pendingDecode?.cancel()
        requestedPose = frame
        let ticket = generation
        let art = self.art
        // 首次出现且尚无画面时，同步解码当前单帧（约 20 KB JPEG），确保首帧零闪白。
        if pet.image == nil, let immediate = art.frame(frame) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pet.image = immediate
            CATransaction.commit()
            pose = frame
            guard !reduced, let next = nextFrame() else { return }
            if frame == 0 {
                // 待机静置播放 1 轮后进入省电静帧，避免持续在后台 20 FPS 解码 JPEG
                guard idleLoopsRemaining > 0 else { return }
                idleLoopsRemaining -= 1
                DispatchQueue.main.asyncAfter(deadline: .now() + .random(in: 1.8...4.2)) { [weak self] in
                    guard let self, ticket == self.generation, self.active else { return }
                    self.display(next)
                }
                return
            }
            let idle = mood == .resting && !cheering && (frame < 61 || (208...251).contains(frame))
            let fps: Double = idle || (frame >= 252 && mood == .thinking) ? 20 : 30
            let target = max(deadline + (1 / fps), DispatchTime.now() + (0.75 / fps))
            display(next, at: target)
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let image = art.frame(frame) else { return }
            DispatchQueue.main.asyncAfter(deadline: deadline) {
                guard let self, ticket == self.generation, self.active, self.art == art else { return }
                self.pendingDecode = nil
                self.pet.image = image
                self.pose = frame
                guard !self.reduced, let next = self.nextFrame() else { return }
                if frame == 0 {
                    // Don't keep a decoded buffer during the long idle pause, and stop after 1 idle cycle for battery.
                    guard self.idleLoopsRemaining > 0 else { return }
                    self.idleLoopsRemaining -= 1
                    DispatchQueue.main.asyncAfter(deadline: .now() + .random(in: 1.8...4.2)) { [weak self] in
                        guard let self, ticket == self.generation, self.active else { return }
                        self.display(next)
                    }
                    return
                }
                let idle = self.mood == .resting && !self.cheering && (frame < 61 || (208...251).contains(frame))
                let fps: Double = idle || (frame >= 252 && self.mood == .thinking) ? 20 : 30
                // Start decoding now. Account for scheduler jitter without bursting after a stall.
                let target = max(deadline + (1 / fps), DispatchTime.now() + (0.75 / fps))
                self.display(next, at: target)
            }
        }
        pendingDecode = work
        MurlocArt.decoder.async(execute: work)
    }
}
