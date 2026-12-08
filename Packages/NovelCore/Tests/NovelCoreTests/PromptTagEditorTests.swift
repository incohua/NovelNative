import Foundation
import Testing

@testable import NovelCore

struct PromptTagEditorTests {
    private let numeric = PromptWeightStyle.numeric(allowsNegative: true)
    private let numericNoNegative = PromptWeightStyle.numeric(allowsNegative: false)

    @Test("只解析不修改：重新拼回区间之外的字符必须逐字不变")
    func parsingKeepsTextByteForByte() {
        let prompt = "  1girl,\n  {{a}} ,，:3 ,  1.5::b, c::  \n,"
        let tokens = PromptTagParser.parse(prompt)
        let chars = Array(prompt)
        var rebuilt = ""
        var cursor = 0
        for token in tokens {
            rebuilt += String(chars[cursor..<token.range.lowerBound])
            rebuilt += String(chars[token.range])
            cursor = token.range.upperBound
        }
        rebuilt += String(chars[cursor...])
        #expect(rebuilt == prompt)
    }

    @Test("数值模式增强与减弱，回到 1.0 去掉包装")
    func numericAdjust() {
        #expect(PromptTagEditor.adjusting("a, b", tokenAt: 1, step: 1, style: numeric) == "a, 1.1::b::")
        #expect(PromptTagEditor.adjusting("a, 1.1::b::", tokenAt: 1, step: -1, style: numeric) == "a, b")
        #expect(PromptTagEditor.adjusting("a, 1.2::b::", tokenAt: 1, step: 1, style: numeric) == "a, 1.3::b::")
        #expect(PromptTagEditor.adjusting("a", tokenAt: 0, step: -1, style: numeric) == "0.9::a::")
    }

