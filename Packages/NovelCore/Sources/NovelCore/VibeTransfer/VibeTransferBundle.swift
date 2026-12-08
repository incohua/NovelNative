import Foundation

/// 对齐 NovelAI 官方合集 `.naiv4vibebundle` Schema（`identifier == "novelai-vibe-transfer-bundle"`）。
public struct VibeTransferBundle: Codable, Equatable, Hashable, Sendable {
    public static let expectedIdentifier = "novelai-vibe-transfer-bundle"
    public static let supportedVersion = 1

    public var identifier: String
    public var version: Int
    public var vibes: [VibeTransferFile]

    public init(
        identifier: String = VibeTransferBundle.expectedIdentifier,
        version: Int = VibeTransferBundle.supportedVersion,
        vibes: [VibeTransferFile]
    ) {
        self.identifier = identifier
        self.version = version
        self.vibes = vibes
    }

    public func validate() throws(VibeTransferError) {
        guard identifier == Self.expectedIdentifier else {
            throw .unsupportedIdentifier(identifier)
        }
        guard version == Self.supportedVersion else {
            throw .unsupportedVersion(version)
        }
        guard !vibes.isEmpty else {
            throw .emptyBundle
        }
        for file in vibes {
            try file.validate()
        }
    }
}
