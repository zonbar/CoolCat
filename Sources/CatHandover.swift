import AppKit
import CoreGraphics
import QuartzCore
import AVFoundation

// MARK: - 对峙配音

/// 两只猫弓背对峙时播放的 3 秒猫叫。
/// 音频放在 app bundle 的 Resources 里；取不到时静默跳过（例如命令行离屏渲染）。
final class CatDuelVoice {
    static let shared = CatDuelVoice()

    private var player: AVAudioPlayer?
    private var lastPlayed: CFTimeInterval = -1e9
    private var didTryLoading = false

    /// 动画开始前预加载，避免对峙那一刻才读盘造成卡顿
    func prepare() {
        guard !didTryLoading else { return }
        didTryLoading = true
        guard let url = Bundle.main.url(forResource: "CatDuel", withExtension: "wav") else { return }
        guard let p = try? AVAudioPlayer(contentsOf: url) else { return }
        p.volume = 0.85
        p.prepareToPlay()
        player = p
    }

    func play(now: CFTimeInterval = CACurrentMediaTime()) {
        guard CatHandover.isEnabled, CatSettings.shared.handoverVoice else { return }
        prepare()
        guard let p = player, now - lastPlayed > 1.0 else { return }
        lastPlayed = now
        p.currentTime = 0
        p.play()
    }

    /// 关掉配音时立刻停掉正在播的这一声
    func stop() { player?.stop() }
}

// MARK: - 外观快照

/// 一只猫的完整外观（毛色 + 瞳色 + 自定义猫 ID）。
/// 切换动画期间不改动全局设置，只把两份快照分别喂给渲染器，播完才提交。
struct CatLook: Equatable {
    var coat: CatCoatTheme
    var eye: EyeColorTheme
    var petID: String?

    static var current: CatLook {
        CatLook(coat: CatSettings.shared.coatTheme,
                eye: CatSettings.shared.eyeTheme,
                petID: PetLibrary.shared.active?.id)
    }

    static func look(for option: CoatOption) -> CatLook {
        switch option {
        case .classic(let coat):
            return CatLook(coat: coat, eye: coat.signatureEye, petID: nil)
        case .pet(let id):
            guard let pet = PetLibrary.shared.pet(id: id) else { return .current }
            // 自定义猫的瞳色由 PetSpec 决定，eyeTheme 只是回退值
            return CatLook(coat: pet.style.baseCoat, eye: CatSettings.shared.eyeTheme, petID: id)
        }
    }

    /// 经典黑猫：入场沿用原版侧身帧，落座后切回 CoolCat 自己的待机形象
    var isClassicBlack: Bool {
        guard petID == nil else { return false }
        if case .classicBlack = coat { return true }
        return false
    }

    /// 把这份外观写进全局设置（只在动画结束时调用一次）
    func apply() {
        let settings = CatSettings.shared
        settings.customPetID = petID
        settings.coatTheme = coat
        settings.eyeTheme = eye
    }
}

// MARK: - 时间线

/// 九段式「相遇 → 对峙 → 交接」编排。数值集中在这里，方便整体提速或缩短。
/// 单位：秒。
private enum Beat {
    static let approachEnd: CGFloat = 1.55   // 新猫走到旧猫面前
    static let braceEnd: CGFloat = 2.42      // 双双弓背压低，对峙开始（配音从这里起）
    static let duelEnd: CGFloat = 5.42       // 弓背炸毛对峙
    static let turnEnd: CGFloat = 6.00       // 旧猫转身
    static let exitEnd: CGFloat = 7.92       // 旧猫离场
    static let watchEnd: CGFloat = 8.15      // 新猫目送
    static let walkEnd: CGFloat = 9.25       // 新猫走向座位
    static let sitEnd: CGFloat = 10.20       // 坐下
    static let total: CGFloat = 10.58        // 收尾，交回主画面
}

private func clamp01(_ v: CGFloat) -> CGFloat { min(1, max(0, v)) }
private func smooth(_ v: CGFloat) -> CGFloat { v * v * (3 - 2 * v) }
private func ramp(_ t: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
    smooth(clamp01((t - a) / (b - a)))
}
private func linear(_ t: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
    clamp01((t - a) / (b - a))
}
private func mix(_ a: CGFloat, _ b: CGFloat, _ k: CGFloat) -> CGFloat { a + (b - a) * k }

// MARK: - 帧数据

