// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct ApplicationProfile: Hashable, Sendable {
    let id: String
    let name: String

    func isSelected(by criterion: String) -> Bool {
        id == criterion || name == criterion
    }
}

enum ApplicationProfileUnavailableReason: String, Equatable, Sendable {
    case profileDataUnavailable
    case windowTitleUnavailable
    case unrecognizedWindowTitle
}

enum SavedWindowGroupProfileFact: Equatable, Sendable {
    case known([ApplicationProfile])
    case unavailable(ApplicationProfileUnavailableReason)
}

@MainActor
protocol ApplicationProfileProvider: AnyObject {
    var bundleId: String { get }
    func profileFact(forWindowTitle title: String?) -> SavedWindowGroupProfileFact
}

@MainActor
final class ApplicationProfileProviderRegistry {
    static let standard = ApplicationProfileProviderRegistry(providers: [
        ChromiumProfileProvider.googleChrome()
    ])

    private let providersByBundleId: [String: any ApplicationProfileProvider]

    init(providers: [any ApplicationProfileProvider]) {
        var providersByBundleId: [String: any ApplicationProfileProvider] = [:]
        for provider in providers {
            providersByBundleId[provider.bundleId] = provider
        }
        self.providersByBundleId = providersByBundleId
    }

    var supportedBundleIds: Set<String> {
        Set(providersByBundleId.keys)
    }

    func provider(forBundleId bundleId: String?) -> (any ApplicationProfileProvider)? {
        bundleId.flatMap { providersByBundleId[$0] }
    }
}

struct ChromiumProfileCatalog: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let id: String
        let localName: String
        let gaiaGivenName: String
        let gaiaName: String
        let isUsingDefaultName: Bool
        var userName = ""
        var enterpriseLabel = ""

        var gaiaNameToDisplay: String {
            gaiaGivenName.isEmpty ? gaiaName : gaiaGivenName
        }

        var localNameToDisplay: String {
            enterpriseLabel.isEmpty ? localName : enterpriseLabel
        }
    }

    let entries: [Entry]

    init(entries: [Entry]) {
        self.entries = entries.sorted { $0.id < $1.id }
    }

    init(localStateData: Data) throws {
        guard let root = try JSONSerialization.jsonObject(with: localStateData) as? [String: Any],
              let profile = root["profile"] as? [String: Any],
              let infoCache = profile["info_cache"] as? [String: Any]
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let entries = infoCache.compactMap { id, value -> Entry? in
            guard let attributes = value as? [String: Any] else { return nil }
            return Entry(
                id: id,
                localName: attributes["name"] as? String ?? "",
                gaiaGivenName: attributes["gaia_given_name"] as? String ?? "",
                gaiaName: attributes["gaia_name"] as? String ?? "",
                isUsingDefaultName: attributes["is_using_default_name"] as? Bool ?? false,
                userName: attributes["user_name"] as? String ?? "",
                enterpriseLabel: attributes["enterprise_label"] as? String ?? ""
            )
        }
        self.init(entries: entries)
    }

    func windowTitleLabel(for entry: Entry) -> String {
        let name = displayName(for: entry)
        guard entry.isUsingDefaultName, entry.gaiaNameToDisplay.isEmpty, entries.count > 1 else { return name }
        return entry.userName.isEmpty ? name : entry.userName
    }

    private func displayName(for entry: Entry) -> String {
        let gaiaName = entry.gaiaNameToDisplay
        guard !gaiaName.isEmpty else { return entry.localNameToDisplay }
        guard shouldShowLocalName(of: entry, besideGaiaName: gaiaName) else { return gaiaName }
        return "\(gaiaName) (\(entry.localNameToDisplay))"
    }

    func profiles(withWindowTitleLabel label: String) -> [ApplicationProfile] {
        entries
            .filter { windowTitleLabel(for: $0) == label }
            .map { ApplicationProfile(id: $0.id, name: $0.localName) }
    }

    var profiles: [ApplicationProfile] {
        entries.map { ApplicationProfile(id: $0.id, name: $0.localName) }
    }

    private func shouldShowLocalName(of entry: Entry, besideGaiaName gaiaName: String) -> Bool {
        if Self.equalsIgnoringASCIICase(gaiaName, entry.localNameToDisplay) { return false }
        if !entry.isUsingDefaultName || !entry.enterpriseLabel.isEmpty { return true }
        return entries.contains { other in
            guard other.id != entry.id, other.gaiaNameToDisplay == gaiaName else { return false }
            return other.isUsingDefaultName
                || Self.equalsIgnoringASCIICase(other.gaiaNameToDisplay, other.localNameToDisplay)
        }
    }

    private static func equalsIgnoringASCIICase(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf16.count == rhs.utf16.count
            && zip(lhs.utf16, rhs.utf16).allSatisfy { asciiLowercased($0) == asciiLowercased($1) }
    }

    private static func asciiLowercased(_ unit: UTF16.CodeUnit) -> UTF16.CodeUnit {
        (0x41 ... 0x5A).contains(unit) ? unit + 0x20 : unit
    }
}

