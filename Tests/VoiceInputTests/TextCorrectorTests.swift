import XCTest
@testable import VoiceInput

/// TextCorrector 的纯函数部分：prompt 构建、响应解析、模型映射。
/// 不发网络请求。
final class TextCorrectorTests: XCTestCase {

    // MARK: - 质量档 → 模型映射

    func testQualityMapsToConcreteModelIDs() {
        for quality in CorrectionQuality.allCases {
            XCTAssertEqual(quality.model(for: .glm), "glm-5.2")
        }
    }

    /// 免费 flash 档在 ai-info 实测会遭遇共享池拥塞（429 code 1305），把批次拖到分钟级。
    /// `glm-4.7-flashx` 则在本账号 2026-07-31 实测 9/9 返回 429 code 1113 余额不足。
    /// 两者都不得被任何档位选中 —— 选中等于每次白等一个往返再降级回原文。
    func testNoQualityMapsToUnusableGLMModels() {
        let banned = ["glm-4.7-flash", "glm-4.7-flashx", "glm-4-flash", "glm-4.6v-flash"]
        for quality in CorrectionQuality.allCases {
            let model = quality.model(for: .glm)
            XCTAssertFalse(banned.contains(model), "\(quality) 映射到了不可用模型 \(model)")
            XCTAssertFalse(model.contains("flash"), "\(quality) 映射到了 flash 系模型 \(model)")
        }
    }

    /// 服务商只有一个可用模型时不该给用户看三个档位 —— 那是假选择。
    func testGLMReportsNoModelChoiceWhileItHasASingleModel() {
        XCTAssertFalse(CorrectionService.glm.hasModelChoice)
    }

    // MARK: - 欠费识别

    /// 修正失败会静默降级成粘贴原文，用户只会觉得"修正好像没生效"。
    /// 欠费必须和一般故障分开，否则查不出原因（一个要充值，一个等等就好）。
    func testArrearsDetectionByGLMErrorCode() {
        XCTAssertTrue(TextCorrector.isArrears(code: "1113", message: "余额不足或无可用资源包,请充值。"))
    }

    func testArrearsDetectionByMessageWhenCodeMissing() {
        XCTAssertTrue(TextCorrector.isArrears(code: "", message: "余额不足或无可用资源包,请充值。"))
        XCTAssertTrue(TextCorrector.isArrears(code: "", message: "Insufficient balance"))
    }

    func testOrdinaryErrorsAreNotTreatedAsArrears() {
        XCTAssertFalse(TextCorrector.isArrears(code: "1305", message: "该模型当前访问量过大"))
        XCTAssertFalse(TextCorrector.isArrears(code: "1211", message: "模型不存在，请检查模型代码。"))
    }

    func testParseClassifiesArrearsErrorBody() {
        let data = try! JSONSerialization.data(
            withJSONObject: ["error": ["message": "余额不足或无可用资源包,请充值。", "code": "1113"]]
        )
        let result = TextCorrector.parseResponse(data, originalText: "x")
        guard case .failure(.insufficientBalance) = result else {
            return XCTFail("应识别为余额不足，实际 \(result)")
        }
    }

    func testArrearsErrorHasActionableUserMessage() {
        let msg = CorrectionError.insufficientBalance("余额不足").userMessage
        XCTAssertTrue(msg.contains("余额不足"))
        XCTAssertTrue(msg.contains("充值"))
    }

    // MARK: - Prompt 构建

    func testUserPromptContainsTextToCorrect() {
        let prompt = TextCorrector.buildUserPrompt(text: "帮我打开 cloud", context: [])
        XCTAssertTrue(prompt.contains("帮我打开 cloud"))
        XCTAssertTrue(prompt.contains("<待修正>"))
    }

    func testUserPromptOmitsContextBlockWhenNoContext() {
        let prompt = TextCorrector.buildUserPrompt(text: "测试", context: [])
        XCTAssertFalse(prompt.contains("<最近输入>"))
    }

