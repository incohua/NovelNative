import Foundation

/// 逐元素容错解码 JSON 数组：跳过单条格式损坏或字段不兼容的记录，保留其余健康记录。
public struct LossyDecodableArray<Element: Decodable>: Decodable {
    public let elements: [Element]
    public let droppedCount: Int

    private struct SkippableElement: Decodable {
        let value: Element?

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            self.value = try? container.decode(Element.self)
        }
    }

    private struct IgnoredElement: Decodable {}

    public init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var decoded: [Element] = []
        var dropped = 0
        while !container.isAtEnd {
            if let item = try? container.decode(SkippableElement.self) {
                if let value = item.value {
                    decoded.append(value)
                } else {
                    dropped += 1
                }
            } else {
                _ = try? container.decode(IgnoredElement.self)
                dropped += 1
            }
        }
        self.elements = decoded
        self.droppedCount = dropped
    }
}
