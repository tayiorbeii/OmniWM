// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

struct NiriAccordionSettingsControls: View {
    @Bindable var settings: SettingsStore
    @Bindable var controller: WMController

    var body: some View {
        Picker("Accordion Axis", selection: Bindable(settings.niri).accordionAxis) {
            ForEach(AccordionAxis.allCases, id: \.self) { axis in
                Text(axis.localizedDisplayName).tag(axis)
            }
        }
        .id("Accordion Axis")
        .settingsField(.niriAccordionAxis)
        .onChange(of: settings.niri.accordionAxis) { _, newValue in
            controller.updateNiriConfig(accordionAxis: newValue)
        }

        SettingsSliderRow(
            field: .init(.niriAccordionPadding),
            label: "Accordion Padding",
            value: Bindable(settings.niri).accordionPadding,
            range: 0 ... 200,
            step: 5,
            valueText: "\(Int(settings.niri.accordionPadding)) pt",
            valueWidth: 56
        )
        .id("Accordion Padding")
        .onChange(of: settings.niri.accordionPadding) { _, newValue in
            controller.updateNiriConfig(accordionPadding: newValue)
        }
    }
}