    func testUserPromptIncludesContextAndMarksItNotToBeCorrected() {
        let prompt = TextCorrector.buildUserPrompt(
            text: "再帮我跑一下 cloud",
            context: ["我在用 Claude Code 写这个项目", "Claude 的响应有点慢"]
        )
        XCTAssertTrue(prompt.contains("<最近输入>"))
        XCTAssertTrue(prompt.contains("我在用 Claude Code 写这个项目"))
        XCTAssertTrue(prompt.contains("Claude 的响应有点慢"))
        XCTAssertTrue(prompt.contains("不要修正它们"))
        // 待修正文本必须出现在上下文之后，避免模型混淆边界
        let ctxRange = prompt.range(of: "<最近输入>")!
        let targetRange = prompt.range(of: "<待修正>")!
        XCTAssertTrue(ctxRange.lowerBound < targetRange.lowerBound)
    }

    func testUserPromptDropsBlankContextEntries() {
        let prompt = TextCorrector.buildUserPrompt(text: "测试", context: ["  ", "\n", ""])
        XCTAssertFalse(prompt.contains("<最近输入>"))
    }

    func testUserPromptKeepsOnlyTheMostRecentContextEntries() {
        let total = TextCorrector.contextLimit + 5
        let context = (1...total).map { "第\($0)条内容" }
        let prompt = TextCorrector.buildUserPrompt(text: "测试", context: context)

        XCTAssertTrue(prompt.contains("第\(total)条内容"), "最新一条必须在")
        XCTAssertTrue(prompt.contains("第\(total - TextCorrector.contextLimit + 1)条内容"), "窗口内最旧一条必须在")
        XCTAssertFalse(
            prompt.contains("第\(total - TextCorrector.contextLimit)条内容"),
            "只应保留最近 \(TextCorrector.contextLimit) 条"
        )
        XCTAssertFalse(prompt.contains("第1条内容"))
    }

    // MARK: - 专名词典

    func testUserPromptOmitsDictionaryBlockWhenEmpty() {
        let prompt = TextCorrector.buildUserPrompt(text: "测试", context: [], properNouns: [])
        XCTAssertFalse(prompt.contains("<专名词典>"))
    }

    func testUserPromptIncludesProperNouns() {
        let prompt = TextCorrector.buildUserPrompt(
            text: "田轨号劫又打了两把",
            context: [],
            properNouns: ["天轨浩劫", "无头 chrome"]
        )
        XCTAssertTrue(prompt.contains("<专名词典>"))
        XCTAssertTrue(prompt.contains("天轨浩劫"))
        XCTAssertTrue(prompt.contains("无头 chrome"))
    }

    /// 词典只给词、不给映射。给映射等于把替换规则"无法做语境判断"的机械缺陷
    /// 传染给模型，反而抹掉它本来具备的判断力。
    func testDictionaryBlockTellsModelNotToForceTheWordsIn() {
        let prompt = TextCorrector.buildUserPrompt(text: "测试", context: [], properNouns: ["天轨浩劫"])
        XCTAssertTrue(prompt.contains("不要为了用上它们而改变原意"))
        XCTAssertTrue(prompt.contains("未必出现在本次文本中"))
    }

    func testDictionaryComesBeforeContextAndTarget() {
        let prompt = TextCorrector.buildUserPrompt(
            text: "待修文本",
            context: ["最近说的话"],
            properNouns: ["天轨浩劫"]
        )
        let dict = prompt.range(of: "<专名词典>")!
        let ctx = prompt.range(of: "<最近输入>")!
        let target = prompt.range(of: "<待修正>")!
        XCTAssertTrue(dict.lowerBound < ctx.lowerBound)
        XCTAssertTrue(ctx.lowerBound < target.lowerBound)
    }

    func testDictionaryDropsBlankEntries() {
        let prompt = TextCorrector.buildUserPrompt(text: "测试", context: [], properNouns: ["  ", "\n"])
        XCTAssertFalse(prompt.contains("<专名词典>"))
    }

