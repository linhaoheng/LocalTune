import AVFAudio
import Foundation

/// 音频会话 —— 🔴 **全工程只有这一个地方碰 `AVAudioSession`。**
///
/// 它**只管执行**：「该不该还」「要不要换硬件率」是 `Decisions/AudioSessionPolicies`
/// 算好的（那边是纯函数、能单测），这里只剩"把结论落到系统上"。
///
/// 🔴 同一个决定**不许有两处实现** —— 一处「看条件才配」、一处「无条件配」
/// 于是从不同入口进来行为不一样。现在执行只有一处。
///
/// ⚠️ **不做这件事的后果是听得见的**：系统默认类别会尊重静音开关 ⇒
/// 静音键拨下去，歌就没声了。
///
/// ## 换出口（`routeChangeNotification`）
///
/// 系统换音频出口（拔耳机 / 蓝牙断开 / 被抢到通话档 / AirPlay 回本机）时，
/// **只有这里**订那条通知，把系统那份 `userInfo` 收成一份**值**（`AudioRouteChangeFacts`）交给外面。
/// 「该不该暂停 / 重抢 / 续播 / 重建」是**判断**（`Decisions/AudioRoutePolicies.swift`），不在这里做 ——
/// 这里只负责「读会话对象 → 值」，一个暂停令都不下。
///
/// 🔴 它同时记**出口指纹**（`lastOutputFingerprint`）喂 `outputsActuallyChanged`：
/// 判断层靠它分「真的换了硬件」和「无效抖动」，不然后者也会让我们白断一次音。
/// ⚠️ **不是每条通知都记指纹** —— 只有我们认的那三种 reason 记（见 `AudioRouteChangeReason`）。
///
/// ## 打断通知（`interruptionNotification`）—— 2026-11-12 起**订**
///
/// 原先"不订"的三条理由里，第 2 条**不成立**：SFB 只在 `.ended` 带 `shouldResume` 时
/// 才报「在播」，不带时**一声不吭** —— 我们于是分不出「系统不许续」和「还没结束」。
/// （当年为此补过一条「回前台 ＋ 别的 App 没在放」的替身判据，**2026-11-24 已删**：
/// 替身会变真 —— 抖音占着时挡住一次，抖音被系统挂起后立刻就放行，等于自己开声。
/// 理由见 `docs/设计/播放中断与恢复设计.md` §11.6。）
///
/// 现在补上这一位，但**只读事实、不做判断**：
///
/// - 这里把 `.ended` 的 `shouldResume` 收成一个 `Bool` 交出去；
/// - **该不该续**在 `PlayManager.handleInterruptionEnded`（票 + 同一首 + 这一位）；
/// - `.began` **不处理** —— 票由「引擎在播时报停」压（`PlaybackHolds.noteInterruptionPause`），
///   那条比通知更接近事实；多一个压票的地方就是第二个真相。
///
/// ⚠️ 与 SFB 内部那条观察**并存**：它管引擎，我们管票；冲突由"票 ＋ 同一首"挡住
/// （换歌 `clearAll`、用户暂停销票）。
/// 落地规格与真值表见 `docs/设计/播放中断与恢复设计.md`；缺口对账见
/// `docs/设计/播放器能力对账.md` §一 B。
///
/// ## 媒体服务重启（`mediaServicesWereResetNotification`）
///
/// 媒体服务进程（`mediaserverd`）崩了又起，系统会发这条通知 —— **手里所有音频对象全部作废**
/// （`AVAudioEngine` / 节点 / 会话），表现出来是「彻底没声」且**不自愈**：那条「停」的回调
/// **根本不来**（对象已经死了，谁回调你）。**只有这里**订它，收成一个**不带值**的回调。
///
/// 🔴 **只订 `reset`，不订 `lost`**：`lost` ＝ 服务已经没了、**还没回来**；只有 `reset` 之后
/// 才**建得出来**音频对象。在 `lost` 上丢对象 / 重造 / 起播 ＝ 对着一个不存在的服务建对象
/// （`AVAudioEngine` 建不出来 ⇒ SFB `throw std::runtime_error`，从 ObjC++ 边界抛出来是**崩溃**）。
/// 出处：Apple **QA1749**「Most applications only need to respond to the later reset notification」。
///
/// ⚠️ **这里只「观察到」（收成一句不带值的回调）** —— 「丢死对象 / 重造 / 要不要接着放」
/// 全不在这儿。别在这儿下任何播放的令。
/// 接线在 `PlayManager.init`（旁边就是 `startObservingRouteChanges` 那根线）。
///
/// ## 硬件采样率（`setPreferredSampleRate`）—— 2026-11-19 起**有**
///
/// 引擎按**解码器产出的格式**出声（44.1k 的文件就是 44.1k），会话却是上一次协商好的硬件率
/// （常常 48k）⇒ 中间那道重采样的转换**一直在**。插拔耳机正好让硬件换档，这道转换立刻变贵。
///
/// 两条参考实现都做、我们此前一处都没有：
/// - 伪代码 `AudioPlayer412_pseudo.c:1014874`：`connect:to:format:` 之后立刻用**刚连上的
///   那个格式的率**去设；`oneplayer5_ida_pseudo.c:592214` 同一处逻辑；
/// - primuse `Services/Audio/AudioSessionManager.swift:116`（`setPreferredSampleRate`，
///   注释「避免 CoreAudio 重采样（44.1 → 48 这种）」）；Cosmos
///   `PlayerEngine.swift:4794–4832`（`configureAudioSession(for:)`，四条前提）。
///
/// 落点：`AppServices` 把 `playerService.onConnectOutcome` 那条连线结果同时喂给
/// `alignHardwareSampleRate(to:)` —— 它只在**引擎连上那一刻**才拿得到真值，早一步没有、
/// 晚一步就已经在重采样了。
///
/// ## 线程
///
/// **全在主线程**：通知观察挂在主队列上（`queue: .main`），所以回调、`routeChangeHandler`、
/// 观察句柄都在主线程读写，不需要锁。`prepareForPlayback()` / `alignHardwareSampleRate(to:)`
/// 也由主线程调（`PlayManager` / 装配层）。
///
/// 🔴 这一句现在**由编译器看着**（整个类 `@MainActor`）—— 以前它只是句注释。
/// 三条观察的「挂 / 摘」是这条规矩里唯一要绕一下的地方，绕法见各自的调用点
/// （观察块里 `MainActor.assumeIsolated`、`deinit` 里直接摘句柄）。规矩与实测见 `线程亲和设计.md`。
@MainActor
final class AudioSessionController {

