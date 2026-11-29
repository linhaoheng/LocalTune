import RxSwift
import SnapKit
import UIKit

/// 全 App **唯一一份**「底部那一块」：**渐隐背板 ＋ 胶囊 ＋ 阴影**。
///
/// ## 它为什么在标签栏容器这一层
///
/// 底部这几样的**相对顺序**本身就是效果的一部分（从下往上）：
///
/// ```
/// 页面内容
///   ↑ 标签栏（自己铺底，画底色 + 图标文字）
///   ↑ 背板（上沿渐隐）＋ 胶囊 ＋ 阴影   ← 整块在标签栏之上，影子落在标签栏那一格
/// ```
///
/// 🔴 **背板只在有 tab 时铺**：它要把 tab 上方的页面内容淡到 tab 那一格的颜色，
/// tab 不在（进二级页）就没有要接的那一格 ⇒ 跟着收掉，不留一条多余的色带在迷你条背后。
///
/// 🔴 这一块住在**标签栏上面**，宿主用 `layer.zPosition` 钉住 —— **不靠子视图顺序**：
/// 系统在 push / pop 转场里会重排标签栏，`addSubview` 出来的"在上面"进一次详情页再出来就反了。
/// 住下面则影子被实色标签栏挡死；住上面，影子才落得回标签栏那一格。
/// 它**不会盖住 tab** —— 背板和胶囊的下沿都停在标签栏**顶边**
/// （`updateBottomLift()` 把胶囊底边钉在 `tabBar.frame.minY`），
/// 两者都画在 tab 之上、与 tab 不重叠，只有阴影外扩那一点点落在 tab 上。
///
/// 🔴 **标签栏那一格归标签栏自己**（`configureWithOpaqueBackground()` +
/// `AppColor.bottomSheetBackground`）：这一块只铺到胶囊底边为止，不替它垫底。
/// 备份里标签栏是透明的，那是因为当时导航容器的玻璃背板一直延伸铺到屏幕底、替它垫住了；
/// 现在底部块搬到了标签栏容器、没有那层玻璃 ⇒ 标签栏必须自己画。
///
/// ## 位置只由一条约束决定
///
/// 胶囊和背板各有一根底边约束，都由 `updateBottomLift()` 写**同一个常量**：
/// - tab 在 → 贴 tab **外框**顶边（只认这条稳定真值，不翻子视图猜玻璃）；
/// - tab 不在 → 贴窗口安全区下沿（home 条），正好接住详情页那 56 点让位。
///
/// 背板另有一条判据：tab 不在时**收掉**（它没有要接的那一格），不留在迷你条背后当色带。
/// 阴影仍挂在胶囊上（它本来就是胶囊的影子）。
///
/// 🔴 "tab 在不在"由宿主明确告知（`setTabBarVisible(_:)`，转场一开始就报）——
/// 标签栏藏起来时 `isHidden` / `alpha` / `frame` 都未必变，靠猜它必然漏掉一次 ⇒
/// 表现就是"进了歌单详情页条子还悬在 tab 那一格"。
/// 🔴 全程只改**自己**那根常量，不碰 tabBar 的 frame、不强制布局 ⇒ 不踩 `FB24250687`。
///
/// ## 触摸：只放行胶囊
///
/// 这一层是**满屏**容器（要吃到正确的安全区），但只该拦胶囊那一带的点击。
/// 其余位置 `hitTest` 直接返回 `nil`，页面照常拿得到事件（见 `hitTest(_:with:)`）。
///
/// ## 线程
///
/// 全在主线程：由标签栏容器在 `viewDidLoad` 里建；订阅的两条流（`PlayManager.state` /
/// `PlayManager.position`）也在主线程上推（见 `PlayManager` 文件头）。
final class BottomChromeView: UIView {

    // MARK: - 三层

    /// 背板：只有**上沿渐隐**，从透明升到实色。
    private let fadePane = BottomFadePane()

