import Foundation
import NovelCore
import Testing
import UIKit

@testable import NovelNative

@Suite("PromptEditorUIKitTests")
struct PromptEditorUIKitTests {
    @Test("NovelAIPromptSyntaxHighlighter 准确识别权重、括号、注释、随机块、角色竖线与命名前缀")
    func syntaxHighlighterCoversNovelAIGrammar() {
        let prompt =
            "artist:wlop, 1.2::silver hair::, -0.5::blurry::, {blue eyes}, [hat], /*{ignored}|1.5::x::*/, ||day|night||, Text:\"Hello\" | 1boy"
        let tokens = NovelAIPromptSyntaxHighlighter.tokenize(prompt)

        func substring(_ token: NovelAIPromptSyntaxHighlighter.HighlightToken) -> String {
            (prompt as NSString).substring(with: token.utf16Range)
        }

        let pairs = tokens.map { ($0.kind, substring($0)) }
        #expect(pairs.contains { $0.0 == .namespacePrefix && $0.1 == "artist:" })
        #expect(pairs.contains { $0.0 == .positiveWeight && $0.1 == "1.2::" })
        #expect(pairs.contains { $0.0 == .negativeWeight && $0.1 == "-0.5::" })
        #expect(pairs.contains { $0.0 == .braceStrengthen && $0.1 == "{" })
        #expect(pairs.contains { $0.0 == .braceStrengthen && $0.1 == "}" })
        #expect(pairs.contains { $0.0 == .bracketWeaken && $0.1 == "[" })
        #expect(pairs.contains { $0.0 == .bracketWeaken && $0.1 == "]" })
        #expect(pairs.contains { $0.0 == .disabledComment && $0.1 == "/*{ignored}|1.5::x::*/" })
        #expect(pairs.contains { $0.0 == .randomChoice && $0.1 == "||" })
        #expect(pairs.contains { $0.0 == .randomChoice && $0.1 == "|" })
        #expect(pairs.contains { $0.0 == .namespacePrefix && $0.1 == "Text:" })
        #expect(pairs.contains { $0.0 == .characterPipe && $0.1 == "|" })

        // 注释内部的符号绝不应被重复切分高亮
        let commentToken = tokens.first { $0.kind == .disabledComment }
        #expect(commentToken != nil)
        if let commentRange = commentToken?.utf16Range {
            let overlapping = tokens.filter {
                $0.kind != .disabledComment
                    && NSIntersectionRange($0.utf16Range, commentRange).length > 0
            }
            #expect(overlapping.isEmpty)
        }
    }

    @Test("NovelAIPromptSyntaxHighlighter 对未闭合注释、CJK 与多标量 Emoji 保持 UTF-16 区间越界安全")
    func syntaxHighlighterHandlesUnclosedCommentsAndUnicode() {
        let prompt = "🎨✨银发少女, 1.3::星空::, /*未闭合注释 {test}"
        let tokens = NovelAIPromptSyntaxHighlighter.tokenize(prompt)
        let totalUTF16 = prompt.utf16.count
        for token in tokens {
            #expect(token.utf16Range.location >= 0)
            #expect(token.utf16Range.location + token.utf16Range.length <= totalUTF16)
        }
        let comment = tokens.first { $0.kind == .disabledComment }
        #expect(comment != nil)
        #expect((prompt as NSString).substring(with: comment!.utf16Range) == "/*未闭合注释 {test}")
    }

    @Test("PromptTextView UTF-16 与 Swift Character 偏移在 ASCII、中文与 Emoji 混合文本下无损往返")
    func utf16AndCharacterOffsetRoundTrip() {
        let text = "1girl, 🎨银发少女, 1.2::silver hair:: ✨"
        let charCount = text.count

        // 精确选定「银发少女」（跳过 1girl, [7] + 🎨[1] = 8，长度 4）
        let targetOffsets = 8..<12
        let utf16Range = PromptTextView.utf16Range(fromCharacterOffsets: targetOffsets, in: text)
        #expect(utf16Range != nil)
        if let utf16Range {
            #expect((text as NSString).substring(with: utf16Range) == "银发少女")
            let roundTripped = PromptTextView.characterOffsets(fromUTF16Range: utf16Range, in: text)
            #expect(roundTripped == targetOffsets)
        }

        // 越界区间自动安全截断不崩溃
        let clamped = PromptTextView.utf16Range(fromCharacterOffsets: -5..<(charCount + 20), in: text)
        #expect(clamped == NSRange(location: 0, length: text.utf16.count))
        let outOfBoundsBack = PromptTextView.characterOffsets(
            fromUTF16Range: NSRange(location: 999, length: 50),
            in: text
        )
        #expect(outOfBoundsBack == charCount..<charCount)
    }

    @Test("PromptTagChipCell 支持 120+ 标签批量测量且不超出容器宽度与最小高度契约")
    @MainActor
    func tagChipCellMeasuresLargeTagWallWithinBounds() {
        let rawPrompt = (1...120)
            .map { index in
                index.isMultiple(of: 7)
                    ? "1.2::very long descriptive prompt tag number \(index) with extra details::"
                    : "tag_\(index)"
            }
            .joined(separator: ", ")
        let tokens = PromptTagParser.parse(rawPrompt)
        let identified = PromptTagListView.identify(tokens)
        #expect(identified.count == 120)

        let maxWidth: CGFloat = 320
        for item in identified {
            let renderItem = PromptTagChipRenderItem(
                identified: item,
                translation: "中文释义\(item.index)",
                badge: item.index.isMultiple(of: 7) ? "1.2" : nil,
                accessibilityLabel: item.token.text
            )
            let size = PromptTagChipCell.measureSize(for: renderItem, maxWidth: maxWidth)
            #expect(size.width > 0 && size.width <= maxWidth)
            #expect(size.height >= 32)
        }
    }