struct HandoverCat {
    var look: CatLook
    /// 脚底中点在主画布（360x320）里的位置
    var x: CGFloat
    var y: CGFloat
    /// 1 = 朝右，-1 = 朝左
    var facing: CGFloat
    var pose: RoamPose
    var phase: CGFloat
    var alpha: CGFloat
    var scale: CGFloat
    /// 弓背炸毛程度 0...1（对峙时）
    var arch: CGFloat
}

extension CatLook {
    /// 交接动画用的原版风格配色 key。
    /// 所有内置猫都按原版渲染器的画风烘焙了对应配色，过场里一律使用这套形象。
    var handoverBreed: String {
        if let id = petID { return id }
        switch coat {
        case .classicBlack: return "original-black"
        case .siamese: return "classic-siamese"
        case .shorthair: return "classic-shorthair"
        case .orangeWhite: return "classic-orangewhite"
        }
    }
}

struct HandoverFrame {
    /// 交接动画已播放的时间（毫秒），交给原版时间轴生成帧
    var elapsed: CGFloat
    /// 旧猫；离场后为 nil
    var resident: HandoverCat?
    /// 新猫
    var visitor: HandoverCat
    var clipMinX: CGFloat
    var clipMaxX: CGFloat
}

// MARK: - 状态机

final class CatHandover {
    static let shared = CatHandover()

    /// 总开关：关掉后所有切换回到「点了立刻换」的原行为
    static var isEnabled = true

    private var from: CatLook?
    private var to: CatLook?
    private var start: CFTimeInterval?
    private var queued: CoatOption?
    private var duelPlayed = false

    /// 已选中但还没生效的外观，让设置面板的缩略图立刻高亮
    private(set) var targetOption: CoatOption?

    var isPlaying: Bool { start != nil }

    /// 请求换猫。返回 true 表示动画已接管，调用方不要再直接改全局设置。
    @discardableResult
    func request(_ option: CoatOption, now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
        guard Self.isEnabled else { return false }
        let target = CatLook.look(for: option)
        if !isPlaying && target == CatLook.current { return false }

        targetOption = option
        if isPlaying {
            // 播放中又点了一只：排到队尾，播完接着来一段，不打断当前动画
            queued = option
            return true
        }
        from = CatLook.current
        to = target
        start = now
        duelPlayed = false
        CatDuelVoice.shared.prepare()
        return true
    }

    /// 每帧调用一次。返回动画帧；返回 nil 表示已结束（外观此时才真正提交）。
    func tick(now: CFTimeInterval = CACurrentMediaTime()) -> HandoverFrame? {
        guard let begin = start, let old = from, let new = to else { return nil }
        let t = CGFloat(now - begin)
        if t >= Beat.total {
            finish(now: now)
            return nil
        }
        // 对峙开始（2.42s）叫一声；配音 3 秒，正好覆盖到 5.42s 对峙结束
        if !duelPlayed && t >= Beat.braceEnd {
            duelPlayed = true
            CatDuelVoice.shared.play(now: now)
        }
        return frame(at: t, from: old, to: new)
    }

    private func finish(now: CFTimeInterval) {
        let committed = to
        let next = queued
        committed?.apply()
        from = nil
        to = nil
        start = nil
        queued = nil
        targetOption = nil
        duelPlayed = false
        if let option = next { _ = request(option, now: now) }
    }

    /// 把时间轴换算成两只侧身猫的位姿
    private func frame(at t: CGFloat, from old: CatLook, to new: CatLook) -> HandoverFrame {
        let approach = ramp(t, 0, Beat.approachEnd)
        let brace = ramp(t, Beat.approachEnd, Beat.braceEnd)
        let duel = linear(t, Beat.braceEnd, Beat.duelEnd)
        let turn = ramp(t, Beat.duelEnd, Beat.turnEnd)
        let exit = ramp(t, Beat.turnEnd, Beat.exitEnd)
        let walk = ramp(t, Beat.watchEnd, Beat.walkEnd)
        let sit = ramp(t, Beat.walkEnd, Beat.sitEnd)

        let groundY = CatPhysics.seatAnchor.y            // 226
        let stageW = CatPhysics.canvasSize.width          // 360
        let stride = t * 9

        // 新猫：从画面左外走进 → 停在旧猫对面（鼻尖对鼻尖）→ 走到座位
        let visitorX = mix(mix(-72, 176, approach), CatPhysics.seatAnchor.x, walk)
                     + sin(duel * .pi * 6) * 2.6 * (1 - walk)
        let visitorPose: RoamPose = sit > 0.25 ? .sit
            : (walk > 0.02 ? .walk : (brace > 0.15 ? .crouch : .walk))
        let visitor = HandoverCat(
            look: new, x: visitorX, y: groundY,
            facing: 1, pose: visitorPose, phase: stride,
            alpha: min(1, t / 0.35), scale: 0.95,
            arch: brace * (1 - walk)
        )

        // 旧猫：原地迎客 → 转身 → 弓着背向右走出画面
        let residentX = mix(286, 430, exit)
        var resident: HandoverCat? = nil
        if t < Beat.exitEnd {
            resident = HandoverCat(
                look: old, x: residentX, y: groundY,
                facing: turn > 0.5 ? 1 : -1,
                pose: exit > 0.02 ? .walk : (brace > 0.15 ? .crouch : .stand),
                phase: stride + .pi,
                alpha: 1 - ramp(t, Beat.exitEnd - 0.45, Beat.exitEnd),
                scale: 0.95,
                arch: brace
            )
        }

        return HandoverFrame(elapsed: t * 1000,
                             resident: resident, visitor: visitor,
                             clipMinX: 0, clipMaxX: stageW)
    }
}