@MainActor
final class ChromiumProfileProvider: ApplicationProfileProvider {
    private struct FileStamp: Equatable {
        let modificationDate: Date?
        let size: Int?
    }

    let bundleId: String
    let productName: String
    let localStateURL: URL
    private let fileManager: FileManager
    private var cached: (stamp: FileStamp, catalog: ChromiumProfileCatalog)?

    init(bundleId: String, productName: String, localStateURL: URL, fileManager: FileManager = .default) {
        self.bundleId = bundleId
        self.productName = productName
        self.localStateURL = localStateURL
        self.fileManager = fileManager
    }

    static func googleChrome(fileManager: FileManager = .default) -> ChromiumProfileProvider {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return ChromiumProfileProvider(
            bundleId: "com.google.Chrome",
            productName: "Google Chrome",
            localStateURL: support.appendingPathComponent("Google/Chrome/Local State"),
            fileManager: fileManager
        )
    }

    var catalog: ChromiumProfileCatalog? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: localStateURL.path) else {
            cached = nil
            return nil
        }
        let stamp = FileStamp(
            modificationDate: attributes[.modificationDate] as? Date,
            size: (attributes[.size] as? NSNumber)?.intValue
        )
        if let cached, cached.stamp == stamp { return cached.catalog }
        let catalog = (try? Data(contentsOf: localStateURL)).flatMap { try? ChromiumProfileCatalog(localStateData: $0) }
        cached = catalog.map { (stamp, $0) }
        return catalog
    }

    func profileFact(forWindowTitle title: String?) -> SavedWindowGroupProfileFact {
        guard let catalog, !catalog.entries.isEmpty else { return .unavailable(.profileDataUnavailable) }
        guard let title, !title.isEmpty else { return .unavailable(.windowTitleUnavailable) }
        return Self.profileFact(forWindowTitle: title, productName: productName, catalog: catalog)
    }

    private static let titleSeparators = [" - ", " \u{2013} "]

    static func profileFact(
        forWindowTitle title: String,
        productName: String,
        catalog: ChromiumProfileCatalog
    ) -> SavedWindowGroupProfileFact {
        let markers = titleSeparators.compactMap { title.range(of: "\($0)\(productName)", options: .backwards) }
        guard let marker = markers.max(by: { $0.lowerBound < $1.lowerBound }) else {
            return .unavailable(.unrecognizedWindowTitle)
        }
        let trailer = title[marker.upperBound...]
        if trailer.isEmpty {
            return catalog.entries.count == 1 ? .known(catalog.profiles) : .unavailable(.unrecognizedWindowTitle)
        }
        guard let separator = titleSeparators.first(where: { trailer.hasPrefix($0) }) else {
            return .unavailable(.unrecognizedWindowTitle)
        }
        let profiles = catalog.profiles(withWindowTitleLabel: String(trailer.dropFirst(separator.count)))
        return profiles.isEmpty ? .unavailable(.unrecognizedWindowTitle) : .known(profiles)
    }
}
