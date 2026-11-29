import Foundation

/// 列表行「谁在播」的呈现输入 —— 页面从 `PlayerState` 投影过来，行只画、不订播放器。
struct SongPlaybackChrome: Equatable {
    /// 当前装的那一首；没有 = 还没点过歌。
    var currentTrackID: Track.ID?
    /// 是不是真的在出声（对应 `PlayerState.isActuallyPlaying`）——
    /// 竖杠动画用它；暂停时当前行仍蓝字 + 静竖杠。
    var isActuallyPlaying: Bool
    /// 播放会话是否活跃（对应 `PlayerState.isPlaybackActive`，**在装也算在播**）——
    /// **播放键图态**用它（封面流那颗键）：用户刚点了这一首，换歌那几百毫秒里
    /// 要看到"在播"；画成"没在播"会先闪一下播放键、再跳回来。
    /// ⚠️ 和上面的 `isActuallyPlaying` 答的是两个问题，别互相替代（同 `PlayerState` 那条规矩）。
    var isPlaybackActive: Bool

    static let idle = SongPlaybackChrome(
        currentTrackID: nil,
        isActuallyPlaying: false,
        isPlaybackActive: false
    )

    /// 从播放真相投影 —— **全工程只这一处**拼字段，曲库 / 歌单详情 VM 都调它。
    /// 一次投影出两个布尔：同一个 `PlayerState`、同一行取，天然一致。
    static func from(_ state: PlayerState) -> SongPlaybackChrome {
        SongPlaybackChrome(
            currentTrackID: state.track?.id,
            isActuallyPlaying: state.isActuallyPlaying,
            isPlaybackActive: state.isPlaybackActive
        )
    }

    func isCurrent(_ id: Track.ID) -> Bool { currentTrackID == id }

    /// 点这一行该干什么 —— **当前这首 → 切换播放/暂停，否则开播**。
    ///
    /// 判据在 chrome 上，不散进两个 ViewModel。只认"是不是当前这首"；暂停该续播还是从头，
    /// 是播放器状态机的事（`togglePlayPause()` 里一处决定），这里不跟着判播放态。
    /// 播放页只从迷你条进，列表行不再承担打开播放页的职责。
    func rowTapOutcome(for id: Track.ID) -> SongRowTapOutcome {
        // 🔴 只问"是不是当前这首"，不读 isActuallyPlaying —— "暂停还是继续"由播放器状态机
        // 在 togglePlayPause() 里唯一决定（暂停就从原地续、装载中不动、失败就重试）。
        // 列表层再判一遍播放态就是两份判据，得靠两边状态一致才对得上。
        if isCurrent(id) { return .toggleCurrent }
        return .startPlayback
    }
}

/// 点歌曲列表一行之后的去向 —— 用 enum，不用 `Bool`。
enum SongRowTapOutcome {
    /// 当前这首 → 交给 `togglePlayPause()` 切换（在播则暂停、暂停则续播）。
    case toggleCurrent
    /// 其它 → 开播 / 切歌。
    case startPlayback
    /// 🔴 **文件不在本机** → 不播，给一句提示。
    ///
    /// ⚠️ 它**不是**「播放失败」：播放失败是"文件在、但解不开"，两者的出路完全不同
    ///（一个要重新导入，一个要换一份文件）。判据在各自 ViewModel 的 `handleRowTap` 最前面。
    case missingFile
}
