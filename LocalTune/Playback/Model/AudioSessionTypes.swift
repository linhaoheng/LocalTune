/// 「现在这个状态，该不该把输出还回去」—— 判断的**输出值**。
///
/// 🔴 **为什么是 enum 不是 `Bool`**：这是 `audioSessionRelease(for:)` 的
/// **具名出口**，两个答案的后果差得很远 —— `.release` 是**同步跨进程**把会话关掉，
/// `.keepActive` 是**一个字都不动**。一个 `Bool` 传到调用点只剩 `guard x else { return }`，
/// 读的人得回去翻函数名才知道 `true` 到底代表「还」还是「留」（两种读法都通顺，早晚读反）。
///
/// 🔴 这是值类型，放 `Model/`：
/// - 判断（`AudioSessionPolicies.swift`）产它；
/// - 执行（`PlayManager` 那条订阅）消费它。
enum AudioSessionRelease: Equatable {
    /// 真·不出声了（播完 / 没放成 / 什么都没装）—— 把输出**还回去**。
    case release

    /// 留着，别动 —— 暂停 / 在播 / 在装。
    ///
    /// ⚠️ 和 `.release` 的差别**不是程度、是方向**：`deactivate()` 是同步跨进程调用，
    /// 「先还了、要播再拿回来」不是等价做法 —— 中间那段时间别人能把输出抢走。
    case keepActive
}
