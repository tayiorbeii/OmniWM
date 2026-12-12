// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

enum OmniScriptMetadataParser {
    static let maxHeaderBytes = 8192
    static let maxHeaderLines = 40

    private static let emptyTitleFallback = "Untitled Script"
    private static let acronymWords: Set<String> = [
        "API",
        "CLI",
        "CPU",
        "GPU",
        "HTTP",
        "HTTPS",
        "ID",
        "IPC",
        "JSON",
        "PR",
        "SQL",
        "UI",
        "URL",
        "UUID",
        "WM",
        "XML"
    ]

    static func parse(fileURL: URL) -> OmniScriptMetadata {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            return OmniScriptMetadata()
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxHeaderBytes),
              !data.isEmpty,
              !data.contains(0),
              let text = decodeHeaderPrefix(data)
        else {
            return OmniScriptMetadata()
        }
        return parse(text: text)
    }

    private static func decodeHeaderPrefix(_ data: Data) -> String? {
        if let exact = String(data: data, encoding: .utf8) {
            return exact
        }
        guard data.count == maxHeaderBytes, data.count > 1 else {
            return nil
        }
        for trim in 1 ... min(3, data.count - 1) {
            let suffix = data.suffix(trim)
            guard isValidIncompleteUTF8Prefix(suffix),
                  let decoded = String(data: data.dropLast(trim), encoding: .utf8)
            else {
                continue
            }
            return decoded
        }
        return nil
    }

    private static func isValidIncompleteUTF8Prefix(_ suffix: Data.SubSequence) -> Bool {
        guard let lead = suffix.first,
              let expectedLength = utf8LeadByteSequenceLength(lead),
              suffix.count < expectedLength
        else {
            return false
        }
        if suffix.count == 1 {
            return true
        }
        let second = suffix[suffix.index(after: suffix.startIndex)]
        let validSecond: Bool = switch lead {
        case 0xE0: (0xA0 ... 0xBF).contains(second)
        case 0xED: (0x80 ... 0x9F).contains(second)
        case 0xF0: (0x90 ... 0xBF).contains(second)
        case 0xF4: (0x80 ... 0x8F).contains(second)
        default: (0x80 ... 0xBF).contains(second)
        }
        guard validSecond else { return false }
        return suffix.dropFirst(2).allSatisfy { (0x80 ... 0xBF).contains($0) }
    }

    private static func utf8LeadByteSequenceLength(_ byte: UInt8) -> Int? {
        switch byte {
        case 0xC2 ... 0xDF: 2
        case 0xE0 ... 0xEF: 3
        case 0xF0 ... 0xF4: 4
        default: nil
        }
    }

    static func stripUTF8BOM(_ text: String) -> String {
        text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }

    static func normalizeLuauSourceText(_ text: String) -> String {
        let stripped = stripUTF8BOM(text)
        guard stripped.hasPrefix("#!") else { return stripped }
        return "--" + stripped.dropFirst(2)
    }

    static func parse(text: String) -> OmniScriptMetadata {
        var metadata = OmniScriptMetadata()
        let normalizedText = stripUTF8BOM(text)
        let lines = normalizedText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (index, rawLine) in lines.prefix(maxHeaderLines).enumerated() {
            let line = trimHorizontalWhitespace(String(rawLine))
            if index == 0, line.hasPrefix("#!") { continue }
            if line.isEmpty { continue }
            guard let commentBody = stripCommentPrefix(line) else { break }
            let trimmedBody = trimHorizontalWhitespace(commentBody)
            if trimmedBody.isEmpty || isIgnoredHeaderComment(trimmedBody) { continue }
            guard let colonIndex = trimmedBody.firstIndex(of: ":") else { continue }
            let rawKey = trimHorizontalWhitespace(String(trimmedBody[..<colonIndex]))
            let value = trimHorizontalWhitespace(String(trimmedBody[trimmedBody.index(after: colonIndex)...]))
            guard !rawKey.isEmpty, !value.isEmpty, isValidKey(rawKey) else { continue }
            applyHeaderField(key: rawKey.lowercased(), value: value, into: &metadata)
        }
        return metadata
    }

    static func humanizedTitle(from fileURL: URL) -> String {
        let stem = fileURL.deletingPathExtension().lastPathComponent
        let base = stem.isEmpty ? fileURL.lastPathComponent : stem
        let words = splitTitleWords(base)
        guard !words.isEmpty else { return emptyTitleFallback }
        return words.map(formatTitleWord).joined(separator: " ")
    }

    static func parseTerminal(_ rawValue: String) -> LauncherTerminal? {
        let normalized = rawValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
        switch normalized {
        case "background",
             "bg",
             "silent",
             "false",
             "no",
             "off",
             "0":
            return .background
        case "builtin",
             "quake",
             "quaketerminal":
            return .builtIn
        case "terminal",
             "appleterminal",
             "true",
             "yes",
             "on",
             "1":
            return .terminal
        case "ghostty":
            return .ghostty
        case "iterm",
             "iterm2":
            return .iterm
        case "kitty":
            return .kitty
        case "default",
             "defaultterminal":
            return .defaultTerminal
        default:
            return nil
        }
    }

    private static func applyHeaderField(
        key: String,
        value: String,
        into metadata: inout OmniScriptMetadata
    ) {
        switch key {
        case "name",
             "title":
            if metadata.name == nil { metadata.name = value }
        case "description",
             "desc",
             "summary":
            if metadata.description == nil { metadata.description = value }
        case "keyword",
             "keywords",
             "tag",
             "tags",
             "alias",
             "aliases":
            appendUniqueTokens(
                value.split(whereSeparator: { $0 == "," || $0 == ";" }).map(String.init),
                to: &metadata.keywords
            )
        case "icon",
             "symbol":
            if metadata.symbol == nil { metadata.symbol = value }
        case "terminal",
             "mode",
             "run":
            if metadata.terminal == nil { metadata.terminal = parseTerminal(value) }
        case "interpreter":
            if metadata.interpreter == nil { metadata.interpreter = value }
        case "workingdirectory",
             "working-directory",
             "cwd",
             "dir":
            if metadata.workingDirectory == nil { metadata.workingDirectory = value }
        case "reads",
             "read":
            appendUniqueTokens(
                value.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace }).map(String.init),
                to: &metadata.reads
            )
        case "shortcut":
            if metadata.shortcutHint == nil { metadata.shortcutHint = value }
        default:
            break
        }
    }

    private static func appendUniqueTokens(_ rawTokens: [String], to destination: inout [String]) {
        for rawToken in rawTokens {
            let trimmed = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !destination.contains(trimmed) else { continue }
            destination.append(trimmed)
        }
    }

    private static func stripCommentPrefix(_ line: String) -> String? {
        if line.hasPrefix("//") { return String(line.dropFirst(2)) }
        if line.hasPrefix("--") { return String(line.dropFirst(2)) }
        if line.hasPrefix("#") { return String(line.dropFirst(1)) }
        return nil
    }

    private static func isIgnoredHeaderComment(_ body: String) -> Bool {
        body.hasPrefix("SPDX-License-Identifier:") || body.hasPrefix("Copyright ")
    }

    private static func isValidKey(_ key: String) -> Bool {
        key.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || scalar == " "
                || scalar == "-"
        }
    }

    private static func trimHorizontalWhitespace(_ string: String) -> String {
        let trimmed = string.drop { $0 == " " || $0 == "\t" || $0 == "\r" }
        return String(trimmed.reversed().drop { $0 == " " || $0 == "\t" || $0 == "\r" }.reversed())
    }

    private static func splitTitleWords(_ input: String) -> [String] {
        let chunks = input.split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == "." || $0.isWhitespace })
        var words: [String] = []
        for chunk in chunks {
            words.append(contentsOf: splitCamelCase(String(chunk)))
        }
        return words
    }

    private static func splitCamelCase(_ word: String) -> [String] {
        guard !word.isEmpty else { return [] }
        let chars = Array(word)
        var result: [String] = []
        var start = 0
        for index in 1 ..< chars.count {
            let prev = chars[index - 1]
            let curr = chars[index]
            let next: Character? = index + 1 < chars.count ? chars[index + 1] : nil
            let startsNew = ((prev.isLowercase || prev.isNumber) && curr.isUppercase)
                || (prev.isUppercase && curr.isUppercase && next?.isLowercase == true)
            if startsNew {
                result.append(String(chars[start ..< index]))
                start = index
            }
        }
        result.append(String(chars[start...]))
        return result
    }

    private static func formatTitleWord(_ word: String) -> String {
        let upper = word.uppercased()
        if word == upper, word.count > 1 || acronymWords.contains(upper) {
            return upper
        }
        if acronymWords.contains(upper) {
            return upper
        }
        guard let first = word.first else { return "" }
        return first.uppercased() + word.dropFirst().lowercased()
    }
}
