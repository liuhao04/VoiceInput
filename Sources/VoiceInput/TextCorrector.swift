import Foundation

/// 修正服务商。当前只实现智谱 GLM（OpenAI 兼容端点）；
/// Claude API / 无头 Claude 订阅按产品方案属于第三步，此处预留枚举位。
enum CorrectionService: String, Codable, CaseIterable {
    case glm

    var displayName: String {
        switch self {
        case .glm: return "智谱 GLM"
        }
    }

    var baseURL: String {
        switch self {
        case .glm: return "https://open.bigmodel.cn/api/paas/v4"
        }
    }

    /// 该服务商的凭证获取页，供设置界面引导用户
    var credentialURL: String {
        switch self {
        case .glm: return "https://open.bigmodel.cn/usercenter/apikeys"
        }
    }
}

/// 质量档。用户面对的是"要快还是要准"，模型 ID 由档位映射，
/// 模型迭代时只改这里的映射表，用户无感。
enum CorrectionQuality: String, Codable, CaseIterable {
    case fast
    case balanced
    case high

    var displayName: String {
        switch self {
        case .fast: return "快"
        case .balanced: return "均衡"
        case .high: return "高"
        }
    }

    /// 档位 → 具体模型 ID。
    ///
    /// GLM 当前**所有档位都用 `glm-5.2`**，理由（2026-07-31 实测）：
    /// - `glm-4.7-flashx` 在本账号上 9/9 调用返回 429 `1113 余额不足或无可用资源包`。
    ///   选它等于每次都白等一个往返再降级回原文。**不要因为它在 ai-info 早期能用就加回来**，
    ///   要加先用真实 key 打一次确认它真的通。
    /// - 免费的 `glm-4.7-flash` 一律不用：共享池拥塞（429 code 1305）会把请求拖到分钟级。
    /// - `glm-5.2` 短文本修正的实测中位延迟约 2.3s，质量够用，没有换档的必要。
    ///
    /// 枚举保留三档是为了 Claude API 接入时（Haiku / Sonnet / Opus 是真实差异）复用。
    /// 服务商只有一个可用模型时，设置界面会自动隐藏档位选择（见 `hasModelChoice`）。
    func model(for service: CorrectionService) -> String {
        switch service {
        case .glm:
            return "glm-5.2"
        }
    }
}

extension CorrectionService {
    /// 该服务商是否真的提供多个可选模型。只有一个时不给用户看假的档位选择。
    var hasModelChoice: Bool {
        Set(CorrectionQuality.allCases.map { $0.model(for: self) }).count > 1
    }
}

/// 一条上下文：实际被采纳的文本 + 采纳时间。
/// 存的永远是最终版本（用户手改 > 模型修正 > ASR 原文），因为写入发生在文本被采用之后。
struct ContextEntry: Codable, Equatable {
    let time: Date
    let text: String
}

enum CorrectionError: Error, Equatable {
    /// 未启用或缺少 API Key
    case notConfigured
    /// 超过本地预算时间
    case timedOut
    /// 用户主动放弃（ESC / 再次按触发键）
    case cancelled
    /// 网络层失败
    case network(String)
    /// HTTP 非 2xx
    case badStatus(Int, String)
    /// 服务商账号余额不足 / 无可用资源包（GLM code 1113）。
    /// 单独一类是因为修正失败会静默降级成粘贴原文，用户只会觉得"修正好像没生效"，
    /// 不把欠费和一般网络故障区分开就查不出原因。
    case insufficientBalance(String)
    /// 响应结构不符合预期
    case malformed
    /// 模型返回空内容
    case empty
    /// 模型返回的内容明显不是"修正后的原文"（例如答非所问、长篇解释）
    case implausible
    /// 长度护栏只拦异常增长；非空缩短结果交给用户通过 diff 审阅。
    case lengthOutOfRange

    var userMessage: String {
        switch self {
        case .notConfigured: return "未配置修正服务"
        case .timedOut: return "修正超时"
        case .cancelled: return "已取消修正"
        case .network: return "修正请求失败"
        case .insufficientBalance: return "修正服务余额不足，请到服务商控制台充值"
        case .badStatus(let code, _): return "修正服务返回错误（\(code)）"
        case .malformed, .empty, .implausible: return "修正结果异常"
        case .lengthOutOfRange: return "修正结果增长过多，已保留原文"
        }
    }
}