    func testRequestBodyCarriesProperNouns() {
        let body = TextCorrector.buildRequestBody(
            model: "glm-5.2", text: "测试", context: [], properNouns: ["天轨浩劫"]
        )
        let messages = body["messages"] as? [[String: String]]
        XCTAssertTrue(messages?[1]["content"]?.contains("天轨浩劫") == true)
    }

    // MARK: - 上下文条数

    /// 用户 2026-08-02 明确要求提到 30 条：覆盖面比 5 条宽得多，
    /// 成本和延迟对 GLM 都可忽略。
    func testContextLimitIsThirty() {
        XCTAssertEqual(TextCorrector.contextLimit, 30)
    }

    // MARK: - 请求体

    /// GLM-4.7 及以后默认是 thinking 模型。不关 thinking 会烧掉上百 reasoning token、
    /// 把延迟拖到几十秒，并吃掉 max_tokens 预算导致输出截断。（ai-info 实测）
    func testRequestBodyDisablesThinking() {
        let body = TextCorrector.buildRequestBody(model: "glm-5.2", text: "测试", context: [])
        let thinking = body["thinking"] as? [String: Any]
        XCTAssertEqual(thinking?["type"] as? String, "disabled")
    }

    func testRequestBodyCarriesModelAndBothMessages() {
        let body = TextCorrector.buildRequestBody(model: "glm-5.2", text: "测试文本", context: [])
        XCTAssertEqual(body["model"] as? String, "glm-5.2")
        let messages = body["messages"] as? [[String: String]]
        XCTAssertEqual(messages?.count, 2)
        XCTAssertEqual(messages?[0]["role"], "system")
        XCTAssertEqual(messages?[1]["role"], "user")
        XCTAssertTrue(messages?[1]["content"]?.contains("测试文本") == true)
    }

    func testRequestBodyGrowsTokenBudgetWithInputLength() {
        let short = TextCorrector.buildRequestBody(model: "m", text: "短", context: [])
        let long = TextCorrector.buildRequestBody(
            model: "m",
            text: String(repeating: "很长的一段话", count: 200),
            context: []
        )
        let shortBudget = short["max_tokens"] as? Int ?? 0
        let longBudget = long["max_tokens"] as? Int ?? 0
        XCTAssertGreaterThanOrEqual(shortBudget, 512, "短文本也要有下限预算")
        XCTAssertGreaterThan(longBudget, shortBudget)
        XCTAssertLessThanOrEqual(longBudget, 4096, "预算要有上限")
    }