    /// 换出口时的回调 —— 值进、值出，跑在主线程。
    private var routeChangeHandler: ((AudioRouteChangeFacts) -> Void)?

    /// 通知观察的句柄（`deinit` 要拿它退订）。
    private var routeChangeObserver: NSObjectProtocol?

    /// 上一次**被我们处理的那几种 reason** 记下的出口指纹。
    ///
    /// 🔴 **不是每条通知都记**（Cosmos `PlayerEngine.swift:1128–1136` 注释）：
    /// 一个没被处理的 reason（`.categoryChange` / `.override` / `.wakeFromSleep`）
    /// 如果顺手把新出口记下来，后面那条 `.routeConfigurationChange` 就会显得「没变」，
    /// 于是跳过真正需要的那次重建。
    private var lastOutputFingerprint: Set<AudioRoutePortKind>?

    /// 媒体服务重启时的回调 —— **不带值**（通知的 `userInfo` 没有我们要的东西），跑在主线程。
    private var mediaServicesResetHandler: (() -> Void)?

    /// 媒体服务通知的观察句柄（`deinit` 要拿它退订）。
    private var mediaServicesObserver: NSObjectProtocol?

    /// 打断结束时的回调 —— 带系统给的 `shouldResume`，跑在主线程。
    private var interruptionHandler: ((Bool) -> Void)?

