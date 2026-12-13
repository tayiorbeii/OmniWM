// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

struct ScriptShortcutSection: View {
    let bindings: [ConfigScriptBinding]
    let masked: Set<KeyBinding>
    var omniScripts: [OmniScriptDefinition] = []
    var onConfigureScriptShortcut: ((String) -> Void)?

    var body: some View {
        if !bindings.isEmpty {
            Section("Script Shortcuts") {
                ForEach(bindings.indices, id: \.self) { index in
                    let binding = bindings[index]
                    LabeledContent {
                        VStack(alignment: .trailing) {
                            Text(verbatim: binding.rawChord)
                            if let modeName = binding.modeName {
                                Text("In the \(modeName) key mode").font(.caption)
                            }
                            if let modeKey = binding.modeKey {
                                HStack {
                                    Text("Mode Key")
                                    Text(verbatim: modeKey.displayString)
                                }
                                .font(.caption)
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: binding.commandText)
                            Text(verbatim: binding.sourceLocation)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if binding.mode == nil, masked.contains(binding.chord) {
                                Text("Not registered")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                    .textSelection(.enabled)
                }
            }
        }
        if !omniScripts.isEmpty {
            Section("Quick Launcher Scripts") {
                ForEach(omniScripts) { script in
                    LabeledContent {
                        HStack(spacing: 8) {
                            Text(script.kindLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let onConfigureScriptShortcut {
                                Button("Configure Shortcut…") {
                                    onConfigureScriptShortcut(script.actionID)
                                }
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(script.title, systemImage: script.symbol)
                            Text(verbatim: script.relativePath)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}