    /// 胶囊的材质层 —— 照 Salt 配方两档：浅 `.systemChromeMaterial`、深 `.prominent`。
    /// ⚠️ 别给它设 `backgroundColor`：色层走下面那张 `tintView`。
    private let capsule = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))

    /// 胶囊的色层 —— 配方里的 `floatingBackgroundColor`：浅全透明、深白 10%。
    private let tintView = UIView()

    /// 胶囊的阴影层。
    ///
    /// 🔴 独立视图：`capsule.clipsToBounds` 会把胶囊自己的 `layer.shadow` 连同圆角一起裁掉。
    private let shadowView = CapsuleShadowView()

    /// 底部那条迷你播放条。**纯显示** —— 依赖全在 `init` 里转给它，这里不留第二份。
    private let miniBar: MiniPlayerBar

    // MARK: - 依赖

    private let playManager: PlayManager

    /// 歌词 —— **只用来取"现在唱到哪一句"**，副标题那一行的逐字由条子自己画。
    ///
    /// ⚠️ 不在这儿存行表：`LyricsManager` 已经是播放域里那份唯一真相，
    /// 这层只把「当前行」转发给条子。
    private let lyrics: LyricsManager

    /// 曲库 —— **只用来取"下一首的歌词首句"**，给滑动预览那一侧当副标题。
    ///
    /// 条子只看得到当前曲的 `LyricsManager`，预览那一首还没进播放域，
    /// 所以要按 id 去库里读一次内嵌歌词、解析出第一句。
    private let library: LibraryStore

    /// 预览首句缓存：`[曲目: (歌词原文, 首句)]`。
    ///
    /// 🔴 **键里带上歌词原文**（不是只按曲目 id）：歌词被编辑 / 换源之后原文变了，
    /// 查缓存时发现对不上就重算 —— 不需要谁来记得"清缓存"。
    /// 以前只按 id 存一个字符串，改了词还是旧首句；清空歌词更糟：存着的空串被当成
    /// "查过、没有歌词"，一直空下去。把值的来源一起存下来，失效就是比较，不是一个动作。
    ///
    /// 存在这一层是因为它跟着"底部块"活，和 `Content` 重算（每换一行都会算）无关；
    /// 不缓存的话，每一句歌词都要读两次库。
    /// 预览侧要的那"第一句" —— **文本 ＋ 它会不会被扫光**。
    ///
    /// 🔴 带着 `willSweep` 一起缓存，是因为"亮/暗"由它决定：行级首句整句出现即已唱（亮），
    /// 逐字首句在这一侧还没唱（暗）。判据和正主同一个函数（`KaraokeSweepPolicy.segments`）。
    private struct FirstLine {
        var text: String
        var willSweep: Bool
    }

    private var firstLineCache: [Track.ID: (source: String, first: FirstLine?)] = [:]

    private let disposeBag = DisposeBag()

    /// 标签栏本体 —— 胶囊要**贴在它顶边**，所以要拿到它。
    ///
    /// ⚠️ `weak`：标签栏归容器所有，这一块只是引用。
    private weak var tabBar: UITabBar?

    /// 胶囊底边那条约束（见 `updateBottomLift()`）。
    private var capsuleBottomLift: NSLayoutConstraint?

    /// 渐变底边那条约束。
    ///
    /// 🔴 **不绑在胶囊上** —— 渐变是 tab 的附属层、只跟 tab 走；
    /// 绑胶囊的话详情页胶囊落到 home 条时，渐变会跟着下去（那条多余的色带）。
    /// 它和胶囊**同一个 target**（都钉在 tab 顶边），由 `updateBottomLift()` 一起写，
    /// 所以不新算一份几何。
    private var fadeBottomLift: NSLayoutConstraint?

    /// 标签栏此刻在不在屏幕上。**唯一写者是 `setTabBarVisible(_:)`**。
    ///
    /// 🔴 判据不取自 tabBar 自己的 `isHidden` / `alpha` / `frame`：系统藏标签栏走的是转场，
    /// 这几样在转场前后未必变（变了也未必赶得上布局回调），拿它们猜就会漏掉一次 ——
    /// 症状正是"进详情页条子不下落"。真值只有导航栈知道：栈里只剩根页 ⇒ tab 在；
    /// 推进了二级页 ⇒ tab 不在。由宿主在转场**一开始**告知，这里不留第二份猜测。
    private var tabBarVisible = true

    /// 告诉底部块"标签栏现在在 / 不在"，并当场重算位置。
    ///
    /// 🔴 **每次都重算，不在状态没变时提前返回**：状态一样、几何却可能已经变了
    /// （切 tab 时标签栏内部会重建，子视图位置在那一刻是中间态）。
    /// 提前返回就会把中间态算错的常量留在屏幕上 —— 表现是"tab 那一格被盖住"。
    /// 重算本身是幂等的（`updateBottomLift()` 有变化阈值），不会抖。
    func setTabBarVisible(_ visible: Bool) {
        tabBarVisible = visible
        syncFadePane()
        updateBottomLift()
    }

    // MARK: - 建立

    init(
        tabBar: UITabBar,
        playManager: PlayManager,
        lyrics: LyricsManager,
        library: LibraryStore,
        artworkProvider: @escaping ArtworkProvider,
        onTapMiniBar: @escaping () -> Void,
        onTogglePlayPause: @escaping () -> Void,
        onPlayNext: @escaping () -> Void,
        onPlayPrevious: @escaping () -> Void
    ) {
        self.tabBar = tabBar
        self.playManager = playManager
        self.lyrics = lyrics
        self.library = library
        self.miniBar = MiniPlayerBar(
            artworkProvider: artworkProvider,
            onTap: onTapMiniBar,
            onPlayPause: onTogglePlayPause,
            onNext: onPlayNext,
            onPrevious: onPlayPrevious
        )
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        buildSubviews()
        applyFloatingEffect()
        bindMiniBar()
    }

    required init?(coder: NSCoder) {
        assertionFailure("界面全部用代码搭，不会从 xib / storyboard 解档")
        return nil
    }

    // MARK: - 底部锚点

    /// 几何变了就重算那根常量 —— 只改自己的约束，不排别人的布局。
    override func layoutSubviews() {
        super.layoutSubviews()
        updateBottomLift()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        updateBottomLift()
    }

    /// 进窗口 / 换窗口时窗口安全区才拿得到，重算一次。
    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateBottomLift()
    }

    /// 算出胶囊底边该落在哪个 Y，再换算成那根约束的常量。
    ///
    /// 约束锚在自身安全区下沿 ⇒ 先把它翻回同一坐标系里的 Y：
    ///
    /// ```
    /// safeBottom = bounds.height − safeAreaInsets.bottom
    /// target     = 底部可见那一格的顶沿 − gap
    /// constant   = target − safeBottom
    /// ```
    ///
    /// - tab 在：顶沿取标签栏**外框**的顶边；
    /// - tab 不在：顶沿取**窗口**安全区下沿。不能读自己的 `safeAreaInsets.bottom` ——
    ///   本视图挂在标签栏容器上，tab 藏起来后它未必跟着退，照它算就是"条子悬着不下落"。
    ///
    /// 🔴 **只认外框，不翻 `subviews` 去猜"看得见的玻璃"。**
    /// 猜过一版：切 tab 时子视图还是中间态，量出来的顶沿落在标签栏里面 ⇒
    /// 胶囊和背板一起压到标签栏上，屏幕上就是**两个 tab 不见了、那一格空白**。
    /// 外框顶边是稳定真值 —— 最多比玻璃高一点点（视觉上就是"浮在 tab 上方"），
    /// 但**永远不会压到 tab**。
    ///
    /// ⚠️ 只在**变了**的时候写回：否则"改常量 → 再排一次 → 再改"会来回抖。
    private func updateBottomLift() {
        guard let capsuleBottomLift, let fadeBottomLift else { return }

        let safeBottom = bounds.height - safeAreaInsets.bottom
        let topOfVisibleBottom: CGFloat
        if tabBarVisible {
            guard let tabTop = tabBarTop() else { return }
            topOfVisibleBottom = tabTop
        } else {
            topOfVisibleBottom = bounds.height - homeIndicatorInset
        }

        let target = topOfVisibleBottom - safeBottom - AppMetrics.miniPlayerFloatingBottomGap
        guard abs(capsuleBottomLift.constant - target) > 0.5 else { return }
        capsuleBottomLift.constant = target
        fadeBottomLift.constant = target
    }

    /// 标签栏**外框**的顶边（本视图坐标）。还没量出来就 `nil`。
    private func tabBarTop() -> CGFloat? {
        guard let tabBar else { return nil }
        let frame = convert(tabBar.bounds, from: tabBar)
        guard frame.height >= 20 else { return nil }
        return frame.minY
    }

    /// 窗口那一层的安全区下沿 —— **只含 home 条，不含标签栏**。
    ///
    /// 这是"tab 不在时胶囊落在哪"的唯一真值：窗口安全区由屏幕给，跟标签栏显隐无关。
    private var homeIndicatorInset: CGFloat {
        window?.safeAreaInsets.bottom ?? 0
    }

    // MARK: - 触摸

    /// 只放行**胶囊里**的点击；满屏容器本身不吃事件。
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        return hit === self ? nil : hit
    }

    // MARK: - 显隐

    /// 底部整块藏没藏 —— **状态自己有一个家**。
    ///
    /// 🔴 不拿"某个视图藏没藏"当状态（原来读的是 `fadePane.isHidden`）：
    /// 那等于让视图当真相，哪天别处碰一下那个视图，状态就跟着错，而且没有任何地方报错。
    /// 视图是**结果**，不是判据。
    private var bottomBlockHidden = false

    /// 藏 / 放**底部整块**（背板、胶囊、阴影一起）。
    ///
    /// 整块收（多选）时三样一起收 —— 留半张淡出的模糊片在屏幕底反而更怪。
    /// 背板另有一条 tab 的判据（`syncFadePane()`），这里只是把"整块收"也喂给它。
    var isBottomBlockHidden: Bool {
        get { bottomBlockHidden }
        set {
            bottomBlockHidden = newValue
            syncFadePane()
            capsule.isHidden = newValue
            shadowView.isHidden = newValue
            // 🔴 藏起来时把触摸也让开：胶囊还在 `hitTest` 的放行名单里，收起来就该彻底收。
            isUserInteractionEnabled = !newValue
        }
    }

    /// 渐变只在**有 tab 要接**的时候才铺。
    ///
    /// 🔴 它的职责是把 tab 上方的页面内容淡到 tab 那一格的颜色 —— tab 不在（进二级页）
    /// 就没有要接的那一格，留着就是迷你条背后一条多余的色带。
    ///
    /// 两个入口（整块收放 / tab 显隐）都走这一个函数，判据只有已有的两个布尔，不新开第三个。
    private func syncFadePane() {
        fadePane.isHidden = bottomBlockHidden || !tabBarVisible
    }

    // MARK: - 配方换档

    /// 深浅切换时换胶囊材质档 —— 配方两档是**不同素材**，系统不会自动切。
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        applyFloatingEffect()
    }

    /// 按当前外观取配方那一档：浅 `chrome`、深 `prominent`。
    private func applyFloatingEffect() {
        let style: UIBlurEffect.Style = traitCollection.userInterfaceStyle == .dark
            ? .prominent
            : .systemChromeMaterial
        capsule.effect = UIBlurEffect(style: style)
    }

    // MARK: - 装配

    private func buildSubviews() {
        // 顺序即层级：背板 → 阴影 → 胶囊。后加的在上面。
        addSubview(fadePane)
        addSubview(shadowView)
        addSubview(capsule)

        // 🔴 圆角加在材质层上 —— 半高圆角即胶囊。裁剪一开，胶囊自己的阴影就没了 ⇒ 影子另起一层。
        let capsuleLayer = capsule.layer
        capsuleLayer.cornerRadius = AppMetrics.miniPlayerCornerRadius
        capsuleLayer.cornerCurve = .continuous
        capsule.clipsToBounds = true

        // 色层 + 条子都装进 `contentView`（里面的子视图不会被模糊）。
        tintView.backgroundColor = AppColor.miniPlayerFill
        capsule.contentView.addSubview(tintView)
        capsule.contentView.addSubview(miniBar)

        // 🔴 背板：宽度铺满、高 49 —— 上沿的淡出由它自己的遮罩给。
        // 底边单独建一条，**不绑胶囊**：它跟 tab 走，不是跟迷你条走。
        fadePane.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview()
            make.height.equalTo(AppMetrics.bottomFadeHeight)
        }
        let fadeBottom = fadePane.bottomAnchor.constraint(
            equalTo: safeAreaLayoutGuide.bottomAnchor,
            constant: -AppMetrics.miniPlayerFloatingBottomGap
        )
        fadeBottom.isActive = true
        fadeBottomLift = fadeBottom

        // 🔴 胶囊：底边贴住底部锚点，左右各缩进 15。
        //
        // 锚点**不是**直接"安全区下沿"：iOS 26 的 tab 变成浮动胶囊、不再压着内容算安全区，
        // 安全区下沿退到了 Home 条 —— 直接贴它就会把胶囊压到 tab 上。
        //
        // 做法：**约束只认安全区**，再由 `bottomLift` 这个常量把底边**抬到 tab 顶边**。
        // - iOS 16：tab 压着内容算安全区，两者本来就重合 ⇒ `bottomLift` 恒为 0；
        // - iOS 26：安全区下沿在 Home 条、tab 顶边更高 ⇒ 抬起来那一段；
        // - tab 藏（进二级页）：tab 挪到屏幕外 ⇒ 抬的量算出来是 0，胶囊落回安全区下沿。
        //
        // ⚠️ 为什么不是一个"胶囊 == tabBar.snp.top"的约束：iOS 26 上 tab 不在同一条视图树里
        // （它有自己的容器），跨树接约束会直接抛 `NSLayoutConstraint` 异常、启动就崩。
        // 这条常量是**唯一的桥**，只动一根轴，且由 `updateBottomLift()` 算（见那里）。
        capsule.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(AppMetrics.miniPlayerFloatingInset)
            make.trailing.equalToSuperview().offset(-AppMetrics.miniPlayerFloatingInset)
            make.height.equalTo(AppMetrics.miniPlayerBarHeight)
        }
        // 🔴 底边单独建一条：**只有 `updateBottomLift()` 会改它的 `constant`**。
        let bottom = capsule.bottomAnchor.constraint(
            equalTo: safeAreaLayoutGuide.bottomAnchor,
            constant: -AppMetrics.miniPlayerFloatingBottomGap
        )
        bottom.isActive = true
        capsuleBottomLift = bottom

        // 🔴 阴影整块贴着胶囊 —— 位置只有上面那一处出处。
        shadowView.snp.makeConstraints { make in
            make.edges.equalTo(capsule)
        }

        // 色层铺满内容视图，条子盖在它上面。
        tintView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }

        // 条子贴内容视图顶边与左右；高度由条子自己带着，两处都设会打架。
        miniBar.snp.makeConstraints { make in
            make.top.leading.trailing.equalToSuperview()
        }
    }

    /// 「谁在播」或「歌词」一变就换条子上的内容；进度／扫光另订一条 —— 10Hz，不进 Content。
    ///
    /// ⚠️ "翻译"那一步不在这儿 —— 它归 `MiniPlayerContent`（预览的 peek 也在那儿拼）。
    ///
    /// 🔴 **歌词和标题同一条流**：副标题那一行跟着 `Content` 一起提交，
    /// 否则"标题换了、词还没到"那一拍会被画出来（屏幕上是「先艺人、再歌词」地闪）。
    private func bindMiniBar() {
        Observable.combineLatest(playManager.state, lyrics.snapshot)
            .map { [weak self] state, snapshot -> MiniPlayerBar.Content in
                guard let self else { return .notPlaying }
                let previous = self.playManager.peekPreviousTrack()
                let next = self.playManager.peekNextTrack()
                return MiniPlayerContent.from(
                    state,
                    previous: previous,
                    previousSubtitle: self.subtitleText(of: previous),
                    next: next,
                    nextSubtitle: self.subtitleText(of: next),
                    lyrics: snapshot
                )
            }
            .distinctUntilChanged()
            .subscribe(onNext: { [weak self] content in
                guard let self else { return }
                // 换行那一拍要按当前位置画一帧 —— 暂停时也一样（拖到中间换行不能画成没唱）。
                self.miniBar.show(content, at: self.playManager.currentPosition)
            })
            .disposed(by: disposeBag)

        Observable.combineLatest(playManager.state, playManager.position)
            .map { MiniPlayerContent.progress(from: $0, elapsed: $1) }
            .distinctUntilChanged()
            .subscribe(onNext: { [weak self] progress in
                self?.miniBar.show(progress)
            })
            .disposed(by: disposeBag)

        // 扫光推进：条子上的当前行由 `Content` 定，这里只管"画到哪儿"。
        Observable.combineLatest(playManager.state, playManager.position)
            .subscribe(onNext: { [weak self] state, position in
                self?.miniBar.advanceLyric(to: position, isActuallyPlaying: state.isActuallyPlaying)
            })
            .disposed(by: disposeBag)
    }

    // MARK: - 预览首句

    /// 某一首在**副标题那一行会显示什么** —— 滑动预览那侧用。
    ///
    /// 🔴 口径和正主那一侧一致：**有首句就摆首句，没有就摆艺人**。
    /// 颜色不靠"这是预览侧"去猜，靠**这段字会不会被扫光**：
    /// 行级首句 → `.linePreview`（唱色，整句出现即"已唱"，没有部分唱的状态）；
    /// 逐字首句 → `.karaokePreview`（未唱色，这一侧一个字都还没唱）；
    /// 没词 → `.credit`（艺人，唱色）。
    /// 猜位置的话，切过去就会看见"同一行字先暗一下再亮"。
    /// 只取"第一句非空的行"，不是"第一行"：行表开头常是空行（前奏 / 曲名行），
    /// 拿第一行会摆出空串。
    /// 🔴 **缓存带着原文比对**：原文没变才用旧首句（`Content` 每换一行都要重算，
    /// 不缓存等于每句读两次库）；变了就现算 —— 编辑 / 换源 / 清空都自动生效。
    /// 🔴 **艺人现取、不进缓存**：改标签时歌词原文没变，缓存键对不上艺人，
    /// 拼进缓存就会陈旧；在返回处拼，改完立刻生效。
    private func subtitleText(of track: Track?) -> MiniPlayerBar.Content.StaticText? {
        guard let track else { return nil }
        let source = LyricsSourcePolicy.text(
            for: track,
            lyrics: try? library.lyrics(for: track.id)
        ) ?? ""
        let first: FirstLine?
        if let cached = firstLineCache[track.id], cached.source == source {
            first = cached.first
        } else {
            let lines = LyricsParser.parse(source)
            if let index = MiniPlayerContent.firstDisplayableLineIndex(in: lines) {
                // 会不会被扫，和正主**同一个判据** —— 不另写一套"有没有 syllables"。
                first = FirstLine(
                    text: lines[index].text,
                    willSweep: !KaraokeSweepPolicy.segments(of: lines[index]).isEmpty
                )
            } else {
                first = nil
            }
            firstLineCache[track.id] = (source: source, first: first)
        }
        if let first {
            return first.willSweep
                ? MiniPlayerBar.Content.StaticText.karaokePreview(first.text)
                : MiniPlayerBar.Content.StaticText.linePreview(first.text)
        }
        return MiniPlayerBar.Content.StaticText.credit(track.artistLine)
    }
}

