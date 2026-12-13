// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation

extension OmniScriptCatalog {
    struct WatchedDirectory: Equatable, Sendable {
        let path: String
        let device: dev_t
        let inode: ino_t
    }

    struct MissingRootWatch: Equatable, Sendable {
        let rootPath: String
        let watchedAncestor: WatchedDirectory?
    }

    struct ScanOutcome: Sendable {
        let scripts: [OmniScriptDefinition]
        let watchDirectories: [WatchedDirectory]
        let watchFiles: [WatchedDirectory]
        let missingRoots: [MissingRootWatch]
        let collisions: [String]
        let visitedEntries: Int
    }

    struct WatchUpdateResult: Sendable {
        let reinstalled: Bool
        let identityDrifted: Bool
    }

    private nonisolated static let maxAncestorWatchHops = 16
    private nonisolated static let scriptExtensions: Set<String> = [
        "sh", "zsh", "bash", "fish", "nu", "py", "rb", "js", "mjs", "ts", "pl", "swift"
    ]

    nonisolated static func scan(
        defaultDirectory: URL,
        extraFolders: [String],
        maxVisitedEntries: Int = OmniScriptCatalog.maxVisitedEntries
    ) -> [OmniScriptDefinition] {
        scanWithWatchDirectories(
            defaultDirectory: defaultDirectory,
            extraFolders: extraFolders,
            maxVisitedEntries: maxVisitedEntries
        ).scripts
    }