/// Explicit request snapshot lets Settings test a draft without changing live configuration.
struct CorrectionRequestConfiguration {
    let service: CorrectionService
    let model: String
    let apiKey: String
    let timeout: Double
    let removeFillers: Bool

    static var current: Self {
        Self(service: Config.correctionService, model: Config.correctionModelID,
             apiKey: Config.correctionAPIKey, timeout: Config.correctionTimeout,
             removeFillers: Config.correctionRemoveFillers)
    }
}

/// 大模型文本修正。
///
/// 设计要点（详见 docs/ai-correction-product-spec.md）：
/// - **先修正再粘贴**，绝不改写已经贴出去的内容
/// - 任何失败都降级为粘贴原文，绝不阻断语音输入
/// - 分段/标点/断句全部交给模型在 prompt 里按语义判断，本地不做任何启发式
final class TextCorrector {
    static let shared = TextCorrector()

    /// 送入上下文的最近输入条数。
    /// 30 条约 1~2k token，对 GLM 的成本和延迟都可忽略，换来的是明显更宽的专名覆盖面。
    static let contextLimit = 30

    /// 上下文的最大保鲜期。
    ///
    /// 2026-08-03 从 2 小时上调到 12 小时：实测日志里连续两次修正都是"上下文 0 条"，
    /// 因为真实使用是零散的（今天用几次、隔一天再用），2 小时窗口几乎总是空的，
    /// 等于这个功能没生效。12 小时覆盖一个完整工作日，跨天的旧话题仍会自然过期。
    /// 冷启动的专名问题已由专名词典解决，上下文只需负责话题连续性。
    static let contextMaxAge: TimeInterval = 12 * 60 * 60

    /// 过滤掉过期条目，并只保留最近 contextLimit 条。纯函数，可单测。
    static func freshContext(_ entries: [ContextEntry], now: Date = Date()) -> [ContextEntry] {
        let alive = entries.filter { now.timeIntervalSince($0.time) <= contextMaxAge }
        return Array(alive.suffix(contextLimit))
    }

