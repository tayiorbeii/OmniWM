// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class ChromiumProfileProviderTests: XCTestCase {
    func testLocalStateParsesEveryProfileFromTheInfoCache() throws {
        let catalog = try catalog(named: "multiple-profiles")

        XCTAssertEqual(catalog.entries.map(\.id), ["Default", "Profile 1", "Profile 2", "Profile 3", "Profile 4"])
        XCTAssertEqual(catalog.entries.map(\.localName), ["Person 1", "Work", "Home", "Home", "Sam"])
        XCTAssertEqual(catalog.entries.map(\.isUsingDefaultName), [true, false, false, false, false])
        XCTAssertEqual(catalog.entries.map(\.gaiaNameToDisplay), ["Alex", "Alex", "", "", "Sam"])
    }

    func testWindowTitleLabelsFollowChromeProfileNameDisplay() throws {
        let catalog = try catalog(named: "multiple-profiles")

        XCTAssertEqual(
            catalog.entries.map(catalog.windowTitleLabel(for:)),
            ["Alex", "Alex (Work)", "Home", "Home", "Sam"]
        )
    }

    func testDefaultNamedProfileShowsItsLocalNameBesideAnotherDefaultNamedProfileWithTheSameAccount() {
        let catalog = ChromiumProfileCatalog(entries: [
            entry("Default", localName: "Person 1", gaiaGivenName: "Alex", isUsingDefaultName: true),
            entry("Profile 1", localName: "Person 2", gaiaGivenName: "Alex", isUsingDefaultName: true)
        ])

        XCTAssertEqual(catalog.entries.map(catalog.windowTitleLabel(for:)), ["Alex (Person 1)", "Alex (Person 2)"])
    }

    func testLocalNameMatchingTheAccountNameIgnoresOnlyASCIICase() {
        let catalog = ChromiumProfileCatalog(entries: [
            entry("Default", localName: "\u{E9}lodie", gaiaGivenName: "\u{C9}lodie"),
            entry("Profile 1", localName: "\u{C9}lodie (\u{E9}lodie)"),
            entry("Profile 2", localName: "alex", gaiaGivenName: "Alex")
        ])

        XCTAssertEqual(
            catalog.entries.map(catalog.windowTitleLabel(for:)),
            ["\u{C9}lodie (\u{E9}lodie)", "\u{C9}lodie (\u{E9}lodie)", "Alex"]
        )
        XCTAssertEqual(
            fact("Inbox - Google Chrome - \u{C9}lodie (\u{E9}lodie)", catalog),
            .known([profile("Default", "\u{E9}lodie"), profile("Profile 1", "\u{C9}lodie (\u{E9}lodie)")])
        )
        XCTAssertEqual(fact("Inbox - Google Chrome - \u{C9}lodie", catalog), .unavailable(.unrecognizedWindowTitle))
    }

    func testEmailAndEnterpriseLabelsKeepWindowsOffProfilesWithACollidingName() throws {
        let catalog = try ChromiumProfileCatalog(localStateData: Data("""
        {"profile": {"info_cache": {
            "Profile 1": {"name": "Person 2", "is_using_default_name": true, "user_name": "alex@example.com"},
            "Profile 2": {"name": "Person 2", "is_using_default_name": false},
            "Profile 3": {"name": "Person 3", "is_using_default_name": true, "gaia_given_name": "Sam",
                          "enterprise_label": "Acme"},
            "Profile 4": {"name": "Sam (Acme)", "is_using_default_name": false}
        }}}
        """.utf8))

        XCTAssertEqual(
            catalog.entries.map(catalog.windowTitleLabel(for:)),
            ["alex@example.com", "Person 2", "Sam (Acme)", "Sam (Acme)"]
        )
        XCTAssertEqual(fact("Inbox - Google Chrome - Person 2", catalog), .known([profile("Profile 2", "Person 2")]))
        XCTAssertEqual(
            fact("Inbox - Google Chrome - alex@example.com", catalog),
            .known([profile("Profile 1", "Person 2")])
        )
        XCTAssertEqual(
            fact("Inbox - Google Chrome - Sam (Acme)", catalog),
            .known([profile("Profile 3", "Person 3"), profile("Profile 4", "Sam (Acme)")])
        )
        XCTAssertEqual(fact("Inbox - Google Chrome - Sam", catalog), .unavailable(.unrecognizedWindowTitle))
    }

    func testMalformedOrIncompleteLocalStateIsRejected() throws {
        XCTAssertThrowsError(try ChromiumProfileCatalog(localStateData: Data("not json".utf8)))
        XCTAssertThrowsError(try ChromiumProfileCatalog(localStateData: Data("[]".utf8)))
        XCTAssertThrowsError(try ChromiumProfileCatalog(localStateData: fixtureData("missing-info-cache")))
    }

    func testBrowserAppendedSuffixIdentifiesTheProfile() throws {
        let catalog = try catalog(named: "multiple-profiles")

        XCTAssertEqual(fact("Inbox - Google Chrome - Alex (Work)", catalog), .known([profile("Profile 1", "Work")]))
        XCTAssertEqual(fact("Inbox - Google Chrome - Alex", catalog), .known([profile("Default", "Person 1")]))
        XCTAssertEqual(fact("Docs - Google Chrome - Sam", catalog), .known([profile("Profile 4", "Sam")]))
    }

    func testOnlyTheLastProductMarkerCounts() throws {
        let catalog = try catalog(named: "multiple-profiles")

        XCTAssertEqual(
            fact("Fake - Google Chrome - Alex (Work) - Google Chrome - Sam", catalog),
            .known([profile("Profile 4", "Sam")])
        )
        XCTAssertEqual(
            fact("Page - Google Chrome - Alex (Work) - Google Chrome", catalog),
            .unavailable(.unrecognizedWindowTitle)
        )
    }

    func testEnDashTitlesFromLocalizedChromeIdentifyTheProfile() throws {
        let catalog = try catalog(named: "multiple-profiles")

        XCTAssertEqual(
            fact("Inbox \u{2013} Google Chrome \u{2013} Alex (Work)", catalog),
            .known([profile("Profile 1", "Work")])
        )
        XCTAssertEqual(
            fact("Fake \u{2013} Google Chrome \u{2013} Alex (Work) - Google Chrome \u{2013} Sam", catalog),
            .known([profile("Profile 4", "Sam")])
        )
        XCTAssertEqual(
            fact("Fake - Google Chrome - Sam \u{2013} Google Chrome", catalog),
            .unavailable(.unrecognizedWindowTitle)
        )
    }

    func testSharedLabelsAreReportedAsEveryCandidateProfile() throws {
        let catalog = try catalog(named: "multiple-profiles")

        XCTAssertEqual(
            fact("Recipes - Google Chrome - Home", catalog),
            .known([profile("Profile 2", "Home"), profile("Profile 3", "Home")])
        )
    }

    func testTitlesWithoutAKnownSuffixAreUnrecognized() throws {
        let catalog = try catalog(named: "multiple-profiles")

        for title in [
            "DevTools - example.com/",
            "Inbox - Google Chrome",
            "Inbox - Google Chrome - Nobody",
            "Inbox - Google Chrome (Incognito)",
            "Inbox - Google Chrome - alex (work)"
        ] {
            XCTAssertEqual(fact(title, catalog), .unavailable(.unrecognizedWindowTitle), title)
        }
    }

    func testSingleProfileWindowsHaveNoSuffix() throws {
        let catalog = try catalog(named: "single-profile")

        XCTAssertEqual(fact("Inbox - Google Chrome", catalog), .known([profile("Default", "Person 1")]))
        XCTAssertEqual(fact("DevTools - example.com/", catalog), .unavailable(.unrecognizedWindowTitle))
    }

    func testProviderReportsUnavailableProfileDataAndTitle() throws {
        let directory = try makeTemporaryDirectory()
        let missing = provider(localState: directory.appendingPathComponent("Local State"))
        XCTAssertEqual(
            missing.profileFact(forWindowTitle: "Inbox - Google Chrome"),
            .unavailable(.profileDataUnavailable)
        )

        let malformedURL = directory.appendingPathComponent("Malformed")
        try Data("{".utf8).write(to: malformedURL)
        XCTAssertEqual(
            provider(localState: malformedURL).profileFact(forWindowTitle: "Inbox - Google Chrome"),
            .unavailable(.profileDataUnavailable)
        )

        let readable = try provider(copying: "multiple-profiles", into: directory)
        XCTAssertEqual(readable.profileFact(forWindowTitle: nil), .unavailable(.windowTitleUnavailable))
        XCTAssertEqual(readable.profileFact(forWindowTitle: ""), .unavailable(.windowTitleUnavailable))
        XCTAssertEqual(
            readable.profileFact(forWindowTitle: "Inbox - Google Chrome - Alex (Work)"),
            .known([profile("Profile 1", "Work")])
        )
    }

    func testProviderReloadsLocalStateOnlyWhenTheFileChanges() throws {
        let directory = try makeTemporaryDirectory()
        let provider = try provider(copying: "multiple-profiles", into: directory)
        let url = provider.localStateURL
        let first = try XCTUnwrap(provider.catalog)
        XCTAssertEqual(provider.catalog, first)

        try fixtureData("single-profile").write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: 60)],
            ofItemAtPath: url.path
        )
        XCTAssertEqual(provider.catalog?.entries.map(\.id), ["Default"])

        try FileManager.default.removeItem(at: url)
        XCTAssertNil(provider.catalog)
    }

    func testProviderRetriesAFailedReadEvenWhenTheFileIsUnchanged() throws {
        let directory = try makeTemporaryDirectory()
        let provider = try provider(copying: "multiple-profiles", into: directory)
        let path = provider.localStateURL.path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path) }
        XCTAssertNil(provider.catalog)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        XCTAssertEqual(provider.catalog?.entries.count, 5)
    }

    func testStandardRegistryServesOnlyGoogleChrome() {
        let registry = ApplicationProfileProviderRegistry.standard

        XCTAssertEqual(registry.supportedBundleIds, ["com.google.Chrome"])
        XCTAssertNotNil(registry.provider(forBundleId: "com.google.Chrome"))
        XCTAssertNil(registry.provider(forBundleId: "com.brave.Browser"))
        XCTAssertNil(registry.provider(forBundleId: nil))
        let chrome = ChromiumProfileProvider.googleChrome()
        XCTAssertTrue(chrome.localStateURL.path.hasSuffix("Library/Application Support/Google/Chrome/Local State"))
    }

    private func fact(_ title: String, _ catalog: ChromiumProfileCatalog) -> SavedWindowGroupProfileFact {
        ChromiumProfileProvider.profileFact(forWindowTitle: title, productName: "Google Chrome", catalog: catalog)
    }

    private func profile(_ id: String, _ name: String) -> ApplicationProfile {
        ApplicationProfile(id: id, name: name)
    }

    private func entry(
        _ id: String,
        localName: String,
        gaiaGivenName: String = "",
        isUsingDefaultName: Bool = false,
        userName: String = "",
        enterpriseLabel: String = ""
    ) -> ChromiumProfileCatalog.Entry {
        ChromiumProfileCatalog.Entry(
            id: id,
            localName: localName,
            gaiaGivenName: gaiaGivenName,
            gaiaName: "",
            isUsingDefaultName: isUsingDefaultName,
            userName: userName,
            enterpriseLabel: enterpriseLabel
        )
    }

    private func catalog(named name: String) throws -> ChromiumProfileCatalog {
        try ChromiumProfileCatalog(localStateData: fixtureData(name))
    }

    private func fixtureData(_ name: String) throws -> Data {
        let resources = try XCTUnwrap(Bundle.module.resourceURL)
        return try Data(contentsOf: resources.appendingPathComponent("Fixtures/ChromiumLocalState/\(name).json"))
    }

    private func provider(localState url: URL) -> ChromiumProfileProvider {
        ChromiumProfileProvider(bundleId: "com.google.Chrome", productName: "Google Chrome", localStateURL: url)
    }

    private func provider(copying fixture: String, into directory: URL) throws -> ChromiumProfileProvider {
        let url = directory.appendingPathComponent("Local State")
        try fixtureData(fixture).write(to: url)
        return provider(localState: url)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMChromiumProfile-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