    func testRequestBodyIsJSONSerializable() {
        let body = TextCorrector.buildRequestBody(model: "glm-5.2", text: "测试", context: ["上下文"])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(body))
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: body))
    }

    // MARK: - 响应解析

    private func responseData(content: String) -> Data {
        let json: [String: Any] = [
            "choices": [["message": ["role": "assistant", "content": content]]]
        ]
        return try! JSONSerialization.data(withJSONObject: json)
    }

    func testParseExtractsCorrectedText() {
        let data = responseData(content: "帮我打开 Claude")
        let result = TextCorrector.parseResponse(data, originalText: "帮我打开 cloud")
        XCTAssertEqual(try? result.get(), "帮我打开 Claude")
    }

    func testParseTrimsSurroundingWhitespace() {
        let data = responseData(content: "\n  帮我打开 Claude  \n")
        let result = TextCorrector.parseResponse(data, originalText: "帮我打开 cloud")
        XCTAssertEqual(try? result.get(), "帮我打开 Claude")
    }

    func testParseRejectsEmptyContent() {
        let data = responseData(content: "   \n  ")
        let result = TextCorrector.parseResponse(data, originalText: "帮我打开 cloud")
        XCTAssertEqual(result.failureError, .empty)
    }

    /// 模型答非所问、写一大段解释时长度会离谱膨胀，必须判废改用原文，
    /// 否则用户输入框里会被塞进一段与本意无关的文字。
    func testParseRejectsImplausiblyLongOutput() {
        let original = "帮我打开 Claude"
        let rambling = String(repeating: "这是模型在解释它做了什么修改以及为什么。", count: 20)
        let result = TextCorrector.parseResponse(responseData(content: rambling), originalText: original)
        XCTAssertEqual(result.failureError, .implausible)
    }

    /// 补标点和分段会让文本变长，这属于正常修正，不能被长度护栏判废。
    /// 末尾句号会被本地归一化去掉（见 normalizeCorrectedText）。
    func testParseAllowsModestLengthGrowthFromPunctuationAndLineBreaks() {
        let original = "今天先把修正引擎写完然后跑一下测试再看看延迟"
        let corrected = "今天先把修正引擎写完，\n然后跑一下测试，\n再看看延迟。"
        let result = TextCorrector.parseResponse(responseData(content: corrected), originalText: original)
        XCTAssertEqual(try? result.get(), "今天先把修正引擎写完，\n然后跑一下测试，\n再看看延迟")
    }

    func testParseRejectsMalformedJSON() {
        let result = TextCorrector.parseResponse(Data("not json".utf8), originalText: "x")
        XCTAssertEqual(result.failureError, .malformed)
    }

    func testParseRejectsResponseWithoutChoices() {
        let data = try! JSONSerialization.data(withJSONObject: ["id": "abc"])
        let result = TextCorrector.parseResponse(data, originalText: "x")
        XCTAssertEqual(result.failureError, .malformed)
    }

    func testParseSurfacesServerErrorBody() {
        let data = try! JSONSerialization.data(
            withJSONObject: ["error": ["message": "该模型当前访问量过大", "code": "1305"]]
        )
        let result = TextCorrector.parseResponse(data, originalText: "x")
        guard case .failure(.badStatus(_, let msg)) = result else {
            return XCTFail("应识别为服务端错误，实际 \(result)")
        }
        XCTAssertEqual(msg, "该模型当前访问量过大")
    }

    // MARK: - 本地归一化

    /// 语音结果常被粘进搜索框和命令行，末尾的句号很碍事。
    /// prompt 里已经要求过，这里是本地兜底（模型不保证每次都听话）。
    func testNormalizeStripsTrailingSentencePunctuation() {
        XCTAssertEqual(TextCorrector.normalizeCorrectedText("打开设置。"), "打开设置")
        XCTAssertEqual(TextCorrector.normalizeCorrectedText("这个方案你觉得怎么样？"), "这个方案你觉得怎么样")
        XCTAssertEqual(TextCorrector.normalizeCorrectedText("Open settings."), "Open settings")
    }

    func testNormalizeKeepsPunctuationInsideText() {
        let s = "先跑测试，再看延迟"
        XCTAssertEqual(TextCorrector.normalizeCorrectedText(s), s)
    }

    /// 分段是核心需求，段间换行必须保留，但只留一个
    func testNormalizeKeepsParagraphBreaksAsSingleNewline() {
        XCTAssertEqual(
            TextCorrector.normalizeCorrectedText("第一段说的是这件事\n第二段说的是另一件事"),
            "第一段说的是这件事\n第二段说的是另一件事"
        )
    }

    /// 用户要的是段间一个换行。空行在聊天框、命令行这些粘贴目标里几乎总是多余的，
    /// 模型即使被 prompt 要求了也常给空行，所以本地兜底压掉。
    func testNormalizeCollapsesBlankLinesToASingleNewline() {
        XCTAssertEqual(TextCorrector.normalizeCorrectedText("第一段\n\n第二段"), "第一段\n第二段")
        XCTAssertEqual(TextCorrector.normalizeCorrectedText("第一段\n\n\n\n第二段"), "第一段\n第二段")
    }

    func testParseAppliesNormalizationToModelOutput() {
        let data = responseData(content: "打开设置。")
        let result = TextCorrector.parseResponse(data, originalText: "打开设置")
        XCTAssertEqual(try? result.get(), "打开设置")
    }

    // MARK: - 系统提示词

    /// 分段判据经过两轮过冲校准（先不分 → 每句都分 → 又不分 → 正反例并给）。
    /// 正反例必须同时在，只给一个方向一定会摆过头。
    func testParagraphRuleGivesBothPositiveAndNegativeExamples() {
        let p = TextCorrector.systemPrompt(removeFillers: true)
        XCTAssertTrue(p.contains("唯一理由"), "要给明确判据，不能只说'按语义分'")
        XCTAssertTrue(p.contains("**不分**"), "缺少反例会导致过度分段")
        XCTAssertTrue(p.contains("**要分**"), "缺少正例会导致完全不分段")
        XCTAssertFalse(p.contains("宁可多分一段"), "这条单方向施压导致过每句都换行")
    }

    /// 反例开头不能带「另外」这类话题切换信号词：模型会学成"看到另外也别分"，
    /// 反而把真正的多件事也糊在一起（2026-09-01 实测踩过）。
    func testNegativeExampleDoesNotStartWithATopicShiftMarker() {
        let p = TextCorrector.systemPrompt(removeFillers: true)
        XCTAssertFalse(p.contains("**不分**（整段都在问同一件事）：「另外"))
    }

    /// 两套 prompt 都必须禁止"增加内容"和"回答文本里的问题"。
    /// 清理档允许口述整理，保真档维持"严禁增删"；两档都不允许回答或增添信息。
    func testBothVariantsForbidAddingOrAnsweringContent() {
        for p in [TextCorrector.systemPrompt(removeFillers: true),
                  TextCorrector.systemPrompt(removeFillers: false)] {
            XCTAssertTrue(p.contains("不回答文本里的问题"))
            XCTAssertTrue(p.contains("不补充信息"))
        }
    }

    func testSystemPromptForbidsTrailingSentencePunctuation() {
        XCTAssertTrue(TextCorrector.systemPrompt(removeFillers: true).contains("不要在整段文本的末尾添加句号"))
    }

    // MARK: - 包裹清理

    func testStripsCodeFence() {
        XCTAssertEqual(TextCorrector.stripWrappers("```\n帮我打开 Claude\n```"), "帮我打开 Claude")
        XCTAssertEqual(TextCorrector.stripWrappers("```text\n帮我打开 Claude\n```"), "帮我打开 Claude")
    }

    func testStripsWholeStringQuoteWrapping() {
        XCTAssertEqual(TextCorrector.stripWrappers("\"帮我打开 Claude\""), "帮我打开 Claude")
        XCTAssertEqual(TextCorrector.stripWrappers("“帮我打开 Claude”"), "帮我打开 Claude")
        XCTAssertEqual(TextCorrector.stripWrappers("「帮我打开 Claude」"), "帮我打开 Claude")
    }

    func testKeepsInnerQuotesIntact() {
        let s = "他说“打开 Claude”，然后就走了"
        XCTAssertEqual(TextCorrector.stripWrappers(s), s)
    }

    func testStripsNothingFromPlainText() {
        XCTAssertEqual(TextCorrector.stripWrappers("帮我打开 Claude"), "帮我打开 Claude")
    }
}

