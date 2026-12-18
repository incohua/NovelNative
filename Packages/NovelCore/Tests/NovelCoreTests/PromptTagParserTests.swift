import Foundation
import Testing

@testable import NovelCore

struct PromptTagParserTests {
    private func texts(_ prompt: String) -> [String] {
        PromptTagParser.parse(prompt).map(\.text)
    }

    @Test("普通词条按逗号切分，区间对应原文位置")
    func plainTokens() {
        let prompt = "1girl, silver hair,  rain"
        let tokens = PromptTagParser.parse(prompt)
        #expect(tokens.map(\.text) == ["1girl", "silver hair", "rain"])
        let chars = Array(prompt)
        for token in tokens {
            #expect(String(chars[token.range]) == token.text)
        }
    }

    @Test("结尾逗号、换行与全角逗号都不产生空词条")
    func separators() {
        #expect(texts("a, b,") == ["a", "b"])
        #expect(texts("a,\nb\n\nc") == ["a", "b", "c"])
        #expect(texts("a，b") == ["a", "b"])
        #expect(texts("") == [])
        #expect(texts(" , ,") == [])
    }

    @Test("括号权重换算为层数，不成对的括号当普通文本")
    func bracketWeights() {
        let tokens = PromptTagParser.parse("{{a}}, [b], {c], {[d]}")
        #expect(tokens[0].emphasis == .brackets(2))
        #expect(tokens[0].text == "a")
        #expect(tokens[1].emphasis == .brackets(-1))
        #expect(tokens[2].emphasis == .none)
        #expect(tokens[2].text == "{c]")
        #expect(tokens[3].emphasis == .none)
        #expect(tokens[3].text == "d")
    }

    @Test("括号内含逗号时整体算一个词条；括号不闭合时按逗号拆开")
    func bracketsWithCommas() {
        #expect(texts("{a, b}, c") == ["a, b", "c"])
        #expect(texts("{a, b, c") == ["{a", "b", "c"])
    }

    @Test("数值权重块：单个、多标签、闭合与相邻块")
    func numericBlocks() {
        let tokens = PromptTagParser.parse("1girl, 1.5::rain, night::, 0.5::coat ::, black shoes")
        #expect(tokens.map(\.text) == ["1girl", "rain, night", "coat", "black shoes"])
        #expect(tokens[1].emphasis == .numeric(Decimal(string: "1.5") ?? 0))
        #expect(tokens[2].emphasis == .numeric(Decimal(string: "0.5") ?? 0))
        #expect(tokens[3].emphasis == .none)

        let adjacent = PromptTagParser.parse("1.5::rain, 0.5::coat ::")
        #expect(adjacent.map(\.text) == ["rain", "coat"])
    }

    @Test("以逗号为主边界：词内空格加数字（如 A 3、year 2024）在普通与数值权重块内都不被空格误拆")
    func spaceBeforeNumberDoesNotSplitToken() {
        let plain = PromptTagParser.parse("A 3, year 2024, artist foo 2")
        #expect(plain.map(\.text) == ["A 3", "year 2024", "artist foo 2"])

        let weighted = PromptTagParser.parse("1.5::A 3::, 0.8::year 2024::, 1.2::artist:foo 3::")
        #expect(weighted.count == 3)
        #expect(weighted.map(\.text) == ["A 3", "year 2024", "artist:foo 3"])
        #expect(weighted[0].emphasis == .numeric(Decimal(string: "1.5") ?? 0))
        #expect(weighted[1].emphasis == .numeric(Decimal(string: "0.8") ?? 0))
        #expect(weighted[2].emphasis == .numeric(Decimal(string: "1.2") ?? 0))

        // 单个数字或逗号后紧贴闭合 :: 的收尾数字不误判为新权重块开头
        let numberOnly = PromptTagParser.parse("1.5::3::, 1.2::a, 3::, b")
        #expect(numberOnly.map(\.text) == ["3", "a, 3", "b"])
        #expect(numberOnly[0].emphasis == .numeric(Decimal(string: "1.5") ?? 0))
        #expect(numberOnly[1].emphasis == .numeric(Decimal(string: "1.2") ?? 0))
        #expect(numberOnly[2].emphasis == .none)

        // 逗号/换行后真正紧跟新权重块与正文时，仍正确拆分为两段
        let commaAdjacent = PromptTagParser.parse("1.5::A 3, 0.5::B 4::")
        #expect(commaAdjacent.map(\.text) == ["A 3", "B 4"])
        #expect(commaAdjacent[0].emphasis == .numeric(Decimal(string: "1.5") ?? 0))
        #expect(commaAdjacent[1].emphasis == .numeric(Decimal(string: "0.5") ?? 0))

        let newlineAdjacent = PromptTagParser.parse("1.5::A 3\n-0.5::B 4::")
        #expect(newlineAdjacent.map(\.text) == ["A 3", "B 4"])
        #expect(newlineAdjacent[1].emphasis == .numeric(Decimal(string: "-0.5") ?? 0))

        // 临时禁用注释包裹含空格数字的数值权重块同样保持完整
        let disabledWeighted = PromptTagParser.parse("/*1.5::A 3::*/, B 2")
        #expect(disabledWeighted.count == 2)
        #expect(disabledWeighted[0].text == "A 3")
        #expect(disabledWeighted[0].emphasis == .numeric(Decimal(string: "1.5") ?? 0))
        #expect(disabledWeighted[0].isDisabled)
        #expect(disabledWeighted[1].text == "B 2")

        // 顿号同样作为主边界切分
        #expect(texts("A 3、B 4、C 5") == ["A 3", "B 4", "C 5"])
    }

