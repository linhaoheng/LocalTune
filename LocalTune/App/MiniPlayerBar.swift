import MarqueeLabel
import SnapKit
import UIKit

/// 底部那条迷你播放条 —— 封面 + **歌名与副标题两行** + 两个键；封面区可左右滑切歌。
/// 顶上另有一条 1pt 进度，**不进 `Content`**。
///
/// ## 两行字
///
/// 上：歌名（15 半粗）。下：**当前那一句歌词 + 逐字扫光**（`MiniPlayerLyricLine`），
/// 没有歌词就空着（**不拿艺人顶**）；换句时整行上滚 —— 旧句滚出去、新句从底下顶上来。
///
/// 🔴 **哪一行进 `Content`，扫光不进**。行只在换句时变（几秒一次），跟标题一起提交；
/// 扫光位置是每 100ms 一帧的，混进这份低频内容等于把条子整份重画十次每秒，
/// `Content` 那个 `Equatable` 也白搭 —— 跟顶上那条进度是同一个理由。
///
/// **纯显示**：它不认识播放器、不认识库 —— 只认一个 `Content`（副标题的行也在里面）、
/// 一个 `Progress`、一个播放时间、一个取封面的动作和四个回调，**全从外部给**。
/// （认识 `LyricsLine` 是因为副标题要画它的逐字；它仍然不碰 `PlayManager`、不订任何流。）
///
/// ## 通栏，不是浮动卡片
///
/// 它**没有自己的背景** —— 玻璃由底下那一整块（`MiniBarNavController` 里那层材质）提供。
///
/// ## 几何
///
/// 整条 **56**；封面 **40**（圆角 8）；两个键宽 **40**、高撑满；
/// 滑动区 = 封面+标题（不含右侧两键）。数字全在 `AppMetrics`。
final class MiniPlayerBar: UIView {

    // MARK: - 内容

    /// 条子上要显示的东西。
    ///
    /// ⚠️ 它是**值**、可以比较（`Equatable`）—— 「内容没变就别重画」是白拿的。
    struct Content: Equatable {

        /// 「未在播放」文案 —— 空歌标题唯一出处。
        static let notPlayingTitle = "未在播放"

        /// 副标题上"不分行的那一段字" —— **按语义分档**，不靠一个布尔区分颜色。
        ///
        /// 三档只按一件事分：**这段字会不会被逐字扫光**。
        /// - `.credit`：**艺人**（这一首没有可显示的歌词行）⇒ 唱色。它是一句完整信息，
        ///   没有"唱没唱"这回事；
        /// - `.linePreview`：**别首的行级歌词首句** ⇒ 唱色。行级歌词没有逐字时间，
        ///   整句出现即"已唱"，不存在"部分唱"的状态；
        /// - `.karaokePreview`：**别首的逐字歌词首句** ⇒ 未唱色。这一句会被扫光，
        ///   而预览这一侧还没开始唱，所以只能画成待唱。
        ///
        /// 🔴 用哪一档由**这段字的属性**决定，不能靠"这块在正主还是预览"去推断 ——
        /// 预览那侧也会摆艺人（下一首没词），那时它同样是唱色；
        /// 预览那侧也会摆行级歌词（下一首没逐字），那时它同样是唱色。
        /// 按位置猜颜色，切歌就会看见"同一行字先暗一下再亮"。
        /// 🔴 也**不再带布尔**：布尔一旦遇到第四种静态字就含糊了，加档就是加 case，
        /// 判据仍然只有一处。
        enum StaticText: Equatable {

            /// 本曲艺人 —— 唱色。
            case credit(String)

            /// 别首的行级歌词首句 —— 唱色（不会被扫）。
            case linePreview(String)

            /// 别首的逐字歌词首句 —— 未唱色（会被扫，这一侧还没唱）。
            case karaokePreview(String)

            /// 这段字的文本本体（三档都是"一段字"，只有颜色不同）。
            var text: String {
                switch self {
                case .credit(let text), .linePreview(let text), .karaokePreview(let text):
                    return text
                }
            }
        }

