// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Dispatch
import Foundation

@MainActor
@Observable
final class OmniScriptCatalog {
    nonisolated static let maxDepth = 3
    nonisolated static let maxScripts = 512
    nonisolated static let maxVisitedEntries = 4096
    nonisolated static let maxVisitedDirectories = 256
    private nonisolated static let maxWatchedDirectories = 64
    private nonisolated static let maxAncestorWatchHops = 16
    private nonisolated static let scriptExtensions: Set<String> = [
        "sh", "zsh", "bash", "fish", "nu", "py", "rb", "js", "mjs", "ts", "pl", "swift"
    ]

    let defaultDirectoryURL: URL
    private(set) var scripts: [OmniScriptDefinition] = []
    private(set) var collisions: [String] = []
    private(set) var isLoading = false
    private(set) var lastError: String?

    @ObservationIgnored var onScriptsChanged: (@MainActor () -> Void)?
    @ObservationIgnored var onPaletteScriptsChanged: (@MainActor () -> Void)?
    @ObservationIgnored var watchDebounceInterval: Duration = .milliseconds(200)
    @ObservationIgnored private var extraFolders: [String] = []
    @ObservationIgnored private var folderWatchers: [DispatchSourceFileSystemObject] = []
    @ObservationIgnored private var watchedPaths: [String] = []
    @ObservationIgnored private var watchDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var needsFollowUpRefresh = false
    @ObservationIgnored private var refreshGeneration: UInt64 = 0
    @ObservationIgnored private(set) var hasLoadedOnce = false

    init(configDirectory: URL) {
        defaultDirectoryURL = configDirectory
            .appendingPathComponent("scripts", isDirectory: true)
            .standardizedFileURL
    }

    isolated deinit {
        stopWatching()
    }

    func script(withID id: String) -> OmniScriptDefinition? {
        scripts.first { $0.id == id }
    }

    func refreshNow(extraFolders: [String]) {
        self.extraFolders = extraFolders
        refreshTask?.cancel()
        refreshTask = nil
        needsFollowUpRefresh = false
        refreshGeneration &+= 1
        let outcome = Self.scanWithWatchDirectories(
            defaultDirectory: defaultDirectoryURL,
            extraFolders: extraFolders
        )
        applyScanOutcome(outcome)
        isLoading = false
    }

    func refresh(extraFolders: [String]) {
        self.extraFolders = extraFolders
        if refreshTask != nil {
            needsFollowUpRefresh = true
            return
        }
        startAsyncRefresh()
    }

    func stopWatching() {
        refreshGeneration &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        needsFollowUpRefresh = false
        if isLoading {
            isLoading = false
        }
        watchDebounceTask?.cancel()
        watchDebounceTask = nil
        watchedPaths.removeAll(keepingCapacity: false)
        cancelWatchers()
    }

    var activeWatchedPaths: [String] {
        watchedPaths
    }

    private func startAsyncRefresh() {
        needsFollowUpRefresh = false
        refreshGeneration &+= 1
        let generation = refreshGeneration
        let defaultDir = defaultDirectoryURL
        let folders = extraFolders
        isLoading = true
        refreshTask = Task.detached(priority: .userInitiated) {
            let outcome = Self.scanWithWatchDirectories(
                defaultDirectory: defaultDir,
                extraFolders: folders
            )
            await MainActor.run { [weak self] in
                guard let self, self.refreshGeneration == generation else { return }
                self.refreshTask = nil
                self.applyScanOutcome(outcome)
                if self.needsFollowUpRefresh {
                    self.startAsyncRefresh()
                } else {
                    self.isLoading = false
                }
            }
        }
    }

    private func applyScanOutcome(_ outcome: ScanOutcome) {
        updateWatchers(for: outcome.watchDirectories)
        let changed = scripts != outcome.scripts
        scripts = outcome.scripts
        collisions = outcome.collisions
        hasLoadedOnce = true
        if outcome.collisions.isEmpty {
            lastError = nil
        } else {
            for message in outcome.collisions {
                Log.config.error("OmniScriptCatalog: \(message)")
            }
            lastError = outcome.collisions.count == 1
                ? outcome.collisions[0]
                : "\(outcome.collisions.count) duplicate script IDs were ignored."
        }
        if changed {
            onScriptsChanged?()
            onPaletteScriptsChanged?()
        }
    }