// MARK: - 背板

/// 底面那条**向上淡出**：一个渐变层，一次成型。
///
/// ## 为什么只有一层
///
/// 这条背板只回答一个问题：*下沿那个颜色由谁给*。答案只能是标签栏那格的同一个令牌
/// `AppColor.bottomSheetBackground`。所以整块背板 = **这一种颜色，按余弦曲线从全透明升到全实**：
/// 透明处露出页面，实色处接上标签栏，中间由曲线本身完成过渡。
///
/// 这里曾经还压着一层 `UIVisualEffectView`（想把内容"糊掉"）。它既不是必需的，也有害：
/// 材质按自己的配方出颜色（浅色恰好是 247 对上了，深色出 33 而标签栏是 19），
/// 于是下沿颜色不再由令牌说了算 —— 表现为深色下一条比标签栏亮的横带。
/// 想去掉它只能再压一层同色渐变去盖，等于同一个渐变画两遍。**病根是那一层，不是盖法。**
///
/// Salt 做的也是同一件事：`-[_LNPopupBarBackgroundMaskView drawRect:]` 把材质按余弦遮罩淡出，
/// 末端取的是条子自己的背景色，而不是"材质渲出来的颜色再被盖一次"。
///
/// ## 数值
///
/// 跨度 49pt（`AppMetrics.bottomFadeHeight`）；停点 24 段余弦，出自
/// `-[_LNPopupBarBackgroundMaskView init]`（反编译见 `SaltPlayer_条子遮罩反编译.txt`）；
/// 末端实色 = 页面量到的 247 / 19，与标签栏那一格逐值相同。
final class BottomFadePane: UIView {

