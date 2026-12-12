// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

struct LauncherEditorRequest: Identifiable {
    let id = UUID()
    var entry: LauncherEntry
    var runOnly = false
}

struct LauncherSettingsPage: View {
    @Bindable var settings: SettingsStore
    @Bindable var controller: WMController
    @Bindable var navigation: SettingsNavigationModel
    @State private var execution = LauncherExecution.shared
    @State private var catalog = LauncherExecutableCatalog.shared
    @State private var showsDiscovery = false

    var body: some View {
        Form {
            savedEntriesSection
            scriptsSection
            executionDefaultsSection
            discoverySection
            refreshSection
            runningAndOutcomeSections
        }
        .formStyle(.grouped)
        .onAppear {
            if !controller.omniScriptCatalog.hasLoadedOnce {
                controller.omniScriptCatalog.refresh(extraFolders: settings.launcher.scriptFolders)
            }
        }
        .onChange(of: navigation.route, initial: true) { _, route in
            if route.anchor == "launcher-discovery" { showsDiscovery = true }
        }
        .sheet(item: $navigation.launcherEditorRequest) { request in
            LauncherEntryEditor(
                entry: request.entry, runOnly: request.runOnly, configuration: settings.launcher,
                save: { entry, arguments in
                    if let index = settings.launcher.entries.firstIndex(where: { $0.id == entry.id }) {
                        settings.editList(at: ["launcher", "entries", String(index), "arguments"], keeping: arguments) {
                            settings.launcher.entries[index] = entry
                        }
                    } else {
                        settings.launcher.entries.append(entry)
                    }
                }, run: run
            )
        }
    }
}

