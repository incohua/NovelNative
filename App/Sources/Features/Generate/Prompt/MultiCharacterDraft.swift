import Foundation
import NovelCore

/// V4.5（5×5 离散网格，上限 6）与 V5（自由归一化画布坐标，上限 22）统一多角色编辑草稿状态。
struct MultiCharacterDraft: Equatable {
    static let v45MaxCharacters = 6
    static let v5MaxCharacters = 22
    private static let columnLetters = ["A", "B", "C", "D", "E"]

    /// 当前模型允许的最大有效角色数（V5: 22，V4.5: 6）。
    let maxCharacters: Int
    /// 当前模型是否支持自由归一化坐标定位（V5: true，V4.5: false）。
    let usesFreeformCoordinates: Bool

    var characters: [CharacterPrompt]
    var autoPositions: Bool
    var selectedCharacterID: UUID?

    init(
        characters: [CharacterPrompt],
        autoPositions: Bool,
        model: NovelImageModel = .v45Full
    ) {
        self.maxCharacters = model.maxCharacterCount
        self.usesFreeformCoordinates = model.supportsFreeformCharacterCoordinates
        self.characters = characters
        self.autoPositions = autoPositions
        self.selectedCharacterID = characters.first?.id
    }

    var canAddCharacter: Bool {
        characters.count < maxCharacters
    }

    func isOverModelLimit(at index: Int) -> Bool {
        index >= maxCharacters
    }

    static func gridCell(for coordinates: PromptCoordinates) -> (column: Int, row: Int) {
        let col = min(max(Int(((coordinates.x - 0.1) / 0.2).rounded()), 0), 4)
        let row = min(max(Int(((coordinates.y - 0.1) / 0.2).rounded()), 0), 4)
        return (col, row)
    }

    static func positionCode(for coordinates: PromptCoordinates) -> String {
        let (col, row) = gridCell(for: coordinates)
        return "\(columnLetters[col])\(row + 1)"
    }

    static func freeformCode(for coordinates: PromptCoordinates) -> String {
        let xText = coordinates.x.formatted(.number.precision(.fractionLength(2)))
        let yText = coordinates.y.formatted(.number.precision(.fractionLength(2)))
        return "\(xText), \(yText)"
    }

    func positionLabel(for coordinates: PromptCoordinates) -> String {
        if autoPositions {
            return "AI"
        }
        return usesFreeformCoordinates
            ? Self.freeformCode(for: coordinates)
            : Self.positionCode(for: coordinates)
    }

    mutating func addCharacter(prompt: String = "", negativePrompt: String = "") {
        guard characters.count < maxCharacters else { return }
        let center = Self.defaultCenter(at: characters.count, freeform: usesFreeformCoordinates)
        let created = CharacterPrompt(
            prompt: prompt,
            negativePrompt: negativePrompt,
            center: center,
            isEnabled: true
        )
        characters.append(created)
        selectedCharacterID = created.id
    }

    mutating func removeCharacter(id: UUID) {
        characters.removeAll { $0.id == id }
        if selectedCharacterID == id {
            selectedCharacterID = characters.first?.id
        }
    }

    /// 按偏移量（`-1` 上移 / `+1` 下移）调整角色顺序，直接影响官方从左到右、从上到下的默认排布优先级。
    @discardableResult
    mutating func moveCharacter(id: UUID, by offset: Int) -> Bool {
        guard offset != 0,
            let index = characters.firstIndex(where: { $0.id == id })
        else {
            return false
        }
        let target = index + offset
        guard characters.indices.contains(target) else {
            return false
        }
        let item = characters.remove(at: index)
        characters.insert(item, at: target)
        return true
    }

    mutating func assignGridPosition(column: Int, row: Int) {
        guard !autoPositions else { return }
        if selectedCharacterID == nil {
            selectedCharacterID = characters.first?.id
        }
        guard let targetID = selectedCharacterID,
            let index = characters.firstIndex(where: { $0.id == targetID })
        else {
            return
        }
        characters[index].center = .grid(column: column, row: row)
    }

    mutating func assignFreeformPosition(id: UUID? = nil, x: Double, y: Double) {
        guard !autoPositions else { return }
        let resolvedID = id ?? selectedCharacterID ?? characters.first?.id
        guard let resolvedID,
            let index = characters.firstIndex(where: { $0.id == resolvedID })
        else {
            return
        }
        selectedCharacterID = resolvedID
        let clampedX = Self.quantizedCoordinate(x)
        let clampedY = Self.quantizedCoordinate(y)
        characters[index].center = PromptCoordinates(x: clampedX, y: clampedY)
    }

    /// 从行内 `|` 拆分出的角色列表导入角色条目（受当前模型上限约束）。
    mutating func importInlineCharacters(_ characterPrompts: [String]) {
        guard !characterPrompts.isEmpty else { return }
        let remainingCapacity = max(0, maxCharacters - characters.count)
        guard remainingCapacity > 0 else { return }
        for promptText in characterPrompts.prefix(remainingCapacity) {
            addCharacter(prompt: promptText)
        }
    }

    private static func quantizedCoordinate(_ raw: Double) -> Double {
        let clamped = min(max(raw, 0.02), 0.98)
        return (clamped * 100.0).rounded() / 100.0
    }

    private static func defaultCenter(at index: Int, freeform: Bool) -> PromptCoordinates {
        let primarySlots: [(Int, Int)] = [(1, 2), (3, 2), (2, 2), (1, 1), (3, 1), (2, 3)]
        if index < primarySlots.count {
            let (col, row) = primarySlots[index]
            return .grid(column: col, row: row)
        }
        if freeform {
            // 第 7–22 位角色在画布内均匀错落展开，避免多点重叠
            let extraIndex = index - primarySlots.count
            let cols = 4
            let col = extraIndex % cols
            let row = extraIndex / cols
            let x = quantizedCoordinate(0.16 + Double(col) * 0.22 + (row.isMultiple(of: 2) ? 0.0 : 0.05))
            let y = quantizedCoordinate(0.18 + Double(row % 4) * 0.21)
            return PromptCoordinates(x: x, y: y)
        }
        let (col, row) = primarySlots[index % primarySlots.count]
        return .grid(column: col, row: row)
    }
}