private extension Result where Failure == CorrectionError {
    var failureError: CorrectionError? {
        if case .failure(let e) = self { return e }
        return nil
    }
}

/// 日志里必须能看到修正前后的实际文本，否则"效果不好"这种反馈事后完全无法复盘
extension TextCorrectorTests {
    func testLogFormFlattensNewlinesSoOneEntryStaysOneLine() {
        XCTAssertEqual(TextCorrector.forLog("第一段\n\n第二段"), "第一段⏎⏎第二段")
    }

    func testLogFormTruncatesLongTextAndKeepsTheRealLength() {
        let long = String(repeating: "字", count: 500)
        let out = TextCorrector.forLog(long, limit: 50)
        XCTAssertTrue(out.hasPrefix(String(repeating: "字", count: 50)))
        XCTAssertTrue(out.contains("共500字"))
    }

    func testLogFormLeavesShortTextIntact() {
        XCTAssertEqual(TextCorrector.forLog("产物在哪里"), "产物在哪里")
    }
}

/// 口语赘词开关切换的是两套 prompt，本地不做任何赘词处理。
/// 赘词和实词的区别只有语境能判断（「那个文件」里的"那个"是指示代词），本地词表必然误删。
extension TextCorrectorTests {
    func testFillerRemovalPromptAllowsDeletingFalseStarts() {
        let p = TextCorrector.systemPrompt(removeFillers: true)
        XCTAssertTrue(p.contains("【口语清理】"))
        XCTAssertTrue(p.contains("自我打断"))
        XCTAssertTrue(p.contains("明确自我更正"))
        XCTAssertTrue(p.contains("不确定"))
    }

