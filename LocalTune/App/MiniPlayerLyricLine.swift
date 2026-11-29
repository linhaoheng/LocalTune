import UIKit

/// 迷你条副标题 —— **当前那一句歌词，带逐字扫光**。
///
/// ## 为什么单开一个类
///
/// `MiniPlayerBar` 已经只管"摆视图 + 读值"，逐字那套（TextKit 排版 → 每字各画一笔 →
/// 合成一张 mask）塞进去，条子就成了第二个歌词页。放这一处，条子只留一行转发。
///
/// ## 两层字 ＋ 一张 mask（跟播放页 `LyricsLineCell` 同一套）
///
/// - 底字 `baseLabel`：**未唱**那一档色，整行永远可见；
/// - 顶字 `litLabel`：**已唱**那一档色，挂 `maskHost` 当遮罩；
/// - mask 由 `KaraokeMaskRenderer` 按播放时间逐字合成 —— 一行折了几块、哪个字扫到哪，
///   全在那边算。**"扫到几成"只在 `KaraokeSweepPolicy` 一处**（本类不自己算进度）。
///
/// 🔴 **没有逐字就不挂 mask**：顶字整行显示 ＝「这一行已唱完」。
/// 跟歌词页同口径（`LyricsLineCell.applyKaraokeLayer`），不是两套颜色逻辑。
///
/// ## 换句过渡 —— **两行常驻，逐帧按数据重画**
///
/// 照 Salt 的每帧采样（`sub_1003AD540`）：`progress = (now − 起点) / 0.75` 钳 0…1，
/// 过一条缓动，算这一帧两行各在哪。换句时旧那句的 **Content 数据**交给 `outgoingRow`，
/// 新句的交给 `currentRow`，两行都从各自的数据画；位置每帧重算。
///
/// 🔴 **旧句的真相是一份 Content 数据，不是一张截图。** 两行视图（`LyricRow`）只是数据的
/// 渲染结果，`show()` 一换内容就 `stopSwap()` 清掉旧句的数据、隐藏它的视图 —— 旧句没有
/// "活着跑完"的动画对象，切歌时当场消失。曾经用 `UIView.animate` + `snapshotView`：
/// 那条动画挂在快照自己的 layer 上、`show()` 停不到它，切歌时旧快照照旧滚完 0.75 秒，
/// 就是"上一首歌词还在往上滚"的残影；根因是**把状态寄存在一张脱离数据的位图里**。
///
/// ## 单行、尾部截断
///
/// 条子只有 56 高，副标题只占一行。TextKit 那边必须按**同样的行数与截断方式**排，
/// 否则超长句子的矩形会落到第二行、跟 `UILabel` 里的截断位置错开 —— 所以
/// `rects(...)` 要显式传 `lineLimit` / `lineBreakMode`，不能吃它的默认（折行）。
final class MiniPlayerLyricLine: UIView {

    /// 这一行的身份 —— **"换句 / 换歌"的唯一判据**，住在行里，不再靠外部布尔。
    ///
    /// 🔴 判据以前是外部传进来的 `animated`：切歌那次传 `false` 才不滚。
    /// 可一旦某次 `show` 被挡下没画、下一次相同内容又被去重挡掉，那个布尔就再也没机会传对。
    /// 身份跟着内容一起进来，判据就不再依赖"哪一次调用真的画了"。
    struct Identity: Equatable {

        /// 这一行属于哪一首；`nil` ＝ 不是某一首的正在播行（空 / 预览）。
        let trackID: Track.ID?

        /// 在这一首里的行号；`nil` ＝ 没有行。
        let lineIndex: Int?
    }

    /// 副标题这一刻摆什么 —— **四种内容各自知道自己是什么**。
    enum Content: Equatable {

        /// 当前曲的某一行（带身份）。有逐字则扫，没逐字则整行已唱色。
        case lyric(Identity, LyricsLine)

