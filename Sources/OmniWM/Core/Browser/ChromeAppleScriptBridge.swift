// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

enum ChromeAppleScriptError: Error, Equatable, LocalizedError {
    case executionFailed(String)
    case timedOut
    case invalidSnapshot(String)
    case invalidTabIdentifier
    case tabUnavailable(String)

    var errorDescription: String? {
        switch self {
        case let .executionFailed(message):
            message.isEmpty ? "Chrome AppleScript failed." : message
        case .timedOut:
            "Google Chrome did not respond in time."
        case let .invalidSnapshot(message):
            message
        case .invalidTabIdentifier:
            "Invalid Chrome tab identifier."
        case let .tabUnavailable(message):
            message
        }
    }
}

enum AppleScriptValue: Equatable, Sendable {
    case string(String)
    case number(String)
    case list([AppleScriptValue])

    var stringValue: String? {
        switch self {
        case let .string(value),
             let .number(value):
            value
        case .list:
            nil
        }
    }

    var exactStringValue: String? {
        guard case let .string(value) = self else { return nil }
        return value
    }

    var listValue: [AppleScriptValue]? {
        guard case let .list(items) = self else { return nil }
        return items
    }

    var intValue: Int? {
        stringValue.flatMap(Int.init)
    }
}

enum AppleScriptSourceParser {
    static func parse(_ source: String) throws -> AppleScriptValue {
        var cursor = Cursor(source)
        cursor.skipWhitespace()
        let value = try cursor.parseValue()
        cursor.skipWhitespace()
        guard cursor.isAtEnd else {
            throw ChromeAppleScriptError.invalidSnapshot("Unexpected trailing characters in AppleScript output.")
        }
        return value
    }

    private struct Cursor {
        let scalars: [Unicode.Scalar]
        var index = 0

        init(_ source: String) {
            scalars = Array(source.unicodeScalars)
        }

        var isAtEnd: Bool {
            index >= scalars.count
        }

        var current: Unicode.Scalar? {
            isAtEnd ? nil : scalars[index]
        }

        mutating func advance() {
            index += 1
        }

        mutating func skipWhitespace() {
            while let scalar = current,
                  scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r"
            {
                advance()
            }
        }

        mutating func parseValue() throws -> AppleScriptValue {
            skipWhitespace()
            guard let scalar = current else {
                throw ChromeAppleScriptError.invalidSnapshot("Unexpected end of AppleScript output.")
            }
            switch scalar {
            case "{":
                return try parseList()
            case "\"":
                return try .string(parseQuotedString())
            default:
                return try parseAtom()
            }
        }

        mutating func parseList() throws -> AppleScriptValue {
            advance()
            skipWhitespace()
            var items: [AppleScriptValue] = []
            if current == "}" {
                advance()
                return .list(items)
            }
            while true {
                items.append(try parseValue())
                skipWhitespace()
                guard let scalar = current else {
                    throw ChromeAppleScriptError.invalidSnapshot("Unterminated list in AppleScript output.")
                }
                if scalar == "," {
                    advance()
                    skipWhitespace()
                    continue
                }
                if scalar == "}" {
                    advance()
                    return .list(items)
                }
                throw ChromeAppleScriptError.invalidSnapshot("Expected ',' or '}' in AppleScript list.")
            }
        }

        mutating func parseQuotedString() throws -> String {
            advance()
            var result = String.UnicodeScalarView()
            while let scalar = current {
                advance()
                if scalar == "\"" {
                    return String(result)
                }
                if scalar == "\\" {
                    guard let escaped = current else {
                        throw ChromeAppleScriptError.invalidSnapshot("Unterminated escape in AppleScript string.")
                    }
                    advance()
                    result.append(unescapedScalar(escaped))
                } else {
                    result.append(scalar)
                }
            }
            throw ChromeAppleScriptError.invalidSnapshot("Unterminated string in AppleScript output.")
        }

        private func unescapedScalar(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
            switch scalar {
            case "n": "\n"
            case "r": "\r"
            case "t": "\t"
            case "\"": "\""
            case "\\": "\\"
            default: scalar
            }
        }

        mutating func parseAtom() throws -> AppleScriptValue {
            let start = index
            while let scalar = current, scalar != ",", scalar != "}", scalar != "\n", scalar != "\r" {
                advance()
            }
            let raw = String(String.UnicodeScalarView(scalars[start ..< index]))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else {
                throw ChromeAppleScriptError.invalidSnapshot("Empty token in AppleScript output.")
            }
            return .number(raw)
        }
    }
}

