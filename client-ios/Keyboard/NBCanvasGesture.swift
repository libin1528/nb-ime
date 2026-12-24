import UIKit

/// 语音画布 9 大正交几何手势识别器（返回 NBGestureKind，具体动作由 NBConfig 配置决定）：
/// - 方向手势：← 左滑、→ 右滑、↑ 上滑、↓ 下滑
/// - 折线手势：↵ 镜像 L（↓←）、∟ 正 L（↓→）
/// - 闭合几何：○ 圆圈、△ 正三角、▽ 倒三角
enum NBCanvasGesture {
    static func recognize(points: [CGPoint], duration: TimeInterval) -> NBGestureKind? {
        guard points.count >= 2, duration > 0.01, duration <= 1.35,
              let first = points.first, let last = points.last else {
            return nil
        }

        // 1. 闭合几何图形（绕行角 >= 230°）：精准区分 正三角 △ / 倒三角 ▽ / 圆圈 ○
        if let closed = recognizeClosedShape(points: points) {
            return closed
        }

        guard duration <= 0.72 else { return nil }

        // 2. L 型折线手势：镜像 L（↓←）与 正 L（↓→）
        if let lShape = recognizeLShape(points: points) {
            return lShape
        }

        let dx = last.x - first.x
        let dy = last.y - first.y
        let absX = abs(dx)
        let absY = abs(dy)

        guard duration <= 0.48 else { return nil }

        // 3. 水平快速直滑
        if absX >= 56, absY <= absX * 0.52 {
            return dx < 0 ? .swipeLeft : .swipeRight
        }

        // 4. 垂直快速直滑
        if absY >= 46, absX <= absY * 0.55 {
            return dy < 0 ? .swipeUp : .swipeDown
        }

        return nil
    }

    private static func recognizeLShape(points: [CGPoint]) -> NBGestureKind? {
        guard points.count >= 4, let first = points.first, let last = points.last else { return nil }

        // 检测镜像 L（↓ 再 ←）
        var bestMirrorIdx = -1
        var bestMirrorScore: CGFloat = -.infinity
        for i in 1..<(points.count - 1) {
            let p = points[i]
            let score = (p.y - first.y) + (p.x - last.x)
            if score > bestMirrorScore {
                bestMirrorScore = score
                bestMirrorIdx = i
            }
        }
        if bestMirrorIdx > 0 {
            let corner = points[bestMirrorIdx]
            let downDY = corner.y - first.y
            let downDX = corner.x - first.x
            let leftDX = last.x - corner.x
            let leftDY = last.y - corner.y
            if downDY >= 28, abs(downDX) <= downDY * 0.80,
               leftDX <= -28, abs(leftDY) <= abs(leftDX) * 0.80 {
                return .mirrorL
            }
        }

        // 检测正 L（↓ 再 →）
        var bestForwardIdx = -1
        var bestForwardScore: CGFloat = -.infinity
        for i in 1..<(points.count - 1) {
            let p = points[i]
            let score = (p.y - first.y) + (last.x - p.x)
            if score > bestForwardScore {
                bestForwardScore = score
                bestForwardIdx = i
            }
        }
        if bestForwardIdx > 0 {
            let corner = points[bestForwardIdx]
            let downDY = corner.y - first.y
            let downDX = corner.x - first.x
            let rightDX = last.x - corner.x
            let rightDY = last.y - corner.y
            if downDY >= 28, abs(downDX) <= downDY * 0.80,
               rightDX >= 28, abs(rightDY) <= rightDX * 0.80 {
                return .forwardL
            }
        }

        return nil
    }

    /// 闭合轮廓分类：通过上/下三分之一水平跨度比精准区分 △（上窄下宽）、▽（上宽下窄）与 ○（上下对称）。
    private static func recognizeClosedShape(points: [CGPoint]) -> NBGestureKind? {
        guard points.count >= 10, let first = points.first, let last = points.last else { return nil }

        var minX = CGFloat.infinity, maxX = -CGFloat.infinity
        var minY = CGFloat.infinity, maxY = -CGFloat.infinity
        var pathLen: CGFloat = 0

        for i in 0..<points.count {
            let p = points[i]
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
            if i > 0 {
                pathLen += hypot(p.x - points[i - 1].x, p.y - points[i - 1].y)
            }
        }

        let width = maxX - minX
        let height = maxY - minY
        guard width >= 36, height >= 36, pathLen >= 130 else { return nil }
        let aspect = width / height
        guard aspect >= 0.42 && aspect <= 2.35 else { return nil }

        let closeDist = hypot(last.x - first.x, last.y - first.y)
        guard closeDist <= max(52, max(width, height) * 0.72) else { return nil }

        // 计算绕行角（闭合图形 >= 4.0 弧度 ≈ 230°）
        let cx = (minX + maxX) * 0.5
        let cy = (minY + maxY) * 0.5
        var totalAngle: CGFloat = 0
        var prevAngle = atan2(first.y - cy, first.x - cx)
        for i in 1..<points.count {
            let angle = atan2(points[i].y - cy, points[i].x - cx)
            var delta = angle - prevAngle
            while delta > .pi { delta -= 2 * .pi }
            while delta < -.pi { delta += 2 * .pi }
            totalAngle += delta
            prevAngle = angle
        }
        guard abs(totalAngle) >= 4.0 else { return nil }

        // 统计顶部 28% 区域与底部 28% 区域的水平跨度
        let topLimit = minY + height * 0.28
        let bottomLimit = maxY - height * 0.28
        let topXs = points.filter { $0.y <= topLimit }.map(\.x)
        let bottomXs = points.filter { $0.y >= bottomLimit }.map(\.x)

        if let tMin = topXs.min(), let tMax = topXs.max(),
           let bMin = bottomXs.min(), let bMax = bottomXs.max() {
            let topSpan = max(1, tMax - tMin)
            let bottomSpan = max(1, bMax - bMin)
            // 正三角 △：上尖下宽
            if topSpan < bottomSpan * 0.62 && bottomSpan >= width * 0.68 {
                return .triangleUp
            }
            // 倒三角 ▽：上宽下尖
            if bottomSpan < topSpan * 0.62 && topSpan >= width * 0.68 {
                return .triangleDown
            }
        }

        return .circle
    }
}
