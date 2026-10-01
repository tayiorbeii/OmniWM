// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 BarutSRB — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

final class WorkspaceAccordionConfigurationTests: XCTestCase {
    func testAccordionDefaultsToFalse() {
        XCTAssertFalse(WorkspaceConfiguration(name: "1").accordion)
    }

    func testWithAccordionKeepsOtherFields() {
        let config = WorkspaceConfiguration(name: "1", layoutType: .niri)
        let copy = config.with(accordion: true)

        XCTAssertTrue(copy.accordion)
        XCTAssertEqual(copy.id, config.id)
        XCTAssertEqual(copy.name, "1")
        XCTAssertEqual(copy.layoutType, .niri)
    }

    func testAccordionRoundTripsThroughLuau() throws {
        var export = SettingsExport.defaults()
        export.workspaceConfigurations[0] = export.workspaceConfigurations[0].with(accordion: true)

        let data = try SettingsLuauDocument.initialSource(export)
        let decoded = try SettingsLuauFixture.decode(data)

        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("accordion = true"))
        XCTAssertTrue(decoded.workspaceConfigurations[0].accordion)
        XCTAssertFalse(decoded.workspaceConfigurations[1].accordion)
    }

    func testWorkspaceWithoutAccordionKeyDecodesAsFalse() throws {
        var export = SettingsExport.defaults()
        export.workspaceConfigurations[0] = export.workspaceConfigurations[0].with(accordion: true)
        var fields = try SettingsLuauFixture.fields(export)
        guard case let .list(workspaces) = fields["workspaces"] else { return XCTFail("Expected a workspace list") }
        fields["workspaces"] = .list(workspaces.map { workspace in
            guard case var .record(entry) = workspace else { return workspace }
            entry["accordion"] = nil
            return .record(entry)
        })

        let decoded = try SettingsLuauFixture.decode(SettingsLuauFixture.source(fields))

        XCTAssertFalse(decoded.workspaceConfigurations.isEmpty)
        XCTAssertTrue(decoded.workspaceConfigurations.allSatisfy { !$0.accordion })
    }
}