    /// 本视图的 `layer` 就是那条渐变（不再单开子层，也就没有"谁压谁"）。
    override class var layerClass: AnyClass { CAGradientLayer.self }

    private var rampLayer: CAGradientLayer { layer as! CAGradientLayer }

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        rampLayer.startPoint = CGPoint(x: 0.5, y: 0)
        rampLayer.endPoint = CGPoint(x: 0.5, y: 1)
        rampLayer.locations = Self.rampLocations
        applyColors()
    }

    required init?(coder: NSCoder) {
        assertionFailure("界面全部用代码搭，不会从 xib / storyboard 解档")
        return nil
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        applyColors()
    }

    /// **余弦缓动**的停点：24 段，`alpha = (1 − cos(π·t)) / 2`。
    ///
    /// 出处：Salt 的 `-[_LNPopupBarBackgroundMaskView init]` —— 它不用两点线性渐变，
    /// 而是 24 个等距停点，颜色按 `(cos(πt) − 1) * −0.5` 在 clear→white 之间插值。
    ///
    /// ⚠️ 为什么非要照它：线性在上端有固定斜率，滚动的内容到那儿会"忽然出现"；
    /// 余弦在 t=0 处斜率为 0，是"从看不见慢慢有一点点"。末尾再补一个 `1.0` 停点：
    /// 余弦曲线最后一段只有 0.958，补满才不会在标签栏顶边留一丝透。
    private static let rampLocations: [NSNumber] = {
        var out: [NSNumber] = (0..<24).map { NSNumber(value: Double($0) / 24.0) }
        out.append(NSNumber(value: 1.0))
        return out
    }()

    /// 色值只有一处出处：`bottomSheetBackground`，跟标签栏那一格同一个令牌。
    ///
    /// ⚠️ `CAGradientLayer` 收 `CGColor`，**不跟动态色自动翻** —— 深浅切换得自己重给一次。
    private func applyColors() {
        let sheet = AppColor.bottomSheetBackground.resolvedColor(with: traitCollection)
        rampLayer.colors = Self.rampLocations.map {
            sheet.withAlphaComponent(CGFloat(Self.rampAlpha(at: $0.doubleValue))).cgColor
        }
    }

    /// 停点 t 处的透明度：`(1 − cos(πt)) / 2`（t ∈ [0, 1]）。
    private static func rampAlpha(at t: Double) -> Double {
        (1 - cos(.pi * min(max(t, 0), 1))) / 2
    }
}

