import RxSwift
import UIKit

/// 每个 tab 各自的**导航容器** —— 一条导航栈，外加"进二级页时谁让位"这档子事。
///
/// ## 它现在**不管**底部那一块了
///
/// 迷你条、背板、胶囊、阴影**都不在这儿** —— 它们住在标签栏容器上（`BottomChromeView`）。
/// 原因只有一条：胶囊的**影子要落在标签栏那一格上**，那就必须压在标签栏之上；而标签栏只属于
/// 标签栏容器。住在这条导航栈里时，胶囊和标签栏是兄弟、标签栏排在后 ⇒ 影子下半圈永远被盖掉。
///
/// ⚠️ 这一段历史别弄丢：上一版**故意**把条子挂到每条导航栈上，是为了避开
/// `FB24250687`（iOS 26 标签栏在转场里被量宽，标题截成 `…`）。当时的问题是"手算 frame、
/// 转场里强制排整棵树"。**搬回去不是把旧做法搬回来** —— 新结构全程走约束、
/// 转场里一行布局都不排，那条前提守住了。
///
/// ## 导航栏外观仍归基类
///
/// 这一层不设导航栏外观（`宪法.md` §二：唯一出处是 `AppNavigationController`）。
/// 档位从 `init` 传进来 —— 谁建栈、谁说自己要哪一档。
///
/// ## 让位
///
/// 让位**只写页面**，绝不写容器：容器自己是 `safeAreaLayoutGuide` 的提供方，
/// 给自己加底边距等于把整条栈的安全区撑高，底部那一块跟着往上跑。
final class MiniBarNavController: AppNavigationController {

    /// 装配层只用 `AppNavigationController` 的构造器建栈 —— 底部那几样依赖不再经过这里。
    ///
    /// ⚠️ **必须显式转一次手**：这个类写了 `required init?(coder:)`，属于自有指定构造器，
    /// Swift 就不再自动继承基类那个 `init(rootViewController:surface:)`。
    ///
    /// ⚠️ `surface` **必须给**（基类就没有默认值）：导航栏外观归基类，这一层不设 ——
    /// 不给就编译不过；该给哪一档是**建栈的人**（`MainTabBarController`）的事。
    override init(rootViewController: UIViewController, surface: NavigationSurface) {
        super.init(rootViewController: rootViewController, surface: surface)
    }

    required init?(coder: NSCoder) {
        assertionFailure("界面全部用代码搭，不会从 xib / storyboard 解档")
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // ⚠️ **根页面不给让位**。
        //
        // 给页面设底边距**只有一处**：`pushViewController` 里给**被推的那一页**设。
        // 建根页面那一步（`initWithRootViewController:`）从来没被设过 ——
        // 根页滚到最底时，最后一截内容会落在底部那一块底下（表格也是"四边贴满"、
        // 底部统计是 45 高的 `tableFooterView`，结构一样）。
        //
        // 下面这行是**备用写法**，已按代码标准 4 登记进
        // `架构与目录规范.md` 的「已知备用代码清单」——**现在没人调它**：
        //     applyBottomInset(to: topViewController)
        // 只在实机验出"根页最后一行 / 统计条被压住"时才放开；用或不用，结论一出就删这一行。
    }

    // MARK: - 进 / 退二级页

    /// 推一页进来 —— 只做两件：藏标签栏、给新页让位。
    /// ⚠️ **这个重写里不排任何布局**：位置全交给约束和系统改安全区。
    override func pushViewController(_ viewController: UIViewController, animated: Bool) {
        // ① 藏标签栏：**必须在 `super` 之前设** —— 这个开关是给**转场**用的，
        //    转场一开始系统就把"要不要藏标签栏"决定完了，晚了设不生效（实机验过）。
        //    ⚠️ 根页面不走这儿（它是 `init` 给的），所以标签栏照常显示。
        if !viewControllers.isEmpty {
            viewController.hidesBottomBarWhenPushed = true
        }

        // ② 给**被推的这一页**让位（不是给容器、更不是给导航控制器自己）。
        //    ⚠️ **底部那块正藏着就不设**：让位那一格正对着系统工具条，多留一块就是空白。
        //    藏没藏问宿主 —— 状态在宿主那一边，这里不留第二份。
        if !isBottomBlockHidden {
            applyBottomInset(to: viewController)
        }

        super.pushViewController(viewController, animated: animated)
    }

    // MARK: - 让位

    /// 给**页面**加底部让位那一格 —— 只动这个页面的 `additionalSafeAreaInsets`。
    ///
    /// 🔴 **只写页面，绝不写容器自己**：容器是安全区的提供方，给自己加底边距等于把整条栈的
    /// 安全区撑高，底部那一块会跟着往上跑（这就是"条子整体高出一截"的来历）。
    ///
    /// ⚠️ 幂等：`additionalSafeAreaInsets` 是**绝对值**不是累加，重复调只是同一个值再设一次。
    private func applyBottomInset(to page: UIViewController) {
        page.additionalSafeAreaInsets.bottom = AppMetrics.miniPlayerBarHeight
    }

    // MARK: - 查询

    /// 🔴 **标签栏此刻该不该露出来 —— 全 App 唯一判据。**
    ///
    /// 栈里只剩根页 ⇒ 露；推进了二级页 ⇒ 藏。
    /// 这条规则本来就写在 `pushViewController` 里（被推的页一律 `hidesBottomBarWhenPushed = true`），
    /// 现在把同一个事实收成这一处：宿主读它决定底部块落点，**不再自己拿 `count == 1` 算一遍**。
    /// 一处判据 ⇒ 以后 push / pop 的规则变了，只有这里要改，不会出现"动作改了、落点没跟上"。
    var isTabBarVisible: Bool { viewControllers.count == 1 }

    /// 底部那块藏没藏 —— 宿主是顺父链最近的 `MiniBarHosting`（正常就是标签栏容器）。
    ///
    /// ⚠️ 只读、不缓存：缓存就要跟宿主的开关同步，那就成了两份状态。
    private var isBottomBlockHidden: Bool {
        (tabBarController as? MiniBarHosting)?.isBottomBlockHidden ?? false
    }
}
