// 在 client-mac 中运行 swiftc -O IconTool/main.swift -o build/make_icon && build/make_icon --all
// 省略 --all 时只重画 Mac 图标。两端共用满幅母稿，只有 macOS 需要留白、圆角和投影。
import Cocoa

let art = URL(fileURLWithPath: "../design/app-icon/nb-wave.svg")
guard let mark = NSImage(data: try Data(contentsOf: art)) else {
    fputs("无法载入 \(art.path)\n", stderr)
    exit(1)
}

func render(_ px: Int, mac: Bool = true) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(px) / 1024
    let edge = CGFloat(mac ? 824 : 1024) * s
    let inset = (CGFloat(px) - edge) / 2
    let body = CGRect(x: inset, y: inset, width: edge, height: edge)
    ctx.interpolationQuality = .high
    if mac {
        ctx.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 20 * s, color: CGColor(gray: 0, alpha: 0.3))
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        let radius = edge * 0.225
        ctx.addPath(CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.clip()
    }
    mark.draw(in: body)
    if mac { ctx.endTransparencyLayer() }
    else { rep.hasAlpha = false }
    return rep.representation(using: .png, properties: [:])!
}

let set = URL(fileURLWithPath: "build/AppIcon.iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for pt in [16, 32, 128, 256, 512] {
    try render(pt).write(to: set.appendingPathComponent("icon_\(pt)x\(pt).png"))
    try render(pt * 2).write(to: set.appendingPathComponent("icon_\(pt)x\(pt)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "build/AppIcon.icns"]
try p.run()
p.waitUntilExit()
guard p.terminationStatus == 0 else { exit(1) }
try Data(contentsOf: URL(fileURLWithPath: "build/AppIcon.icns"))
    .write(to: URL(fileURLWithPath: "AppIcon.icns"), options: .atomic)

if CommandLine.arguments.contains("--all") {
    let ios = render(1024, mac: false)
    let readme = render(512)
    for path in ["../client-ios/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png", "../design/app-icon/NB-Wave-iOS.png"] {
        try ios.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
    for path in ["../design/readme/app-icon.png", "../design/readme/icon.png"] {
        try readme.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