    @Test("数值步进不产生浮点尾巴，多标签块保持整体")
    func numericPrecision() {
        var prompt = "a"
        for _ in 0..<3 {
            prompt = PromptTagEditor.adjusting(prompt, tokenAt: 0, step: 1, style: numeric) ?? prompt
        }
        #expect(prompt == "1.3::a::")
        #expect(
            PromptTagEditor.adjusting("1.5::rain, night::", tokenAt: 0, step: 1, style: numeric) == "1.6::rain, night::"
        )
    }

    @Test("下限与上限：不支持负权重时停在 0.1，支持时到 -10，上限 10")
    func numericBounds() {
        #expect(PromptTagEditor.adjusting("0.1::a::", tokenAt: 0, step: -1, style: numericNoNegative) == "0.1::a::")
        #expect(PromptTagEditor.adjusting("0.1::a::", tokenAt: 0, step: -1, style: numeric) == "0::a::")
        #expect(PromptTagEditor.adjusting("-10::a::", tokenAt: 0, step: -1, style: numeric) == "-10::a::")
        #expect(PromptTagEditor.adjusting("10::a::", tokenAt: 0, step: 1, style: numeric) == "10::a::")
    }

    @Test("括号转数值：按 1.05 的 n 次方取一位小数后再步进")
    func bracketsToNumeric() {
        #expect(PromptTagEditor.adjusting("{{a}}", tokenAt: 0, step: 1, style: numeric) == "1.2::a::")
        #expect(PromptTagEditor.adjusting("[a]", tokenAt: 0, step: 1, style: numeric) == "a")
    }

    @Test("括号模式按层数增减，并能把数值权重换回层数")
    func bracketAdjust() {
        #expect(PromptTagEditor.adjusting("a, b", tokenAt: 1, step: 1, style: .brackets) == "a, {b}")
        #expect(PromptTagEditor.adjusting("{b}", tokenAt: 0, step: 1, style: .brackets) == "{{b}}")
        #expect(PromptTagEditor.adjusting("{b}", tokenAt: 0, step: -1, style: .brackets) == "b")
        #expect(PromptTagEditor.adjusting("b", tokenAt: 0, step: -1, style: .brackets) == "[b]")
        #expect(PromptTagEditor.adjusting("1.1::b::", tokenAt: 0, step: 1, style: .brackets) == "{{{b}}}")
        #expect(PromptTagEditor.adjusting("1.1::b::", tokenAt: 0, step: -1, style: .brackets) == "{b}")
    }

    @Test("重置权重")
    func reset() {
        #expect(PromptTagEditor.resettingWeight("a, 1.3::b::, {c}", tokenAt: 1) == "a, b, {c}")
        #expect(PromptTagEditor.resettingWeight("a, {{c}}", tokenAt: 1) == "a, c")
    }

    @Test("删除词条连同一个逗号，首尾与单个词条都正确")
    func remove() {
        #expect(PromptTagEditor.removing("a, b, c", tokenAt: 1) == "a, c")
        #expect(PromptTagEditor.removing("a, b, c", tokenAt: 0) == "b, c")
        #expect(PromptTagEditor.removing("a, b, c", tokenAt: 2) == "a, b")
        #expect(PromptTagEditor.removing("a", tokenAt: 0) == "")
        #expect(PromptTagEditor.removing("a,\nb,\nc", tokenAt: 1) == "a,\nc")
    }

    @Test("索引越界返回 nil，原文其余部分保持不变")
    func outOfRangeAndUntouched() {
        #expect(PromptTagEditor.adjusting("a", tokenAt: 3, step: 1, style: numeric) == nil)
        #expect(PromptTagEditor.removing("", tokenAt: 0) == nil)
        #expect(PromptTagEditor.adjusting("  a ,\n :3 ", tokenAt: 0, step: 1, style: numeric) == "  1.1::a:: ,\n :3 ")
    }

    @Test("按模型选择权重语法：V4.5 与 V5 统一采用支持负权重的数值写法")
    func styleByModel() {
        #expect(PromptWeightStyle(model: .v45Full) == .numeric(allowsNegative: true))
        #expect(PromptWeightStyle(model: .v45Curated) == .numeric(allowsNegative: true))
        #expect(PromptWeightStyle(model: .v5Full) == .numeric(allowsNegative: true))
        #expect(PromptWeightStyle(model: .v5FullMedium) == .numeric(allowsNegative: true))
        #expect(PromptWeightStyle(model: .v5Curated) == .numeric(allowsNegative: true))
        #expect(PromptWeightStyle(model: .custom("nai-diffusion-4-5-x")) == .numeric(allowsNegative: true))
    }

    @Test("禁用切换 togglingDisabled 保留原文权重并支持双向还原")
    func toggleDisabled() {
        #expect(PromptTagEditor.togglingDisabled("1girl, serafuku, rain", tokenAt: 1) == "1girl, /*serafuku*/, rain")
        #expect(PromptTagEditor.togglingDisabled("1girl, /*serafuku*/, rain", tokenAt: 1) == "1girl, serafuku, rain")
        #expect(
            PromptTagEditor.togglingDisabled("1girl, 1.2::silver hair::", tokenAt: 1)
                == "1girl, /*1.2::silver hair::*/"
        )
        #expect(
            PromptTagEditor.togglingDisabled("1girl, /* 1.2::silver hair:: */", tokenAt: 1)
                == "1girl, 1.2::silver hair::"
        )
        #expect(PromptTagEditor.togglingDisabled("{{masterpiece}}", tokenAt: 0) == "/*{{masterpiece}}*/")
        #expect(PromptTagEditor.togglingDisabled("/*{{masterpiece}}*/", tokenAt: 0) == "{{masterpiece}}")
        #expect(PromptTagEditor.togglingDisabled("1girl", tokenAt: 2) == nil)
    }

    @Test("编辑禁用词条文本、权重与重置权重时均保留外层 /*...*/ 包裹")
    func editingDisabledTokenPreservesCommentWrapper() {
        #expect(
            PromptTagEditor.replacingText("1girl, /*1.2::old::*/, rain", tokenAt: 1, with: "new tag")
                == "1girl, /*1.2::new tag::*/, rain"
        )
        #expect(PromptTagEditor.replacingText("1girl, /*old*/, rain", tokenAt: 1, with: "  ") == "1girl, rain")
        #expect(
            PromptTagEditor.adjusting("1girl, /*serafuku*/", tokenAt: 1, step: 1, style: numeric)
                == "1girl, /*1.1::serafuku::*/"
        )
        #expect(
            PromptTagEditor.adjusting("1girl, /*1.1::serafuku::*/", tokenAt: 1, step: -1, style: numeric)
                == "1girl, /*serafuku*/"
        )
        #expect(
            PromptTagEditor.adjusting("/*serafuku*/", tokenAt: 0, step: 1, style: .brackets)
                == "/*{serafuku}*/"
        )
        #expect(
            PromptTagEditor.resettingWeight("1girl, /*1.4::silver hair::*/, rain", tokenAt: 1)
                == "1girl, /*silver hair*/, rain"
        )
    }

    @Test("拖拽重排 moving 保留各词条权重与禁用包裹，并正确处理边界索引")
    func movingTokens() {
        let prompt = "1girl, 1.2::silver hair::, /*serafuku*/, {{rain}}"
        #expect(
            PromptTagEditor.moving(prompt, tokenAt: 0, to: 2)
                == "1.2::silver hair::, /*serafuku*/, 1girl, {{rain}}"
        )
        #expect(
            PromptTagEditor.moving(prompt, tokenAt: 2, to: 0)
                == "/*serafuku*/, 1girl, 1.2::silver hair::, {{rain}}"
        )
        #expect(
            PromptTagEditor.moving(prompt, tokenAt: 1, to: 3)
                == "1girl, /*serafuku*/, {{rain}}, 1.2::silver hair::"
        )
        #expect(PromptTagEditor.moving(prompt, tokenAt: 1, to: 1) == prompt)
        #expect(PromptTagEditor.moving(prompt, tokenAt: -1, to: 1) == nil)
        #expect(PromptTagEditor.moving(prompt, tokenAt: 0, to: 4) == nil)
    }

    @Test("含行内 | 多角色分隔符的提示词拖拽重排时保留 | 分隔符不破坏结构")
    func movingTokensPreservesInlinePipeSeparators() {
        let inlinePrompt = "1girl, cafe | blue hair, smile | black hair, wave"
        #expect(
            PromptTagEditor.moving(inlinePrompt, tokenAt: 0, to: 1)
                == "cafe, 1girl | blue hair, smile | black hair, wave"
        )
        #expect(
            PromptTagEditor.moving(inlinePrompt, tokenAt: 2, to: 3)
                == "1girl, cafe | smile, blue hair | black hair, wave"
        )
    }
}
