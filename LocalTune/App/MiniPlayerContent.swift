import Foundation

/// 副标题那一行的身份（哪首 / 第几行）—— 写在条子组件里，这里只借用。
private typealias Identity = MiniPlayerLyricLine.Identity

/// 「谁在播」→ 迷你条那一行要显示的东西 —— **`PlayerState` 到 `MiniPlayerBar.Content` 的翻译**。
///
/// ## 为什么住在这儿（`App` 层、跟容器同一个文件夹）
///
/// 这条翻译两头都得认识：一头是 `PlayerState`（`Playback` 层），
/// 一头是 `MiniPlayerBar.Content` / `MiniPlayerBar.Progress`（跟着条子走的展示结构）。
///
/// 🔴 **它只有一个使用方** —— 底部容器 `MiniBarNavController`。按「一个还是多个」的判据
/// （只有一个功能用的，就躺在那个功能的文件夹里），它**不单开一层**、
/// 也不上 `Components`——
/// 它就跟容器住同一层、同一个文件夹。
///
/// 两边的硬线把它夹在中间：
///
/// - `MiniPlayerBar` **不认识播放器**（见它文件头那条硬线）⇒ 翻译不能塞进组件本体；
/// - 容器自己**不算内容**（算出一份可直接渲染的快照是 ViewModel 那类活儿）⇒
///   翻译也不落在 `MiniBarNavController` 里。
///
/// 于是它单独站一处：**纯映射、无状态**，谁都不碰、谁都能读。
///
/// ## 它不是 ViewModel
///
/// ⚠️ **无状态纯映射**：不订流、不存状态、不碰 UI。
/// 「订阅状态」那一步仍归宿主（那是页面 / 容器该做的三件事之一），这里只管"翻"。
/// 所以它是 `enum` 命名空间、不是带状态的类型（同 `AppArtwork` 的写法）。
enum MiniPlayerContent {

    /// 把「谁在播」＋两侧 peek ＋歌词快照翻成条子内容。
    ///
    /// 🔴 **预览必须来自与 `playPrevious` / `playNext` 同一套 peek**
    /// （`PlayManager.peekPreviousTrack` / `peekNextTrack`）—— 另写一份 `adjacentTrack` 是错的。
    ///
    /// 🔴 **副标题的行跟着这份内容一起提交**，不另开一条流 —— 否则"标题换了、歌词还没到"
    /// 那一拍会被画出来，屏幕上就是「先艺人、再歌词」地闪一下。行只在换句时变（几秒一次），
    /// 不是每帧，所以放得进这份低频内容。
    static func from(
        _ state: PlayerState,
        previous: Track?,
        previousSubtitle: MiniPlayerBar.Content.StaticText?,
        next: Track?,
        nextSubtitle: MiniPlayerBar.Content.StaticText?,
        lyrics: LyricsManager.Snapshot
    ) -> MiniPlayerBar.Content {
        let previousNeighbor = queueNeighbor(peeked: previous)
        let nextNeighbor = queueNeighbor(peeked: next)

        guard let track = state.track else {
            return MiniPlayerBar.Content(
                title: MiniPlayerBar.Content.notPlayingTitle,
                isPlaybackActive: false,
                artworkPath: nil,
                subtitle: .none,
                previousPreview: preview(from: previousNeighbor, subtitle: previousSubtitle),
                nextPreview: preview(from: nextNeighbor, subtitle: nextSubtitle)
            )
        }
        return MiniPlayerBar.Content(
            title: track.title,
            isPlaybackActive: state.isPlaybackActive,
            artworkPath: track.artworkPath,
            subtitle: subtitle(from: lyrics, track: track),
            previousPreview: preview(from: previousNeighbor, subtitle: previousSubtitle),
            nextPreview: preview(from: nextNeighbor, subtitle: nextSubtitle)
        )
    }

    /// 副标题这一刻摆什么 —— **只认这首歌**：有可显示的行就摆行，没有就摆艺人。
    ///
    /// 🔴 行号用 `sungIndex`（**无前瞻**），不是 `currentIndex`：条子只有一行，
    /// 展示行号提前 0.25 秒跳的话，新句还没开口就显示出来、一个字没唱，看着就是
    /// "换行了但不亮"。两个行号的出处见 `LyricsManager.Snapshot`。
    ///
    /// - 快照不是这首歌 ⇒ **艺人**。换表已原子化，这一帧实际看不见；真出现了也不挂别的歌的词。
    /// - 行表空 ⇒ 这一首没词 ⇒ **艺人**（和滑动预览那侧同一口径）。
    /// - 还没到第一句（`sungIndex == nil`）⇒ 取**第一句非空行**，和滑动预览同一口径。
    ///   不能拿 `lines.startIndex`：前奏空行会让"预览能看见首句，切进去却空白"。
    /// - 行号越界（行表被换掉一半之类）⇒ 落后到艺人，别留空白。
    ///
    /// ⚠️ **空行（`line.text` 为空）不回落艺人**：那是歌词排版里的一行（间奏），
    /// 条子该空着；只有"整首没有可显示的行"才给艺人。见 `applySubtitle` 的 `.empty` 分支。
    private static func subtitle(
        from snapshot: LyricsManager.Snapshot,
        track: Track
    ) -> MiniPlayerBar.Content.Subtitle {
        let trackID = track.id
        // 艺人 = `.credit`：它不是待唱内容，是一句完整信息，档位自带唱色。
        let artist = MiniPlayerBar.Content.Subtitle.text(
            MiniPlayerBar.Content.StaticText.credit(track.artistLine)
        )
        guard snapshot.trackID == trackID else { return artist }
        let lines = snapshot.lines
        guard !lines.isEmpty else { return artist }
        // `sungIndex` 非 nil 时连空行也保留身份（间奏空行也是一行）；
        // 只有"还没到第一句"才取第一句非空行。
        let index = snapshot.sungIndex ?? firstDisplayableLineIndex(in: lines)
        guard let index, lines.indices.contains(index) else { return artist }
        return .line(identity: Identity(trackID: trackID, lineIndex: index), line: lines[index])
    }

    /// "第一句非空行"的唯一出处 —— 滑动预览和副标题都走这里。
    static func firstDisplayableLineIndex(in lines: [LyricsLine]) -> Int? {
        lines.firstIndex(where: { !$0.text.isEmpty })
    }

    /// 顶上那条进度 —— **不进 `Content`**。10Hz 推 Content 会掐 Marquee。
    ///
    /// 引擎还没为当前曲装过（冷恢复）→ 不画。没当前曲或总长 0 → 不画。
    /// 装过之后有歌就画，进度为 0 也画（空轨）。
    static func progress(
        from state: PlayerState,
        elapsed: TimeInterval
    ) -> MiniPlayerBar.Progress {
        guard let track = state.track else { return .hidden }
        guard !state.engineNeedsPrepare else { return .hidden }
        let duration = resolvedPlaybackDuration(
            engine: state.duration,
            library: track.durationMs
        )
        guard duration > 0 else { return .hidden }
        let ratio = elapsed.isFinite ? elapsed / duration : 0
        return MiniPlayerBar.Progress(
            fraction: Float(min(max(ratio, 0), 1)),
            visible: true
        )
    }

    private static func preview(
        from neighbor: QueueNeighbor,
        subtitle: MiniPlayerBar.Content.StaticText?
    ) -> MiniPlayerBar.Content.Preview? {
        switch neighbor {
        case .available(let track):
            return MiniPlayerBar.Content.Preview(
                title: track.title,
                subtitle: subtitle,
                artworkPath: track.artworkPath
            )
        case .unavailable:
            return nil
        }
    }
}
