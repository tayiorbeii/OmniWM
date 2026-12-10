// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
@testable import OmniWM
import OmniWMIPC
import XCTest

@MainActor
final class SavedWindowGroupProfileTests: XCTestCase {
    private let chrome = "com.google.Chrome"
    private let workspace = UUID(uuidString: "C0000000-0000-0000-0000-000000000003")!
    private let work = ApplicationProfile(id: "Profile 1", name: "Work")
    private let home = ApplicationProfile(id: "Profile 2", name: "Home")
    private let otherHome = ApplicationProfile(id: "Profile 3", name: "Home")
    private let sessionToken = "profile-session"
    func testProfileRequiresABundleIdWithARegisteredProvider() {
        let catalog = SavedWindowGroupCatalog(groups: [
            group("Chrome", include: [.init(bundleId: chrome, profile: "Work")]),
            group("Other", include: [.init(bundleId: "com.example.browser", profile: "Work")]),
            group(
                "Excluded",
                include: [.init(bundleId: chrome)],
                exclude: [.init(bundleId: "org.example", profile: "A")]
            ),
            group("Blank", include: [.init(bundleId: chrome, profile: " ")]),
            group("NoBundle", include: [.init(bundleId: "", profile: "Work")])
        ])

        XCTAssertEqual(catalog.entries.map(\.issues), [
            [],
            [.unsupportedProfileProvider(.init(kind: .include, index: 0), bundleId: "com.example.browser")],
            [.unsupportedProfileProvider(.init(kind: .exclude, index: 0), bundleId: "org.example")],
            [.emptyProfile(.init(kind: .include, index: 0))],
            [.missingBundleId(.init(kind: .include, index: 0))]
        ])
        let custom = SavedWindowGroupCatalog(
            groups: [group("Other", include: [.init(bundleId: "com.example.browser", profile: "Work")])],
            profileBundleIds: ["com.example.browser"]
        )
        XCTAssertEqual(custom.entries.map(\.issues), [[]])
    }