    private func updateWatchers(for paths: [String]) {
        let desired = Self.uniqueWatchPaths(paths)
        guard desired != watchedPaths else { return }
        cancelWatchers()
        watchedPaths.removeAll(keepingCapacity: true)
        for path in desired {
            let fd = Darwin.open(path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .delete, .rename, .extend, .attrib],
                queue: .main
            )
            source.setEventHandler { [weak self] in
                self?.scheduleWatchRefresh()
            }
            source.setCancelHandler {
                Darwin.close(fd)
            }
            source.resume()
            folderWatchers.append(source)
            watchedPaths.append(path)
        }
    }

    private func cancelWatchers() {
        for watcher in folderWatchers {
            watcher.cancel()
        }
        folderWatchers.removeAll(keepingCapacity: false)
    }

    private func scheduleWatchRefresh() {
        watchDebounceTask?.cancel()
        let interval = watchDebounceInterval
        watchDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled, let self else { return }
            self.refresh(extraFolders: self.extraFolders)
        }
    }
}

extension OmniScriptCatalog {
    nonisolated static func scan(defaultDirectory: URL, extraFolders: [String]) -> [OmniScriptDefinition] {
        scanWithWatchDirectories(defaultDirectory: defaultDirectory, extraFolders: extraFolders).scripts
    }

    private struct ScanRoot {
        let folderURL: URL
        let canonicalPath: String
        let isDefaultFolder: Bool
    }

    private struct ScanOutcome: Sendable {
        let scripts: [OmniScriptDefinition]
        let watchDirectories: [String]
        let collisions: [String]
    }

    private struct ScanState {
        var visitedDirectories: Set<String> = []
        var visitedEntries = 0
        var watchDirectories: [String] = []
        var seenWatchDirectories: Set<String> = []
        var seenIDs: Set<String> = []
        var results: [OmniScriptDefinition] = []
        var collisions: [String] = []

        mutating func addWatchDirectory(_ canonicalPath: String) {
            guard watchDirectories.count < OmniScriptCatalog.maxWatchedDirectories,
                  seenWatchDirectories.insert(canonicalPath).inserted
            else {
                return
            }
            watchDirectories.append(canonicalPath)
        }
    }

    private nonisolated static func uniqueWatchPaths(_ paths: [String]) -> [String] {
        var seen: Set<String> = []
        var unique: [String] = []
        for path in paths {
            guard unique.count < maxWatchedDirectories, seen.insert(path).inserted else { continue }
            unique.append(path)
        }
        return unique
    }

    private nonisolated static func scanWithWatchDirectories(
        defaultDirectory: URL,
        extraFolders: [String]
    ) -> ScanOutcome {
        var state = ScanState()
        let roots = deduplicatedRoots(defaultDirectory: defaultDirectory, extraFolders: extraFolders, state: &state)

        for root in roots {
            guard state.results.count < maxScripts,
                  state.visitedEntries < maxVisitedEntries,
                  state.visitedDirectories.count < maxVisitedDirectories,
                  !Task.isCancelled
            else {
                break
            }
            scanDirectory(
                currentURL: root.folderURL,
                root: root,
                relativePrefix: "",
                depth: 0,
                state: &state
            )
        }

        let sorted = state.results.sorted { lhs, rhs in
            let titleOrder = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            return titleOrder == .orderedSame ? lhs.id < rhs.id : titleOrder == .orderedAscending
        }
        return ScanOutcome(scripts: sorted, watchDirectories: state.watchDirectories, collisions: state.collisions)
    }

    private nonisolated static func deduplicatedRoots(
        defaultDirectory: URL,
        extraFolders: [String],
        state: inout ScanState
    ) -> [ScanRoot] {
        var candidates: [(URL, Bool)] = [(defaultDirectory.standardizedFileURL, true)]
        for raw in extraFolders {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let url = URL(fileURLWithPath: LauncherPaths.expanded(trimmed), isDirectory: true).standardizedFileURL
            candidates.append((url, false))
        }

        var roots: [ScanRoot] = []
        var seenCanonical: Set<String> = []
        let manager = FileManager.default
        for (url, isDefault) in candidates {
            let canonicalURL = url.resolvingSymlinksInPath()
            var isDirectory: ObjCBool = false
            if manager.fileExists(atPath: canonicalURL.path, isDirectory: &isDirectory), isDirectory.boolValue {
                let canonicalPath = canonicalURL.standardizedFileURL.path
                guard seenCanonical.insert(canonicalPath).inserted else { continue }
                roots.append(ScanRoot(folderURL: url, canonicalPath: canonicalPath, isDefaultFolder: isDefault))
            } else if let ancestor = nearestExistingDirectory(for: url, manager: manager) {
                state.addWatchDirectory(ancestor)
            }
        }
        return roots
    }