        /// 当前曲的某一行，但文本为空。
        ///
        /// ⚠️ 现有解析器会把空文本行丢掉，正常曲库到不了这一档；这是类型层面的防御。
        /// 真出现时 `sungIndex` 会走到它，所以**必须带身份**：否则会被折叠成
        /// 无身份的 `.none`，空行前后的两句都判不出"同一首换句"。
        case empty(Identity)

        /// **不分行的静态文字** —— 没有身份、不扫光、不滚；颜色只按一件事分：
        /// **这段字会不会被逐字扫光**。
        ///
        /// - `.sungText`：**唱色**（`AppColor.title`）。不该扫的字都归这一档 ——
        ///   艺人（没有"唱没唱"这回事）、以及**行级歌词**（没有逐字时间，整句出现即"已唱"，
        ///   不存在"部分唱"的状态，画成待唱灰就是错的）。
        /// - `.unsungText`：**未唱色**（`AppColor.subtitle`）。只有"会被扫光、但这一侧还没开始唱"
        ///   的字才归它 —— 现在唯一来源是滑动预览那侧**别首的逐字歌词首句**。
        ///
        /// ⚠️ 两档都**不挂 mask**：静态字不该有半亮半暗，颜色直接染在 `baseLabel` 上。
        /// ⚠️ 用哪一档由**这段字的属性**决定，不由"它在正主还是预览"决定。
        case sungText(String)
        case unsungText(String)

        /// 没有当前行（未在播放 / 没词 / 快照不属于这首歌）。
        /// **不带身份**，所以任何状态切到它都不滚。
        case none
    }

    // MARK: - 两行

    /// 当前那句（正主）、换句时正在滚出的旧那句。**常驻各一份**，不再截图、不再新建。
    /// 两行结构相同：都是"两层字 + 一张 mask"，都从一份 `Content` 数据画出来。
    private let currentRow = LyricRow()
    private let outgoingRow = LyricRow()

    // MARK: - 状态

    /// 现在摆着什么。`Equatable` 让调用方不必自己记"上一次是哪一行"。
    private(set) var content: Content = .none

    /// 换句那一趟的起点（`CACurrentMediaTime()`）—— `nil` ＝ 没在滚。
    ///
    /// 🔴 位置**不存**：每帧从 `startedAt` 和当前时间算；旧句的内容在 `outgoingRow` 里，
    /// 新句的在外面传进来。内容一换就 `stopSwap()`，下一帧自然没有旧句 —— 不存在
    /// "旧动画还在跑"。
    private var swapStartedAt: CFTimeInterval?

    /// 换句驱动表 —— 全类就这一条，跟播放页逐字那条同款（弱 target 壳防保留环）。
    private var swapLink: CADisplayLink?
    private var swapProxy: SwapDisplayLinkProxy?

    // MARK: - 建立

    override init(frame: CGRect) {
        super.init(frame: frame)
        buildSubviews()
    }

    required init?(coder: NSCoder) {
        assertionFailure("界面全部用代码搭，不会从 xib / storyboard 解档")
        return nil
    }

    deinit {
        // display link 强引用 target（经弱壳）；view 没了必须停表，别留一条空转的 link。
        swapLink?.invalidate()
    }

    private func buildSubviews() {
        isUserInteractionEnabled = false
        clipsToBounds = true

        // 顺序：旧句在下、新句在上。滚出时新句从下方盖上来，交接处是两行叠一起的那道边。
        addSubview(outgoingRow)
        addSubview(currentRow)
        outgoingRow.isHidden = true
    }

    // MARK: - 对外

