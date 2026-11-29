import Foundation

/// 从酷狗 KRC 的 `[language:…]` 头里解出**逐行译文**。
///
/// 酷狗把译文单独装在头标签里（正文文件本身没有译文行）：
/// ```
/// [language:<base64 JSON>]
/// ```
/// 那份 JSON 的结构（`type` 分语种）：
/// ```
/// { "content": [ { "language": …, "type": 1, "lyricContent": [ ["译文1"], ["译文2"], … ] } ], "version": … }
/// ```
/// `type = 1` 是翻译、`type = 0` 是罗马音（注音）—— 我们**只要 type 1**。
/// `lyricContent` 是二维数组，每项 `[0]` 是那一行译文；`"//"` 表示这一行没译文。
///
/// 🔴 **照抄 Lyricify** `KrcParser.cs` 的 `KrcTranslationParser.GetTranslationFromKrc`
///（`未命名文件夹 2/Lyricify-Lyrics-Helper-master/.../Parsers/KrcParser.cs:219-250`）：
/// 取标签 → base64 解 → JSON → 找 `type == 1` → 逐条取 `[0]`；`type` 判据、`"//"` 空值、
/// 按下标对齐歌词行，全都不改。项目里的副本规格见 `docs/设计/获取歌词-酷狗源.md` §C 表第 9 行。
///
/// ⚠️ **纯函数、不碰歌词模型**：只负责"解出 `[String]`"，挂到哪一行是调用方的事。
/// 解不出来（没标签 / base64 坏 / JSON 结构不对 / 没有 type 1）一律 `nil` —— When in doubt
/// 宁可没有译文，也不能把编出来的东西喂给歌词。
enum KugouTranslationDecoder {

    /// `type == 1`（翻译）。`type == 0` 是罗马音，不要。
    private static let translationType = 1

    /// 从 KRC 明文里解出译文数组，**下标与歌词行一一对应**。
    /// - returns: 每行译文；某行没译文时是空串 `""`（对应 Lyricify 的 `"//"` → `""`）。
    ///            整份没有译文载荷时 `nil`。
    static func translations(in krc: String) -> [String]? {
        guard let payload = tagValue(in: krc, named: "language"),
              let data = Data(base64Encoded: payload),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let contents = json["content"] as? [[String: Any]]
        else { return nil }

        // Lyricify 用 FirstOrDefault(t => t.Type == 1)：取第一条 type 1，不是合并所有。
        guard let translation = contents.first(where: { ($0["type"] as? Int) == translationType }),
              let rows = translation["lyricContent"] as? [[Any]],
              !rows.isEmpty
        else { return nil }

        // 每项取 [0]；Lyricify 把 "//" 当"这行没译文" ⇒ 空串。
        return rows.map { row in
            guard let text = row.first as? String else { return "" }
            return text == "//" ? "" : text
        }
    }

    /// 把译文**内联成正文的相邻行**（Text → Text，纯函数）。
    ///
    /// 🔴 **为什么必须在清洗之前内联**：源客户端会先删制作信息行，若在那之后才按
    /// "行号"挂译文，行的基准已经短了几行，译文就整体错位（实测酷狗 "Legends Never
    /// Die" 从第 5 句才冒出译文、且内容串了 4 行）。把译文写成正文的**同时间戳相邻行**，
    /// 让它跟正文行一起过清洗、一起被解析 —— 两者永不脱节，配对策略再按时间戳并回一行。
    ///
    /// - 只给 `[起,长]` 的正文行注入；某行译文为空（酷狗的 `"//"`）就不写附属行。
    /// - 译文行的起点比正文晚 1ms（配对容差 2ms 内）：保证解析后正文稳定排在前面，
    ///   配对时原文不会被当成附属行。
    /// - 没有译文载荷 ⇒ 原文逐字节返回。
    static func injectingTranslations(into krc: String) -> String {
        guard let translations = translations(in: krc) else { return krc }
        var output: [String] = []
        var lineIndex = 0
        for line in krc.components(separatedBy: .newlines) {
            output.append(line)
            guard let head = krcHead(of: line) else { continue }
            // 译文数组按 KRC 行序编排，含制作信息行的空位 —— 每个 `[起,长]` 行占一项。
            if lineIndex < translations.count {
                let text = translations[lineIndex]
                if !text.isEmpty {
                    output.append(advanced(head: head, byMilliseconds: 1) + text)
                }
            }
            lineIndex += 1
        }
        return output.joined(separator: "\n")
    }

    /// KRC 行的行头 `[起,长]`（行首、纯数字）。别的标签（`[language:…]`）不算。
    private static let lineHeadPattern = try? NSRegularExpression(
        pattern: #"^\[\d+,\d+\]"#
    )

    private static func krcHead(of line: String) -> String? {
        guard let pattern = lineHeadPattern,
              let match = pattern.firstMatch(
                  in: line, range: NSRange(location: 0, length: (line as NSString).length)
              )
        else { return nil }
        return (line as NSString).substring(with: match.range)
    }

    /// 把 `[起,长]` 的起点推后几毫秒，长不变。
    private static func advanced(head: String, byMilliseconds delta: Int) -> String {
        guard let comma = head.firstIndex(of: ","),
              let start = Int(head[head.index(after: head.startIndex)..<comma])
        else { return head }
        return "[\(start + delta)\(head[comma...])"
    }

    /// 取 `[name:value]` 标签里 `value` 的那一段（第一个匹配）。没有就 `nil`。
    private static func tagValue(in text: String, named name: String) -> String? {
        let open = "[" + name + ":"
        guard let start = text.range(of: open) else { return nil }
        let valueStart = start.upperBound
        guard let end = text.range(of: "]", range: valueStart..<text.endIndex) else { return nil }
        return String(text[valueStart..<end.lowerBound])
    }
}
