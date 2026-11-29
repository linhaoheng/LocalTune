import AVFAudio

/// 一个输出口的「类」—— 把系统的 `AVAudioSession.Port` 收成我们自己的词。
///
/// 🔴 **判断层只吃这个，不碰会话对象。** 「读会话」留在执行层（`AudioSessionController`）；
/// 这里只是一个**值**，所以判断层能不带引擎跑单测。
///
/// ⚠️ 本文件用 `AVAudioSession.Port` 这个**值类型**（`String` 的包装）当构造入参 ——
/// 和 `AudioSessionRelease` 用 `AVAudioSession` 那套值类型是同一条先例：
/// 碰的是值类型、不是 `AVAudioSession` 那个对象，判断层的「纯」没破。
enum AudioRoutePortKind: Hashable {
    /// 本机扬声器 / 听筒 —— 就是「外放」。
    case builtIn

    case airPlay

    case bluetoothA2DP

    /// 蓝牙**通话档** —— 别的 App 抢麦克风时系统会切到它。
    case bluetoothHFP

    case bluetoothLE

    /// **车机**（CarPlay）—— 单列一格，因为**硬件采样率归它自己**：
    /// 它常驻 48 kHz，在这儿请求别的率会把正在用的路由拆掉（出处：Cosmos
    /// `PlayerEngine.swift:4815–4822` 的 `isCarPlayEnvironment` 分支）。
    case carPlay

    /// 别的**外接**：有线耳机 / USB 耳放 / HDMI……
    ///
    /// ⚠️ 判「是不是外接」看的是**「不是 `.builtIn`」**，不是在这里穷举 ——
    /// 新出的口类型一律落到这儿，也就自动算外接。
    case other

    /// 系统的 port 类型 → 我们的词。
    ///
    /// 值类型自己的构造（同 `init(rawValue:)`）：纯、无副作用、能单测 ——
    /// 所以「读会话」与「分类」这两件事分得开。
    init(_ port: AVAudioSession.Port) {
        switch port {
        case .builtInSpeaker, .builtInReceiver:
            self = .builtIn
        case .airPlay:
            self = .airPlay
        case .bluetoothA2DP:
            self = .bluetoothA2DP
        case .bluetoothHFP:
            self = .bluetoothHFP
        case .bluetoothLE:
            self = .bluetoothLE
        case .carAudio:
            self = .carPlay
        default:
            self = .other
        }
    }
}

/// 传输时钟由**系统 / 配件自己协商**的无线口 —— 蓝牙各档与 AirPlay。
///
/// 🔴 出处：primuse `SharedConstants.swift:3803–3813`
/// （`shouldRequestNominalSampleRateChange` 的 `isSystemManagedWirelessOutput`），注释原话：
/// 「Wireless routes negotiate their own clock and can change it while the stream is active.
/// Writing their nominal rate from the app can trigger a second hardware reconfiguration
/// and leave an existing audio graph with stale formats.」
extension AudioRoutePortKind {
    var isSystemManagedWireless: Bool {
        switch self {
        case .airPlay, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
            return true
        case .builtIn, .carPlay, .other:
            return false
        }
    }
}

/// 通知给的 `reason` —— 只收我们要认的那三种，其余一律 `.other`。
///
/// 🔴 为什么要留这个分类，而不是只记「是不是 `.oldDeviceUnavailable`」：
/// 换出口之后**必须按新硬件的格式重建一次播放管线**，而 Cosmos 只在
/// `.oldDeviceUnavailable` / `.newDeviceAvailable` / `.routeConfigurationChange`
/// 三种 reason 上做（`PlayerEngine.swift:1110–1150`）；其余的 reason
/// （`.categoryChange` / `.override` / `.wakeFromSleep`）它连出口指纹都**故意不记**，
/// 理由是那些事件会「吞掉」真正的变化，让后一条该重建的通知看起来像没变。
enum AudioRouteChangeReason: Equatable {

    /// 外接走了（拔耳机 / 蓝牙断开），也可能是 A2DP ↔ HFP 换档 / 导航提示。
    case oldDeviceUnavailable

    /// 有新出口接上了（插耳机 / 连蓝牙）。
    case newDeviceAvailable

    /// 出口配置变了（插拔之外的重配，例如编解码器重新协商）。
    case routeConfigurationChange

    /// 其余 reason：不重建、也不记指纹。
    case other