        /// 一侧滑动预览（封面 + 标题 + 副标题）。`nil` ＝ 这一侧不能切，松手回弹。
        ///
        /// 🔴 预览**也带副标题**：滑动过程中那一侧就是一整条"下一条内容"，
        /// 只摆歌名会让副标题那一行空着，滑到位再"长"出来（Salt 是整条一起出现的）。
        struct Preview: Equatable {
            var title: String
            /// 预览副标题：别首的首句，或那一首没有词时的艺人 —— 颜色由档位自带。
            /// `nil` ＝ 那一侧副标题空着。
            var subtitle: StaticText?
            var artworkPath: String?
        }

        /// 副标题这一刻摆什么 —— **三档互斥，同一个"空"只有一种说法**。
        ///
        /// 🔴 没有 `.pending` 这一档：换表已经原子化（`LyricsManager` 一次给齐行表＋行号），
        /// 不会再出现"歌换了、词还没到"的中间帧。上一首的词不会被挂到新歌名下，
        /// 也就不需要一个"保持画面"的占位态去猜。
        enum Subtitle: Equatable {

            /// 摆这一行（`identity` 带着是哪首、第几行）。
            ///
            /// 🔴 `line` **不可选**：以前是 `LyricsLine?`，于是"空"能用 `.line(nil)` 和 `.none`
            /// 两种方式表达 —— 同一个事实两种写法，迟早会有一处漏判。
            /// "有行表但取不到这一行"根本不是一种行，它归 `.text`（艺人）或 `.none`。
            case line(identity: MiniPlayerLyricLine.Identity, line: LyricsLine)

            /// 不分行的静态字（艺人 / 别首首句）：无身份 ⇒ 不滚、不扫光。
            case text(StaticText)

            /// 副标题空着：没歌在播，或这一首连一行可显示的字都没有。
            case none
        }

        var title: String
        /// 播放会话是否活跃（在装 / 在播）= 显示暂停键，否则显示播放键。
        var isPlaybackActive: Bool
        /// 封面文件名；没图传 `nil`。
        var artworkPath: String?
        /// 副标题：当前那一句歌词（带逐字）、一段静态字（艺人 / 别首首句），或空着。
        var subtitle: Subtitle
        /// 右滑预览（上一首）；没有就不提交上一首。
        var previousPreview: Preview?
        /// 左滑预览（下一首）；没有就不提交下一首。
        var nextPreview: Preview?

        /// 没有歌在播时的样子 —— 条子照样在，写着「未在播放」。
        /// 点条子仍会回调；打不打开播放页由 `AppRouter.presentNowPlaying` 门闩决定。
        static let notPlaying = Content(
            title: notPlayingTitle,
            isPlaybackActive: false,
            artworkPath: nil,
            subtitle: .none,
            previousPreview: nil,
            nextPreview: nil
        )
    }

    /// 顶上那条进度。**不进 `Content`** —— 10Hz 推 Content 会掐 Marquee。
    ///
    /// ⚠️ 它是**值**、可以比较：流上 `distinctUntilChanged` 才推得出类型，不用手写比较闭包。
    struct Progress: Equatable {
        var fraction: Float
        var visible: Bool

        static let hidden = Progress(fraction: 0, visible: false)
    }

    // MARK: - 依赖

    private let artworkProvider: ArtworkProvider
    private let onTap: () -> Void
    private let onPlayPause: () -> Void
    private let onNext: () -> Void
    private let onPrevious: () -> Void

    // MARK: - 私有

    /// 流上最新收到的一份。**只代表"收到了什么"**，不代表画过。
    private var latestContent: Content = .notPlaying

    /// 真正画过的最后一份。**只有 `tryApply()` 会写**。
    ///
    /// 🔴 两者必须分开：动画期间 `show` 只记不画，若拿 `latestContent` 判重，
    /// 后续相同内容会被挡掉，新歌第一句就永远停在"收到但没画"。
    private var appliedContent: Content?

    private var progress: Progress = .hidden

    /// 提交切歌动画进行中 —— 这段时间 `show` 只改播放键，不碰封面/标题 transform。
    ///
    /// ⚠️ 不要「等 currentTrack 晚到」那种补丁：我们的 `start` 会立刻改 `PlayerState`；
    /// 这里只防 0.2s 滑出动画被中途 `show` 掐掉。
    private var isCommittingSwipe = false