    /// 换内容。**同一个值不重设** —— 重设会让逐字那一层闪一下。
    ///
    /// 🔴 **滚不滚由两份内容的身份推，不看外面传的布尔**：
    /// 有字行和空行都带身份；只有 `trackID` 相同、`lineIndex` 不同才整行上滚
    /// （见 `beginSwap()`）。换首、预览、真正清空都直接换字 ——
    /// 切歌时旧歌那句不能滚出来。
    /// 身份跟着内容一起写进来，判据就只有一处，不存在"这次该滚却没滚"。
    ///
    /// - Returns: 内容是否真的换了。**调用方靠它决定要不要 `render(at:)`**：
    ///   播放 / 暂停等只改按钮的 `Content` 变化里行没换，不该按旧时间重画扫光。
    @discardableResult
    func show(_ content: Content) -> Bool {
        let previous = self.content
        guard content != previous else { return false }

        // 🔴 不管换首还是换句，先收掉上一趟 —— 旧句生死的唯一出口。
        // 切歌时旧句的数据在这儿清空、视图隐藏，不会"自己跑完"那 0.75 秒。
        stopSwap()

        // 旧句最后一次画到的播放时间 —— 装数据时遮罩会被清空，装完立刻按这个时间补一帧，
        // 否则旧句会"先全暗一帧、下一帧才全亮"地闪一下。
        let outgoingTime = currentRow.lastRenderedTime

        self.content = content
        let lineAdvance = Self.isLineAdvance(from: previous, to: content) && window != nil
        if lineAdvance {
            // 同曲换句：旧句的 Content 交给 outgoingRow（数据），新句给 currentRow。
            outgoingRow.load(previous)
            if let outgoingTime {
                outgoingRow.render(at: outgoingTime)
            }
            outgoingRow.isHidden = false
        } else {
            // 换首 / 预览 / 清空：没有旧句，直接换字、不滚。
            outgoingRow.isHidden = true
        }
        currentRow.load(content)

        setNeedsLayout()
        layoutIfNeeded()
        if lineAdvance {
            beginSwap()
        }
        return true
    }

    /// 同一首里从第 N 句到第 N+1 句 —— **唯一会滚的换法**。
    ///
    /// 🔴 有字行和空行都算"一行"，只看身份，不看 `text` 是否为空。
    /// 空行带 trackID + lineIndex，不会被折叠成无身份的 `.none`；
    /// 真出现空行时，前后两句都能判成同一首换句。
    ///
    /// 换首（`trackID` 不同）、首次落位、真正清空、预览都不是换句，一律不滚。
    private static func isLineAdvance(from old: Content, to new: Content) -> Bool {
        guard let oldID = identity(of: old), let newID = identity(of: new),
              let oldTrack = oldID.trackID, oldTrack == newID.trackID,
              let oldIndex = oldID.lineIndex, let newIndex = newID.lineIndex,
              oldIndex != newIndex else { return false }
        return true
    }

    /// 只有"当前曲的某一行"才有身份；静态字（艺人 / 别首首句）和真正清空没有。
    private static func identity(of content: Content) -> Identity? {
        switch content {
        case .lyric(let identity, _), .empty(let identity):
            return identity
        case .sungText(_), .unsungText(_), .none:
            return nil
        }
    }

    /// 这一帧该不该往前跑 —— **判据只有 `KaraokeSweepPolicy.runState` 一处**（同播放页）。
    ///
    /// 🔴 以前条子只看一个 `isPlaying` 布尔：装载中 / 不在屏上 / 行级歌词这些档都混在一起。
    /// 现在四个判据交给那一个纯函数，这里只执行它的结果：`.running` 才推进，
    /// `.frozen` 保留最后一帧（什么都不做），`.idle` 本来就不画。
    func advance(to time: TimeInterval, isActuallyPlaying: Bool) {
        let state = KaraokeSweepPolicy.runStateForCurrentLine(
            hasKaraoke: !currentRow.segments.isEmpty,
            isActuallyPlaying: isActuallyPlaying,
            isOnScreen: isOnScreen
        )
        if state == .running {
            render(at: time)
        }
    }