    /// 系统那个 `rawValue` → 我们的词。
    ///
    /// ⚠️ 比 `rawValue` 而不是 `init(rawValue:)` —— 那个初始化器的可失败性在 SDK 间不一致
    /// （与 `AudioSessionController` 里原来那行同一条理由）。
    init(rawValue: UInt?) {
        guard let rawValue else {
            self = .other
            return
        }
        switch rawValue {
        case AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue:
            self = .oldDeviceUnavailable
        case AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue:
            self = .newDeviceAvailable
        case AVAudioSession.RouteChangeReason.routeConfigurationChange.rawValue:
            self = .routeConfigurationChange
        default:
            self = .other
        }
    }
}

/// 一次「系统换了音频出口」的快照 —— 判断层只吃它。
///
/// 🔴 **判断和执行两边都用**（`AudioSessionController` 产、`Decisions/` 消费）⇒ 归最底的
/// `Model/`。
struct AudioRouteChangeFacts: Equatable {

    /// 通知给的 reason（已收成我们的三＋一）。
    let reason: AudioRouteChangeReason

    /// 变更**前**的出口（从通知的 `userInfo` 里取）。
    let previousOutputs: [AudioRoutePortKind]

    /// 变更**后**（现读）的出口。
    let currentOutputs: [AudioRoutePortKind]

    /// 这次通知带来的出口，跟**上一次路由事件记下的指纹**比，是不是真的换了。
    ///
    /// 🔴 不是「`currentOutputs` 非空」那么弱：`.routeConfigurationChange` 会被蓝牙
    /// 编解码器重协商、别的 App 碰会话、乃至我们自己设采样率触发，出口根本没变也照发。
    /// 拿它当重建的闸门，才不会为了一个没变的出口白断一次音
    /// （Cosmos `PlayerEngine.swift:1141–1146` 的 `outputActuallyChanged`）。
    let outputsActuallyChanged: Bool

    /// 通知给的是不是「外接走了」。
    ///
    /// ⚠️ **光看它不够** —— iOS 会在仍挂内建扬声器时发这个 reason（假通知），
    /// 也会在蓝牙 A2DP ↔ HFP 换档时报它。它只当外接丢失判据里**三个条件的一个**。
    var reasonIsOldDeviceUnavailable: Bool {
        reason == .oldDeviceUnavailable
    }
}

/// 「蓝牙被抢到通话档之后，那趟续播还续不续」的结论。
///
/// 与 primuse 同名同义：`wait`（还不能动，票留着）/ `discard`（票作废）/ `resume`（接着放）。
enum BluetoothDeferredResumeDecision: Equatable {
    /// 现在还不能动（还在通话档 / 不欠打断收尾）—— 票留着，等下一次。
    case wait

    /// 这张票作废了（票主不是当前曲 / 用户已经不想听）—— 清掉，绝不偷偷响起来。
    case discard

    /// 条件齐了 —— 接着放。
    case resume
}

/// 这次 `routeChange` 要做的**那一件事**。
///
/// 🔴 返回 enum、不返回 `Bool`：要说清「是哪一种」，
/// 顺带把处理**顺序**（AirPlay 重抢 → 外接丢失暂停 → 蓝牙延期续播）钉在判断层一处，
/// 执行层不再自己排。
///
/// ⚠️ 它是**动作**，不是「这次的全部工作」：和它正交的还有「要不要按新出口重建」
/// （`AudioRouteChangePlan.rebuildsOutput`）—— 拔耳机就是「暂停 ＋ 重建」两件事。
enum AudioRouteChangeAction: Equatable {
    /// 什么都不做。
    case none

    /// AirPlay 回到本机 ⇒ 重抢本地会话焦点并接着放。
    case reacquireAfterAirPlay

    /// 外接真丢了（拔耳机 / 蓝牙断开）⇒ 暂停，别外放。
    case pauseForExternalLoss

    /// 蓝牙被抢到通话档 ⇒ 按这张结论处理。
    case bluetoothDeferred(BluetoothDeferredResumeDecision)
}

/// 一次路由变化的**完整计划**：先做什么动作，以及做完之后要不要按新出口重建。
///
/// 🔴 为什么重建不能塞进 `AudioRouteChangeAction` 的 case 里：它跟那三个动作是**正交**的。
/// 拔耳机既要「暂停」又要「重建」（按扬声器的格式重连好，用户点播放立刻响）；
/// 插耳机只是「重建」；AirPlay 回本机只是「重抢」。塞进一个 case 就只能表达其中一件。
/// Cosmos 也是这么分的 —— `shouldReconfigureOutput` 是个独立标志，不影响它自己的暂停 / 续播分支
/// （`PlayerEngine.swift:1139–1150`）。
struct AudioRouteChangePlan: Equatable {
    let action: AudioRouteChangeAction

    /// 处理完 `action` 之后，要不要**按新出口重建播放管线**。
    let rebuildsOutput: Bool
}