    /// 打断通知的观察句柄（`deinit` 要拿它退订）。
    private var interruptionObserver: NSObjectProtocol?

    /// 要开始播了 —— 把会话配成「音乐播放」并激活。
    ///
    /// 类别 / 模式是写死的 `.playback` + `.default`：用户按了播放就是要听，
    /// **不看「别的 App 是不是在放」**（看了就成了分岔：同一个 App 从不同入口进来行为不一样，
    /// 还会「点了播放却没声」）。
    ///
    /// 🔴 **路由共享策略写死 `.longFormAudio`**，出处 primuse `AudioSessionManager.swift:101–106`。
    /// 它把本 App 的输出算作「长音频」，与系统「音乐」「播客」同一档 —— AirPlay 上的表现是
    /// **本 App 独占那条路由、独立于手机的默认输出**（primuse 注释原话：AirPlay 路由归本 App、
    /// 手机仍留给别的 App，且在选定路由上保持不可混音）；有线 / 蓝牙 / 外放不变。
    /// 官方对它的要求（配套用 Media Player 做远程控制与 Now Playing）我们已经满足 ——
    /// 那就是 `NowPlayingCenter` 那一套。
    ///
    /// ⚠️ **同一段里 primuse 还调了 `setSupportsMultichannelContent(true)`，我们不抄** ——
    /// 那条的前提是真有 AVPlayer / AVSampleBufferAudioRenderer 的多声道供给链，我们走 SFB 没有，
    /// 声明了就是虚假声明（控制中心会给用户露出「空间音频可用」而我们拿不出内容）。
    ///
    /// ⚠️ **未在 AirPlay 设备上实测**（本机没有 AirPlay 目标）—— 行为按官方与 primuse 口径落，
    /// 但「验没验」不许写成已验证。
    func prepareForPlayback() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        } catch {
            // 「不可能发生的状态」：类别 / 模式 / 策略都是常量，写对后这条永不失败 ——
            // 走到这儿＝参数写错了（程序员 bug）。按宪法 §三·零容忍 1 用 assertionFailure，
            // 不给用户弹错；release 继续，声音按系统默认类别出去（＝降级行为）。
            assertionFailure("音频会话类别 / 模式 / 路由策略非法：\(error)")
        }
        activate()
    }

    /// 不出声了 —— 把输出**还回去**（`setActive(false, .notifyOthersOnDeactivation)`）。
    ///
    /// 「该不该还」不归这里管：判据是 `audioSessionRelease(for:)`（纯函数），
    /// 由 `PlayManager` 喂状态给它、只在 `.release` 那一格调进来。
    ///
    /// ⚠️ **谁调它**：`PlayManager` 盯「要不要出声」**那一个信号**（`isPlaybackActive` 由真变假）——
    /// **不在 7 个停机点各补一句**（漏一处就永不释放，那正是加这一刀之前的现状）。
    func deactivate() {
        do {
            // 🔴 `notifyOthersOnDeactivation` 是**关键** —— 它才是「我让路了，你们可以起」那句通知。
            // 省掉它，别人的 App 仍要等系统来把我们中断一遍，这一刀就白做了。
            try AVAudioSession.sharedInstance()
                .setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            // 敢吞：打断**中**调用 `setActive(false)` 本来就会失败，那不是错。
            // 去向：下一次 `prepareForPlayback()` 会重新配、重新激活，不重试、不打扰用户。
        }
    }

    /// 引擎刚连上 —— 让系统按**引擎这一档率**出声，别再每一拍重采样。
    ///
    /// 调用方只给「引擎报来的率」；要不要动、动得了动不了，全在
    /// `shouldRequestHardwareSampleRateChange(targetHz:currentHz:routeIsSystemManagedWireless:routeIsCarPlay:)`
    /// —— 四条前提（有效区间 / 车机不动 / 无线不动 / 差不到 1 Hz 不动）只有那一处。
    ///
    /// 🔴 **在「连线成功」之后调，不在起播之前**：这时才拿得到解码器真正的产出格式
    /// （`EffectsGraph.processingSampleRate` 就是 `source.outputFormat` 的率）。
    /// 伪代码同一顺序：`AudioPlayer412_pseudo.c:1014874`（`connect:to:format:` 之后紧跟这一句）。
    func alignHardwareSampleRate(to targetHz: Double) {
        let session = AVAudioSession.sharedInstance()
        let kinds = currentOutputKinds()
        guard shouldRequestHardwareSampleRateChange(
            targetHz: targetHz,
            currentHz: session.sampleRate,
            routeIsSystemManagedWireless: kinds.contains(where: \.isSystemManagedWireless),
            routeIsCarPlay: kinds.contains(.carPlay)
        ) else { return }

        do {
            try session.setPreferredSampleRate(targetHz)
        } catch {
            // 敢吞：这只是一个 **hint**，系统可以拒绝（primuse 同一口径）。被拒绝的后果
            // 有界 —— 回到「每一拍重采样」那个老状态，声音照旧出得来。
            return
        }
        // 🔴 **改完必须重新激活才生效** —— 出处 Cosmos `PlayerEngine.swift:4826–4828`
        // 的注释原文「CRITICAL: Must activate session for sample rate change to take effect」。
        activate()
    }

    /// 激活会话（`setActive(true)`）—— 两处共用的那一句。
    ///
    /// ⚠️ 它是**同步跨进程**调用，跑在调用它的那条线程上（＝主线程，`PlayManager` 里）。
    private func activate() {
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            // 敢吞：这条**会自愈** —— 被电话 / 其他 App 打断、切路由都会例行失败，库常自己恢复。
            // 去向：影响有界（这一次声音可能按系统默认类别出去、被静音键静掉）；
            // 自愈路径＝下一次起播 prepareForPlayback() 重配，不重试、不打扰用户。
            // 🔴 不弹错、不许跳歌或把状态打成 `.failed`：会话失败和「这首歌能不能放」是两回事。
        }
    }

    /// 开始盯系统换出口 —— **全工程唯一**订 `routeChangeNotification` 的地方。
    ///
    /// 回调在主队列上、带一份值。**只挂一次**：调用点只有 `PlayManager.init` 一处，
    /// 退订由 `deinit` 摘句柄（所以这里不需要"先退掉上次"那一步）。
    func startObservingRouteChanges(_ handler: @escaping (AudioRouteChangeFacts) -> Void) {
        routeChangeHandler = handler
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            // 🔴 观察块本身**不带隔离**：`queue: .main` 是运行时事实，类型上没写。
            // 这里把「已知在主队列上」写成一次**显式声明** —— 哪天真不在主线程，debug 会当场炸，
            // 而不是悄悄写坏状态。
            MainActor.assumeIsolated { self?.handleRouteChange(note) }
        }
    }

    /// 开始盯**媒体服务重启** —— **全工程唯一**订 `mediaServicesWereResetNotification` 的地方。
    ///
    /// 🔴 **只订 `reset`**（不订 `lost`），理由见类头那一节。回调不带值、跑在主队列上；
    /// 只挂一次（调用点是 `PlayManager.init`），退订在 `deinit`。
    func startObservingMediaServices(_ handler: @escaping () -> Void) {
        mediaServicesResetHandler = handler
        mediaServicesObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            // 同上面路由那条：`queue: .main` 是运行时事实，这里显式声明出来。
            MainActor.assumeIsolated { self?.mediaServicesResetHandler?() }
        }
    }

    /// 开始盯**打断结束** —— 全工程唯一订 `interruptionNotification` 的地方。
    ///
    /// 🔴 只关心 `.ended` 的**系统许可**（`.began` 不处理，理由见类头「打断通知」）。
    /// 回调在主队列上、带一个 `Bool`；只挂一次（调用点是 `PlayManager.init`），退订在 `deinit`。
    func startObservingInterruptions(_ handler: @escaping (Bool) -> Void) {
        interruptionHandler = handler
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            // 同路由 / 媒体服务那两条：`queue: .main` 是运行时事实，这里显式声明出来。
            MainActor.assumeIsolated { self?.handleInterruption(note) }
        }
    }

    /// 通知来了 ⇒ 只取「`.ended` ＋ 系统给不给续」，交给外面判。
    private func handleInterruption(_ note: Notification) {
        guard let typeValue = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue),
              type == .ended else {
            return
        }
        let optionsValue = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
            .contains(.shouldResume)
        interruptionHandler?(shouldResume)
    }

    /// 现在的出口是不是蓝牙**通话档**（HFP）—— 续播前问一句。
    ///
    /// 别的 App 抢麦克风（微信长按说话、语音备忘录）时，系统会把蓝牙从 A2DP 切到 HFP；
    /// 这时去激活我们的非混音会话会**把对方刚开的录音打断**。所以「要出声」之前先问它。
    var isCurrentRouteBluetoothHFP: Bool {
        currentOutputKinds().contains(.bluetoothHFP)
    }

    /// 现读一份事实 —— 没有变更事件时的兜底（HFP 续播看门狗轮询用）。
    ///
    /// ⚠️ 这不是一次变更 ⇒ reason 填 `.other`、出口填**现读**的、`outputsActuallyChanged`
    /// 填 `false`（否则轮询每一拍都会要求重建一次播放）。蓝牙那条判据只看新出口，不受影响。
    func currentRouteFacts() -> AudioRouteChangeFacts {
        let kinds = currentOutputKinds()
        return AudioRouteChangeFacts(
            reason: .other,
            previousOutputs: kinds,
            currentOutputs: kinds,
            outputsActuallyChanged: false
        )
    }

    /// 通知来了 ⇒ 收成一份值，交给外面。
    ///
    /// ⚠️ 观察挂在主队列上，所以这里就在主线程：可以**现读**当前路由
    /// （`userInfo` 里那份是变更**前**的旧路由）。
    private func handleRouteChange(_ note: Notification) {
        let reasonValue = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        let reason = AudioRouteChangeReason(rawValue: reasonValue)
        let previousOutputs = (note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey]
            as? AVAudioSessionRouteDescription)?.outputs ?? []
        let currentOutputs = currentOutputKinds()

        // 指纹比对：**先算再决定记不记**（记的是「这次之后的样子」，比的是「这次之前的样子」）。
        let fingerprint = Set(currentOutputs)
        let outputsActuallyChanged = fingerprint != lastOutputFingerprint
        switch reason {
        case .oldDeviceUnavailable, .newDeviceAvailable, .routeConfigurationChange:
            lastOutputFingerprint = fingerprint
        case .other:
            break
        }

        let facts = AudioRouteChangeFacts(
            reason: reason,
            previousOutputs: previousOutputs.map { AudioRoutePortKind($0.portType) },
            currentOutputs: currentOutputs,
            outputsActuallyChanged: outputsActuallyChanged
        )
        routeChangeHandler?(facts)
    }

    /// 现读当前出口、翻成我们的词。
    private func currentOutputKinds() -> [AudioRoutePortKind] {
        AVAudioSession.sharedInstance().currentRoute.outputs.map { AudioRoutePortKind($0.portType) }
    }

    deinit {
        // 通知的观察块被 `NotificationCenter` 持有 ⇒ 必须显式退订（代码标准第 13 条）。
        //
        // 🔴 **这是全类唯一的退订点**：`deinit` 在 Swift 里**永远是非隔离的**，
        // 调不了本类的主隔离方法（编译器会拦），所以这里直接摘句柄。
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
        }
        if let mediaServicesObserver {
            NotificationCenter.default.removeObserver(mediaServicesObserver)
        }
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
    }
}