    @Test("负权重与未闭合的数值块")
    func negativeAndUnclosed() {
        let negative = PromptTagParser.parse("-1::hat::")
        #expect(negative.first?.emphasis == .numeric(-1))
        let unclosed = PromptTagParser.parse("a, 2::b, c")
        #expect(unclosed.map(\.text) == ["a", "b, c"])
        #expect(unclosed[1].range.upperBound == Array("a, 2::b, c").count)
    }

    @Test("单冒号、颜文字、孤立 :: 不被当成权重")
    func notWeights() {
        let tokens = PromptTagParser.parse("artist:xxx, :3, ^_^, ::, 2girls")
        #expect(tokens.map(\.text) == ["artist:xxx", ":3", "^_^", "::", "2girls"])
        #expect(tokens.allSatisfy { $0.emphasis == .none })
    }

    @Test("替换词条文本：保留普通、数值、负权重与括号强调，清空文本则删除词条")
    func replacingTokenTextPreservesEmphasisAndDeletesOnEmpty() {
        #expect(
            PromptTagEditor.replacingText("1girl, silver hair, rain", tokenAt: 1, with: "long hair")
                == "1girl, long hair, rain"
        )
        #expect(
            PromptTagEditor.replacingText("1girl, 1.2::old::, rain", tokenAt: 1, with: " new tag ")
                == "1girl, 1.2::new tag::, rain"
        )
        #expect(
            PromptTagEditor.replacingText("-0.8::blurry::, 1girl", tokenAt: 0, with: "foggy")
                == "-0.8::foggy::, 1girl"
        )
        #expect(
            PromptTagEditor.replacingText("{{old}}, [weak]", tokenAt: 0, with: "bright")
                == "{{bright}}, [weak]"
        )
        #expect(
            PromptTagEditor.replacingText("{{old}}, [weak]", tokenAt: 1, with: "soft")
                == "{{old}}, [soft]"
        )
        #expect(
            PromptTagEditor.replacingText("a, 1.2::old::, c", tokenAt: 1, with: "   ")
                == "a, c"
        )
        #expect(
            PromptTagEditor.replacingText("1.2::only::", tokenAt: 0, with: "")
                == ""
        )
        #expect(
            PromptTagEditor.replacingText("1girl, 1.2::old::", tokenAt: 1, with: "old")
                == "1girl, 1.2::old::"
        )
        #expect(PromptTagEditor.replacingText("1girl", tokenAt: 2, with: "other") == nil)
    }

    @Test("临时禁用 /*...*/ 语法：解析普通词条、数值权重块与括号强调，并保持原文区间准确")
    func disabledTokensParsing() {
        let prompt =
            "1girl, /*serafuku*/, /*1.2::silver hair::*/, /*{{masterpiece}}*/, /* 1.5::rain, night:: */, /*-0.8::hat::*/"
        let tokens = PromptTagParser.parse(prompt)
        #expect(tokens.count == 6)

        #expect(tokens[0].text == "1girl")
        #expect(tokens[0].isDisabled == false)

        #expect(tokens[1].text == "serafuku")
        #expect(tokens[1].emphasis == .none)
        #expect(tokens[1].isDisabled == true)

        #expect(tokens[2].text == "silver hair")
        #expect(tokens[2].emphasis == .numeric(Decimal(string: "1.2") ?? 0))
        #expect(tokens[2].isDisabled == true)

        #expect(tokens[3].text == "masterpiece")
        #expect(tokens[3].emphasis == .brackets(2))
        #expect(tokens[3].isDisabled == true)

        #expect(tokens[4].text == "rain, night")
        #expect(tokens[4].emphasis == .numeric(Decimal(string: "1.5") ?? 0))
        #expect(tokens[4].isDisabled == true)

        #expect(tokens[5].text == "hat")
        #expect(tokens[5].emphasis == .numeric(Decimal(string: "-0.8") ?? 0))
        #expect(tokens[5].isDisabled == true)

        let chars = Array(prompt)
        #expect(String(chars[tokens[1].range]) == "/*serafuku*/")
        #expect(String(chars[tokens[2].range]) == "/*1.2::silver hair::*/")
        #expect(String(chars[tokens[3].range]) == "/*{{masterpiece}}*/")
    }

    @Test("未闭合与空注释块不误判为禁用词条")
    func unclosedAndEmptyComments() {
        let unclosed = PromptTagParser.parse("1girl, /*unclosed, rain")
        #expect(unclosed.allSatisfy { !$0.isDisabled })
        #expect(unclosed.map(\.text) == ["1girl", "/*unclosed", "rain"])

        let empty = PromptTagParser.parse("1girl, /**/, /*   */, rain")
        #expect(empty.allSatisfy { !$0.isDisabled })
    }

    @Test("strippingDisabledTags：无禁用词条原样返回，含禁用词条时干净剥离词条与多余逗号")
    func strippingDisabledTags() {
        let unchanged = "  1girl, 1.2::silver hair::  "
        #expect(PromptTagParser.strippingDisabledTags(from: unchanged) == unchanged)

        #expect(PromptTagParser.strippingDisabledTags(from: "1girl, /*serafuku*/, blue eyes") == "1girl, blue eyes")
        #expect(PromptTagParser.strippingDisabledTags(from: "/*1girl*/, silver hair") == "silver hair")
        #expect(PromptTagParser.strippingDisabledTags(from: "1girl, /*1.2::silver hair::*/") == "1girl")
        #expect(PromptTagParser.strippingDisabledTags(from: "/*1girl*/, /*{{masterpiece}}*/") == "")
        #expect(
            PromptTagParser.strippingDisabledTags(from: "1girl, /*a*/, /*1.5::b, c::*/, blue eyes")
                == "1girl, blue eyes"
        )
    }

    @Test("PromptTagParser.parse 记忆化缓存对相同、不同与并发输入结果与未缓存解析完全等价")
    func parseMemoizationMatchesUncachedAcrossRepeatedDistinctAndConcurrentInputs() async {
        let samples = [
            "1girl, silver hair, 1.2::blue eyes::, /*hat*/, {masterpiece}",
            "artist:wlop, 1.5::A 3::, -0.5::blurry::, ||day|night||",
            "solo, rain-soaked street, neon signs, cinematic lighting",
            "/*1girl*/, 2girls, [sketch], :3, ^_^",
            "masterpiece, best quality, year 2024, 0.8::monochrome::",
            "  ,  1boy, /*disabled block*/,  ",
        ]

        // 1. 重复命中 + 超过 4 槽容量淘汰轮换
        for prompt in samples {
            let expected = PromptTagParser.parseUncached(prompt)
            #expect(PromptTagParser.parse(prompt) == expected)
            #expect(PromptTagParser.parse(prompt) == expected)
        }
        // 再次回查最早已被淘汰的槽位，依然严格等价
        for prompt in samples.reversed() {
            #expect(PromptTagParser.parse(prompt) == PromptTagParser.parseUncached(prompt))
        }

        // 2. 并发高压力读取写入安全且结果无错乱
        await withTaskGroup(of: Bool.self) { group in
            for iteration in 0..<48 {
                let prompt = samples[iteration % samples.count]
                group.addTask {
                    PromptTagParser.parse(prompt) == PromptTagParser.parseUncached(prompt)
                }
            }
            for await matched in group {
                #expect(matched)
            }
        }
    }
}
