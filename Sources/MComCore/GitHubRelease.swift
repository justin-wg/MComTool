import Foundation

/// MComTool publishes stable releases with vMAJOR.MINOR.PATCH tags.
public struct GitHubRelease: Decodable {
    public let tag_name: String
    public let draft: Bool
    public let prerelease: Bool
    public let assets: [Asset]

    public struct Asset: Decodable {
        let name: String
        let state: String
        let size: Int
    }

    public static let latestPage = URL(string: "https://github.com/justin-wg/MComTool/releases/latest")!
    public static let endpoint = URL(string: "https://api.github.com/repos/justin-wg/MComTool/releases/latest")!

    public func update(for installed: String, architecture: String) throws -> (version: String, download: URL)? {
        guard !draft, !prerelease, tag_name.first == "v" else { throw ReleaseError.invalidVersion }
        let version = String(tag_name.dropFirst())
        let current = try Self.components(installed)
        let latest = try Self.components(version)
        guard current.lexicographicallyPrecedes(latest) else { return nil }

        let filename = "MComTool-macOS-\(architecture).dmg"
        guard assets.contains(where: { $0.name == filename && $0.state == "uploaded" && $0.size > 0 }) else {
            throw ReleaseError.missingAsset
        }
        let url = URL(string: "https://github.com/justin-wg/MComTool/releases/download/\(tag_name)/\(filename)")!
        return (version, url)
    }

    private static func components(_ version: String) throws -> [Int] {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw ReleaseError.invalidVersion }
        return try parts.map { part in
            guard part.allSatisfy({ $0 >= "0" && $0 <= "9" }), let number = Int(part),
                  String(number) == part else { throw ReleaseError.invalidVersion }
            return number
        }
    }

    public enum ReleaseError: Error { case invalidVersion, missingAsset }
}
