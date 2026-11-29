/// 会话这一块的两条判断 —— **纯函数**：不碰引擎、不碰界面，能单测。
///
/// 执行只有一处：`Player/AudioSessionController.swift`（全工程唯一碰 `AVAudioSession`
/// 的地方）。两边靠值类型传话 —— 本文件不读会话对象，只吃数字和 Bool。
///
/// ⚠️ 这里**不 `import AVFAudio`**：本文件一个系统音频类型都不碰（要填的类别 / 模式是常量，
/// 已经写死在执行层），引了也只是让人以为判断层跟会话对象有关系。

/// 「现在这个状态，音频会话该不该还给系统」—— **纯函数**，能单测。
///
/// 🔴 判据一句话：**「暂停」不是「停播」**。
/// - `.stopped` / `.failed` / `.idle`：真·不出声了（播完 / 没放成 / 什么都没装）⇒ **还**；
/// - `.paused`：用户随时点继续 ⇒ **不还**。暂停的音乐 App 仍持有会话是系统常规
///   （锁屏控件、蓝牙键都靠会话活着）；还了 ⇒ 系统把引擎从背后停掉 ⇒ 库的「继续」无声失败
///   ⇒ 按钮显示在播、实际没声（装机实测的回归，就出在这儿）。
/// - `.playing` / `.loading`：正要出声 / 在出声 ⇒ 不还（正常流程里这两格走不到调用点，
///   列在这儿是穷举保护 —— `Status` 多一个态时这里当场编译不过）。
///
/// ⚠️ 它和 `PlayerState.isPlaybackActive` 是**两个判据、各管各的**：
/// 那个是**按钮图态**（在装也算在播），这个是**还不还会话**（暂停都算停播）—— 别互相替代。
func audioSessionRelease(for status: PlayerState.Status) -> AudioSessionRelease {
    switch status {
    case .stopped, .failed, .idle:
        return .release
    case .paused, .playing, .loading:
        return .keepActive
    }
}

// MARK: - 硬件采样率

/// 采样率这个数的**有效区间**（Hz）—— 出处 primuse `SharedConstants.swift:3776–3777`
/// 的 `minimumSampleRate` / `maximumSampleRate`：超出它的一律不往下传。
let minimumHardwareSampleRate = 8_000.0
let maximumHardwareSampleRate = 384_000.0

/// 「两档率算不算同一档」的容差（Hz）—— 出处同上 `:3778` 的 `matchTolerance`。
///
/// ⚠️ 它挡的是**浮点噪声**（44100.000001 这种），不是音质取舍。
let hardwareSampleRateMatchTolerance = 1.0

/// 「引擎报来的这一档率，要不要让系统跟着换」—— **纯函数**，能单测。
///
/// 🔴 用处：不让 CoreAudio 每一拍替我们从 44.1 重采样到 48（反过来也一样）。
/// 引擎按**解码器实际产出的格式**出声，会话却是上一次协商好的硬件率，中间那道转换
/// 就一直存在；插拔耳机恰好把硬件换档，这道转换立刻变贵。
///
/// 判据逐条都有出处，**一条不省**：
///
/// | 条件 | 出处 |
/// |---|---|
/// | 目标率与当前率都得在 `8000…384000` 之内 | primuse `SharedConstants.swift:3776–3777`；`:3819–3820` |
/// | **车机上不动** —— 车机自己拥有硬件率（常驻 48k），请求别的率会拆掉正在用的路由 | Cosmos `PlayerEngine.swift:4815–4822`（注释原文 `CarPlay owns the hardware sample rate`） |
/// | **蓝牙 / AirPlay 不动** —— 无线口自己协商传输时钟，且在流还在跑的时候会变；从 App 这边写名义率会触发第二次硬件重配，把已建好的图留在旧格式上 | primuse `SharedConstants.swift:3803–3813` |
/// | 差不到 1 Hz 就**不动** —— `setPreferredSampleRate` ＋ `setActive` 是阻塞的跨进程调用，还会逼硬件重配 | Cosmos `PlayerEngine.swift:4824`（注释原文 `setPreferredSampleRate + setActive are blocking XPC calls`） |
///
/// ⚠️ 容差那一格两边写法差一个等号：Cosmos 用 `> 1.0` 才改，primuse 用 `< 1.0` 算相同
/// ⇒ 恰好 1 Hz 时结论相反。取 primuse（它有具名常量、判据成体系）；实际率都是
/// 44100 / 48000 / 96000 这种，差不到这一格。
///
/// - Parameters:
///   - targetHz: 引擎这次连上的**实际**格式的率（取解码器产出，不取库里存的字段）。
///   - currentHz: 会话此刻的硬件率（`AVAudioSession.sampleRate`）。
///   - routeIsSystemManagedWireless: 现在这个出口是不是蓝牙 / AirPlay。
///   - routeIsCarPlay: 现在这个出口是不是车机。
func shouldRequestHardwareSampleRateChange(
    targetHz: Double,
    currentHz: Double,
    routeIsSystemManagedWireless: Bool,
    routeIsCarPlay: Bool
) -> Bool {
    // 无效的数不往下传：`setPreferredSampleRate(0)` 会变成被吞掉的错误，等于白跑一趟。
    guard isUsableHardwareSampleRate(targetHz), isUsableHardwareSampleRate(currentHz) else {
        return false
    }
    if routeIsCarPlay { return false }
    if routeIsSystemManagedWireless { return false }
    return abs(currentHz - targetHz) >= hardwareSampleRateMatchTolerance
}

private func isUsableHardwareSampleRate(_ hz: Double) -> Bool {
    hz.isFinite && hz >= minimumHardwareSampleRate && hz <= maximumHardwareSampleRate
}
