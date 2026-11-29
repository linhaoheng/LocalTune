import SnapKit
import UIKit

/// 底部两个 Tab 的容器：**歌曲** / **歌单** —— 标签栏本体 **＋** 底部那一整块。
///
/// ## 层级：底部块在标签栏**上面**，靠 `zPosition` 钉住
///
/// 🔴 胶囊的影子要落在**标签栏那一格**上 ⇒ 这一块必须在标签栏之上，否则影子被挡死
/// （tab 现在是不透明实色，挡得干干净净；备份里看得见是因为那时 tab 透明）。
///
/// 🔴 **子视图顺序靠不住**：系统在 push / pop 转场里会重排标签栏
/// （`hidesBottomBarWhenPushed` 的显隐就是靠这个做的）。实测：刚打开时这一块在标签栏上面、
/// 影子覆盖 tab；**进一次详情页再出来，顺序就反过来了**。所以层级用 `layer.zPosition = 1` 定，
/// 不靠 `addSubview` 的先后 —— **层级是属性，不是动作**。
///
/// 🔴 它**不会盖住 tab**：背板和胶囊的下沿都停在标签栏**顶边**（`updateBottomLift()`
/// 把胶囊底边钉在 `tabBar.frame.minY`），两者都画在 tab 之上、与 tab 不重叠；
/// 只有阴影向外扩那一点点落在 tab 上 —— 那正是要的效果。
///
/// ⚠️ 别拿第十四轮吓自己：那次不是 `zPosition` 的错，是拿 `tabBar.subviews` 猜
/// "看得见的玻璃"、量出的顶沿落在标签栏内部，背板压进了 tab。猜法早就删了。
///
/// 效果出处见映射文档 §1（底部容器那一节）：
///
/// - 两个 tab，选中和未选中**用同一个图标**
/// - 标签栏**自己铺底**（`AppColor.bottomSheetBackground`），跟底部那一块用同一个令牌，两段接成一整块
/// - 选中色 `accent`、未选中 `subtitle`
/// - 转屏权限**跟着当前选中的那一页**，容器自己不拍
/// - 迷你条**一直显示**（没歌在播时写着「未在播放」），只有进多选模式才藏
/// - 点迷你条 → 当前 tab 的 `AppRouter.presentNowPlaying`；**无当前曲时门闩直接 return**
///
/// ## 底部那一块为什么住在这儿
///
/// 胶囊的影子要落在**标签栏那一格**上 ⇒ 它必须画在标签栏之上，而标签栏只属于容器。
/// 具体三层与几何全在 `BottomChromeView`，这里只负责**建它、铺满、钉层级**。
///
/// ⚠️ 中间有一版把条子放进每条导航栈（`MiniBarNavController`）。搬回来的理由是
/// **条子全 App 一份**（切 tab 不换实例、依赖只给一次），**不是"影子被盖"** ——
/// 兄弟顺序用 `layer.zPosition` 就能定，跟住在哪一层无关（这一点第十九轮才理清）。
/// 搬回来也不是把"手算 frame"那套搬回来 —— 新结构全程约束、转场里一行布局不排
/// （守住 `FB24250687` 的前提）。
///
/// **代价（认了）**：条子重新变成**全 App 一份**，切 tab 不会换实例。
final class MainTabBarController: UITabBarController {

    /// 服务容器 —— 页面要用的服务**从这里往下发**（页面自己不摸全局，见 `AppServices` 的说明）。
    private let services: AppServices

    /// 每个 tab 的 Router —— **顺序跟 `viewControllers` 一一对应**。
    ///
    /// 底部那块是全局一份，点条子时要问"现在在哪条栈上" ⇒ 得留下这份索引。
    private var routers: [AppRouter] = []

    /// 底部那一整块（背板 + 胶囊 + 阴影）。在 `viewDidLoad` 里建 —— 它要盖在标签栏之上。
    private var bottomChrome: BottomChromeView?

    init(services: AppServices) {
        self.services = services
        super.init(nibName: nil, bundle: nil)
        setupTabs()
        setupTabBarAppearance()
    }

    required init?(coder: NSCoder) {
        assertionFailure("界面全部用代码搭，不会从 xib / storyboard 解档")
        return nil
    }

    // MARK: - 转屏