    private nonisolated static func nearestExistingDirectory(for url: URL, manager: FileManager) -> String? {
        var candidate = url.standardizedFileURL.deletingLastPathComponent()
        for _ in 0 ..< maxAncestorWatchHops {
            var isDirectory: ObjCBool = false
            let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
            if manager.fileExists(atPath: resolved.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return resolved.path
            }
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path { break }
            candidate = parent
        }
        return nil
    }

    private nonisolated static func scanDirectory(
        currentURL: URL,
        root: ScanRoot,
        relativePrefix: String,
        depth: Int,
        state: inout ScanState
    ) {
        guard depth <= maxDepth,
              state.results.count < maxScripts,
              state.visitedEntries < maxVisitedEntries,
              state.visitedDirectories.count < maxVisitedDirectories,
              !Task.isCancelled
        else {
            return
        }
        let canonicalDir = currentURL.resolvingSymlinksInPath().standardizedFileURL.path
        guard state.visitedDirectories.insert(canonicalDir).inserted else { return }
        state.addWatchDirectory(canonicalDir)
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(
            at: currentURL,
            includingPropertiesForKeys: [
                .isDirectoryKey,
                .isRegularFileKey,
                .isSymbolicLinkKey,
                .contentModificationDateKey
            ],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let sortedEntries = entries.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for entryURL in sortedEntries {
            guard state.results.count < maxScripts,
                  state.visitedEntries < maxVisitedEntries,
                  !Task.isCancelled
            else {
                return
            }
            state.visitedEntries += 1
            scanDirectoryEntry(
                entryURL,
                root: root,
                relativePrefix: relativePrefix,
                depth: depth,
                state: &state
            )
        }
    }

    private nonisolated static func scanDirectoryEntry(
        _ entryURL: URL,
        root: ScanRoot,
        relativePrefix: String,
        depth: Int,
        state: inout ScanState
    ) {
        let name = entryURL.lastPathComponent
        guard !name.hasPrefix("."), name != "node_modules", !name.hasSuffix(".app") else { return }
        let manager = FileManager.default
        let resolvedURL = entryURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: resolvedURL.path, isDirectory: &isDirectory) else { return }
        let relPath = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
        if isDirectory.boolValue {
            scanDirectory(
                currentURL: entryURL,
                root: root,
                relativePrefix: relPath,
                depth: depth + 1,
                state: &state
            )
        } else if let definition = buildDefinition(
            fileURL: entryURL,
            resolvedURL: resolvedURL,
            root: root,
            relativePath: relPath
        ) {
            if state.seenIDs.insert(definition.id).inserted {
                state.results.append(definition)
            } else {
                state.collisions
                    .append("Duplicate script ID '\(definition.id)' ignored at \(definition.fileURL.path)")
            }
        }
    }

    private nonisolated static func buildDefinition(
        fileURL: URL,
        resolvedURL: URL,
        root: ScanRoot,
        relativePath: String
    ) -> OmniScriptDefinition? {
        guard let values = try? resolvedURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
              values.isRegularFile == true
        else {
            return nil
        }
        let ext = fileURL.pathExtension.lowercased()
        let kind: OmniScriptKind
        let metadata: OmniScriptMetadata
        if ext == "luau" {
            kind = .luau
            metadata = OmniScriptMetadataParser.parse(fileURL: resolvedURL)
        } else if FileManager.default.isExecutableFile(atPath: resolvedURL.path) {
            kind = .executable
            metadata = OmniScriptMetadataParser.parse(fileURL: resolvedURL)
        } else if scriptExtensions.contains(ext) {
            let parsed = OmniScriptMetadataParser.parse(fileURL: resolvedURL)
            guard parsed.interpreter != nil else { return nil }
            kind = .executable
            metadata = parsed
        } else {
            return nil
        }

        guard let id = OmniScriptDefinition.canonicalID(
            relativePath: relativePath,
            canonicalFolderPath: root.canonicalPath,
            isDefaultFolder: root.isDefaultFolder
        ) else {
            return nil
        }

        let title = metadata.name ?? OmniScriptMetadataParser.humanizedTitle(from: fileURL)
        let defaultKindText = kind == .luau ? "Luau script" : "Executable script"
        let subtitle = metadata.description ?? "\(defaultKindText) · \(relativePath)"
        let symbol = metadata.symbol ?? (kind == .luau ? "scroll" : "terminal")

        return OmniScriptDefinition(
            id: id,
            fileURL: fileURL.standardizedFileURL,
            folderURL: root.folderURL,
            isDefaultFolder: root.isDefaultFolder,
            relativePath: relativePath,
            kind: kind,
            title: title,
            subtitle: subtitle,
            symbol: symbol,
            metadata: metadata,
            modifiedAt: values.contentModificationDate
        )
    }
}
