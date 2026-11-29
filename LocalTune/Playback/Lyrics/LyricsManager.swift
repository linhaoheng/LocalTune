import Foundation
import RxRelay
import RxSwift

/// 「这首歌的歌词」＋「现在唱到第几行」—— 播放域里**唯一**管歌词的地方。
///
/// ## 它做两件事
///
/// - 订 `PlayManager.state`：装的歌换了（或那首歌的歌词被编辑过）→ 按 `LyricsSourcePolicy` 取一份、用 `LyricsParser` 重解析一遍；
/// - 订 `PlayManager.position`：播放时间 + 行表 → 二分出「现在该高亮第几行」；
///
/// 两样合成**一条** `snapshot` 推给界面 —— 界面拿到的永远是「哪一首 ＋ 行表 ＋ 当前行号」。
///
/// ## 换歌
///
/// 解析是同步的，所以换表**一步到位**：新 `trackID` + 新行表 + 两个行号在同一份快照里
/// 一起推出去。界面认 `trackID` 就知道换了首（播放页整表重建、条子直接换字），
/// 不需要"先空表再铺词"两步过渡 —— 那两步的中间帧会让条子摆错第一句。
/// 只比歌词字符串而不比曲目，则会出现「下一首了、上一首那几句还挂着」。
///
/// ## 两个行号，不要合并
///
/// - `currentIndex`（带 0.25 前瞻）给播放页列表：提前高亮下一行，跟手；
/// - `sungIndex`（无前瞻）给迷你条：现在真的唱到哪句。条子只有一行，跟着提前跳会
///   在开口前就显示新句、一个字没亮。
///
/// ## 线程
///
/// **全在主线程**：`state` / `position` 两条流本来就保证在主线程上推（见 `PlayManager`）。
@MainActor
final class LyricsManager {

    /// 歌词这一刻的样子 —— 界面收这一份就够。
    struct Snapshot: Equatable {

        /// 这份行表属于哪一首；`nil` ＝ 没装歌。
        let trackID: Track.ID?

        /// 解析后的行，按时间升序。没有歌词就是空数组。
        let lines: [LyricsLine]

        /// **展示**行号（带 `lookahead`）：播放页列表提前高亮下一行用。
        /// `nil` ＝ 还没到第一句（或没有歌词）。
        ///
        /// ⚠️ 它**提前 0.25 秒**跳到下一行 —— 那是列表的呈现策略，不是"现在唱到哪句"。
        let currentIndex: Int?

        /// **事实**行号（不带 `lookahead`）：迷你条副标题用 —— "现在真的唱到哪一句"。
        ///
        /// 🔴 与 `currentIndex` 分家（同一帧两个值）：条子只有一行，若跟着展示行号提前跳，
        /// 新行还没开口就显示出来、一个字没唱，看着就是"换行了但不亮"。
        let sungIndex: Int?

        static let empty = Snapshot(trackID: nil, lines: [], currentIndex: nil, sungIndex: nil)
    }

    private let lookahead: TimeInterval

    /// 播放域的当前曲目 —— **只用来在换表那一拍读一次位置**（见 `reload`）。
    /// 判据不跟着它走：行号仍由 `position` 那条流算，这里只取"此刻"的那个读数。
    private let playManager: PlayManager

    /// 曲库 —— 用来取内嵌歌词。
    ///
    /// **为什么播放域现在要拿数据层**：拆表之前歌词跟着 `Track` 一起来
    ///（`PlayManager.state.track`），拆完之后"这首歌的歌词"要**按 id 再取一次**。
    /// 方向是本来就有的（`NowPlayingViewModel` 早就在 `library` 上取 `track(id:)`），不是新开的口子。
    private let library: LibraryStore

    /// 现在这一份。**界面只订这一条**。
    let snapshot: Observable<Snapshot>

    /// 此刻的快照（换歌时页面要用「正在播的 id」对齐行表）。
    var now: Snapshot { snapshotRelay.value }

    private let snapshotRelay = BehaviorRelay(value: Snapshot.empty)

    /// 上一次解析对应的曲目 ＋ 原文。
    ///
    /// 🔴 **两者都要比**：只比文本 ⇒ 换到歌词碰巧相同的下一首会跳过；
    /// 只比曲目 id ⇒ 同曲编辑过不会重解析。
    private var lastParsedTrackID: Track.ID?
    private var lastParsedText: String?

    private let disposeBag = DisposeBag()

    init(
        playManager: PlayManager,
        library: LibraryStore,
        lookahead: TimeInterval = AppMetrics.nowPlayingLyricsLookahead
    ) {
        self.library = library
        self.lookahead = lookahead
        self.playManager = playManager
        snapshot = snapshotRelay.asObservable()

        playManager.state
            .subscribe(onNext: { [weak self] state in
                self?.reload(track: state.track)
            })
            .disposed(by: disposeBag)

        playManager.position
            .subscribe(onNext: { [weak self] position in
                self?.updateCurrentIndex(at: position)
            })
            .disposed(by: disposeBag)
    }

    // MARK: - 两条订阅的实现

    /// 曲目或原文变了才重解析。
    private func reload(track: Track?) {
        let trackID = track?.id
        // 内嵌歌词住在侧表 —— 按 id 取一次（主键查，微秒级）。
        let lyrics = trackID.flatMap { id in try? library.lyrics(for: id) }
        let raw = LyricsSourcePolicy.text(for: track, lyrics: lyrics) ?? ""
        let songChanged = trackID != lastParsedTrackID
        guard songChanged || raw != lastParsedText else { return }

        lastParsedTrackID = trackID
        lastParsedText = raw

        // 🔴 **换表原子**：行表 + 两个行号在同一份快照里一次给齐。
        // 以前分两步（先空表 `currentIndex: nil`，再行表仍 `nil`），中间那一帧
        // 迷你条会按"还没到第一句"摆一行 —— 播在第 5 句时先画首句再跳过去。
        // 换歌同理：一步到位，界面按 `trackID` 拆掉上一首，不必靠空表过渡。
        let lines = LyricsParser.parse(raw)
        let position = playManager.currentPosition
        snapshotRelay.accept(
            Snapshot(
                trackID: trackID,
                lines: lines,
                currentIndex: Self.index(in: lines, at: position, lookahead: lookahead),
                sungIndex: Self.index(in: lines, at: position, lookahead: 0)
            )
        )
    }

    /// 用现在这份行表算两个行号；两个都没变就不推。
    private func updateCurrentIndex(at position: TimeInterval) {
        let current = snapshotRelay.value
        // 空表：行号保持 nil，别拿上一首的进度去「猜」一行。
        guard !current.lines.isEmpty else { return }
        let display = Self.index(in: current.lines, at: position, lookahead: lookahead)
        let sung = Self.index(in: current.lines, at: position, lookahead: 0)
        guard display != current.currentIndex || sung != current.sungIndex else { return }
        snapshotRelay.accept(
            Snapshot(
                trackID: current.trackID,
                lines: current.lines,
                currentIndex: display,
                sungIndex: sung
            )
        )
    }

    /// 两个行号共用同一个判据，只有 `lookahead` 不同 —— 不各写一套二分。
    private static func index(
        in lines: [LyricsLine],
        at position: TimeInterval,
        lookahead: TimeInterval
    ) -> Int? {
        LyricsPlaybackPolicy.activeLineIndex(in: lines, at: position, lookahead: lookahead)
    }
}