    /// 转屏权限**由当前选中的页决定** —— 容器自己不定规矩。
    ///
    /// 例：以后播放页要支持横屏，它自己在那一页重写就行，不用回来改这里。
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        selectedViewController?.supportedInterfaceOrientations ?? .portrait
    }

    // ⚠️ 这里**没有**覆写 `shouldAutorotate`（那意思也是"跟着当前页"）——
    // 它在 iOS 16 就被废弃、被系统忽略了（编译会给一条黄警告），而我们最低正好是 iOS 16。
    // iOS 16 起「转不转」只看 `supportedInterfaceOrientations` 这一个。
    //
    // 留给以后的：哪个页的转屏权限要是跟别的页**不一样**（比如播放页横屏、其余竖屏），
    // 切到它的时候要主动调一次 `setNeedsUpdateOfSupportedInterfaceOrientations()`——
    // iOS 16 起系统不保证每次都重新问一遍。现在两个 tab 都是竖屏，没有这个需求。

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        installBottomChrome()
    }

    /// 布局后把"标签栏在不在"交给底部块，由它重算位置。
    ///
    /// 🔴 位置必须跟着每次布局重算：切 tab 会重建标签栏内部视图，
    /// 那一两帧的几何是中间态，只在转场回调里算一次会把错值留在屏幕上。
    /// （层级不在这里 —— 建的时候定一次，见 `installBottomChrome()`。）
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        syncBottomChrome()
    }

    /// 把"标签栏在不在"交给底部块 —— 这里只**转手**，不自己判。
    ///
    /// 🔴 判据只有一处：`MiniBarNavController.isTabBarVisible`（栈里只剩根页）。
    /// 原来这里写 `(stack?.viewControllers.count ?? 1) == 1` 是**第二份判据** ——
    /// 同一条规则两个写法，push 那边一改这边就漏。现在只读它那一个。
    ///
    /// ⚠️ 这里**只传一个布尔**，不排布局、不量按钮、不动 tabBar 的 frame
    /// ⇒ 不碰 `FB24250687` 那个"转场里量标题宽度"的时机。
    private func syncBottomChrome() {
        guard let bottomChrome else { return }
        // 只做一件事：把判据转给底部块，让它重算位置。
        // 层级不在这里 —— 建的时候加在标签栏上面，之后不再动（见 `installBottomChrome()`）。
        let stack = selectedViewController as? MiniBarNavController
        bottomChrome.setTabBarVisible(stack?.isTabBarVisible ?? true)
    }

    // MARK: - 私有

    /// 建底部那一整块、铺满、挂到最前。
    ///
    /// 🔴 三层结构（背板 / 胶囊 / 阴影）全在 `BottomChromeView` 里 —— 这里只管挂上去。
    /// 🔴 几何**全交给约束**（满屏铺开，内部只改自己那根常量）：
    /// 标签栏在不在由 `syncBottomChrome()` 在每次布局后告知，不强制排别人的布局。
    private func installBottomChrome() {
        // ⚠️ 闭包里用 `weak` 抓（`services` 是个结构体持有引用，`playManager` 是类）：
        //    这几个闭包住在条子的实例里、条子住在这一块里、这一块住在本容器里 ——
        //    强引用会转成环，容器永远不释放。
        let playManager = services.playManager

        let chrome = BottomChromeView(
            tabBar: tabBar,
            playManager: playManager,
            // 副标题那一行歌词 —— 取"现在唱到第几句"。
            lyrics: services.lyricsManager,
            // 滑动预览那一侧的歌词首句 —— 要按 id 去库里读一次。
            library: services.library,
            artworkProvider: AppArtwork.image,
            // 点整条 = 弹播放页。**跳转只能从 Router 出去**，所以问"当前那条栈"要 Router。
            onTapMiniBar: { [weak self] in self?.currentRouter?.presentNowPlaying() },
            // 播放 / 暂停 —— 接到播放器。
            onTogglePlayPause: { [weak playManager] in playManager?.togglePlayPause() },
            // 下一首 —— 走到最后一首它什么都不做（队列里确实没有下一首）。
            onPlayNext: { [weak playManager] in playManager?.playNext() },
            // 上一首 —— 迷你条左右滑触发；队首顺序播放时它什么都不做。
            onPlayPrevious: { [weak playManager] in playManager?.playPrevious() }
        )

        // 🔴 **加在标签栏上面，并用 `zPosition` 钉住。**
        //
        // 胶囊的影子要落在**标签栏那一格**上 ⇒ 这一块必须在标签栏之上。
        // tab 现在是不透明实色，住下面的话影子被挡得干干净净（备份里能看见，
        // 是因为那时 tab 透明）。
        //
        // 🔴 **为什么不能只靠 `addSubview` 的顺序**：系统在 push / pop 转场里会重排标签栏
        // （`hidesBottomBarWhenPushed` 的显隐就是靠这个做的）。实测：刚打开时这一块在标签栏
        // 上面、影子覆盖 tab；**进一次详情页再出来，顺序就反过来了**，变成标签栏盖住影子。
        // 子视图顺序会被系统改，`zPosition` 不会 —— 层级是属性，不是动作。
        //
        // ⚠️ 别拿第十四轮吓自己：那次不是 `zPosition` 的错，是当时用 `tabBar.subviews`
        //    猜"看得见的玻璃"、量出的顶沿落在标签栏内部，背板压进了 tab。猜法早就删了。
        //
        // 🔴 **它不会盖住 tab**：背板和胶囊的下沿都停在标签栏**顶边**
        // （`updateBottomLift()` 把胶囊底边钉在 `tabBar.frame.minY`），两者都画在 tab 之上、
        // 与 tab 不重叠；只有阴影向外扩那一点点落在 tab 上 —— 那正是要的效果。
        view.addSubview(chrome)
        chrome.layer.zPosition = 1
        chrome.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        bottomChrome = chrome
        syncBottomChrome()
    }

    /// 当前选中的那条栈的 Router —— 点条子时用它跳转。
    ///
    /// ⚠️ `selectedIndex` 在装载期间可能越界（`NSNotFound`），所以先夹一下再取。
    private var currentRouter: AppRouter? {
        guard routers.indices.contains(selectedIndex) else { return nil }
        return routers[selectedIndex]
    }

    private func setupTabs() {
        // ⚠️ **每个 tab 各有一个 Router** —— Router 绑的是"一条导航栈"，
        // 而两个 tab 是两条互不相干的栈。
        //
        // 顺序上有个绕不开的环：栈要等根页面造好才能造，而根页面要拿到 Router ——
        // 所以先建 Router、由它造出根页面和栈，最后再把栈绑回 Router。
        let songsRouter = AppRouter(services: services)
        let songs = makeTab(
            router: songsRouter,
            root: songsRouter.makeSongsViewController(),
            title: "歌曲",
            symbol: "music.quarternote.3"
        )
        songsRouter.attach(to: songs)

        let playlistsRouter = AppRouter(services: services)
        let playlists = makeTab(
            router: playlistsRouter,
            root: playlistsRouter.makePlaylistsViewController(),
            title: "歌单",
            symbol: "music.note.list"
        )
        playlistsRouter.attach(to: playlists)

        viewControllers = [songs, playlists]
        // ⚠️ 索引必须跟 `viewControllers` 同序 —— `currentRouter` 就靠这个下标取。
        routers = [songsRouter, playlistsRouter]
    }

    /// 造一个 tab —— **一条导航栈，外加它自己的 tab 项**。
    ///
    /// 底部那几样依赖（播放器、取封面、三个动作）**不再经这里**：那一块是全局一份，
    /// 建在 `installBottomChrome()` 里。这一层只负责"这条栈穿哪一档皮"。
    private func makeTab(
        router: AppRouter,
        root: UIViewController,
        title: String,
        symbol: String
    ) -> MiniBarNavController {
        let nav = MiniBarNavController(
            rootViewController: root,
            // 🔴 **这条栈穿哪一档皮，在这儿说**（`宪法.md` §二：导航栏外观的唯一出处是
            // `AppNavigationController`，档位由**建栈的人**声明）。两个 tab 都是普通页面栈 ⇒ `.page`。
            surface: .page
        )
        // 🔴 转场**一开始**就要告诉底部块"标签栏还在不在" —— 等 `viewDidLayoutSubviews`
        // 可能慢半拍，等 `didShow` 要等动画走完（"详情页条子要等一下才落下"）。两条栈都挂上。
        nav.delegate = self

        // 选中和未选中**用同一个图标**（见文件顶上那份效果出处）。
        nav.tabBarItem = UITabBarItem(
            title: title,
            image: UIImage(systemName: symbol),
            selectedImage: UIImage(systemName: symbol)
        )
        return nav
    }

    private func setupTabBarAppearance() {
        let appearance = UITabBarAppearance()
        // 🔴 **标签栏自己铺底**，而且**只用 appearance 这一条路**：
        // `configureWithOpaqueBackground()` 把材质清成 nil、只留纯色，
        // 底色由 `appearance.backgroundColor` 给。一件事一个机制，没有第二处。
        //
        // 🔴 为什么不用 `tabBar.backgroundColor`：那是另一套机制（视图底色），
        // 只有在 appearance 恰好透明时才看得见 —— 两个机制管同一件事、靠条件让路。
        // 一旦有人把 appearance 改成不透明，那个底色就静默失效。
        //
        // 🔴 为什么不用 `configureWithTransparentBackground()`（备份的写法）：
        // 备份里标签栏能透明，是因为当时导航容器的玻璃背板一直延伸铺到屏幕底、
        // 替它垫住了这一格。现在底部块搬到了标签栏容器、没有那层玻璃
        // ⇒ 标签栏必须自己画。
        //
        // ⚠️ `UITabBarAppearance()` 默认是 `configureWithDefaultBackground()`（带材质），
        //    和上面这个"只有纯色"是**两个状态** —— 别只设 `backgroundColor` 就以为配好了。
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = AppColor.bottomSheetBackground
        // 顶边那条发丝线**关掉**：胶囊贴住 tab，那条线夹在中间反而多一道分界。
        // 分界由背板的下沿 + 胶囊的阴影勾出来，不靠线。
        appearance.shadowColor = .clear

        // 选中 / 未选中两个颜色各一处出处，appearance 和 tabBar 自己的 tint 都用它们。
        let selectedColor = AppColor.accent
        let normalColor = AppColor.subtitle

        appearance.stackedLayoutAppearance.normal.iconColor = normalColor
        appearance.stackedLayoutAppearance.normal.titleTextAttributes = [.foregroundColor: normalColor]
        appearance.stackedLayoutAppearance.selected.iconColor = selectedColor
        appearance.stackedLayoutAppearance.selected.titleTextAttributes = [.foregroundColor: selectedColor]

        // 两个都要设：`scrollEdgeAppearance` 管"内容顶到边缘时"的样子，
        // 只设 `standardAppearance` 的话，列表滚到顶会突然冒出一层底色。
        tabBar.standardAppearance = appearance
        tabBar.scrollEdgeAppearance = appearance

        // 这两行是给系统自己的那部分（比如某些转场）兜底，跟上面的 appearance 一致。
        tabBar.tintColor = selectedColor
        tabBar.unselectedItemTintColor = normalColor
    }
}