    func testProfileCriterionRoundTripsThroughSettingsJSON() throws {
        let original = group("Work", include: [.init(bundleId: chrome, profile: "Work")])
        let decoded = try JSONDecoder().decode(SavedWindowGroup.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.include.first?.profile, "Work")

        let withoutProfile = try JSONDecoder().decode(
            SavedWindowGroup.self,
            from: Data(#"{"id":"\#(UUID())","name":"A","scope":"allWorkspaces","include":[{"bundleId":"b"}]}"#.utf8)
        )
        XCTAssertNil(withoutProfile.include.first?.profile)
    }

    func testProfileClausesRequireTheWindowTitleOnlyForMatchingApps() throws {
        let compiled = try compiled(include: [.init(bundleId: chrome, profile: "Work")])

        let chromeNeeds = compiled.windowFactRequirements(for: .known(bundleId: chrome, name: "Chrome"))
        XCTAssertTrue(chromeNeeds.needsWindowFacts)
        XCTAssertTrue(chromeNeeds.needsTitle)
        XCTAssertTrue(chromeNeeds.needsProfile)
        let otherNeeds = compiled.windowFactRequirements(for: .known(bundleId: "com.example", name: "Other"))
        XCTAssertFalse(otherNeeds.needsWindowFacts || otherNeeds.needsTitle || otherNeeds.needsProfile)
    }

    func testMatchedMismatchedAndUnknownProfiles() throws {
        let compiled = try compiled(include: [.init(bundleId: chrome, profile: "Work")])
        let resolution = SavedWindowGroupResolver.resolve(compiled, in: snapshot([
            candidate(1, .known([work])),
            candidate(2, .known([home])),
            candidate(3, .unavailable(.unrecognizedWindowTitle)),
            candidate(4, .unavailable(.profileDataUnavailable)),
            candidate(5, nil)
        ]))

        XCTAssertEqual(resolution.status, .incomplete)
        XCTAssertEqual(resolution.members.map(\.token.windowId), [1])
        XCTAssertEqual(resolution.members.first?.profile, .known([work]))
        XCTAssertEqual(resolution.unresolved.map(\.token.windowId), [3, 4, 5])
        XCTAssertEqual(
            resolution.unresolved.map(\.clauses),
            Array(repeating: [.init(clause: .init(kind: .include, index: 0), facts: [.profile])], count: 3)
        )
        XCTAssertEqual(resolution.unresolved.map(\.profile), [
            .unavailable(.unrecognizedWindowTitle),
            .unavailable(.profileDataUnavailable),
            nil
        ])
    }

    func testProfileMatchesByDirectoryOrName() throws {
        for criterion in ["Work", "Profile 1"] {
            let compiled = try compiled(include: [.init(bundleId: chrome, profile: criterion)])
            let resolution = SavedWindowGroupResolver.resolve(compiled, in: snapshot([
                candidate(1, .known([work])),
                candidate(2, .known([home]))
            ]))
            XCTAssertEqual(resolution.status, .resolved, criterion)
            XCTAssertEqual(resolution.members.map(\.token.windowId), [1], criterion)
        }
        let caseSensitive = try compiled(include: [.init(bundleId: chrome, profile: "work")])
        XCTAssertEqual(
            SavedWindowGroupResolver.resolve(caseSensitive, in: snapshot([candidate(1, .known([work]))])).status,
            .noMatch
        )
    }

    func testAmbiguousProfilesResolveOnlyWhenEveryCandidateAgrees() throws {
        let byName = try compiled(include: [.init(bundleId: chrome, profile: "Home")])
        let agreed = SavedWindowGroupResolver.resolve(byName, in: snapshot([candidate(1, .known([home, otherHome]))]))
        XCTAssertEqual(agreed.status, .resolved)
        XCTAssertEqual(agreed.members.map(\.token.windowId), [1])

        let byDirectory = try compiled(include: [.init(bundleId: chrome, profile: "Profile 2")])
        let straddled = SavedWindowGroupResolver.resolve(
            byDirectory,
            in: snapshot([candidate(1, .known([home, otherHome]))])
        )
        XCTAssertEqual(straddled.status, .incomplete)
        XCTAssertTrue(straddled.members.isEmpty)
        XCTAssertEqual(straddled.unresolved.first?.profile, .known([home, otherHome]))

        let elsewhere = try compiled(include: [.init(bundleId: chrome, profile: "Work")])
        XCTAssertEqual(
            SavedWindowGroupResolver.resolve(elsewhere, in: snapshot([candidate(1, .known([home, otherHome]))]))
                .status,
            .noMatch
        )
    }

    func testUnknownProfileOnAnExclusionLeavesTheWindowUnresolved() throws {
        let compiled = try compiled(
            include: [.init(bundleId: chrome)],
            exclude: [.init(bundleId: chrome, profile: "Home")]
        )
        let resolution = SavedWindowGroupResolver.resolve(compiled, in: snapshot([
            candidate(1, .known([work])),
            candidate(2, .known([home])),
            candidate(3, .unavailable(.windowTitleUnavailable))
        ]))

        XCTAssertEqual(resolution.members.map(\.token.windowId), [1])
        XCTAssertEqual(resolution.unresolved.map(\.token.windowId), [3])
        XCTAssertEqual(
            resolution.unresolved.first?.clauses,
            [.init(clause: .init(kind: .exclude, index: 0), facts: [.profile])]
        )
    }

    func testDefiniteExclusionRemovesAWindowWhoseProfileIsUnknown() throws {
        let compiled = try compiled(
            include: [.init(bundleId: chrome, profile: "Work")],
            exclude: [.init(bundleId: chrome, titleSubstring: "DevTools")]
        )
        let resolution = SavedWindowGroupResolver.resolve(compiled, in: snapshot([
            candidate(1, .known([work])),
            candidate(2, .unavailable(.unrecognizedWindowTitle), title: "DevTools - example.com/")
        ]))

        XCTAssertEqual(resolution.status, .resolved)
        XCTAssertEqual(resolution.members.map(\.token.windowId), [1])
        XCTAssertTrue(resolution.unresolved.isEmpty)
    }

    func testProfilelessClauseStillMatchesWhenAnotherClauseNeedsAProfile() throws {
        let compiled = try compiled(include: [
            .init(bundleId: chrome, profile: "Work"),
            .init(bundleId: chrome, titleSubstring: "Inbox")
        ])
        let resolution = SavedWindowGroupResolver.resolve(compiled, in: snapshot([
            candidate(1, .unavailable(.unrecognizedWindowTitle), title: "Inbox")
        ]))

        XCTAssertEqual(resolution.members.map(\.clauseIndex), [1])
        XCTAssertEqual(
            resolution.members.first?.unresolvedClauses,
            [.init(clause: .init(kind: .include, index: 0), facts: [.profile])]
        )
        XCTAssertEqual(resolution.status, .incomplete)
    }

    func testUnreadableSubroleAndUnknownProfileAreReportedTogether() throws {
        let compiled = try compiled(include: [.init(bundleId: chrome, axSubrole: "AXStandardWindow", profile: "Work")])
        var unreadableSubrole = Self.facts(title: "Title")
        unreadableSubrole.subroleReadFailed = true
        let resolution = SavedWindowGroupResolver.resolve(compiled, in: snapshot([
            candidate(1, .known([work]), title: "Inbox"),
            candidate(2, .unavailable(.unrecognizedWindowTitle), window: unreadableSubrole),
            candidate(3, .known([home]), window: unreadableSubrole)
        ]))

        XCTAssertEqual(resolution.members.map(\.token.windowId), [1])
        XCTAssertEqual(resolution.members.first?.title, "Inbox")
        XCTAssertEqual(resolution.members.first?.application, .known(bundleId: chrome, name: "Google Chrome"))
        XCTAssertEqual(resolution.members.first?.profile, .known([work]))
        XCTAssertEqual(resolution.unresolved.map(\.token.windowId), [2])
        XCTAssertEqual(
            resolution.unresolved.first?.clauses,
            [.init(clause: .init(kind: .include, index: 0), facts: [.accessibilityRole, .profile])]
        )
        XCTAssertEqual(resolution.unresolved.first?.title, "Title")
        XCTAssertEqual(resolution.unresolved.first?.profile, .unavailable(.unrecognizedWindowTitle))
    }

    func testControllerSnapshotAsksTheRegisteredProviderWithTheWindowTitle() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "OmniWMSavedWindowGroupProfile")
        let workspaceId = try XCTUnwrap(
            WindowAdmissionTestSupport.workspace(named: "95", layoutType: .niri, controller: controller)
        )
        let tokens = [
            WindowToken(pid: 95_001, windowId: 95_101),
            WindowToken(pid: 95_001, windowId: 95_102),
            WindowToken(pid: 95_001, windowId: 95_103),
            WindowToken(pid: 95_002, windowId: 95_104)
        ]
        for token in tokens {
            _ = WindowAdmissionTestSupport.track(token, in: workspaceId, controller: controller)
        }
        let titles = [
            95_101: "Inbox - Google Chrome - Alex (Work)",
            95_102: "Inbox - Google Chrome - Alex",
            95_103: "DevTools - example.com/",
            95_104: "Notes"
        ]
        var titleRequests: [Int: Bool] = [:]
        let reader = try SavedWindowGroupSnapshotReader(
            applicationInfo: { pid in
                let bundleId = pid == 95_001 ? self.chrome : "com.example.editor"
                return AppInfoCache.AppInfo(name: bundleId, bundleId: bundleId, icon: nil, activationPolicy: .regular)
            },
            windowFacts: { entry, includeTitle in
                titleRequests[entry.token.windowId] = includeTitle
                return Self.facts(title: includeTitle ? titles[entry.token.windowId] : nil)
            },
            profileProviders: fixtureRegistry()
        )
        controller.settings.savedWindowGroups = [
            group("Work", include: [.init(bundleId: chrome, profile: "Work"), .init(bundleId: "com.example.editor")])
        ]