    private enum SwipeDirection {
        case previous
        case next
        case none
    }

    private var currentSwipeDirection: SwipeDirection = .none
    private var initialSwipeX: CGFloat = 0

    private let swipeContentView = UIView()
    private let artworkView = UIImageView()
    private let titleLabel = MarqueeLabel()
    /// 副标题：当前那一句歌词（带逐字）。自己管排版与 mask，条子只转发。
    private let lyricLine = MiniPlayerLyricLine()
    private let previewArtworkView = UIImageView()
    private let previewTitleLabel = MarqueeLabel()
    /// 预览侧的副标题 —— 跟正主那一行同一位置，滑动时整条一起走。
    private let previewLyricLine = MiniPlayerLyricLine()
    private let playPauseButton = PressScaleButton(icon: nil)
    private let nextButton = PressScaleButton(icon: nil)
    private let progressView = UIProgressView(progressViewStyle: .default)

    /// 最后一次喂进来的播放位置 —— 切歌动画结束、`Content` 已换好时，
    /// 副标题要按这个时间画一帧（那一拍没有新位置推下来）。
    private var lastKnownTime: TimeInterval = 0

    // MARK: - 建立

    /// 🔴 **要用的东西全从这个 `init` 进**。
    init(
        artworkProvider: @escaping ArtworkProvider,
        onTap: @escaping () -> Void,
        onPlayPause: @escaping () -> Void,
        onNext: @escaping () -> Void,
        onPrevious: @escaping () -> Void
    ) {
        self.artworkProvider = artworkProvider
        self.onTap = onTap
        self.onPlayPause = onPlayPause
        self.onNext = onNext
        self.onPrevious = onPrevious
        super.init(frame: .zero)
        buildSubviews()
        wireActions()
    }

    required init?(coder: NSCoder) {
        assertionFailure("界面全部用代码搭，不会从 xib / storyboard 解档")
        return nil
    }

    // MARK: - 对外

    /// 顶上进度。**不进 `Content`**。值没变就什么都不做。
    func show(_ progress: Progress) {
        guard progress != self.progress else { return }
        self.progress = progress
        if progress.visible {
            progressView.setProgress(progress.fraction, animated: false)
            progressView.isHidden = false
        } else {
            progressView.isHidden = true
            progressView.setProgress(0, animated: false)
        }
    }

    /// 收到一份新内容。**只记，不直接画**。
    ///
    /// - Parameter time: 这一刻的播放位置 —— 副标题换行（或第一次落位）要按它画一帧，
    ///   暂停时也一样，不然切到新句会画成"一个字都没唱"。
    func show(_ content: Content, at time: TimeInterval) {
        guard content != latestContent else { return }
        latestContent = content
        lastKnownTime = time
        tryApply()
    }

    /// 唯一绘制出口。
    ///
    /// 🔴 判重只看 `appliedContent`（画过什么），不看 `latestContent`（收到什么）。
    /// 动画期间只让播放键跟着状态走；动画收尾再按最新那份画。
    /// 这样再加一个"暂时不能画"的条件，也不会吞掉已经收到的内容。
    ///
    /// ⚠️ 这里**只做整份 `Content` 比较**，不列字段：
    /// 要画哪些东西的清单只有 `apply(_:at:)` 一处。新增字段时只改那处，不会漏。
    private func tryApply() {
        guard !isCommittingSwipe else {
            applyPlayPause(latestContent.isPlaybackActive)
            return
        }
        if let applied = appliedContent, applied == latestContent { return }

        apply(latestContent, at: lastKnownTime)
        appliedContent = latestContent
    }

    /// 这一帧画到哪儿 —— **判据交给 `KaraokeSweepPolicy.runState`**（同播放页）。
    ///
    /// 🔴 用 `isActuallyPlaying` 不是 `isPlaybackActive`：装载中引擎还没出声、
    /// 位置还是 0，让扫光起跑会先亮一小块再跳回去重扫。
    func advanceLyric(to time: TimeInterval, isActuallyPlaying: Bool) {
        lastKnownTime = time
        lyricLine.advance(to: time, isActuallyPlaying: isActuallyPlaying)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        tryApply()
    }

