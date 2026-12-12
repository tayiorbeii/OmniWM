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
    private nonisolated static let maxWatchedDirectories = 64
    private nonisolated static let scriptExtensions: Set<String> = [
        "sh", "zsh", "bash", "fish", "nu", "py", "rb", "js", "mjs", "ts", "pl", "swift"
    ]

    let defaultDirectoryURL: URL
    private(set) var scripts: [OmniScriptDefinition] = []
    private(set) var isLoading = false
    private(set) var lastError: String?

    @ObservationIgnored var onScriptsChanged: (@MainActor () -> Void)?
    @ObservationIgnored var onPaletteScriptsChanged: (@MainActor () -> Void)?
    @ObservationIgnored private var extraFolders: [String] = []
    @ObservationIgnored private var folderWatchers: [DispatchSourceFileSystemObject] = []
    @ObservationIgnored private var watchedPaths: [String] = []
    @ObservationIgnored private var watchDebounceTask: Task<Void, Never>?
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
        refreshGeneration &+= 1
        let generation = refreshGeneration
        let defaultDir = defaultDirectoryURL
        isLoading = true
        Task.detached(priority: .userInitiated) {
            let outcome = Self.scanWithWatchDirectories(
                defaultDirectory: defaultDir,
                extraFolders: extraFolders
            )
            await MainActor.run { [weak self] in
                guard let self, self.refreshGeneration == generation else { return }
                self.applyScanOutcome(outcome)
                self.isLoading = false
            }
        }
    }

    func stopWatching() {
        watchDebounceTask?.cancel()
        watchDebounceTask = nil
        cancelWatchers()
    }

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
    }

    private struct ScanState {
        var visitedDirectories: Set<String> = []
        var watchDirectories: [String] = []
        var seenIDs: Set<String> = []
        var results: [OmniScriptDefinition] = []
    }

    private func applyScanOutcome(_ outcome: ScanOutcome) {
        updateWatchers(for: outcome.watchDirectories)
        let changed = scripts != outcome.scripts
        scripts = outcome.scripts
        hasLoadedOnce = true
        lastError = nil
        if changed {
            onScriptsChanged?()
            onPaletteScriptsChanged?()
        }
    }

    private func updateWatchers(for paths: [String]) {
        guard paths != watchedPaths else { return }
        watchedPaths = paths
        cancelWatchers()
        for path in paths.prefix(Self.maxWatchedDirectories) {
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
        }
    }

    private func cancelWatchers() {
        for watcher in folderWatchers {
            watcher.cancel()
        }
        folderWatchers.removeAll(keepingCapacity: true)
    }

    private func scheduleWatchRefresh() {
        watchDebounceTask?.cancel()
        watchDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            self.refresh(extraFolders: self.extraFolders)
        }
    }

    private nonisolated static func scanWithWatchDirectories(
        defaultDirectory: URL,
        extraFolders: [String]
    ) -> ScanOutcome {
        let roots = deduplicatedRoots(defaultDirectory: defaultDirectory, extraFolders: extraFolders)
        var state = ScanState()

        for root in roots {
            guard state.results.count < maxScripts else { break }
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
        return ScanOutcome(scripts: sorted, watchDirectories: state.watchDirectories)
    }

    private nonisolated static func deduplicatedRoots(
        defaultDirectory: URL,
        extraFolders: [String]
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
            guard manager.fileExists(atPath: canonicalURL.path, isDirectory: &isDirectory),
                  isDirectory.boolValue
            else {
                continue
            }
            let canonicalPath = canonicalURL.standardizedFileURL.path
            guard seenCanonical.insert(canonicalPath).inserted else { continue }
            roots.append(ScanRoot(folderURL: url, canonicalPath: canonicalPath, isDefaultFolder: isDefault))
        }
        return roots
    }

    private nonisolated static func scanDirectory(
        currentURL: URL,
        root: ScanRoot,
        relativePrefix: String,
        depth: Int,
        state: inout ScanState
    ) {
        guard depth <= maxDepth, state.results.count < maxScripts else { return }
        let canonicalDir = currentURL.resolvingSymlinksInPath().standardizedFileURL.path
        guard state.visitedDirectories.insert(canonicalDir).inserted else { return }
        if state.watchDirectories.count < maxWatchedDirectories {
            state.watchDirectories.append(canonicalDir)
        }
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
            guard state.results.count < maxScripts else { return }
            let name = entryURL.lastPathComponent
            guard !name.hasPrefix("."), name != "node_modules", !name.hasSuffix(".app") else { continue }
            let resolvedURL = entryURL.resolvingSymlinksInPath()
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: resolvedURL.path, isDirectory: &isDirectory) else { continue }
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
            ), state.seenIDs.insert(definition.id).inserted {
                state.results.append(definition)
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