    private let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: cfg)
    }

    init(session: URLSession) {
        self.session = session
    }

    // MARK: - Prompt 构建（纯函数，可单测）

    /// 系统提示词。分「保留原话」和「清理赘词」两套，由 `Config.correctionRemoveFillers` 选。
    ///
    /// 两套 prompt 而不是本地词表：赘词和实词的区别只有语境能判断
    /// （「**那个**文件在哪」里的"那个"是指示代词），本地维护 `呃/那个/就是说` 之类的
    /// 词表必然误删。凡是需要理解意思的，一律交给模型。
    ///
    /// 【排版】里分段那条是两轮实测校准出来的，**改之前先看这段历史**：
    /// 1. 只说"按语义分段换行" → 模型一个换行都不给，159 字口述堆成一整段。
    /// 2. 加"宁可多分一段，也不要堆成一坨" → 摆到另一个极端，每句话都换行，
    ///    同一件事的追问确认也被拆开。
    /// 3. 改成"默认整段不分" → 又摆回不分，连"做完功能"+"订高铁票"这种明显两件事都不分。
    /// 4. 现在这版：给**唯一判据**（换了另一件不相关的事）+ **正反例并给**。
    ///    单方向施压一定会摆过头，必须两个方向同时标定边界。
    ///
    /// ⚠️ 反例的措辞有讲究：它原本以「另外，」开头，而「另外」正是真·话题切换的信号词，
    /// 结果模型学成"看到另外也别分"，D/E 这类明显两件事全不分了。反例开头不能带切换信号词。
    static func systemPrompt(removeFillers: Bool) -> String {
        let correctness = removeFillers
            ? """
            【纠错】
            - 修正同音字、近音字、专有名词的写法与大小写、中英文混排。
            - **严禁增加**语义内容：不补充信息、不解释、不回答文本里的问题、不总结、不评论。
              删除只限于下面【口语清理】允许的范围。
            - 拿不准就保持原样，宁可不改也不要改错。
            """
            : """
            【纠错】
            - 修正同音字、近音字、专有名词的写法与大小写、中英文混排。
            - 严禁增删语义内容：不补充信息、不解释、不回答文本里的问题、不总结、不评论。
            - 拿不准就保持原样，宁可不改也不要改错。
            """

        let fillers = removeFillers
            ? """


            【口语清理】
            - 输出最终要表达的一版通顺口述：清理迟疑、重复起头、自我打断，以及已被后半句替代的残句；合并重复成分，必要时只调整局部语序和连接词。
            - 明确自我更正只保留最后确定的说法，不保留已经作废的试探过程。例如「选红色，不，选蓝色」整理为「选蓝色」。
            - 尚未决定不能替用户拍板。例如「红色还是蓝色，我再想想」必须保留两个选项和不确定性。
            - 强调、对比、列举、否定、条件、数量、先后顺序及等待确认等操作限制必须保留；不要把讨论变成执行指令。
            - 「那个」「这个」当指示代词用时（那个文件、这个项目）是实词，必须保留。
            - 不要全文润色、改成书面语或改变原意和语气。不流畅不等于有内容可删；缺失的对象或动作不得靠猜测补齐。
            """
            : """


            【保留原话】
            - 用户要的是逐字保真。口头禅、语气词、重复起头一律保留，只做纠错和排版。
            """

        return """
        你是语音识别结果的校对员。用户通过语音口述产生了一段文本，你要修正识别错误并整理排版。

        \(correctness)\(fillers)

        【纠错依据】
        - 先判断本句已有的信息，再参考最近输入与专名词典。最近输入可能是其他话题或含识别错误，不能当成确定答案。
        - 替换实词必须同时有读音或字形接近的依据，以及本句语义支持；仅仅让句子更通顺、更符合常识，不是替换依据。
        - 专名词典只提供候选拼写，不是强制替换指令。复合词中只有一部分匹配时，不得把其余部分也改成词典里的内容。
        - 找不到足够依据时保留原词；不要把不明确的词扩展成自己猜测的具体概念，不要编造缺失的动作、对象、原因或确认条件。
        - 普通名词的对象或含义尚不明确时，保持其原有词形和模糊性；不能为了让句子完整、专业或顺口而给名词补字。清理口述残句不等于补全没有说出的实词。
          例如「这个点还没定」不能擅自扩成「这个时间点还没定」；「处理这批料」不能擅自扩成「处理这批资料」。这些扩写虽然通顺，却新增了原文没有确定的信息。
        - 在输出前核对每处实词替换：无法说明读音或字形依据及当前句意支持的，撤回这处替换。只输出文本，不输出核对过程。

        【排版】
        - 句内按语义补齐逗号、顿号等标点。
        - **分段**：分段的**唯一理由**是「一件事说完了，开始说另一件不相关的事」。在两件事的交界处换行。
          同一件事的展开一律留在同一段，包括举例、罗列、补充、追问、确认，哪怕说了三五句、中间有多个问号。
          - **不分**（整段都在问同一件事）：「我想再跟你确认一下，stage0 这个阶段会产生的产物都有什么？是一、产物存档，二、母题卡，三、禁用清单，是这些吗？那么评审报告该放到哪里呢」
          - **要分**（两件事互不相关，交界处换行）：「先帮我把专名词典的导入做完」换行「我明天要去北京出差，帮我看一下有没有早上的高铁票」
          - **要分**（三件事，两处换行）：「把昨天崩溃的日志发我看看」换行「记得把测试补上」换行「下周的评审会帮我约一下时间」
        - **段与段之间只用一个换行，不要留空行。**
        - **不要在整段文本的末尾添加句号、问号、感叹号**。用户常常把结果粘进搜索框或命令行，末尾的结束标点是多余的。段落中间的标点正常保留。

        【输出】
        直接输出修正后的文本本身。不要任何前言、说明、引号包裹或代码块包裹。
        """
    }

    /// 构建用户消息。三块用明确的分隔标记隔开，避免模型把参考资料当成需要修正的内容。
    ///
    /// 专名词典**只给词、不给映射**。给映射（"把 cloud 改成 claude"）等于把替换规则
    /// 无法做语境判断的机械缺陷传染给模型，反而抹掉它本来具备的判断力。
    static func buildUserPrompt(text: String, context: [String], properNouns: [String] = []) -> String {
        var parts: [String] = []

        let nouns = properNouns
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !nouns.isEmpty {
            parts.append("""
            以下仅是用户可能使用的专名候选，不表示本次文本提到了它们。只有读音或字形接近且本句语义支持时才参考其拼写。
            注意：词表里的词未必出现在本次文本中，**不要为了用上它们而改变原意**。
            只匹配复合词的一部分不能套用整个专名；没有可靠候选就保留原词，不用词典补全缺失内容。
            <专名词典>
            \(nouns.joined(separator: "\n"))
            </专名词典>
            """)
        }

        let usable = context
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .suffix(contextLimit)
        if !usable.isEmpty {
            parts.append("""
            以下是该用户最近几次的语音输入，仅供你判断用词习惯和当前话题，不要修正它们、不要输出它们：
            <最近输入>
            \(usable.joined(separator: "\n"))
            </最近输入>
            """)
        }

        parts.append("""
        请按系统要求纠错和整理下面这段口述；无法确定的实词保留原样，不猜测补全。只输出结果：
        <待修正>
        \(text)
        </待修正>
        """)
        return parts.joined(separator: "\n\n")
    }

    /// 构建 OpenAI 兼容的请求体。
    ///
    /// `thinking: disabled` 是必须的：GLM-4.7 及以后默认是 thinking 模型，
    /// 不关会平白烧掉上百 reasoning token、把延迟拖到几十秒，
    /// 且 thinking 会吃掉 max_tokens 预算导致输出被截断。（来自 ai-info 实测）
    static func buildRequestBody(
        model: String,
        text: String,
        context: [String],
        properNouns: [String] = [],
        removeFillers: Bool = true
    ) -> [String: Any] {
        // 中文大致 1 字 ≈ 1~2 token，留 3 倍余量，并给一个下限和上限
        let budget = min(4096, max(512, text.count * 3))
        return [
            "model": model,
            "messages": [
                ["role": "system", "content": systemPrompt(removeFillers: removeFillers)],
                ["role": "user", "content": buildUserPrompt(text: text, context: context, properNouns: properNouns)],
            ],
            "thinking": ["type": "disabled"],
            "temperature": 0.2,
            "max_tokens": budget,
            "stream": false,
        ]
    }

    // MARK: - 响应解析（纯函数，可单测）

    /// 增长护栏：超过这个比例的新增内容仍拒绝。缩短不能仅凭字数判错，交给 diff 审阅。
    static let lengthGuardRatio: Double = 0.30

    /// 绝对字数下限：变化字数不超过这个值时，不管百分比多高都放行。
    /// 短文本天然会被百分比噪声误伤——3 个字改 1 个字就是 33%，
    /// 但这种改动本身风险很低，不该被护栏拦下来。这是确定性数值判断，
    /// 符合"本地只做确定性处理"的通则，不涉及任何语义判断。
    static let lengthGuardMinDelta: Int = 3

    /// 纯函数：判断增长是否超出护栏。不判断缩短是否合理，也不授权自动采用结果。
    static func lengthOutOfGuard(original: Int, corrected: Int) -> Bool {
        guard original > 0 else { return false }
        let delta = corrected - original
        guard delta > lengthGuardMinDelta else { return false }
        let ratio = Double(delta) / Double(original)
        return ratio > lengthGuardRatio
    }

    /// 从 OpenAI 兼容响应里取出修正后的文本，并做基本合理性检查。
    ///
    /// 两层拦截，拦的是两类不同的问题：
    /// - `.implausible`：模型明显没在做校对（答非所问、长篇解释），量级远超正常修正。
    /// - `.lengthOutOfRange`：超过 30% 且多于 3 字的增长，可能塞入了原文没有的内容。
    /// 非空缩短不在这里拒绝：口述去重也可能显著缩短，是否误删由用户看 diff 决定。
    static func parseResponse(_ data: Data, originalText: String) -> Result<String, CorrectionError> {
        guard
            let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else {
            return .failure(.malformed)
        }
        // 服务端错误体：{"error": {"message": ..., "code": ...}}
        if let err = root["error"] as? [String: Any] {
            let msg = (err["message"] as? String) ?? "未知错误"
            let code = (err["code"] as? String) ?? String(describing: err["code"] ?? "")
            if isArrears(code: code, message: msg) {
                return .failure(.insufficientBalance(msg))
            }
            return .failure(.badStatus(0, msg))
        }
        guard
            let choices = root["choices"] as? [[String: Any]],
            let first = choices.first,
            let message = first["message"] as? [String: Any],
            let raw = message["content"] as? String
        else {
            return .failure(.malformed)
        }

        let cleaned = normalizeCorrectedText(stripWrappers(raw))
        if cleaned.isEmpty {
            return .failure(.empty)
        }
        // 模型答非所问（写了一大段解释）时长度会离谱地膨胀，直接判废用原文
        if cleaned.count > max(originalText.count * 2 + 40, 80) {
            Log.log("[Correct] 拒绝异常增长 原文\(originalText.count)字→候选\(cleaned.count)字 候选: \(forLog(cleaned))")
            return .failure(.implausible)
        }
        // 只拦异常增长；缩短后的非空文本返回面板显示 diff，不自动插入。
        if lengthOutOfGuard(original: originalText.count, corrected: cleaned.count) {
            Log.log("[Correct] 增长护栏拒绝 原文\(originalText.count)字→候选\(cleaned.count)字 候选: \(forLog(cleaned))")
            return .failure(.lengthOutOfRange)
        }
        return .success(cleaned)
    }

    /// 日志用的文本形式：把换行显式化，过长时截断，避免一条日志刷屏。
    static func forLog(_ text: String, limit: Int = 200) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: "⏎")
        if flat.count <= limit { return flat }
        return String(flat.prefix(limit)) + "…(共\(flat.count)字)"
    }

    /// 判断服务端错误是不是"账号没钱了"。
    /// GLM 用 code `1113`，文案是"余额不足或无可用资源包,请充值"。
    /// 这类错误和网络故障的处置完全不同（一个要充值，一个等一会儿就好），必须分开。
    static func isArrears(code: String, message: String) -> Bool {
        if code == "1113" { return true }
        let markers = ["余额不足", "无可用资源包", "请充值", "欠费", "insufficient balance", "quota"]
        let lowered = message.lowercased()
        return markers.contains { lowered.contains($0.lowercased()) }
    }

    /// 修正结果的本地归一化。
    ///
    /// 只做**确定性**处理，不做任何需要语义判断的事（那些一律交给模型）：
    /// - 去掉整段末尾的结束标点。prompt 里已经要求过，这里是兜底 —— 模型不保证每次都听话，
    ///   而"末尾有没有句号"是纯形式判断，本地做更可靠。语音结果常被粘进搜索框和命令行，
    ///   尾巴上一个句号很碍事，这也是快速通道 `TextReplacer` 一直在做的事。
    /// - 压掉多余的空行，避免模型分段时留下三四个连续换行。
    static func normalizeCorrectedText(_ text: String) -> String {
        // 段间只留一个换行。模型即使被 prompt 要求了也常给空行，这里做确定性兜底。
        // 空行在粘贴目标里（聊天框、命令行、代码注释）几乎总是多余的。
        var s = text.replacingOccurrences(
            of: "\n{2,}",
            with: "\n",
            options: .regularExpression
        )
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return TextReplacer.removeTrailingPunctuation(s)
    }

    /// 去掉模型偶尔加上的代码块围栏和整体引号包裹
    static func stripWrappers(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        if s.hasPrefix("```") {
            var lines = s.components(separatedBy: "\n")
            lines.removeFirst()
            if let last = lines.last, last.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                lines.removeLast()
            }
            s = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let quotePairs: [(Character, Character)] = [("\"", "\""), ("“", "”"), ("「", "」"), ("『", "』")]
        for (open, close) in quotePairs {
            if s.count >= 2, s.first == open, s.last == close {
                s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        return s
    }

    // MARK: - 发起修正

    /// 是否已具备可用配置（启用 + 有 key）
    static var isReady: Bool {
        Config.correctionEnabled && !Config.correctionAPIKey.isEmpty
    }

    /// 前台应用是否命中敏感黑名单（产品方案 §6.4 第 3 条）。纯函数，可单测。
    ///
    /// 命中时上层必须**完全不发修正请求**（不只是不用结果——请求本身就不该发出去），
    /// 因为一旦发出，文本已经离开本机到达第三方服务器，"事后丢弃"挽救不了。
    /// bundleID 为 nil（取不到前台应用信息）时保守放行，不拦——拦住会让功能在正常场景
    /// 里意外失效，而"取不到 bundle id"本身极少发生在真正敏感的场景（那些都是有明确
    /// bundle id 的原生 app）。
    static func isSensitiveApp(bundleID: String?, blacklist: [String] = Config.sensitiveAppBundleIDs) -> Bool {
        guard let bundleID = bundleID, !bundleID.isEmpty else { return false }
        return blacklist.contains(bundleID)
    }

    /// 修正一段文本。completion 保证在主线程被调用**恰好一次**，
    /// 且一定会在 Config.correctionTimeout 内返回（超时走 .timedOut）。
    ///
    /// 返回的 cancel 闭包用于用户主动放弃（ESC / 再次按触发键）。
    @discardableResult
    func correct(
        text: String,
        context: [String],
        properNouns: [String] = [],
        completion: @escaping (Result<String, CorrectionError>) -> Void
    ) -> () -> Void {
        guard Self.isReady else {
            DispatchQueue.main.async { completion(.failure(.notConfigured)) }
            return {}
        }

        return correct(text: text, context: context, properNouns: properNouns,
                       configuration: .current, completion: completion)
    }

    /// Settings probes call this overload with synthetic text and an explicit draft.
    @discardableResult
    func correct(
        text: String,
        context: [String],
        properNouns: [String] = [],
        configuration: CorrectionRequestConfiguration,
        completion: @escaping (Result<String, CorrectionError>) -> Void
    ) -> () -> Void {
        let service = configuration.service
        let model = configuration.model
        let timeout = configuration.timeout
        let apiKey = configuration.apiKey
        guard !apiKey.isEmpty else {
            DispatchQueue.main.async { completion(.failure(.notConfigured)) }
            return {}
        }

        guard let url = URL(string: service.baseURL + "/chat/completions") else {
            DispatchQueue.main.async { completion(.failure(.notConfigured)) }
            return {}
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let body = Self.buildRequestBody(
            model: model, text: text, context: context,
            properNouns: properNouns, removeFillers: configuration.removeFillers
        )
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else {
            DispatchQueue.main.async { completion(.failure(.malformed)) }
            return {}
        }
        request.httpBody = bodyData

        // 只允许回调一次：超时 / 网络返回 / 用户取消三者竞争
        let settled = Settled()
        let started = CFAbsoluteTimeGetCurrent()

        func finish(_ result: Result<String, CorrectionError>) {
            guard settled.claim() else { return }
            let cost = CFAbsoluteTimeGetCurrent() - started
            // 记下修正前后的实际文本：只记字数的话，事后完全无法判断修正质量好不好，
            // 而"效果不好"恰恰是最需要复盘的反馈（2026-08-03 加）。
            switch result {
            case .success(let s):
                Log.log(String(format: "[Correct] 完成 model=%@ 用时=%.2fs 原文%d字→修正%d字", model, cost, text.count, s.count))
                if s == text {
                    Log.log("[Correct] 修正前后一致，原文: \(Self.forLog(text))")
                } else {
                    Log.log("[Correct] 修正前: \(Self.forLog(text))")
                    Log.log("[Correct] 修正后: \(Self.forLog(s))")
                }
            case .failure(let e):
                Log.log(String(format: "[Correct] 失败 model=%@ 用时=%.2fs 原因=%@", model, cost, String(describing: e)))
                Log.log("[Correct] 未修正的原文: \(Self.forLog(text))")
            }
            DispatchQueue.main.async { completion(result) }
        }

        let task = session.dataTask(with: request) { data, response, error in
            if let error = error {
                let ns = error as NSError
                if ns.code == NSURLErrorCancelled { return }  // 由 cancel/超时路径负责回调
                if ns.code == NSURLErrorTimedOut {
                    finish(.failure(.timedOut))
                } else {
                    finish(.failure(.network(error.localizedDescription)))
                }
                return
            }
            guard let data = data else {
                finish(.failure(.malformed))
                return
            }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                // 欠费是 HTTP 429 + body 里的 code 1113，先按错误体分类再退回通用状态码
                if case .failure(let parsed) = Self.parseResponse(data, originalText: text),
                   case .insufficientBalance = parsed {
                    finish(.failure(parsed))
                    return
                }
                let snippet = String(data: data.prefix(300), encoding: .utf8) ?? ""
                finish(.failure(.badStatus(http.statusCode, snippet)))
                return
            }
            finish(Self.parseResponse(data, originalText: text))
        }

        // 本地预算兜底：即使 URLSession 因任何原因不回调，也要在预算内解除面板等待
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak task] in
            guard !settled.isSettled else { return }
            task?.cancel()
            finish(.failure(.timedOut))
        }

        Log.log("[Correct] 发起修正 service=\(service.rawValue) model=\(model) 原文\(text.count)字 上下文\(min(context.count, Self.contextLimit))条 专名\(properNouns.count)个 预算\(timeout)s")
        task.resume()

        return { [weak task] in
            guard !settled.isSettled else { return }
            task?.cancel()
            finish(.failure(.cancelled))
        }
    }
}

/// 一次性认领标记，保证竞态下 completion 只被调用一次
private final class Settled {
    private let lock = NSLock()
    private var done = false

    var isSettled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return done
    }

    /// 认领成功返回 true；已被认领过返回 false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
