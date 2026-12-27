import UIKit

extension Bundle {
    // The keyboard owns the artwork. The app previews the same embedded files
    // without loading the extension executable or copying assets to an App Group.
    static let nbKeyboardArt: Bundle = {
        let main = Bundle.main
        guard main.bundleURL.pathExtension != "appex",
              let plugins = main.builtInPlugInsURL,
              let keyboard = Bundle(url: plugins.appendingPathComponent("NBIMEKeyboard.appex")) else { return main }
        return keyboard
    }()
}

/// Decode once at the maximum rendered size, especially in the keyboard extension.
enum NBRoseArt {
    private static func image(_ name: String, _ width: Int, type: String = "png") -> UIImage {
        guard let url = Bundle.nbKeyboardArt.url(forResource: name, withExtension: type, subdirectory: "RoseDragon"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: width,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return UIImage() }
        return UIImage(cgImage: cg, scale: 3, orientation: .up)
    }
    static let nest = image("Cloud", 1080, type: "jpg")
    // Align the paws across all eight poses so the body stays planted.
    static let frames: [UIImage] = {
        let sheet = image("Poses", 1536).cgImage
        let tops = [28, 412, 800, 1194]
        return (0..<8).map { index in
            let rect = CGRect(x: index % 2 * 512, y: tops[index / 2], width: 512, height: 300)
            guard let frame = sheet?.cropping(to: rect) else { return UIImage() }
            return UIImage(cgImage: frame, scale: 2, orientation: .up)
        }
    }()
    static let key = image("CloudKey", 111).resizableImage(
        withCapInsets: UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12), resizingMode: .stretch)
}

/// Shared by the keyboard and the skin picker. Only one future pose may be pending.
final class NBDragonView: UIView {
    enum Mood {
        case resting, searching, offline, listening, cancelling, thinking
    }

    private enum Pose: Int {
        case prone, asleep, peeking, rising, alert, curious, wings, tilted

        // The last four frames are expressions at the same height.
        var height: Int {
            switch self {
            case .prone, .asleep: return 0
            case .peeking: return 1
            case .rising: return 2
            case .alert, .curious, .wings, .tilted: return 3
            }
        }
    }