struct ChromeTabRecord: Equatable, Hashable, Sendable {
    let tabId: String
    let chromeWindowId: String
    let title: String
    let url: String
    let isActiveInWindow: Bool
    let windowName: String
}

struct ChromeTabSelectionResult: Equatable, Sendable {
    let chromeWindowId: String
    let tabId: String
}

protocol ChromeAppleScriptExecutor: Sendable {
    func run(script: String, timeout: Duration) async throws -> String
}

struct LiveChromeAppleScriptExecutor: ChromeAppleScriptExecutor {
    func run(script: String, timeout: Duration) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let outcome = Self.executeSynchronously(script: script, timeout: timeout)
                continuation.resume(with: outcome)
            }
        }
    }

    private static func executeSynchronously(
        script: String,
        timeout: Duration
    ) -> Result<String, any Error> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-s", "s", "-e", script]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let state = ProcessTimeoutState()
        let timeoutSeconds = Double(timeout.components.seconds)
            + Double(timeout.components.attoseconds) / 1_000_000_000_000_000_000
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + max(0.1, timeoutSeconds))
        timer.setEventHandler {
            state.markTimedOut()
            if process.isRunning {
                process.terminate()
            }
        }

        do {
            try process.run()
        } catch {
            return .failure(ChromeAppleScriptError.executionFailed(error.localizedDescription))
        }

        timer.resume()
        let outputData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errorData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()

        if state.didTimeOut {
            return .failure(ChromeAppleScriptError.timedOut)
        }
        guard process.terminationStatus == 0 else {
            let errorMessage = String(decoding: errorData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(ChromeAppleScriptError.executionFailed(errorMessage))
        }
        let stdout = String(decoding: outputData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return .success(stdout)
    }
}

private final class ProcessTimeoutState: @unchecked Sendable {
    private let lock = NSLock()
    private var timedOut = false

    var didTimeOut: Bool {
        lock.withLock { timedOut }
    }

    func markTimedOut() {
        lock.withLock { timedOut = true }
    }
}

struct ChromeAppleScriptBridge: Sendable {
    static let googleChromeBundleId = "com.google.Chrome"

    private let executor: any ChromeAppleScriptExecutor
    private let timeout: Duration

    init(
        executor: any ChromeAppleScriptExecutor = LiveChromeAppleScriptExecutor(),
        timeout: Duration = .seconds(3)
    ) {
        self.executor = executor
        self.timeout = timeout
    }

    func listTabs() async throws -> [ChromeTabRecord] {
        let raw = try await executor.run(script: Self.listTabsScript, timeout: timeout)
        return try Self.parseTabsSnapshot(raw)
    }

    func frontWindowId() async throws -> String? {
        let raw = try await executor.run(script: Self.frontWindowScript, timeout: timeout)
        return try Self.parseFrontWindowId(raw)
    }

    func selectTab(tabId: String, activateWindow: Bool = true) async throws -> ChromeTabSelectionResult {
        guard Self.isNumericIdentifier(tabId) else {
            throw ChromeAppleScriptError.invalidTabIdentifier
        }
        let raw: String
        do {
            let script = Self.selectTabScript(tabId: tabId, activateWindow: activateWindow)
            raw = try await executor.run(script: script, timeout: timeout)
        } catch let ChromeAppleScriptError.executionFailed(message) {
            throw ChromeAppleScriptError.tabUnavailable(message)
        }
        return try Self.parseSelectionResult(raw, expectedTabId: tabId)
    }

    static func parseTabsSnapshot(_ raw: String) throws -> [ChromeTabRecord] {
        guard case let .list(sections) = try AppleScriptSourceParser.parse(raw),
              sections.count == 6,
              let windowIds = sections[0].listValue,
              let activeIndices = sections[1].listValue,
              let windowNames = sections[2].listValue,
              let tabIdsByWindow = sections[3].listValue,
              let titlesByWindow = sections[4].listValue,
              let urlsByWindow = sections[5].listValue
        else {
            throw ChromeAppleScriptError.invalidSnapshot("Invalid Chrome tab snapshot.")
        }

        let count = windowIds.count
        guard activeIndices.count == count,
              windowNames.count == count,
              tabIdsByWindow.count == count,
              titlesByWindow.count == count,
              urlsByWindow.count == count
        else {
            throw ChromeAppleScriptError.invalidSnapshot("Chrome windows changed during discovery.")
        }

        var seenTabIds: Set<String> = []
        var records: [ChromeTabRecord] = []
        for windowIndex in 0 ..< count {
            let columns = RawWindowColumns(
                windowId: windowIds[windowIndex],
                activeIndex: activeIndices[windowIndex],
                windowName: windowNames[windowIndex],
                tabIds: tabIdsByWindow[windowIndex],
                titles: titlesByWindow[windowIndex],
                urls: urlsByWindow[windowIndex]
            )
            let windowRecords = try parseWindowTabs(columns, seenTabIds: &seenTabIds)
            records.append(contentsOf: windowRecords)
        }
        return records
    }

