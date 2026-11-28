import AppKit
import CoreGraphics

/// 播放从原版前端逐帧烘焙出来的单只猫交接动画。
///
/// 每一帧都由原版 Canvas 渲染器在浏览器里真实绘制后导出，因此猫的形象、
/// 姿态、配色都与原版完全一致，不依赖任何手写近似绘制代码。
/// 每只猫单独烘焙（resident / visitor），这样可以和 CoolCat 程序化绘制的猫
/// 自由混合，同品种互切也不会缺帧。烘焙时屏蔽了原版键盘、鼠标及其阴影。
final class HandoverFramePlayer {
    static let shared = HandoverFramePlayer()

    /// 烘焙参数
    private let fps = 15
    private let frameCount = 160
    private let sourceSize = CGSize(width: 564, height: 480)
    /// 所有帧内容的固定裁剪框（原版坐标系）
    private let crop = CGRect(x: 4, y: 120, width: 468, height: 227)

    private var cache: [String: CGImage] = [:]
    private var cacheLimit = 400

    /// - Parameters:
    ///   - breed: black / siamese / huangzongzi
    ///   - role: resident（旧猫）或 visitor（新猫）
    func draw(breed: String, role: String, elapsedMs: CGFloat, in ctx: CGContext) {
        let index = max(0, min(frameCount - 1, Int(elapsedMs / 1000 * CGFloat(fps))))
        guard let image = image(breed: breed, role: role, index: index) else { return }

        let canvas = CatPhysics.canvasSize
        let sx = canvas.width / sourceSize.width
        let sy = canvas.height / sourceSize.height
        let rect = CGRect(x: crop.minX * sx, y: crop.minY * sy,
                          width: crop.width * sx, height: crop.height * sy)
        ctx.saveGState()
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high
        // CGImage 使用左下原点；宿主 NSView 是 flipped 坐标系，绘制时绕矩形中心翻转回来
        ctx.translateBy(x: 0, y: rect.minY + rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: rect)
        ctx.restoreGState()
    }

    private func image(breed: String, role: String, index: Int) -> CGImage? {
        let key = "\(breed)/\(role)/\(index)"
        if let hit = cache[key] { return hit }
        guard let root = Bundle.main.resourceURL?
                .appendingPathComponent("HandoverCats", isDirectory: true) else { return nil }
        let url = root.appendingPathComponent(breed, isDirectory: true)
                      .appendingPathComponent(role, isDirectory: true)
                      .appendingPathComponent(String(format: "%04d.png", index))
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        if cache.count >= cacheLimit { cache.removeAll(keepingCapacity: true) }
        cache[key] = image
        return image
    }
}