// MARK: - 让路

extension MainTabBarController: MiniBarHosting {

    /// 藏 / 放**底部那一整块** —— 进多选时给系统工具条腾地方。
    ///
    /// ⚠️ 整块收（背板 + 胶囊 + 阴影）：只收胶囊会留下半张淡出的模糊片。
    /// 这是**既有决定**（用户已确认），胶囊化后行为不改。
    /// ⚠️ 跟**让位无关**：那一格照旧让着 —— 收掉反而会让工具条压住列表最后一行。
    func setBottomBlockHidden(_ hidden: Bool) {
        bottomChrome?.isBottomBlockHidden = hidden
    }

    /// 底部那块藏没藏 —— 状态**只在这一处**，进二级页要不要让位就靠它（见 `MiniBarNavController`）。
    var isBottomBlockHidden: Bool {
        bottomChrome?.isBottomBlockHidden ?? false
    }
}

// MARK: - 转场开始

extension MainTabBarController: UINavigationControllerDelegate {

    /// push / pop（含手势返回）**一开始**就同步底部块。
    ///
    /// 🔴 用 `willShow` 不用 `didShow`：`didShow` 是转场**走完**才来，胶囊要等动画结束才动，
    /// 就是"进详情页要等一下才落下"。`willShow` 来的时候导航栈**已经改好了**
    /// （push 的页已入栈、pop 的页已出栈），读到的就是转场后的真值 ⇒ 立刻落下 / 抬起。
    ///
    /// ⚠️ 这里只改**自己那根约束的常量**，不 `layoutIfNeeded`、不碰 tabBar 的 frame。
    /// 老版本在 `willShow` 里排整棵树才踩到 `FB24250687`；这里没有那个动作。
    func navigationController(
        _ navigationController: UINavigationController,
        willShow viewController: UIViewController,
        animated: Bool
    ) {
        syncBottomChrome()

        // 🔴 边缘滑到一半松手 ⇒ 这次转场被**取消**，上面那次同步就不作数了。
        // 表现：迷你条跟着"要回根页"升上去，松手回弹后标签栏还在，条子却留在上面不下来。
        // 转场协调器的收尾回调是 UIKit 给"取消"留的正式出口（`context.isCancelled`）：
        // 收尾时栈已经定下来，这时再同步一次最准 —— 这条路子是备份里验证过的写法。
        _ = navigationController.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] context in
            guard context.isCancelled else { return }
            self?.syncBottomChrome()
        }
    }
}