    private let sprite = UIImageView()
    private let stars = CAEmitterLayer()
    private var mood: Mood = .resting
    private var current: Pose = .prone
    private var nextPose: DispatchWorkItem?
    private var voicePeak: Float = 0
    private var idleBlinksRemaining = 1
    private var motionEnabled: Bool {
        window != nil && !isHidden && UIView.areAnimationsEnabled && !UIAccessibility.isReduceMotionEnabled
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        isUserInteractionEnabled = false
        sprite.contentMode = .scaleAspectFit
        sprite.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        sprite.frame = bounds
        sprite.layer.shadowColor = UIColor(red: 0.52, green: 0.16, blue: 0.28, alpha: 1).cgColor
        sprite.layer.shadowOffset = CGSize(width: 0, height: 3)
        sprite.layer.shadowRadius = 4
        sprite.layer.shadowOpacity = 0.18
        stars.emitterShape = .line
        stars.birthRate = 0
        layer.addSublayer(stars)
        addSubview(sprite)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshMotion),
                                               name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        stars.frame = bounds
        stars.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY + bounds.height * 0.15)
        stars.emitterSize = CGSize(width: min(bounds.width, bounds.height * 1.9), height: 1)
    }

    private func sparkle(_ color: UIColor, star: Bool) -> CAEmitterCell {
        let cell = CAEmitterCell()
        let size = CGSize(width: 14, height: 14)
        cell.contents = UIGraphicsImageRenderer(size: size).image { ctx in
            let g = ctx.cgContext
            g.setFillColor(color.cgColor)
            g.setShadow(offset: .zero, blur: 2, color: color.cgColor)
            if star {
                for i in 0..<8 {
                    let angle = CGFloat(i) * .pi / 4
                    let r: CGFloat = i.isMultiple(of: 2) ? 6 : 1.6
                    let p = CGPoint(x: 7 + r * cos(angle), y: 7 + r * sin(angle))
                    if i == 0 { g.move(to: p) } else { g.addLine(to: p) }
                }
                g.closePath()
                g.fillPath()
            } else {
                g.fillEllipse(in: CGRect(x: 4, y: 4, width: 6, height: 6))
            }
        }.cgImage
        cell.contentsScale = traitCollection.displayScale
        cell.birthRate = star ? 10 : 14
        cell.lifetime = 1.45
        cell.emissionLongitude = -.pi / 2
        cell.emissionRange = .pi * 0.54
        cell.velocity = 67
        cell.velocityRange = 23
        cell.scale = 0.80
        cell.scaleRange = 0.36
        cell.scaleSpeed = -0.16
        cell.alphaSpeed = -0.72
        cell.spinRange = 2.2
        return cell
    }

    func show(_ visible: Bool) {
        guard isHidden == visible else { return }
        isHidden = !visible
        if !visible {
            mood = .resting
            sprite.image = nil
        }
        refreshMotion()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refreshMotion()
    }

    private var target: Pose {
        switch mood {
        case .resting: return .prone
        case .offline: return .asleep
        case .searching: return .peeking
        case .listening: return .alert
        case .cancelling: return .rising
        case .thinking: return .tilted
        }
    }

    @objc private func refreshMotion() {
        stopSequence()
        layer.removeAnimation(forKey: "weight")
        sprite.layer.removeAllAnimations()
        stars.emitterCells = nil
        idleBlinksRemaining = 1
        guard !isHidden else { return }
        current = target
        sprite.image = NBRoseArt.frames[current.rawValue]
        settle()
    }

    func setMood(_ newMood: Mood, completed: Bool = false) {
        guard !isHidden, mood != newMood || completed else { return }
        let previous = mood
        mood = newMood
        idleBlinksRemaining = 1
        sprite.layer.removeAnimation(forKey: "breath")
        guard motionEnabled else { refreshMotion(); return }
        stopSequence()
        if newMood == .searching && previous == .resting && current.height == 0 {
            // A fast initial handshake should not look like a press.
            after(0.36) { $0.play([.peeking]) }
            return
        }

        // Reverse from the current height, even halfway through a lift or a nod.
        var path: [Pose] = []
        if newMood == .resting && previous == .offline {
            path = lift(to: .alert) + [.curious, .alert]
            shift([-2.8, -0.5, 0], duration: 0.53)
        } else if newMood == .resting && completed {
            path = [.curious, .wings, .curious, .alert]
            shift([1, -4.8, -1.4, 0.6, 0], duration: 0.68)
        } else {
            switch newMood {
            case .offline:
                stars.emitterCells = nil
                shift([-0.8, 2.2, 0.6, 0], duration: 0.48)
            case .listening: shift([-2.2, 0.4, 0], duration: 0.40)
            case .cancelling: shift([1.8, 0], duration: 0.24)
            case .thinking: shift([-1.6, 0], duration: 0.36)
            default: shift([0], duration: 0.18)
            }
        }
        if newMood == .listening { startStars() }
        play(path + lift(from: path.last ?? current, to: target))
    }

    private func lift(from start: Pose? = nil, to end: Pose) -> [Pose] {
        let height = (start ?? current).height
        let steps: [Pose] = [.peeking, .rising]
        let between = steps.filter { $0.height > min(height, end.height) && $0.height < max(height, end.height) }
        return (height > end.height ? Array(between.reversed()) : between) + [end]
    }

    // Follow through between exposures. Interruptions start at the visible position.
    private func shift(_ offsets: [CGFloat], duration: TimeInterval) {
        let movement = CAKeyframeAnimation(keyPath: "transform.translation.y")
        movement.values = [layer.presentation()?.transform.m42 ?? 0] + offsets
        movement.duration = duration
        movement.calculationMode = .cubic
        layer.add(movement, forKey: "weight")
    }

    private func stopSequence() {
        nextPose?.cancel()
        nextPose = nil
        voicePeak = 0
        stars.birthRate = 0
    }

    private func after(_ delay: TimeInterval, _ action: @escaping (NBDragonView) -> Void) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.nextPose = nil
            guard self.motionEnabled else { self.refreshMotion(); return }
            action(self)
        }
        nextPose = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func pose(_ next: Pose) {
        guard next != current else { return }
        current = next
        let image = NBRoseArt.frames[next.rawValue]
        // Blend the two existing textures directly, without snapshots of the shadow or particles.
        let blend = CABasicAnimation(keyPath: "contents")
        blend.fromValue = sprite.image?.cgImage
        blend.toValue = image.cgImage
        blend.duration = 0.068
        blend.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        sprite.image = image
        sprite.layer.add(blend, forKey: "pose")
    }

    private func play(_ path: [Pose]) {
        guard let first = path.first else { settle(); return }
        pose(first)
        guard path.count > 1 else { settle(); return }
        let pause: TimeInterval
        switch first {
        case .wings: pause = 0.20
        case .curious, .tilted: pause = 0.16
        case .alert: pause = path.count > 3 ? 0.17 : 0.10
        default: pause = 0.092
        }
        after(pause) { $0.play(Array(path.dropFirst())) }
    }

    private func settle() {
        guard motionEnabled else { return }
        if mood == .offline {
            sprite.layer.removeAnimation(forKey: "breath")
            return
        }
        if sprite.layer.animation(forKey: "breath") == nil {
            let breath = CABasicAnimation(keyPath: "transform.translation.y")
            breath.fromValue = 0
            breath.toValue = -1.6
            breath.duration = 1.85
            breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            breath.autoreverses = true
            // 待机仅呼吸 2 轮后静息，释放屏幕刷新率省电；录音/思考态保持连续呼吸
            breath.repeatCount = (mood == .resting) ? 2 : .infinity
            sprite.layer.add(breath, forKey: "breath")
        }
        switch mood {
        case .resting:
            guard idleBlinksRemaining > 0 else { return }
            idleBlinksRemaining -= 1
            after(.random(in: 2.8...4.5)) { dragon in
                dragon.pose(.asleep)
                dragon.after(0.16) { $0.play([.prone]) }
            }
        case .listening:
            if stars.birthRate == 0 { startStars() }
            after(0.58) { dragon in
                let flutter = dragon.voicePeak > 0.25
                dragon.voicePeak = 0
                if flutter {
                    dragon.shift([0.6, -3.2, -1, 0], duration: 0.51)
                    dragon.play([.curious, .wings, .curious, .alert])
                } else {
                    dragon.after(0.95) { $0.play([.tilted, .alert]) }
                }
            }
        case .thinking:
            after(1.25) { $0.play([.alert, .tilted]) }
        case .searching, .cancelling, .offline:
            break
        }
    }

    private func startStars() {
        if stars.emitterCells == nil {
            stars.emitterCells = [
                sparkle(.white, star: true),
                sparkle(UIColor(red: 1, green: 0.64, blue: 0.28, alpha: 1), star: true),
                sparkle(UIColor(red: 1, green: 0.51, blue: 0.70, alpha: 0.9), star: false)
            ]
        }
        stars.birthRate = 0.78
    }

    func sound(_ level: Float) {
        guard mood == .listening, motionEnabled else { return }
        let volume = min(1, max(0, level))
        voicePeak = max(voicePeak, volume)
        // Fast attack, slower decay so quiet syllables do not switch off the sparkle.
        let goal = 0.78 + volume * 2.3
        stars.birthRate += (goal - stars.birthRate) * (goal > stars.birthRate ? 0.72 : 0.21)
    }
}