    @Test("NovelAIPromptSyntaxHighlighter 增量差异高亮在连续编辑后与全量高亮属性 100% 一致且保留未改动前缀")
    @MainActor
    func incrementalHighlightingMatchesFreshPassAndPreservesUntouchedPrefix() {
        let baseFont = UIFont.preferredFont(forTextStyle: .body)
        let baseColor = UIColor.label
        let accentColor = UIColor.systemBlue

        let incrementalStorage = NSTextStorage()
        let editRecorder = TextStorageAttributeEditRecorder()
        incrementalStorage.delegate = editRecorder

        let edits: [(String, (NSTextStorage) -> Void)] = [
            (
                "初始插入含权重与命名前缀",
                { storage in
                    storage.replaceCharacters(
                        in: NSRange(location: 0, length: storage.length),
                        with: "artist:wlop, 1.2::silver hair::, {blue eyes}, [hat]"
                    )
                }
            ),
            (
                "句尾追加注释与随机块",
                { storage in
                    storage.replaceCharacters(
                        in: NSRange(location: storage.length, length: 0),
                        with: ", /*disabled*/, ||day|night||"
                    )
                }
            ),
            (
                "句中插入中文与负权重并删除花括号",
                { storage in
                    storage.replaceCharacters(
                        in: NSRange(location: 33, length: 11),
                        with: "-0.5::🎨银发少女::"
                    )
                }
            ),
            (
                "粘贴带富文本背景色/下划线片段并自动清洗",
                { storage in
                    let pasted = NSAttributedString(
                        string: ", 1.4::starry sky::",
                        attributes: [
                            .font: baseFont,
                            .foregroundColor: UIColor.systemPink,
                            .backgroundColor: UIColor.systemYellow,
                            .underlineStyle: NSUnderlineStyle.single.rawValue,
                        ]
                    )
                    storage.append(pasted)
                }
            ),
        ]

        func assertStorageMatchesFreshHighlight(_ storage: NSTextStorage, label: String) {
            let freshStorage = NSTextStorage(string: storage.string)
            NovelAIPromptSyntaxHighlighter.applyHighlighting(
                to: freshStorage,
                baseFont: baseFont,
                baseColor: baseColor,
                accentColor: accentColor
            )
            #expect(storage.length == freshStorage.length, "\(label): 长度必须一致")
            for idx in 0..<storage.length {
                let incAttrs = storage.attributes(at: idx, effectiveRange: nil)
                let freshAttrs = freshStorage.attributes(at: idx, effectiveRange: nil)

                let incFont = incAttrs[.font] as? UIFont
                let freshFont = freshAttrs[.font] as? UIFont
                #expect(incFont == freshFont, "\(label) @ \(idx): 字体不一致")

                let incColor = incAttrs[.foregroundColor] as? UIColor
                let freshColor = freshAttrs[.foregroundColor] as? UIColor
                #expect(incColor == freshColor, "\(label) @ \(idx): 前景色不一致")

                let incStrike = (incAttrs[.strikethroughStyle] as? Int) ?? 0
                let freshStrike = (freshAttrs[.strikethroughStyle] as? Int) ?? 0
                #expect(incStrike == freshStrike, "\(label) @ \(idx): 删除线不一致")

                #expect(incAttrs[.backgroundColor] == nil, "\(label) @ \(idx): 不应残留背景色")
                #expect(incAttrs[.underlineStyle] == nil, "\(label) @ \(idx): 不应残留下划线")
            }
        }

        for (label, mutate) in edits {
            mutate(incrementalStorage)
            NovelAIPromptSyntaxHighlighter.applyHighlighting(
                to: incrementalStorage,
                baseFont: baseFont,
                baseColor: baseColor,
                accentColor: accentColor
            )
            assertStorageMatchesFreshHighlight(incrementalStorage, label: label)
        }

        // 仅在长文本末尾追加新权重词条，验证增量差异高亮不重写前半段已高亮前缀
        let untouchedPrefixLength = 30
        incrementalStorage.replaceCharacters(
            in: NSRange(location: incrementalStorage.length, length: 0),
            with: ", 1.3::moonlight::"
        )
        editRecorder.recordedAttributeRanges.removeAll()
        NovelAIPromptSyntaxHighlighter.applyHighlighting(
            to: incrementalStorage,
            baseFont: baseFont,
            baseColor: baseColor,
            accentColor: accentColor
        )
        assertStorageMatchesFreshHighlight(incrementalStorage, label: "末尾追加后增量比对")
        #expect(!editRecorder.recordedAttributeRanges.isEmpty)
        for range in editRecorder.recordedAttributeRanges {
            #expect(
                range.location >= untouchedPrefixLength,
                "未改动的长前缀区间 0..<\(untouchedPrefixLength) 不应被 setAttributes 误触，实际 editedRange=\(range)"
            )
        }
    }
}

@MainActor
private final class TextStorageAttributeEditRecorder: NSObject, NSTextStorageDelegate {
    var recordedAttributeRanges: [NSRange] = []

    func textStorage(
        _ textStorage: NSTextStorage,
        willProcessEditing editedMask: NSTextStorage.EditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        if editedMask.contains(.editedAttributes), !editedMask.contains(.editedCharacters) {
            recordedAttributeRanges.append(editedRange)
        }
    }
}