extension LauncherSettingsPage {
    @ViewBuilder
    private var savedEntriesSection: some View {
        Section("Saved Entries") {
            ForEach(settings.launcher.entries) { entry in
                let actionID = ActionCatalog.shortcutActionID(for: entry, in: settings.hotkeyBindings)
                HStack {
                    Label(entry.name, systemImage: entry.symbol)
                    Spacer()
                    Text(entry.kind.title).foregroundStyle(.secondary)
                    if let shortcut = assignedShortcutLabel(for: actionID) {
                        Text(shortcut)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button("Run") { run(entry) }
                    Button("Configure Shortcut…") {
                        configureShortcut(for: entry)
                    }
                    Button("Edit") { navigation.launcherEditorRequest = .init(entry: entry) }
                    Button("Remove", role: .destructive) {
                        controller.commandPaletteController.removeLauncherEntry(entry.id, settings: settings)
                    }
                }
                .settingsField(.launcherEntries, row: entry.id.uuidString)
            }
            Menu("Add Entry…") {
                ForEach([LauncherEntry.Kind.application, .command, .script], id: \.self) { kind in
                    Button(kind.title) { add(kind) }
                }
            }
            .settingsField(.launcherEntries, row: nil)
            SettingsCaption("Saved apps, commands, and scripts appear together in the Launcher.")
        }
    }

    @ViewBuilder
    private var scriptsSection: some View {
        let scriptCatalog = controller.omniScriptCatalog
        Section("Scripts") {
            LabeledContent("Default Folder") {
                HStack(spacing: 8) {
                    Text(scriptCatalog.defaultDirectoryURL.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Button("Open Folder") {
                        openDefaultScriptsFolder(scriptCatalog.defaultDirectoryURL)
                    }
                    Button("Reload Scripts") {
                        scriptCatalog.refresh(extraFolders: settings.launcher.scriptFolders)
                    }
                }
            }
            if let error = scriptCatalog.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if scriptCatalog.scripts.isEmpty {
                SettingsCaption(
                    "Drop .luau or executable scripts into \(scriptCatalog.defaultDirectoryURL.path) or add folders under Discovery to run them from Scripts mode."
                )
            } else {
                ForEach(scriptCatalog.scripts) { script in
                    HStack {
                        Label(script.title, systemImage: script.symbol)
                        Spacer()
                        Text(script.kindLabel).foregroundStyle(.secondary)
                        if let shortcut = assignedShortcutLabel(for: script.actionID) {
                            Text(shortcut)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button("Run") {
                            _ = OmniScriptRunner.run(script, controller: controller)
                        }
                        Button("Configure Shortcut…") {
                            configureShortcut(for: script)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var executionDefaultsSection: some View {
        Section("Execution Defaults") {
            Picker("Shell", selection: $settings.launcher.shell) {
                ForEach(LauncherShell.allCases.filter { $0 != .defaultShell }, id: \.self) { shell in
                    Text(shell.title).tag(shell)
                }
            }
            .onChange(of: settings.launcher.shell) { _, _ in settings.launcher.shellExecutable = "" }
            .settingsField(.launcherShell, .launcherShellExecutable)
            Picker("Terminal", selection: $settings.launcher.terminal) {
                ForEach(
                    LauncherTerminal.allCases.filter { $0 != .defaultTerminal && $0 != .background },
                    id: \.self
                ) { Text($0.title).tag($0) }
            }
            .settingsField(.launcherTerminal)
            SettingsCaption("Used by saved entries and CLI tools unless an entry overrides them.")
            SettingsCaption(
                "Commands open in a fresh session and keep their output visible. The built-in option requires the Ghostty Quake Terminal. Background execution is available per entry."
            )
        }
        .id("launcher-execution")
    }

    @ViewBuilder
    private var discoverySection: some View {
        Section {
            DisclosureGroup("Discovery and Advanced Options", isExpanded: $showsDiscovery) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("App Folders").font(.headline)
                    folderList($settings.launcher.appFolders, field: .launcherAppFolders)
                    SettingsCaption(
                        "Standard app folders and active Nix profiles are included. Add custom folders for other apps, including Homebrew formula apps kept inside a keg."
                    )
                    Divider()
                    Text("Extra CLI Folders").font(.headline)
                    folderList($settings.launcher.cliFolders, field: .launcherCliFolders)
                    SettingsCaption(
                        "CLI search uses the selected shell’s PATH, Homebrew, and active Nix profiles. Extra folders are searched after PATH."
                    )
                    Divider()
                    Text("Script Folders").font(.headline)
                    folderList($settings.launcher.scriptFolders, field: .launcherScriptFolders)
                    SettingsCaption(
                        "Scripts in ~/.config/omniwm/scripts are always included. Add extra folders for Luau and executable quick-launcher scripts."
                    )
                    Divider()
                    fileField("Custom Shell Executable", path: $settings.launcher.shellExecutable)
                        .settingsField(.launcherShellExecutable)
                }
                .padding(.vertical, 8)
            }
        }
        .id("launcher-discovery")
    }

    @ViewBuilder
    private var refreshSection: some View {
        Section {
            HStack {
                Button("Refresh Launcher") {
                    ApplicationCatalogService.shared.refreshIfNeeded(
                        refreshMetadata: true, extraFolders: settings.launcher.appFolders
                    )
                    catalog.refresh(configuration: settings.launcher, force: true)
                    controller.omniScriptCatalog.refresh(extraFolders: settings.launcher.scriptFolders)
                }
                if catalog.isLoading { ProgressView().controlSize(.small) }
            }
            if let failure = catalog.failure { Text(failure).foregroundStyle(.red) }
        }
    }

    @ViewBuilder
    private var runningAndOutcomeSections: some View {
        if !execution.running.isEmpty {
            Section("Running") {
                ForEach(execution.running.keys.sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
                    HStack { ProgressView().controlSize(.small)
                        Text(execution.running[id] ?? "")
                    }
                }
            }
        }
        if let outcome = execution.outcome {
            Section(outcome.name) {
                Text(outcome.message).foregroundStyle(outcome.failed ? .red : .secondary)
                if !outcome.output.isEmpty {
                    ScrollView {
                        Text(outcome.output).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 220)
                }
                Button("Dismiss") { execution.outcome = nil }
            }
        }
    }

    func configureShortcut(for script: OmniScriptDefinition) {
        settings.reconcileDynamicHotkeys()
        navigation.request(SettingsRoute(section: .hotkeys, itemID: script.actionID))
    }

    private func openDefaultScriptsFolder(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        controller.omniScriptCatalog.refresh(extraFolders: settings.launcher.scriptFolders)
        NSWorkspace.shared.open(url)
    }

    func configureShortcut(for entry: LauncherEntry) {
        settings.reconcileDynamicHotkeys()
        let actionID = ActionCatalog.shortcutActionID(for: entry, in: settings.hotkeyBindings)
        navigation.request(SettingsRoute(section: .hotkeys, itemID: actionID))
    }

    func configureShortcut(bundleID: String) {
        settings.reconcileDynamicHotkeys()
        navigation.request(SettingsRoute(section: .hotkeys, itemID: ActionCatalog.openAppPrefix + bundleID))
    }

    private func assignedShortcutLabel(for actionID: String) -> String? {
        guard let binding = settings.hotkeyBindings.first(where: { $0.id == actionID }),
              !binding.binding.isUnassigned
        else { return nil }
        return HotkeySettingsDisplayModel.displayString(for: binding.binding)
    }

    private func run(_ entry: LauncherEntry) {
        controller.commandPaletteController.actionExecutor.perform(.launchEntry(controller, entry, ""))
    }

    private func add(_ kind: LauncherEntry.Kind) {
        var entry = LauncherEntry()
        entry.kind = kind
        navigation.launcherEditorRequest = .init(entry: entry)
    }

    private func folderList(_ folders: Binding<[String]>, field: SettingsFieldID) -> some View {
        VStack(alignment: .leading) {
            ForEach(folders.wrappedValue.indices, id: \.self) { index in
                HStack {
                    Text(folders.wrappedValue[index]).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Remove") {
                        let kept = folders.wrappedValue.indices.filter { $0 != index }.map(Optional.some)
                        settings.editList(at: field.rawValue.split(separator: ".").map(String.init), keeping: kept) {
                            folders.wrappedValue.remove(at: index)
                        }
                    }
                }
                .settingsField(field, index: index)
            }
            Button("Add Folder…") {
                if let path = LauncherEntryEditor.choosePath(directory: true), !folders.wrappedValue.contains(path) {
                    folders.wrappedValue.append(path)
                }
            }
            .settingsField(field, index: nil)
        }
    }

    private func fileField(_ title: String, path: Binding<String>) -> some View {
        HStack {
            TextField(title, text: path, prompt: Text("Use the selected shell"))
            Button("Choose…") { if let value = LauncherEntryEditor.choosePath() { path.wrappedValue = value } }
        }
    }
}
