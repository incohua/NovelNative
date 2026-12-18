import NovelCore
import SwiftUI

/// AI 改写提示词前后的标签级差异摘要（基于 `PromptTagParser.parse` 按逗号语法切分，不受空格数字词条干扰）。
nonisolated struct PromptDiffSummary: Equatable, Sendable {
    let addedTags: [String]
    let removedTags: [String]

    var hasChanges: Bool {
        !addedTags.isEmpty || !removedTags.isEmpty
    }

    static func compute(from previous: String, to updated: String) -> PromptDiffSummary {
        let oldTokens = rawTokens(in: previous)
        let newTokens = rawTokens(in: updated)

        var oldCounts: [String: Int] = [:]
        for token in oldTokens {
            oldCounts[normalizedKey(token), default: 0] += 1
        }

        var remainingOld = oldCounts
        var added: [String] = []
        for token in newTokens {
            let key = normalizedKey(token)
            if let count = remainingOld[key], count > 0 {
                remainingOld[key] = count - 1
            } else {
                added.append(token)
            }
        }

        var newCounts: [String: Int] = [:]
        for token in newTokens {
            newCounts[normalizedKey(token), default: 0] += 1
        }

        var remainingNew = newCounts
        var removed: [String] = []
        for token in oldTokens {
            let key = normalizedKey(token)
            if let count = remainingNew[key], count > 0 {
                remainingNew[key] = count - 1
            } else {
                removed.append(token)
            }
        }

        return PromptDiffSummary(addedTags: added, removedTags: removed)
    }

    private static func rawTokens(in source: String) -> [String] {
        let chars = Array(source)
        return PromptTagParser.parse(source).compactMap { token in
            guard token.range.lowerBound >= 0, token.range.upperBound <= chars.count else {
                return nil
            }
            let slice = String(chars[token.range]).trimmingCharacters(in: .whitespacesAndNewlines)
            return slice.isEmpty ? nil : slice
        }
    }

    private static func normalizedKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// AI 提示词改写完成后短暂呈现的紧凑单行变更条：用 `+` / `−` 标签胶囊直观呈现增删改动，支持一键撤销。
struct PromptMagicDiffStripView: View {
    let diff: PromptDiffSummary
    var horizontalPadding: CGFloat = 12
    var onUndo: (() -> Void)? = nil

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                if let onUndo {
                    Button(action: onUndo) {
                        Label("撤销", systemImage: AppSymbols.undo)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(Color.accentColor.opacity(0.14), in: .capsule)
                            .contentShape(.capsule.inset(by: -6))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("撤销 AI 修改")
                }

                ForEach(Array(diff.addedTags.enumerated()), id: \.offset) { _, tag in
                    Text("+ \(tag)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.green)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(Color.green.opacity(0.13), in: .capsule)
                        .accessibilityLabel("新增 \(tag)")
                }

                ForEach(Array(diff.removedTags.enumerated()), id: \.offset) { _, tag in
                    Text("− \(tag)")
                        .font(.caption)
                        .strikethrough(true, color: Color.red.opacity(0.75))
                        .foregroundStyle(Color.red.opacity(0.85))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(Color.red.opacity(0.10), in: .capsule)
                        .accessibilityLabel("移除 \(tag)")
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.Generate.magicDiffStrip)
    }
}