    /// 允许删赘词时，"严禁增删"必须放宽成"严禁增加"，否则模型会守着旧约束不动手
    func testFillerRemovalPromptRelaxesTheNoDeletionRule() {
        let p = TextCorrector.systemPrompt(removeFillers: true)
        XCTAssertTrue(p.contains("严禁增加"))
        XCTAssertFalse(p.contains("严禁增删语义内容"))
    }

    func testVerbatimPromptKeepsTheStrictNoEditRule() {
        let p = TextCorrector.systemPrompt(removeFillers: false)
        XCTAssertTrue(p.contains("严禁增删语义内容"))
        XCTAssertTrue(p.contains("【保留原话】"))
        XCTAssertFalse(p.contains("【口语清理】"))
    }

    /// 指示代词必须显式保护，否则模型会把「那个文件」的"那个"当口头禅删掉
    func testFillerRemovalPromptProtectsDemonstratives() {
        let p = TextCorrector.systemPrompt(removeFillers: true)
        XCTAssertTrue(p.contains("指示代词"))
        XCTAssertTrue(p.contains("必须保留"))
    }

    /// 两套 prompt 的排版和输出要求必须一致，只在赘词处理上分叉
    func testBothVariantsShareFormattingAndOutputRules() {
        for p in [TextCorrector.systemPrompt(removeFillers: true),
                  TextCorrector.systemPrompt(removeFillers: false)] {
            XCTAssertTrue(p.contains("唯一理由"))
            XCTAssertTrue(p.contains("不要在整段文本的末尾添加句号"))
            XCTAssertTrue(p.contains("不要任何前言"))
        }
    }

    func testRequestBodyPicksThePromptVariant() {
        let strip = TextCorrector.buildRequestBody(
            model: "m", text: "测试", context: [], properNouns: [], removeFillers: true)
        let keep = TextCorrector.buildRequestBody(
            model: "m", text: "测试", context: [], properNouns: [], removeFillers: false)
        let sysOf: ([String: Any]) -> String = { ($0["messages"] as! [[String: String]])[0]["content"]! }
        XCTAssertTrue(sysOf(strip).contains("【口语清理】"))
        XCTAssertTrue(sysOf(keep).contains("【保留原话】"))
    }
}

/// 段间只留一个换行（2026-09-01 用户要求）。空行在聊天框、命令行这些粘贴目标里几乎总是多余的。
/// prompt 里要求 + normalize 本地兜底，两道都要在。
extension TextCorrectorTests {
    func testBothPromptVariantsAskForSingleNewlineBetweenParagraphs() {
        for p in [TextCorrector.systemPrompt(removeFillers: true),
                  TextCorrector.systemPrompt(removeFillers: false)] {
            XCTAssertTrue(p.contains("只用一个换行"))
            XCTAssertTrue(p.contains("不要留空行"))
        }
    }

    /// 排版小节之间要有空行分隔，否则【纠错】和【口语清理】会挤在一起
    func testPromptSectionsAreSeparatedByBlankLines() {
        let p = TextCorrector.systemPrompt(removeFillers: true)
        XCTAssertTrue(p.contains("\n\n【口语清理】"), "【口语清理】前应有空行")
        XCTAssertTrue(p.contains("\n\n【排版】"))
        XCTAssertTrue(p.contains("\n\n【输出】"))

        let verbatim = TextCorrector.systemPrompt(removeFillers: false)
        XCTAssertTrue(verbatim.contains("\n\n【保留原话】"), "【保留原话】前应有空行")
    }
}