    nonisolated static func scanWithWatchDirectories(
        defaultDirectory: URL,
        extraFolders: [String],
        maxVisitedEntries: Int = OmniScriptCatalog.maxVisitedEntries
    ) -> ScanOutcome {
        var state = ScanState(maxVisitedEntries: maxVisitedEntries)
        let roots = deduplicatedRoots(defaultDirectory: defaultDirectory, extraFolders: extraFolders, state: &state)

        for root in roots {
            guard state.canContinueVisitingDirectories, !Task.isCancelled else { break }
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
        return ScanOutcome(
            scripts: sorted,
            watchDirectories: state.watchDirectories,
            watchFiles: state.mergedWatchFiles(),
            missingRoots: state.missingRoots,
            collisions: state.collisions,
            visitedEntries: state.visitedEntries
        )
    }

    nonisolated static func directoryIdentity(forPath path: String) -> WatchedDirectory? {
        var info = stat()
        guard Darwin.fstatat(AT_FDCWD, path, &info, 0) == 0 else { return nil }
        return WatchedDirectory(path: path, device: info.st_dev, inode: info.st_ino)
    }

    nonisolated static func directoryIdentity(fd: Int32, path: String) -> WatchedDirectory? {
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0 else { return nil }
        return WatchedDirectory(path: path, device: info.st_dev, inode: info.st_ino)
    }

    private struct ScanRoot {
        let folderURL: URL
        let canonicalPath: String
        let isDefaultFolder: Bool
    }

    private struct ScanState {
        let maxVisitedEntries: Int
        var visitedDirectories: Set<String> = []
        var visitedEntries = 0
        var watchDirectories: [WatchedDirectory] = []
        var seenWatchDirectories: Set<String> = []
        var watchFiles: [WatchedDirectory] = []
        var seenWatchFiles: Set<String> = []
        var candidateWatchFiles: [WatchedDirectory] = []
        var seenCandidateWatchFiles: Set<String> = []
        var missingRoots: [MissingRootWatch] = []
        var seenIDs: Set<String> = []
        var results: [OmniScriptDefinition] = []
        var collisions: [String] = []

        var canContinueVisitingDirectories: Bool {
            results.count < OmniScriptCatalog.maxScripts
                && visitedEntries < maxVisitedEntries
                && visitedDirectories.count < OmniScriptCatalog.maxVisitedDirectories
        }

        mutating func addWatchDirectory(_ identity: WatchedDirectory) {
            guard watchDirectories.count < OmniScriptCatalog.maxWatchedDirectories,
                  seenWatchDirectories.insert(identity.path).inserted
            else {
                return
            }
            watchDirectories.append(identity)
        }

        mutating func addWatchDirectory(_ canonicalPath: String) {
            guard watchDirectories.count < OmniScriptCatalog.maxWatchedDirectories,
                  !seenWatchDirectories.contains(canonicalPath),
                  let identity = OmniScriptCatalog.directoryIdentity(forPath: canonicalPath)
            else {
                return
            }
            addWatchDirectory(identity)
        }

        mutating func addWatchFile(_ canonicalPath: String) {
            guard watchFiles.count < OmniScriptCatalog.maxWatchedFiles,
                  !seenWatchFiles.contains(canonicalPath),
                  let identity = OmniScriptCatalog.directoryIdentity(forPath: canonicalPath)
            else {
                return
            }
            seenWatchFiles.insert(canonicalPath)
            watchFiles.append(identity)
        }

        mutating func addCandidateWatchFile(_ canonicalPath: String) {
            guard candidateWatchFiles.count < OmniScriptCatalog.maxWatchedFiles,
                  !seenWatchFiles.contains(canonicalPath),
                  !seenCandidateWatchFiles.contains(canonicalPath),
                  let identity = OmniScriptCatalog.directoryIdentity(forPath: canonicalPath)
            else {
                return
            }
            seenCandidateWatchFiles.insert(canonicalPath)
            candidateWatchFiles.append(identity)
        }

        func mergedWatchFiles() -> [WatchedDirectory] {
            guard watchFiles.count < OmniScriptCatalog.maxWatchedFiles,
                  !candidateWatchFiles.isEmpty
            else {
                return watchFiles
            }
            var merged = watchFiles
            for candidate in candidateWatchFiles where !seenWatchFiles.contains(candidate.path) {
                guard merged.count < OmniScriptCatalog.maxWatchedFiles else { break }
                merged.append(candidate)
            }
            return merged
        }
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
            } else {
                let ancestor = nearestExistingDirectoryIdentity(forPath: url.path, manager: manager)
                if let ancestor {
                    state.addWatchDirectory(ancestor)
                }
                state.missingRoots.append(MissingRootWatch(rootPath: url.path, watchedAncestor: ancestor))
            }
        }
        return roots
    }

    nonisolated static func nearestExistingDirectoryIdentity(
        forPath path: String,
        manager: FileManager = .default
    ) -> WatchedDirectory? {
        var candidate = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.deletingLastPathComponent()
        for _ in 0 ..< maxAncestorWatchHops {
            var isDirectory: ObjCBool = false
            let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
            if manager.fileExists(atPath: resolved.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return directoryIdentity(forPath: resolved.path)
            }
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path { break }
            candidate = parent
        }
        return nil
    }

    nonisolated static func missingRootStateChanged(
        _ missing: MissingRootWatch,
        manager: FileManager = .default
    ) -> Bool {
        let canonicalPath = URL(fileURLWithPath: missing.rootPath, isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        var isDirectory: ObjCBool = false
        if manager.fileExists(atPath: canonicalPath, isDirectory: &isDirectory), isDirectory.boolValue {
            return true
        }
        return nearestExistingDirectoryIdentity(forPath: missing.rootPath, manager: manager) != missing.watchedAncestor
    }

    private nonisolated static func scanDirectory(
        currentURL: URL,
        root: ScanRoot,
        relativePrefix: String,
        depth: Int,
        state: inout ScanState
    ) {
        guard depth <= maxDepth, state.canContinueVisitingDirectories, !Task.isCancelled else { return }
        let canonicalDir = currentURL.resolvingSymlinksInPath().standardizedFileURL.path
        guard state.visitedDirectories.insert(canonicalDir).inserted else { return }
        state.addWatchDirectory(canonicalDir)
        let entryNames = readBoundedDirectoryEntries(atPath: currentURL.path, state: &state)
        for name in entryNames {
            guard state.results.count < maxScripts, !Task.isCancelled else { return }
            scanDirectoryEntry(
                currentURL.appendingPathComponent(name),
                root: root,
                relativePrefix: relativePrefix,
                depth: depth,
                state: &state
            )
        }
    }

    private nonisolated static func readBoundedDirectoryEntries(
        atPath path: String,
        state: inout ScanState
    ) -> [String] {
        guard let dir = Darwin.opendir(path) else { return [] }
        defer { Darwin.closedir(dir) }
        var names: [String] = []
        while state.visitedEntries < state.maxVisitedEntries, !Task.isCancelled, let entry = Darwin.readdir(dir) {
            guard let name = directoryEntryName(entry), !name.isEmpty, name != ".", name != ".." else { continue }
            state.visitedEntries += 1
            guard !name.hasPrefix("."), name != "node_modules", !name.hasSuffix(".app") else { continue }
            names.append(name)
        }
        return names.sorted()
    }

    private nonisolated static func directoryEntryName(_ entry: UnsafeMutablePointer<dirent>) -> String? {
        guard let reclenOffset = MemoryLayout<dirent>.offset(of: \.d_reclen),
              let namlenOffset = MemoryLayout<dirent>.offset(of: \.d_namlen),
              let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name)
        else {
            return nil
        }
        let raw = UnsafeRawPointer(entry)
        let recordLength = Int(raw.loadUnaligned(fromByteOffset: reclenOffset, as: UInt16.self))
        let nameLength = Int(raw.loadUnaligned(fromByteOffset: namlenOffset, as: UInt16.self))
        guard recordLength >= nameOffset, nameLength <= recordLength - nameOffset else {
            return nil
        }
        let nameBytes = UnsafeRawBufferPointer(start: raw.advanced(by: nameOffset), count: nameLength)
        let validBytes = nameBytes.prefix { $0 != 0 }
        return String(decoding: validBytes, as: UTF8.self)
    }

    private nonisolated static func scanDirectoryEntry(
        _ entryURL: URL,
        root: ScanRoot,
        relativePrefix: String,
        depth: Int,
        state: inout ScanState
    ) {
        let name = entryURL.lastPathComponent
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
                state.addWatchFile(resolvedURL.standardizedFileURL.path)
            } else {
                state.collisions
                    .append("Duplicate script ID '\(definition.id)' ignored at \(definition.fileURL.path)")
            }
        } else if isWatchableScriptCandidate(fileURL: entryURL, resolvedURL: resolvedURL) {
            state.addCandidateWatchFile(resolvedURL.standardizedFileURL.path)
        }
    }

    private nonisolated static func isWatchableScriptCandidate(
        fileURL: URL,
        resolvedURL: URL
    ) -> Bool {
        guard let values = try? resolvedURL.resourceValues(forKeys: [.isRegularFileKey]),
              values.isRegularFile == true
        else {
            return false
        }
        let ext = fileURL.pathExtension.lowercased()
        return ext == "luau"
            || scriptExtensions.contains(ext)
            || FileManager.default.isExecutableFile(atPath: resolvedURL.path)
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
