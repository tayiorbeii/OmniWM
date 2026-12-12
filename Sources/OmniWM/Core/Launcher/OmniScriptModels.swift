// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CryptoKit
import Foundation

enum OmniScriptKind: String, Codable, Equatable, Hashable, Sendable {
    case luau
    case executable
}

struct OmniScriptMetadata: Equatable, Hashable, Sendable {
    var name: String?
    var description: String?
    var keywords: [String] = []
    var symbol: String?
    var terminal: LauncherTerminal?
    var interpreter: String?
    var workingDirectory: String?
    var reads: [String] = []
    var shortcutHint: String?
}

struct OmniScriptDefinition: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let fileURL: URL
    let folderURL: URL
    let isDefaultFolder: Bool
    let relativePath: String
    let kind: OmniScriptKind
    let title: String
    let subtitle: String
    let symbol: String
    let metadata: OmniScriptMetadata
    let modifiedAt: Date?

    var actionID: String {
        ActionCatalog.omniScriptPrefix + id
    }

    var kindLabel: String {
        kind == .luau ? "Luau" : "Script"
    }

    var defaultSymbol: String {
        kind == .luau ? "scroll" : "terminal"
    }

    var searchKeywords: [String] {
        ActionCatalog.uniqueTerms(
            metadata.keywords
                + [
                    fileURL.deletingPathExtension().lastPathComponent,
                    relativePath,
                    kindLabel,
                    "omni",
                    "script",
                    metadata.description ?? "",
                    metadata.shortcutHint ?? ""
                ]
        )
    }

    static func canonicalID(
        relativePath: String,
        canonicalFolderPath: String,
        isDefaultFolder: Bool
    ) -> String? {
        var normalized = relativePath.precomposedStringWithCanonicalMapping
        while normalized.hasPrefix("/") {
            normalized.removeFirst()
        }
        guard !normalized.isEmpty else { return nil }
        let candidate: String
        if isDefaultFolder {
            candidate = "default/\(normalized)"
        } else {
            let folderDigest = sha256Hex16Bytes(canonicalFolderPath.precomposedStringWithCanonicalMapping)
            candidate = "folder/\(folderDigest)/\(normalized)"
        }
        return ActionCatalog.isValidPaletteItemName(candidate) ? candidate : nil
    }

    static func sha256Hex16Bytes(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.prefix(16).map { byte in
            let hex = String(byte, radix: 16, uppercase: false)
            return byte < 16 ? "0" + hex : hex
        }.joined()
    }
}