/// 增长护栏保留；非空缩短进入 diff 审阅，不能仅凭字数认定误删。
extension TextCorrectorTests {

    // MARK: 纯函数边界值

    func testLengthOutOfGuardAllowsExactlyThirtyPercentGrowth() {
        // 原文 100 字，改动 30 字 = 恰好 30%，用 100 而不是小基数避免和下面的
        // 绝对字数下限（3 字）互相干扰，单独隔离出比例边界
        XCTAssertFalse(TextCorrector.lengthOutOfGuard(original: 100, corrected: 130))
    }

    func testLengthOutOfGuardRejectsJustOverThirtyPercentGrowth() {
        // 原文 100 字，改动 31 字 = 31%，刚好越过阈值，应拦
        XCTAssertTrue(TextCorrector.lengthOutOfGuard(original: 100, corrected: 131))
    }

    func testLengthOutOfGuardAllowsShrinkageForDiffReview() {
        XCTAssertFalse(TextCorrector.lengthOutOfGuard(original: 20, corrected: 11))
        XCTAssertFalse(TextCorrector.lengthOutOfGuard(original: 100, corrected: 1))
    }

    /// 绝对字数下限：短文本天然会被百分比噪声误伤（3 个字改 1 个字就是 33%），
    /// 但风险很低，不该被拦。这是确定性数值判断（本地只做确定性处理的通则）。
    func testLengthOutOfGuardIgnoresTinyAbsoluteDifferencesOnShortText() {
        XCTAssertFalse(TextCorrector.lengthOutOfGuard(original: 3, corrected: 2))
        XCTAssertFalse(TextCorrector.lengthOutOfGuard(original: 5, corrected: 7))
    }

    func testLengthOutOfGuardHandlesEmptyOriginalWithoutCrashing() {
        // 原文长度 0 是不该出现的边界（TextCorrector.correct 不会用空原文调用），
        // 但纯函数必须对任何输入都是防御性的：不能除零崩溃。
        XCTAssertFalse(TextCorrector.lengthOutOfGuard(original: 0, corrected: 5))
    }

    // MARK: 接入 parseResponse 的故障注入

    /// 字数不能判断删得是否合理。非空缩短进入 diff，不能自动认定安全或直接插入。
    func testParseReturnsShortenedResultForDiffReview() {
        let original = "先帮我把专名词典的导入做完，然后再看一下上下文窗口要不要跟着调整一下"
        let corrected = "先帮我把专名词典的导入做完"  // 后半句被整段吃掉了
        let result = TextCorrector.parseResponse(responseData(content: corrected), originalText: original)
        XCTAssertEqual(try? result.get(), corrected)
    }

    func testParseAllowsSpokenSelfCorrectionWithoutLosingRestriction() {
        let original = "把超时设成五秒，不对，改成八秒，但先别上线"
        let corrected = "把超时设成八秒，但先别上线"
        let result = TextCorrector.parseResponse(responseData(content: corrected), originalText: original)
        XCTAssertEqual(try? result.get(), corrected)
    }

    func testParseStillRejectsEmptyResultAfterNormalization() {
        let result = TextCorrector.parseResponse(responseData(content: "。"), originalText: "先别上线")
        XCTAssertEqual(result.failureError, .empty)
    }

    /// 故障注入：模型往结果里塞了不属于原文的内容，但篇幅还没到触发 .implausible
    /// 的量级（那条阈值给的余量很大，见 parseResponse 注释）。这类"没离谱但过头"的膨胀
    /// 正是新增这道护栏要单独拦下的，不能被老的 .implausible 检查漏过去。
    func testParseRejectsModerateExpansionBelowImplausibleThreshold() {
        let original = "帮我把这个问题记下来"  // 10 字
        let corrected = "帮我把这个问题记下来，另外我建议你也一并检查一下相关的历史记录"  // 远超 30%，但远小于 implausible 的门槛
        let result = TextCorrector.parseResponse(responseData(content: corrected), originalText: original)
        XCTAssertEqual(result.failureError, .lengthOutOfRange)
    }