        let resolution = try controller.resolveSavedWindowGroup(named: "Work", reader: reader).get()

        XCTAssertEqual(resolution.members.map(\.token), [tokens[0], tokens[3]])
        XCTAssertEqual(resolution.members.map(\.profile), [.known([work]), nil])
        XCTAssertEqual(resolution.unresolved.map(\.token), [tokens[2]])
        XCTAssertEqual(resolution.unresolved.first?.profile, .unavailable(.unrecognizedWindowTitle))
        XCTAssertEqual(titleRequests[95_101], true)
        XCTAssertNil(titleRequests[95_104])

        let executor = IPCWindowGroupRequestExecutor(controller: controller, sessionToken: sessionToken, reader: reader)
        guard case let .windowGroupResolution(payload)? = executor.response(for: .resolve(name: "Work"), id: "r")
            .result?.payload
        else {
            return XCTFail("expected resolution")
        }
        XCTAssertEqual(payload.status, .incomplete)
        XCTAssertEqual(payload.members.first?.title, titles[95_101])
        XCTAssertEqual(payload.members.first?.app, IPCAppRef(name: chrome, bundleId: chrome))
        XCTAssertEqual(payload.unresolved.first?.title, titles[95_103])
        XCTAssertEqual(payload.members.map(\.profile), [
            IPCWindowGroupProfileFact(status: .resolved, profiles: [.init(id: "Profile 1", name: "Work")]),
            nil
        ])
        XCTAssertEqual(
            payload.unresolved.first?.profile,
            IPCWindowGroupProfileFact(status: .unavailable, reason: .unrecognizedWindowTitle)
        )
        XCTAssertEqual(payload.unresolved.first?.unresolvedClauses.first?.facts, [.profile])