    /// 条子的"在屏上"—— 胶囊被整块收掉时自己也还在窗口里，得往上问一层。
    private var isOnScreen: Bool {
        guard window != nil else { return false }
        var node: UIView? = self
        while let current = node {
            guard !current.isHidden else { return false }
            node = current.superview
        }
        return true
    }

    /// 把**当前句**按给定时间画一帧 —— **换行 / 首次落位时用**，暂停时也要画（不然新行是空的）。
    /// 去重在 `LyricRow.render` 里（换句那一拍会连着来两次）。
    func render(at time: TimeInterval) {
        currentRow.render(at: time)
    }

    // MARK: - 换行过渡

    /// 换句那一下：**旧句向上滚出、新句从底下顶上来**，整块位移一个行高。
    ///
    /// 🔴 **照 Salt 的每帧重算，不是发一段自己跑完的动画。** `sub_1003AD540` 里只有一个量在动：
    /// `progress = (now − 起点) / 0.75` 钳 0…1、过一条曲线，算出这一帧的 offset，行表整体按它平移。
    /// 数据一换，下一帧就是新内容。我们的两行各自持有一份 Content 数据，位置由 progress 算出；
    /// 旧句那行也按当前播放时间逐帧重画（同 Salt 行表每行按时间采样），不是一张定格的图。
    private func beginSwap() {
        swapStartedAt = CACurrentMediaTime()
        paintSwap(progress: 0)
        startSwapLink()
    }

    /// 这一帧两行各在哪 —— 位移是**算出来的**，不累积、不靠动画器。
    private func paintSwap(progress: TimeInterval) {
        let height = bounds.height
        let eased = MiniPlayerSwapCurve.eased(progress)
        currentRow.transform = CGAffineTransform(translationX: 0, y: height * (1 - eased))
        outgoingRow.transform = CGAffineTransform(translationX: 0, y: -height * eased)
    }

    /// 一帧 —— 弱壳转进来（`fileprivate`，同播放页那条）。
    fileprivate func swapTick() {
        guard let startedAt = swapStartedAt else { stopSwap(); return }
        let duration = AppMetrics.miniPlayerLyricSwapDuration
        let elapsed = CACurrentMediaTime() - startedAt
        let progress = duration > 0 ? elapsed / duration : 1
        guard progress < 1 else {
            paintSwap(progress: 1)
            stopSwap()  // 走完也走同一处收尾：清旧句数据、新字归位、停表
            return
        }
        paintSwap(progress: progress)
        // 旧句按当前播放时间逐帧重画（跟 Salt 行表逐行采样一致），不是定格位图。
        if let time = currentRow.lastRenderedTime {
            outgoingRow.render(at: time)
        }
    }

    /// **旧句生死的唯一出口** —— 走完、切歌、连着换句、`deinit` 全走这里。
    ///
    /// 🔴 清的是 `outgoingRow` 的**数据**（`load(.none)`），视图隐藏是它的结果；
    /// 表的停止、新字的归位都绑在这一处 —— 不存在"还有一段动画在别处跑"。
    private func stopSwap() {
        swapLink?.invalidate()
        swapLink = nil
        swapProxy = nil
        swapStartedAt = nil
        outgoingRow.load(.none)
        outgoingRow.isHidden = true
        outgoingRow.transform = .identity
        currentRow.transform = .identity
    }