    /// 保证新护栏没有让老的"离谱"判定失效——量级远超两者阈值时，仍归类为更具体的 .implausible。
    func testImplausibleOutputStillClassifiedAsImplausibleNotJustLengthOutOfRange() {
        let original = "帮我打开 Claude"
        let rambling = String(repeating: "这是模型在解释它做了什么修改以及为什么。", count: 20)
        let result = TextCorrector.parseResponse(responseData(content: rambling), originalText: original)
        XCTAssertEqual(result.failureError, .implausible)
    }

    func testLengthOutOfRangeHasActionableUserMessage() {
        XCTAssertEqual(CorrectionError.lengthOutOfRange.userMessage, "修正结果增长过多，已保留原文")
    }
}

/// 护栏二：敏感应用黑名单（产品方案 §6.4 第 3 条）。
/// 前台是这些 app 时一律不发修正请求——文本一旦发出就到了第三方服务器，
/// 事后判断挽救不了，所以判定点必须在"发不发请求"之前，不是在"用不用结果"之前。
extension TextCorrectorTests {

    func testIsSensitiveAppMatchesBundleIDInBlacklist() {
        let blacklist = ["com.1password.1password", "com.apple.keychainaccess"]
        XCTAssertTrue(TextCorrector.isSensitiveApp(bundleID: "com.1password.1password", blacklist: blacklist))
    }

    func testIsSensitiveAppDoesNotMatchUnlistedBundleID() {
        let blacklist = ["com.1password.1password"]
        XCTAssertFalse(TextCorrector.isSensitiveApp(bundleID: "com.apple.Terminal", blacklist: blacklist))
    }

    /// 故障注入：拿不到前台应用信息（NSWorkspace 偶发返回 nil 的边界场景）。
    /// 保守放行而不是拦：这个功能一旦对"信息缺失"这种常见噪声也拦，就会在正常场景里
    /// 意外失效；真正敏感的原生 app 都有稳定注册的 bundle id，取不到信息本身极少发生
    /// 在这些场景。此行为已在 TextCorrector.isSensitiveApp 的文档注释里明确写出，
    /// 这里用测试把它钉住，防止以后有人"顺手"改成拦截。
    func testIsSensitiveAppFailsOpenWhenBundleIDUnavailable() {
        XCTAssertFalse(TextCorrector.isSensitiveApp(bundleID: nil, blacklist: Config.defaultSensitiveAppBundleIDs))
        XCTAssertFalse(TextCorrector.isSensitiveApp(bundleID: "", blacklist: Config.defaultSensitiveAppBundleIDs))
    }

    func testIsSensitiveAppUsesInjectedBlacklistNotAHardcodedOne() {
        // 同一个 bundle id，在自定义的空表里应该放行——证明判定确实读的是传入的列表，
        // 不是内部写死的名单（"列表可配置"这条约束）。
        XCTAssertFalse(TextCorrector.isSensitiveApp(bundleID: "com.1password.1password", blacklist: []))
    }

    /// 默认名单要覆盖产品方案 §6.4 第 3 条点名的几类：密码管理器、钥匙串、系统设置。
    func testDefaultSensitiveBlacklistCoversNamedCategories() {
        let defaults = Config.defaultSensitiveAppBundleIDs
        XCTAssertTrue(defaults.contains("com.1password.1password"), "应覆盖 1Password")
        XCTAssertTrue(defaults.contains("com.apple.keychainaccess"), "应覆盖钥匙串访问")
        XCTAssertTrue(defaults.contains("com.apple.systempreferences"), "应覆盖系统设置")
    }

    /// 默认列表本身不该有重复或空字符串——这些是纯数据层面的确定性检查，不涉及语义判断。
    func testDefaultSensitiveBlacklistHasNoDuplicatesOrBlankEntries() {
        let defaults = Config.defaultSensitiveAppBundleIDs
        XCTAssertEqual(Set(defaults).count, defaults.count, "默认名单里有重复的 bundle id")
        XCTAssertTrue(defaults.allSatisfy { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
    }
}
