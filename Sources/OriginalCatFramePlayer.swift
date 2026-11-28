import AppKit
import CoreGraphics
import QuartzCore

/// 常驻画面里的「原版猫」帧播放器。
///
/// 帧由原版 Canvas 渲染器在浏览器里按原版姿态引擎逐帧绘制并导出，只有猫本体，
/// 不含原版键盘鼠标。键盘鼠标仍由 CoolCat 自己的渲染器绘制。
final class OriginalCatFramePlayer {
    static let shared = OriginalCatFramePlayer()

    private let fps = 15
    private let frameCount = 233          // 15.5s @ 15fps，覆盖完整眨眼周期
    private let sourceSize = CGSize(width: 564, height: 480)
    /// 原版坐标系中猫本体的裁剪框（含尾巴与少量留白）
    private let crop = CGRect(x: 145, y: 112, width: 215, height: 245)

    private var cache: [String: CGImage] = [:]
    private let cacheLimit = 48

    /// 当前选中的是不是原版猫；返回原版品种名（black / siamese / huangzongzi）
    static func breedForCurrentSettings() -> String? {
        guard let id = CatSettings.shared.customPetID else { return nil }
        return breed(for: id)
    }

    static func breed(for petID: String) -> String? {
        switch petID {
        case "original-black": return "black"
        case "original-siamese": return "siamese"
        case "original-huangzongzi": return "huangzongzi"
        default: return nil
        }
    }

    /// 帧在 360x320 逻辑画布中的绘制矩形
    func destinationRect() -> CGRect {
        let canvas = CatPhysics.canvasSize
        let sx = canvas.width / sourceSize.width
        let sy = canvas.height / sourceSize.height
        return CGRect(x: crop.minX * sx, y: crop.minY * sy,
                      width: crop.width * sx, height: crop.height * sy)
    }

    /// 循环播放常驻帧
    func draw(breed: String, in ctx: CGContext, now: CFTimeInterval = CACurrentMediaTime()) {
        let index = Int(now * CGFloat(fps)) % frameCount
        guard let image = image(breed: breed, index: index) else { return }
        let rect = destinationRect()

        ctx.saveGState()
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high
        // CGImage 左下原点；宿主 NSView 是 flipped 坐标系
        ctx.translateBy(x: 0, y: rect.minY + rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: rect)
        ctx.restoreGState()
    }

    /// 设置面板缩略图用的一张静止帧
    func still(breed: String) -> CGImage? { image(breed: breed, index: 30) }

    private func image(breed: String, index: Int) -> CGImage? {
        let key = "\(breed)/\(index)"
        if let hit = cache[key] { return hit }
        guard let root = Bundle.main.resourceURL?
                .appendingPathComponent("PetFrames", isDirectory: true) else { return nil }
        let url = root.appendingPathComponent(breed, isDirectory: true)
                      .appendingPathComponent(String(format: "%04d.png", index))
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        if cache.count >= cacheLimit { cache.removeAll(keepingCapacity: true) }
        cache[key] = image
        return image
    }
}