    private struct RawWindowColumns {
        let windowId: AppleScriptValue
        let activeIndex: AppleScriptValue
        let windowName: AppleScriptValue
        let tabIds: AppleScriptValue
        let titles: AppleScriptValue
        let urls: AppleScriptValue
    }

    private static func parseWindowTabs(
        _ columns: RawWindowColumns,
        seenTabIds: inout Set<String>
    ) throws -> [ChromeTabRecord] {
        guard let windowId = columns.windowId.stringValue,
              isNumericIdentifier(windowId),
              let tabIds = columns.tabIds.listValue,
              let titles = columns.titles.listValue,
              let urls = columns.urls.listValue,
              tabIds.count == titles.count,
              tabIds.count == urls.count
        else {
            throw ChromeAppleScriptError.invalidSnapshot("Chrome tabs changed during discovery.")
        }
        let activeTabIndex = columns.activeIndex.intValue
        let windowName = columns.windowName.exactStringValue ?? ""
        var records: [ChromeTabRecord] = []
        records.reserveCapacity(tabIds.count)
        for tabIndex in 0 ..< tabIds.count {
            guard let tabId = tabIds[tabIndex].stringValue,
                  isNumericIdentifier(tabId),
                  seenTabIds.insert(tabId).inserted,
                  let title = titles[tabIndex].exactStringValue,
                  let url = urls[tabIndex].exactStringValue
            else {
                throw ChromeAppleScriptError.invalidSnapshot("Invalid Chrome tab identity.")
            }
            records.append(ChromeTabRecord(
                tabId: tabId,
                chromeWindowId: windowId,
                title: title,
                url: url,
                isActiveInWindow: activeTabIndex == tabIndex + 1,
                windowName: windowName
            ))
        }
        return records
    }

    static func parseFrontWindowId(_ raw: String) throws -> String? {
        let value = try AppleScriptSourceParser.parse(raw)
        guard let id = value.stringValue, isNumericIdentifier(id) else { return nil }
        return id
    }

    static func parseSelectionResult(_ raw: String, expectedTabId: String) throws -> ChromeTabSelectionResult {
        guard case let .list(values) = try AppleScriptSourceParser.parse(raw),
              values.count == 2,
              let windowId = values[0].stringValue,
              let confirmedTabId = values[1].stringValue,
              isNumericIdentifier(windowId),
              confirmedTabId == expectedTabId
        else {
            throw ChromeAppleScriptError.tabUnavailable("Chrome did not confirm the selected tab.")
        }
        return ChromeTabSelectionResult(chromeWindowId: windowId, tabId: confirmedTabId)
    }

    static func isNumericIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { (0x30 ... 0x39).contains($0.value) }
    }

    private static let listTabsScript = """
    if application "Google Chrome" is not running then return {{}, {}, {}, {}, {}, {}}
    tell application "Google Chrome"
      set windowIds to get id of every window
      set activeTabIndices to get active tab index of every window
      set windowNames to get name of every window
      set tabIdsByWindow to get id of every tab of every window
      set titlesByWindow to get title of every tab of every window
      set urlsByWindow to get URL of every tab of every window
      return {windowIds, activeTabIndices, windowNames, tabIdsByWindow, titlesByWindow, urlsByWindow}
    end tell
    """

    private static let frontWindowScript = """
    if application "Google Chrome" is not running then return ""
    tell application "Google Chrome"
      if (count of windows) is 0 then return ""
      return id of front window as text
    end tell
    """

    private static func selectTabScript(tabId: String, activateWindow: Bool) -> String {
        let activationBlock = activateWindow
            ? "\n                set index of targetWindow to 1\n                activate"
            : ""
        // Snapshot window references before raising one changes their order.
        return """
        if application "Google Chrome" is not running then error "Chrome is no longer running"
        tell application "Google Chrome"
          set chromeWindows to get windows
          repeat with targetWindow in chromeWindows
            set tabIds to get id of every tab of targetWindow
            repeat with tabIndex from 1 to count of tabIds
              if (item tabIndex of tabIds as text) is "\(tabId)" then
                set active tab index of targetWindow to tabIndex\(activationBlock)
                return {id of targetWindow as text, id of active tab of targetWindow as text}
              end if
            end repeat
          end repeat
          error "The selected tab closed; choose another tab"
        end tell
        """
    }
}