    /// 起表 —— 跟播放页逐字那条同款：垫弱壳，避免 `CADisplayLink` 强引用 self 成环。
    private func startSwapLink() {
        guard swapLink == nil else { return }
        let proxy = SwapDisplayLinkProxy()
        proxy.target = self
        let link = CADisplayLink(target: proxy, selector: #selector(SwapDisplayLinkProxy.tick))
        // 挂 `.common`：默认档在滚动跟踪期间不触发，玻璃条上的手势会让它卡住。
        link.add(to: .main, forMode: .common)
        swapProxy = proxy
        swapLink = link
    }

    // MARK: - 布局

    override func layoutSubviews() {
        super.layoutSubviews()
        // 🔴 只能用 center + bounds，不能用 frame：paintSwap 给这两行挂了非 identity 的
        // transform，而 UIKit 在 transform 非 identity 时设置 frame 会反算 center，
        // 把位移抵消掉 —— 两行叠回原位，就是"上一句不滚、下一句直接重叠"。
        // center / bounds 是 transform 叠加**之前**的量，不会被反算。
        for row in [currentRow, outgoingRow] {
            row.bounds = CGRect(origin: .zero, size: bounds.size)
            row.center = CGPoint(x: bounds.midX, y: bounds.midY)
        }
    }

    // MARK: - 一行（两层字 + 一张 mask）

    /// 一行歌词 —— 正主和换句时滚出的旧句各一份，结构完全相同。
    ///
    /// 🔴 **真相是 `load(_:)` 进来的 Content 数据**；label 和 mask 只是它的渲染结果。
    /// 清一行的做法是 `load(.none)`（清数据），不是藏一张图 —— 这样视图不可能是判据。
    private final class LyricRow: UIView {

        private let baseLabel = UILabel()
        private let litLabel = UILabel()
        private let maskHost = CALayer()
        private let renderer = KaraokeMaskRenderer()

        /// 这一行当前装的是什么数据。
        private(set) var content: Content = .none

        /// 逐字段；空数组 ＝ 行级歌词 / 纯文字（没有逐字）。
        private(set) var segments: [KaraokeSweepPolicy.Segment] = []

        /// 上一帧画到哪个时间 —— `nil` ＝ 还没画过（宽度变了要按同一个时间重画）。
        /// ⚠️ 用可选不用 `0`：真的第 0 秒也是合法时间，拿 0 当"没画过"会把第一帧吃掉。
        private(set) var lastRenderedTime: TimeInterval?

        override init(frame: CGRect) {
            super.init(frame: frame)
            buildSubviews()
        }

        required init?(coder: NSCoder) {
            assertionFailure("界面全部用代码搭，不会从 xib / storyboard 解档")
            return nil
        }

        private func buildSubviews() {
            isUserInteractionEnabled = false
            for label in [baseLabel, litLabel] {
                label.font = AppFont.miniPlayerLyric
                label.numberOfLines = 1
                label.lineBreakMode = .byTruncatingTail
                label.textAlignment = .left
                label.isUserInteractionEnabled = false
                addSubview(label)
            }
            baseLabel.textColor = AppColor.subtitle
            litLabel.textColor = AppColor.title
            litLabel.layer.mask = nil
        }

        /// 装一份数据 —— **一行的唯一入口**。换数据就把遮罩清空，等下一次 `render(at:)` 给真时间。
        func load(_ content: Content) {
            self.content = content
            renderer.invalidate()
            lastRenderedTime = nil
            // 底色每档都要写：`baseLabel` 的颜色是按内容染的（静态字可能用唱色），
            // 从静态字切回歌词时不写回，未唱层会留着主色 —— 整行看着像已经唱完。
            baseLabel.textColor = AppColor.subtitle
            switch content {
            case .lyric(_, let line):
                segments = KaraokeSweepPolicy.segments(of: line)
                if segments.isEmpty {
                    // 🔴 **行级歌词**（没有逐字时间）：没有"部分唱"，整句出现即"已唱"。
                    // 直接用唱色画一层 —— 不再留一层底色躲在下面，也不靠"mask 为空时
                    // 顶字整行露出来"这种隐式后果去决定观感。
                    baseLabel.text = line.text
                    baseLabel.textColor = AppColor.title
                    litLabel.text = nil
                } else {
                    // **逐字**：底色待唱、顶字已唱，靠 mask 一点点揭开。
                    baseLabel.text = line.text
                    litLabel.text = line.text
                }
            case .empty(_):
                segments = []
                baseLabel.text = nil
                litLabel.text = nil
            case .sungText(let text):
                segments = []
                baseLabel.text = text
                baseLabel.textColor = AppColor.title
                litLabel.text = nil
            case .unsungText(let text):
                segments = []
                baseLabel.text = text
                baseLabel.textColor = AppColor.subtitle
                litLabel.text = nil
            case .none:
                segments = []
                baseLabel.text = nil
                litLabel.text = nil
            }
            applyKaraokeLayer()
        }

        /// 按给定时间画一帧。同一个时间重复调用直接返回（换行那一拍会连着来两次）。
        func render(at time: TimeInterval) {
            guard !segments.isEmpty, time != lastRenderedTime else { return }
            lastRenderedTime = time
            drawMask(at: time)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            baseLabel.frame = bounds
            litLabel.frame = bounds
            guard litLabel.layer.mask != nil else { return }
            // 宽度变了 ⇒ 换行位置全变，矩形要重排。按上一帧那个时间重画。
            renderer.invalidate()
            guard let time = lastRenderedTime else { return }
            drawMask(at: time)
        }

        /// 有逐字 ⇒ 挂 mask（按扫光揭开）；没有 ⇒ 摘掉，顶字整行显示。
        private func applyKaraokeLayer() {
            guard !segments.isEmpty else {
                litLabel.layer.mask = nil
                maskHost.contents = nil
                return
            }
            if litLabel.layer.mask !== maskHost { litLabel.layer.mask = maskHost }
            maskHost.contentsGravity = .resize
            if let time = lastRenderedTime {
                drawMask(at: time)
            } else {
                // 新行还没画过：**必须把遮罩清空**（＝一个字都没唱）。
                // 留着上一行的图，新行的已唱部分会按旧字的形状露出来 —— 换行那一帧看得见。
                maskHost.contents = nil
            }
        }

        private func drawMask(at time: TimeInterval) {
            guard case .lyric(_, let line) = content else { return }
            let width = litLabel.bounds.width
            guard width > 0, !segments.isEmpty else { return }

            let style = NSMutableParagraphStyle()
            style.alignment = .left
            style.lineBreakMode = .byTruncatingTail

            let rects = renderer.rects(
                for: segments,
                text: line.text,
                font: AppFont.miniPlayerLyric,
                paragraph: style,
                width: width,
                lineLimit: 1,
                lineBreakMode: .byTruncatingTail
            )
            let strokes = KaraokeMaskRenderer.strokes(segments: segments, rects: rects, at: time)
            let scale = traitCollection.displayScale
            guard let image = KaraokeMaskRenderer.composeMaskImage(
                size: litLabel.bounds.size,
                scale: scale,
                strokes: strokes
            ) else {
                maskHost.contents = nil
                return
            }
            maskHost.frame = litLabel.bounds
            maskHost.contentsScale = scale
            maskHost.contents = image
        }
    }
}

/// 换句位移的缓动曲线 —— **纯函数**，可单测。
///
/// 对应原 `UIView.animate` 的 `.curveEaseInOut` 观感，也对齐 Salt 那句
/// `UnitCurve((now − 起点) / 0.75)`：两端慢、中间快、对称。
enum MiniPlayerSwapCurve {

    /// 0…1 的进度 → 0…1 的缓动值。非有限值和越界都钳回 [0, 1]。
    static func eased(_ progress: TimeInterval) -> CGFloat {
        let p = min(max(progress.isFinite ? progress : 1, 0), 1)
        // easeInOutCubic
        let value = p < 0.5
            ? 4 * p * p * p
            : 1 - pow(-2 * p + 2, 3) / 2
        return CGFloat(value)
    }
}

/// `CADisplayLink` 的弱 target 壳 —— 表强引用壳、壳弱引用行，避免保留环。
/// 跟播放页 `DisplayLinkProxy` 同款，两处不共用是为了各管各的生命周期。
private final class SwapDisplayLinkProxy {

    weak var target: MiniPlayerLyricLine?

    @objc func tick() {
        target?.swapTick()
    }
}