// MARK: - 绘制

extension CatHandover {
    /// 画一帧：先借主渲染器画「座位空着」的背景（键盘、鼠标），再叠两只侧身猫。
    /// 过场主体用原版逐帧烘焙；经典黑猫在落座阶段按原版时间线淡入自己的待机形象。
    static func draw(frame: HandoverFrame, in ctx: CGContext,
                     physics: CatPhysics, now: CFTimeInterval) {
        let savedAway = physics.catAway
        physics.catAway = true
        CatRenderer.draw(in: ctx, physics: physics, showPermissionPill: false, forceHostCat: true)
        physics.catAway = savedAway

        ctx.saveGState()
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.clip(to: CGRect(x: frame.clipMinX, y: 0,
                            width: frame.clipMaxX - frame.clipMinX,
                            height: CatPhysics.canvasSize.height))
        if let old = frame.resident {
            drawCat(old, role: "resident", elapsed: frame.elapsed, in: ctx,
                    now: now, physics: physics)
        }
        drawCat(frame.visitor, role: "visitor", elapsed: frame.elapsed, in: ctx,
                now: now, physics: physics)
        ctx.restoreGState()
    }

    private static func drawCat(_ cat: HandoverCat, role: String, elapsed: CGFloat,
                                in ctx: CGContext, now: CFTimeInterval,
                                physics: CatPhysics) {
        // 经典黑猫：入场/对峙/走动用原版侧身帧；落座阶段按原版 stand 曲线
        // 淡出侧身、淡入 CoolCat 自己的经典黑猫待机形象，细节与常驻画面完全一致。
        if role == "visitor", cat.look.isClassicBlack {
            drawClassicBlackVisitor(cat, elapsed: elapsed, in: ctx,
                                    now: now, physics: physics)
            return
        }
        HandoverFramePlayer.shared.draw(breed: cat.look.handoverBreed, role: role,
                                        elapsedMs: elapsed, in: ctx)
    }

    /// 原版时间线里 stand 从 9530ms 开始衰减，到 10200ms 归零并由正面待机姿态接管。
    /// 这里沿用同一条曲线，只把「正面待机」换成 CoolCat 经典黑猫自己的渲染结果。
    private static func drawClassicBlackVisitor(_ cat: HandoverCat, elapsed: CGFloat,
                                                in ctx: CGContext, now: CFTimeInterval,
                                                physics: CatPhysics) {
        let stand = 1 - smooth(clamp01((elapsed - 9530) / (10200 - 9530)))
        let frontAlpha = 1 - stand

        if frontAlpha > 0.001 {
            let settings = CatSettings.shared
            let saved = (settings.coatTheme, settings.eyeTheme, settings.customPetID)
            defer { (settings.coatTheme, settings.eyeTheme, settings.customPetID) = saved }
            cat.look.apply()

            let savedAway = physics.catAway
            physics.catAway = false
            ctx.saveGState()
            ctx.setAlpha(frontAlpha)
            CatRenderer.draw(in: ctx, physics: physics, showPermissionPill: false,
                             forceHostCat: true)
            ctx.restoreGState()
            physics.catAway = savedAway
        }

        if stand > 0.001, elapsed < 10200 {
            ctx.saveGState()
            ctx.setAlpha(stand)
            HandoverFramePlayer.shared.draw(breed: cat.look.handoverBreed, role: "visitor",
                                            elapsedMs: elapsed, in: ctx)
            ctx.restoreGState()
        }
    }
}