    // MARK: - 装配

    private func buildSubviews() {
        snp.makeConstraints { make in
            make.height.equalTo(AppMetrics.miniPlayerBarHeight)
        }

        // 🔴 胶囊：半高圆角 + 裁剪。材质层（导航容器里的 backdrop）也设同一档圆角，
        // 这里是第二处 —— 因为顶上的进度条长在本 view 里，得由本 view 裁成弧形。
        // ⚠️ 裁剪会把 layer 阴影切掉，所以胶囊形态不设阴影（不是漏写）。
        layer.cornerRadius = AppMetrics.miniPlayerCornerRadius
        layer.cornerCurve = .continuous
        clipsToBounds = true

        nextButton.icon = Self.symbol("forward.fill")
        nextButton.accessibilityLabel = "下一首"
        playPauseButton.accessibilityLabel = "播放"

        configureCover(artworkView)
        configureCover(previewArtworkView)
        previewArtworkView.alpha = 0

        configureMarquee(titleLabel)
        configureMarquee(previewTitleLabel)
        previewTitleLabel.alpha = 0
        previewLyricLine.alpha = 0

        addSubview(swipeContentView)
        addSubview(playPauseButton)
        addSubview(nextButton)
        addSubview(progressView)

        swipeContentView.clipsToBounds = true
        swipeContentView.addSubview(artworkView)
        swipeContentView.addSubview(titleLabel)
        swipeContentView.addSubview(lyricLine)
        swipeContentView.addSubview(previewArtworkView)
        swipeContentView.addSubview(previewTitleLabel)
        swipeContentView.addSubview(previewLyricLine)

        nextButton.snp.makeConstraints { make in
            make.trailing.equalToSuperview().inset(AppMetrics.miniPlayerNextButtonTrailingInset)
            make.top.bottom.equalToSuperview()
            make.width.equalTo(AppMetrics.miniPlayerButtonWidth)
        }

        playPauseButton.snp.makeConstraints { make in
            make.trailing.equalTo(nextButton.snp.leading).offset(-AppMetrics.s10)
            make.top.bottom.equalToSuperview()
            make.width.equalTo(AppMetrics.miniPlayerButtonWidth)
        }

        // 滑动区停在播放键左边 —— 两键不进滑动手势。
        swipeContentView.snp.makeConstraints { make in
            make.leading.top.bottom.equalToSuperview()
            make.trailing.equalTo(playPauseButton.snp.leading).offset(-AppMetrics.s15)
        }

        artworkView.snp.makeConstraints { make in
            make.leading.equalToSuperview().inset(AppMetrics.s15)
            make.centerY.equalToSuperview()
            make.width.height.equalTo(AppMetrics.miniPlayerArtworkSize)
        }

        // 两行字以条子中线为界：歌名压在上半、副标题接在下半。
        // ⚠️ 不整体居中成一个 stack —— 滑动时两行各自吃 transform，
        // 摞在一起反而要多写一层容器；分开写各自平移更直接。
        titleLabel.snp.makeConstraints { make in
            make.leading.equalTo(artworkView.snp.trailing).offset(AppMetrics.s12)
            make.trailing.equalToSuperview()
            make.bottom.equalTo(snp.centerY)
        }

        lyricLine.snp.makeConstraints { make in
            make.leading.trailing.equalTo(titleLabel)
            make.top.equalTo(snp.centerY).offset(AppMetrics.miniPlayerTitleLyricGap)
            make.height.equalTo(AppFont.miniPlayerLyric.lineHeight)
        }

        previewArtworkView.snp.makeConstraints { make in
            make.leading.equalToSuperview().inset(AppMetrics.s15)
            make.centerY.equalToSuperview()
            make.width.height.equalTo(AppMetrics.miniPlayerArtworkSize)
        }

        // 预览侧是歌名 + 歌词首句，但**位置必须跟正主那两行对齐** ——
        // 摆中心的话，一滑就看见歌名从上面跳到中间；副标题那一行同理（空着就是一道缺口）。
        previewTitleLabel.snp.makeConstraints { make in
            make.leading.equalTo(previewArtworkView.snp.trailing).offset(AppMetrics.s12)
            make.trailing.equalToSuperview()
            make.bottom.equalTo(snp.centerY)
        }

        previewLyricLine.snp.makeConstraints { make in
            make.leading.trailing.equalTo(previewTitleLabel)
            make.top.equalTo(snp.centerY).offset(AppMetrics.miniPlayerTitleLyricGap)
            make.height.equalTo(AppFont.miniPlayerLyric.lineHeight)
        }

        progressView.isUserInteractionEnabled = false
        progressView.isHidden = true
        applyProgressColors()
        progressView.snp.makeConstraints { make in
            make.top.equalToSuperview()
            // 左右内缩到胶囊顶边的平段上 —— 不内缩会被圆角裁掉开头那 22.7pt，
            // 表现为「播了十几秒才看见线出头」。推导见 `AppMetrics`。
            make.leading.equalToSuperview().inset(AppMetrics.miniPlayerProgressHorizontalInset)
            make.trailing.equalToSuperview().inset(AppMetrics.miniPlayerProgressHorizontalInset)
            make.height.equalTo(AppMetrics.miniPlayerProgressHeight)
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        applyProgressColors()
    }

    /// 走条强调色叠 α；轨道表面色。不用笼统 `tintColor`，深浅各自解析后再叠透明度。
    private func applyProgressColors() {
        progressView.progressTintColor = UIColor { trait in
            AppColor.accent.resolvedColor(with: trait)
                .withAlphaComponent(AppMetrics.miniPlayerProgressFillAlpha)
        }
        progressView.trackTintColor = AppColor.surface
    }

    private func configureCover(_ view: UIImageView) {
        view.contentMode = .center
        view.tintColor = AppColor.subtitle
        // 空歌底用 `surface`（slate3）。
        view.backgroundColor = AppColor.surface
        view.layer.cornerRadius = AppMetrics.miniPlayerArtworkCornerRadius
        view.layer.cornerCurve = .continuous
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
    }

    /// 迷你条歌名跑马灯 —— **不设**播放页那档尾缓冲和开滚停顿。
    private func configureMarquee(_ label: MarqueeLabel) {
        label.font = AppFont.miniPlayerTitle
        label.textColor = AppColor.title
        label.isUserInteractionEnabled = false
        label.fadeLength = AppMetrics.marqueeFadeLength
        label.speed = .rate(AppMetrics.marqueeScrollRate)
    }

    private func wireActions() {
        playPauseButton.addTarget(self, action: #selector(playPauseTapped), for: .touchUpInside)
        nextButton.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        swipeContentView.addGestureRecognizer(pan)

        // ⚠️ **不用** `tap.require(toFail: pan)` —— 那样会拖慢每次点开播放页。
        // 轻点时 pan 认不出位移 ⇒ 失败，tap 照常触发。
        let tap = UITapGestureRecognizer(target: self, action: #selector(barTapped))
        tap.delegate = self
        swipeContentView.addGestureRecognizer(tap)
    }

    // MARK: - 应用内容

    /// **唯一字段清单** —— 要画什么只在这里列一次。
    ///
    /// 🔴 每个写者自己幂等：标题按当前文本去重（MarqueeLabel 每次 setText 会重置滚动），
    /// 副标题按 `show` 返回值决定是否 render。所以播放 / 暂停这类只改按钮的 `Content`
    /// 即使走整份 apply，也不会把歌词扫光按旧时间重画一遍。
    private func apply(_ content: Content, at time: TimeInterval) {
        // ⚠️ 标题真变了才写 —— MarqueeLabel 每次 setText 都会重置滚动。
        if titleLabel.text != content.title {
            titleLabel.text = content.title
        }
        applyPlayPause(content.isPlaybackActive)
        applyArtwork(content.artworkPath, to: artworkView)
        applySubtitle(content.subtitle, at: time)
    }

    /// 副标题摆什么 —— **摆哪一行、滚不滚，全看那一行自带的 `identity`**。
    ///
    /// 条子这一层不再持有"上一首是哪首"的镜像状态：
    /// 行组件自己记得当前那一行的身份，同一首换句才滚、换首直接换字。
    /// 事实只有一份 —— 在行里，不在两个地方各存一份再互相比。
    private func applySubtitle(_ subtitle: Content.Subtitle, at time: TimeInterval) {
        switch subtitle {
        case .line(let identity, let line):
            // 防御：解析器当前会丢空文本行，正常曲库到不了这档；
            // 真出现时空行也要带身份，不能被折叠成无身份的 `.none`。
            let didChange = line.text.isEmpty
                ? lyricLine.show(.empty(identity))
                : lyricLine.show(.lyric(identity, line))
            // 只有行真的换了才按这个时间画一帧。
            // 播放 / 暂停这类 Content 变化里行没换 ⇒ show 返回 false ⇒ 不重画扫光。
            if didChange {
                lyricLine.render(at: time)
            }
        case .text(let value):
            // 静态字（艺人 / 别首首句）：无身份 ⇒ 不滚；没有 segments ⇒ 不扫光，
            // 也就不必再按时间画一帧。用哪一档颜色由 `value` 自带，不在这里判。
            lyricLine.show(Self.lyricContent(of: value))
        case .none:
            lyricLine.show(.none)
        }
    }

    /// 条子的静态字 → 行组件的内容。**唯一一处把"会不会被扫"翻成"亮/暗"**。
    ///
    /// 行组件只认"唱色 / 未唱色"两档（它只管画），语义三档在 `StaticText` 里。
    private static func lyricContent(of text: Content.StaticText) -> MiniPlayerLyricLine.Content {
        switch text {
        case .credit(let text), .linePreview(let text):
            return text.isEmpty ? .none : .sungText(text)
        case .karaokePreview(let text):
            return text.isEmpty ? .none : .unsungText(text)
        }
    }

    private func applyPlayPause(_ isPlaybackActive: Bool) {
        playPauseButton.icon = Self.symbol(isPlaybackActive ? "pause.fill" : "play.fill")
        playPauseButton.accessibilityLabel = isPlaybackActive ? "暂停" : "播放"
    }

    private func applyArtwork(_ artworkPath: String?, to imageView: UIImageView) {
        let pointSize = CGSize(
            width: AppMetrics.miniPlayerArtworkSize,
            height: AppMetrics.miniPlayerArtworkSize
        )
        guard let image = artworkProvider(artworkPath, pointSize, traitCollection.displayScale) else {
            imageView.image = Self.symbol("music.note")
            imageView.contentMode = .center
            imageView.tintColor = AppColor.subtitle
            return
        }
        imageView.image = image
        imageView.contentMode = .scaleAspectFill
        imageView.tintColor = nil
    }

    private func applyPreview(_ preview: Content.Preview?) {
        let title = preview?.title ?? Content.notPlayingTitle
        // ⚠️ 标题真变了才写 —— 同 `apply`，避免方向来回切时反复掐滚动。
        if previewTitleLabel.text != title {
            previewTitleLabel.text = title
        }
        // 预览侧摆别首的副标题（静态、不扫光）：首句 → 未唱色；那一首没词 → 艺人，唱色。
        // 用哪一档颜色由 `StaticText` 自带，**不按"这是预览"一律染暗** —— 否则下一首没词时，
        // 切过去同一行字会先暗一下再亮，看着像被"唱"了一遍。
        if let subtitle = preview?.subtitle {
            previewLyricLine.show(Self.lyricContent(of: subtitle))
        } else {
            previewLyricLine.show(.none)
        }
        applyArtwork(preview?.artworkPath, to: previewArtworkView)
    }

    private static func symbol(_ name: String) -> UIImage? {
        UIImage(
            systemName: name,
            withConfiguration: UIImage.SymbolConfiguration(
                pointSize: AppMetrics.miniPlayerButtonIconPointSize,
                weight: .medium
            )
        )
    }

    // MARK: - 滑动

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let width = swipeContentView.bounds.width
        guard width > 0, !isCommittingSwipe else { return }

        switch gesture.state {
        case .began:
            initialSwipeX = artworkView.transform.tx
            currentSwipeDirection = .none

        case .changed:
            var offset = gesture.translation(in: swipeContentView).x + initialSwipeX
            offset = min(max(offset, -width), width)
            let direction: SwipeDirection = offset > 0 ? .previous : .next
            let progress = abs(offset)
            if currentSwipeDirection != direction,
               progress > AppMetrics.miniPlayerSwipeDirectionDeadZone {
                currentSwipeDirection = direction
                let preview = direction == .previous
                    ? latestContent.previousPreview
                    : latestContent.nextPreview
                applyPreview(preview)
            }
            applySwipeTransforms(offset: offset, width: width)

        case .ended:
            finishPan(
                translationX: artworkView.transform.tx,
                velocityX: gesture.velocity(in: swipeContentView).x,
                width: width
            )

        case .cancelled:
            // 🔴 系统取消 ≠ 用户松手提交 —— cancelled 当 ended 会误切歌。
            cancelSwipe(width: width)

        default:
            break
        }
    }

    private func finishPan(translationX: CGFloat, velocityX: CGFloat, width: CGFloat) {
        let commit = horizontalSwipeCommit(
            translationX: translationX,
            velocityX: velocityX,
            commitDistance: AppMetrics.miniPlayerSwipeCommitDistance,
            commitVelocity: AppMetrics.miniPlayerSwipeCommitVelocity
        )
        let action = horizontalSwipeAction(
            commit: commit,
            hasPrevious: latestContent.previousPreview != nil,
            hasNext: latestContent.nextPreview != nil
        )
        switch action {
        case .playPrevious:
            commitSwipe(toPrevious: true, width: width)
        case .playNext:
            commitSwipe(toPrevious: false, width: width)
        case .springBack:
            cancelSwipe(width: width)
        }
    }

    private func applySwipeTransforms(offset: CGFloat, width: CGFloat) {
        let currentTransform = CGAffineTransform(translationX: offset, y: 0)
        artworkView.transform = currentTransform
        titleLabel.transform = currentTransform
        lyricLine.transform = currentTransform

        let previewBase = offset <= 0 ? width : -width
        let previewTransform = CGAffineTransform(translationX: offset + previewBase, y: 0)
        previewArtworkView.transform = previewTransform
        previewTitleLabel.transform = previewTransform
        previewLyricLine.transform = previewTransform

        let progress = min(abs(offset) / width, 1)
        let currentAlpha = 1 - progress * AppMetrics.miniPlayerSwipeCurrentFadeFactor
        artworkView.alpha = currentAlpha
        titleLabel.alpha = currentAlpha
        lyricLine.alpha = currentAlpha
        let previewAlpha = min(progress * AppMetrics.miniPlayerSwipePreviewRiseFactor, 1)
        previewArtworkView.alpha = previewAlpha
        previewTitleLabel.alpha = previewAlpha
        previewLyricLine.alpha = previewAlpha
    }

    private func commitSwipe(toPrevious: Bool, width: CGFloat) {
        isCommittingSwipe = true
        // 🔴 按**提交方向**重填预览 —— 不能沿用滑动过程中最后一次 applyPreview。
        // 反例：右滑过死区看到上一首 → 滑回原点附近（未再过死区换预览）→ 向左快拂
        // 提交下一首时，preview 视图里还挂着上一首；或不曾过死区则是空白。
        let preview = toPrevious ? latestContent.previousPreview : latestContent.nextPreview
        applyPreview(preview)
        let exitX = toPrevious ? width : -width
        UIView.animate(
            withDuration: AppMetrics.miniPlayerSwipeCommitDuration,
            delay: 0,
            options: .beginFromCurrentState,
            animations: {
                self.artworkView.transform = CGAffineTransform(translationX: exitX, y: 0)
                self.titleLabel.transform = CGAffineTransform(translationX: exitX, y: 0)
                self.lyricLine.transform = CGAffineTransform(translationX: exitX, y: 0)
                self.artworkView.alpha = 0
                self.titleLabel.alpha = 0
                self.lyricLine.alpha = 0
                self.previewArtworkView.transform = .identity
                self.previewTitleLabel.transform = .identity
                self.previewLyricLine.transform = .identity
                self.previewArtworkView.alpha = 1
                self.previewTitleLabel.alpha = 1
                self.previewLyricLine.alpha = 1
            },
            completion: { _ in
                if toPrevious {
                    self.onPrevious()
                } else {
                    self.onNext()
                }
                // 乐观承接预览，避免切歌后封面闪一帧旧图；随后 state 流会用真 Content 对齐。
                if let image = self.previewArtworkView.image {
                    self.artworkView.image = image
                    self.artworkView.contentMode = self.previewArtworkView.contentMode
                    self.artworkView.tintColor = self.previewArtworkView.tintColor
                }
                self.titleLabel.text = self.previewTitleLabel.text
                // 🔴 动画期间 `show` 只记不画；动画收尾必须走 `tryApply()` 这个唯一出口。
                // 它拿 `latestContent` 和 `appliedContent` 比，不再看"收到没有"：
                // 新歌第一句即使和动画中收到的那份相同，也会因为还没画过而补画一次。
                //
                // 画的是**已经收到的真 Content**，不是预览那句占位。
                // 行身份自带 trackID，跟正主行里旧歌那句一比就判成"换首" ⇒ 直接换字、不滚。
                // 这样复位把 alpha 拉回 1 时，上面已经是新歌那句，不会再露出旧词。
                self.resetSwipeVisuals()
                self.isCommittingSwipe = false
                self.tryApply()
            }
        )
    }

    private func cancelSwipe(width: CGFloat) {
        let previewExit: CGFloat = currentSwipeDirection == .previous ? -width : width
        UIView.animate(
            withDuration: AppMetrics.miniPlayerSwipeSpringDuration,
            delay: 0,
            usingSpringWithDamping: AppMetrics.miniPlayerSwipeSpringDamping,
            initialSpringVelocity: AppMetrics.miniPlayerSwipeSpringVelocity,
            options: [],
            animations: {
                self.artworkView.transform = .identity
                self.titleLabel.transform = .identity
                self.lyricLine.transform = .identity
                self.artworkView.alpha = 1
                self.titleLabel.alpha = 1
                self.lyricLine.alpha = 1
                self.previewArtworkView.transform = CGAffineTransform(translationX: previewExit, y: 0)
                self.previewTitleLabel.transform = CGAffineTransform(translationX: previewExit, y: 0)
                self.previewLyricLine.transform = CGAffineTransform(translationX: previewExit, y: 0)
                self.previewArtworkView.alpha = 0
                self.previewTitleLabel.alpha = 0
                self.previewLyricLine.alpha = 0
            },
            completion: { _ in
                self.currentSwipeDirection = .none
            }
        )
    }

    private func resetSwipeVisuals() {
        artworkView.transform = .identity
        titleLabel.transform = .identity
        lyricLine.transform = .identity
        artworkView.alpha = 1
        titleLabel.alpha = 1
        lyricLine.alpha = 1
        previewArtworkView.transform = .identity
        previewTitleLabel.transform = .identity
        previewLyricLine.transform = .identity
        previewArtworkView.alpha = 0
        previewTitleLabel.alpha = 0
        previewLyricLine.alpha = 0
        currentSwipeDirection = .none
        initialSwipeX = 0
    }

    // MARK: - 动作

    @objc private func playPauseTapped() { onPlayPause() }
    @objc private func nextTapped() { onNext() }
    @objc private func barTapped() { onTap() }
}

// MARK: - 手势

extension MiniPlayerBar: UIGestureRecognizerDelegate {

    /// 只认水平拖 —— 竖滑别带动封面。
    ///
    /// ⚠️ 必须 `override`：`UIView` 自己就有同名方法，不是协议新加的。
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        let v = pan.velocity(in: swipeContentView)
        return abs(v.x) > abs(v.y)
    }

    /// 落在右侧两键上的触摸不交给滑动区 tap（两键不在 swipeContentView 里，一般碰不到；
    /// 整条若以后加手势仍挡 UIControl）。
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldReceive touch: UITouch
    ) -> Bool {
        var view = touch.view
        while let current = view {
            if current is UIControl { return false }
            view = current.superview
        }
        return true
    }
}