// MARK: - 胶囊阴影

/// 阴影专用视图 —— 唯一职责是画那圈贴着胶囊的实影。
///
/// 🔴 必须是**独立视图**：胶囊为了圆角开了 `clipsToBounds`，
/// 它自己的 `layer.shadow` 会被一起裁掉；画在不裁剪的兄弟层上才看得见。
/// 路径每次布局都跟着自己的 bounds 重算 ⇒ 条高 / 缩进改了不用再改这里。
private final class CapsuleShadowView: UIView {

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        // 🔴 纯装饰层，不参与事件。
        // 它跟胶囊同框、又住在标签栏**之上**（底部块现在在标签栏上面），
        // 开着交互就是一个"看不见的手"在胶囊上方接点击。
        isUserInteractionEnabled = false
        layer.masksToBounds = false
        layer.shadowColor = AppColor.shadow.cgColor
        layer.shadowOpacity = AppMetrics.miniPlayerShadowOpacity
        layer.shadowRadius = AppMetrics.miniPlayerShadowRadius
        layer.shadowOffset = AppMetrics.miniPlayerShadowOffset
    }

    required init?(coder: NSCoder) {
        assertionFailure("界面全部用代码搭，不会从 xib / storyboard 解档")
        return nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = UIBezierPath(
            roundedRect: bounds,
            cornerRadius: AppMetrics.miniPlayerCornerRadius
        ).cgPath
    }
}
