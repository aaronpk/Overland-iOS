//
//  ProfileTransfer.swift
//  Overland
//
//  Sharing a profile and adding one that was shared. A profile travels as a small JSON file,
//
//      {"overland_profile": 1, "kind": "trip", "name": "Bike Ride", "settings": {"desired_accuracy": "best", ...}}
//
//  or as a link with the same keys in its query:
//
//      overland://profile?kind=trip&name=Bike%20Ride&desired_accuracy=best&...
//
//  The setting keys and values are the ones a server uses in the "set" part of its response.
//  Settings that are left out get their default value. A profile that's opened is added to its
//  list, after asking, and is never made active.
//

import UIKit
import UniformTypeIdentifiers

enum ProfileTransfer {
    static let fileExtension = "overlandprofile"
    static let typeIdentifier = "com.aaronpk.overland.profile"
    static let linkHost = "profile"
    private static let versionKey = "overland_profile"

    struct Shared {
        var name: String
        var kind: ProfileKind
        var settings: [String: Double]
    }

    // MARK: Writing

    static func fileData(for profile: TrackingProfile) -> Data? {
        let object: [String: Any] = [
            versionKey: 1,
            "kind": profile.kind.rawValue,
            "name": profile.name,
            "settings": profile.kind.externalSettings(for: profile.settings),
        ]
        return try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }

    // Writes the profile to a temporary file named after it, for the share sheet
    static func temporaryFile(for profile: TrackingProfile) -> URL? {
        guard let data = fileData(for: profile) else { return nil }
        let unsafe = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters)
        var name = profile.name.components(separatedBy: unsafe).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = profile.kind.title }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Profiles", isDirectory: true)
        let url = directory.appendingPathComponent(name).appendingPathExtension(fileExtension)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    static func link(for profile: TrackingProfile) -> URL? {
        var components = URLComponents()
        components.scheme = "overland"
        components.host = linkHost
        components.queryItems = [
            URLQueryItem(name: "kind", value: profile.kind.rawValue),
            URLQueryItem(name: "name", value: profile.name),
        ] + profile.kind.fields.map { field in
            URLQueryItem(name: field.key, value: field.queryValue(for: profile.settings[field.key] ?? field.defaultValue))
        }
        return components.url
    }

    // MARK: Reading

    static func isLink(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "overland" && url.host?.lowercased() == linkHost
    }

    static func isFile(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == fileExtension
    }

    static func shared(fromFileData data: Data) -> Shared? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object[versionKey] != nil,
              let kind = (object["kind"] as? String).flatMap({ ProfileKind(rawValue: $0.lowercased()) }) else {
            return nil
        }
        let settings = object["settings"] as? [String: Any] ?? [:]
        return Shared(name: object["name"] as? String ?? "", kind: kind,
                      settings: kind.normalized(kind.settings(fromExternal: settings)))
    }

    static func shared(fromLink url: URL) -> Shared? {
        guard isLink(url), let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
            return nil
        }
        var values: [String: Any] = [:]
        for item in items where values[item.name] == nil {
            values[item.name] = item.value ?? ""
        }
        guard let kind = (values["kind"] as? String).flatMap({ ProfileKind(rawValue: $0.lowercased()) }) else {
            return nil
        }
        return Shared(name: values["name"] as? String ?? "", kind: kind,
                      settings: kind.normalized(kind.settings(fromExternal: values)))
    }
}

// MARK: - Opening a shared profile

@objc(GLProfileImporter) final class ProfileImporter: NSObject {
    // A profile file or an overland://profile link
    @objc static func canOpen(_ url: URL) -> Bool {
        ProfileTransfer.isLink(url) || ProfileTransfer.isFile(url)
    }

    // Asks whether to add the profile, and adds it to its list. It isn't made active.
    @objc static func open(_ url: URL, in window: UIWindow?) {
        let shared = read(url)
        guard let presenter = topViewController(in: window) else { return }
        guard let shared else {
            let alert = UIAlertController(title: "Can't Open Profile",
                                          message: "This isn't a tracking profile Overland can read.",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            presenter.present(alert, animated: true)
            return
        }

        let store = ProfileStore.shared
        let name = store.uniqueName(shared.name, kind: shared.kind)
        let list = shared.kind == .tracking ? "Settings" : "Trip Settings"
        let alert = UIAlertController(
            title: "Add \(shared.kind.title)?",
            message: "“\(name)” will be added to the profiles in \(list). It won't be used until you switch to it there.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Add", style: .default) { _ in
            store.add(name: name, kind: shared.kind, settings: shared.settings)
            showList(of: shared.kind, in: window)
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        presenter.present(alert, animated: true)
    }

    // The profile in a file or a link, or nil if it isn't one this app can read
    static func read(_ url: URL) -> ProfileTransfer.Shared? {
        guard url.isFileURL else { return ProfileTransfer.shared(fromLink: url) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return (try? Data(contentsOf: url)).flatMap { ProfileTransfer.shared(fromFileData: $0) }
    }

    private static func topViewController(in window: UIWindow?) -> UIViewController? {
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    // Shows the tab the profile was added to
    private static func showList(of kind: ProfileKind, in window: UIWindow?) {
        guard let tabs = window?.rootViewController as? UITabBarController else { return }
        let index = tabs.viewControllers?.firstIndex { controller in
            let root = (controller as? UINavigationController)?.viewControllers.first
            return (root as? ProfileListViewController)?.kind == kind
        }
        guard let index else { return }
        tabs.dismiss(animated: true)
        tabs.selectedIndex = index
        (tabs.viewControllers?[index] as? UINavigationController)?.popToRootViewController(animated: false)
    }
}

// MARK: - Sharing a profile

// "Copy Link" in the share sheet
private final class CopyProfileLinkActivity: UIActivity {
    private let link: URL

    init(link: URL) {
        self.link = link
    }

    override var activityType: UIActivity.ActivityType? { UIActivity.ActivityType("com.aaronpk.overland.copy-profile-link") }
    override var activityTitle: String? { "Copy Link" }
    override var activityImage: UIImage? { UIImage(systemName: "link") }
    override class var activityCategory: UIActivity.Category { .action }
    override func canPerform(withActivityItems activityItems: [Any]) -> Bool { true }

    override func perform() {
        UIPasteboard.general.string = link.absoluteString
        activityDidFinish(true)
    }
}

extension UIViewController {
    // Shows the share sheet for a profile's file, with Copy Link for its overland:// link
    func shareProfile(_ profile: TrackingProfile, from sourceView: UIView?) {
        guard let file = ProfileTransfer.temporaryFile(for: profile) else { return }
        let activities = ProfileTransfer.link(for: profile).map { [CopyProfileLinkActivity(link: $0)] } ?? []
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: activities)
        sheet.popoverPresentationController?.sourceView = sourceView ?? view
        if let sourceView {
            sheet.popoverPresentationController?.sourceRect = sourceView.bounds
        }
        present(sheet, animated: true)
    }
}