        guard case let .windowGroup(definition)? = executor.response(for: .inspect(name: "Work"), id: "i")
            .result?.payload
        else {
            return XCTFail("expected definition")
        }
        XCTAssertEqual(definition.include.first, IPCWindowGroupMatcher(bundleId: chrome, profile: "Work"))
    }

    func testInvalidProfileDefinitionsAreTypedOverIPC() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "OmniWMSavedWindowGroupProfileIssues")
        controller.settings.savedWindowGroups = [
            group("Other", include: [.init(bundleId: "com.example.browser", profile: "Work")]),
            group("Blank", include: [.init(bundleId: chrome, profile: "")])
        ]
        let executor = IPCWindowGroupRequestExecutor(controller: controller, sessionToken: sessionToken)

        let other = executor.response(for: .resolve(name: "Other"), id: "1")
        XCTAssertEqual(other.code, .invalidGroup)
        guard case let .windowGroup(definition)? = other.result?.payload else { return XCTFail("expected definition") }
        XCTAssertEqual(definition.issues, [IPCWindowGroupIssue(
            code: .unsupportedProfileProvider,
            clause: .init(kind: .include, index: 0),
            message: "no profile provider for com.example.browser"
        )])

        guard case let .windowGroup(blank)? = executor.response(for: .inspect(name: "Blank"), id: "2").result?.payload
        else {
            return XCTFail("expected definition")
        }
        XCTAssertEqual(blank.issues.map(\.code), [.emptyProfile])
    }

    func testProfileWireShapes() throws {
        let fact = IPCWindowGroupProfileFact(status: .ambiguous, profiles: [.init(id: "Profile 2", name: "Home")])
        let encoded = try String(decoding: JSONEncoder().encode(fact), as: UTF8.self)
        XCTAssertTrue(encoded.contains(#""status":"ambiguous""#), encoded)
        XCTAssertEqual(try JSONDecoder().decode(IPCWindowGroupProfileFact.self, from: Data(encoded.utf8)), fact)
        XCTAssertEqual(IPCWindowGroupFact.profile.rawValue, "profile")
        XCTAssertEqual(IPCWindowGroupIssueCode.unsupportedProfileProvider.rawValue, "unsupported-profile-provider")
        XCTAssertEqual(
            IPCWindowGroupProfileUnavailableReason.unrecognizedWindowTitle.rawValue,
            "unrecognized-window-title"
        )
        XCTAssertEqual(
            IPCWindowGroupProfileFact(SavedWindowGroupProfileFact.known([work, home])).status,
            .ambiguous
        )
        XCTAssertEqual(
            IPCWindowGroupProfileFact(SavedWindowGroupProfileFact.unavailable(.windowTitleUnavailable)),
            IPCWindowGroupProfileFact(status: .unavailable, reason: .windowTitleUnavailable)
        )
    }

    func testPaletteDescribesProfileCriteriaAndDiagnostics() {
        XCTAssertEqual(
            CommandPalettePresentation.groupMatcherDescription(.init(bundleId: chrome, profile: "Work")),
            "com.google.Chrome · profile \"Work\""
        )
        XCTAssertEqual(CommandPalettePresentation.groupProfileDescription(.known([work])), "Profile Work")
        XCTAssertEqual(
            CommandPalettePresentation.groupProfileDescription(.known([home, otherHome])),
            "Ambiguous profile: Home or Home"
        )
        XCTAssertEqual(
            CommandPalettePresentation.groupProfileDescription(.unavailable(.unrecognizedWindowTitle)),
            "Profile unknown: window title not recognized"
        )
        XCTAssertNil(CommandPalettePresentation.groupProfileDescription(nil))
        XCTAssertEqual(
            CommandPalettePresentation.groupMissingFactsDescription([
                .init(clause: .init(kind: .include, index: 0), facts: [.profile])
            ]),
            "include[0] needs profile"
        )
        XCTAssertEqual(
            CommandPalettePresentation.groupIssueDescription(
                .unsupportedProfileProvider(.init(kind: .include, index: 1), bundleId: "org.example")
            ),
            "include[1] selects a profile, but org.example has no profile provider."
        )
    }

    private func group(
        _ name: String,
        include: [SavedWindowGroupMatcher],
        exclude: [SavedWindowGroupMatcher] = []
    ) -> SavedWindowGroup {
        SavedWindowGroup(name: name, scope: .allWorkspaces, include: include, exclude: exclude)
    }

    private func compiled(
        include: [SavedWindowGroupMatcher],
        exclude: [SavedWindowGroupMatcher] = []
    ) throws -> CompiledSavedWindowGroup {
        guard case let .valid(compiled) = SavedWindowGroupCatalog(groups: [
            group("Group", include: include, exclude: exclude)
        ]).lookup("Group") else {
            throw CocoaError(.validationMultipleErrors)
        }
        return compiled
    }

    private func snapshot(_ candidates: [SavedWindowGroupCandidate]) -> SavedWindowGroupSnapshot {
        SavedWindowGroupSnapshot(scope: .allWorkspaces, candidates: candidates, staleTokens: [])
    }

    private func candidate(
        _ windowId: Int,
        _ profile: SavedWindowGroupProfileFact?,
        title: String = "Title",
        window: AXWindowFacts? = nil
    ) -> SavedWindowGroupCandidate {
        SavedWindowGroupCandidate(
            token: WindowToken(pid: 7, windowId: windowId),
            workspaceId: workspace,
            isAppHidden: false,
            application: .known(bundleId: chrome, name: "Google Chrome"),
            window: window ?? Self.facts(title: title),
            profile: profile
        )
    }

    private func fixtureRegistry() throws -> ApplicationProfileProviderRegistry {
        let resources = try XCTUnwrap(Bundle.module.resourceURL)
        let source = resources.appendingPathComponent("Fixtures/ChromiumLocalState/multiple-profiles.json")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMSavedGroupProfile-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let localState = directory.appendingPathComponent("Local State")
        try FileManager.default.copyItem(at: source, to: localState)
        return ApplicationProfileProviderRegistry(providers: [
            ChromiumProfileProvider(bundleId: chrome, productName: "Google Chrome", localStateURL: localState)
        ])
    }

    private static func facts(title: String?) -> AXWindowFacts {
        AXWindowFacts(
            role: "AXWindow",
            subrole: "AXStandardWindow",
            title: title,
            hasCloseButton: true,
            hasFullscreenButton: true,
            fullscreenButtonEnabled: true,
            hasZoomButton: true,
            hasMinimizeButton: true,
            appPolicy: .regular,
            bundleId: nil,
            attributeFetchSucceeded: true
        )
    }
}
