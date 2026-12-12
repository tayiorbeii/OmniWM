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
    nonisolated static let maxWatchedDirectories = 64

    let defaultDirectoryURL: URL
    private(set) var scripts: [OmniScriptDefinition] = []
    private(set) var collisions: [String] = []
    private(set) var isLoading = false
    private(set) var lastError: String?

    @ObservationIgnored var onScriptsChanged: (@MainActor () -> Void)?
    @ObservationIgnored var onPaletteScriptsChanged: (@MainActor () -> Void)?
    @ObservationIgnored var watchDebounceInterval: Duration = .milliseconds(200)
    @ObservationIgnored private var extraFolders: [String] = []
    @ObservationIgnored private var activeRefreshFolders: [String]?
    @ObservationIgnored private var folderWatchers: [DispatchSourceFileSystemObject] = []
    @ObservationIgnored private var watchedDirectories: [WatchedDirectory] = []
    @ObservationIgnored private var watchersNeedReinstall = false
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

    var activeWatchedPaths: [String] {
        watchedDirectories.map(\.path)
    }

    var activeWatchedInodes: [ino_t] {
        watchedDirectories.map(\.inode)
    }

    func script(withID id: String) -> OmniScriptDefinition? {
        scripts.first { $0.id == id }
    }

    func refreshNow(extraFolders: [String]) {
        self.extraFolders = extraFolders
        refreshTask?.cancel()
        refreshTask = nil
        activeRefreshFolders = nil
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
            if activeRefreshFolders == extraFolders {
                needsFollowUpRefresh = true
                return
            }
            refreshGeneration &+= 1
            refreshTask?.cancel()
            refreshTask = nil
        }
        startAsyncRefresh()
    }

    func stopWatching() {
        refreshGeneration &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        activeRefreshFolders = nil
        needsFollowUpRefresh = false
        watchersNeedReinstall = false
        if isLoading {
            isLoading = false
        }
        watchDebounceTask?.cancel()
        watchDebounceTask = nil
        watchedDirectories.removeAll(keepingCapacity: false)
        cancelWatchers()
    }

    private func startAsyncRefresh() {
        needsFollowUpRefresh = false
        refreshGeneration &+= 1
        let generation = refreshGeneration
        let defaultDir = defaultDirectoryURL
        let folders = extraFolders
        activeRefreshFolders = folders
        isLoading = true
        refreshTask = Task.detached(priority: .userInitiated) {
            let outcome = Self.scanWithWatchDirectories(
                defaultDirectory: defaultDir,
                extraFolders: folders
            )
            await MainActor.run { [weak self] in
                guard let self,
                      self.refreshGeneration == generation,
                      self.extraFolders == folders
                else {
                    return
                }
                self.refreshTask = nil
                self.activeRefreshFolders = nil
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
        let reinstalled = updateWatchers(for: outcome.watchDirectories)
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
        if reinstalled, !outcome.missingRootPaths.isEmpty {
            reconcileMissingRootsAfterWatchInstall(
                outcome.missingRootPaths,
                generation: refreshGeneration,
                folders: extraFolders
            )
        }
    }

    @discardableResult
    private func updateWatchers(for desired: [WatchedDirectory]) -> Bool {
        let needsInstall = watchersNeedReinstall || desired != watchedDirectories
        guard needsInstall else { return false }
        watchersNeedReinstall = false
        cancelWatchers()
        watchedDirectories.removeAll(keepingCapacity: true)
        for directory in desired {
            let fd = Darwin.open(directory.path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            guard let openedIdentity = Self.directoryIdentity(fd: fd, path: directory.path) else {
                Darwin.close(fd)
                continue
            }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .delete, .rename, .revoke, .extend, .attrib],
                queue: .main
            )
            source.setEventHandler { [weak self, weak source] in
                guard let self else { return }
                if let flags = source?.data,
                   flags.contains(.delete) || flags.contains(.rename) || flags.contains(.revoke)
                {
                    self.watchersNeedReinstall = true
                }
                self.scheduleWatchRefresh()
            }
            source.setCancelHandler {
                Darwin.close(fd)
            }
            source.resume()
            folderWatchers.append(source)
            watchedDirectories.append(openedIdentity)
        }
        return true
    }

    private func reconcileMissingRootsAfterWatchInstall(
        _ missingPaths: [String],
        generation: UInt64,
        folders: [String]
    ) {
        Task.detached(priority: .utility) {
            let appeared = missingPaths.contains { FileManager.default.fileExists(atPath: $0) }
            guard appeared else { return }
            await MainActor.run { [weak self] in
                guard let self,
                      self.refreshGeneration == generation,
                      self.extraFolders == folders
                else {
                    return
                }
                self.refresh(extraFolders: folders)
            }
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
