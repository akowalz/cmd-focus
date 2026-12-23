import AppKit

/// Reads the badge labels ("3", "DEV") the Dock draws on app tiles.
///
/// A badge isn't part of an app's icon, and an app can't ask for another app's badge directly,
/// so this reads the Dock's own tiles through Accessibility.
nonisolated enum DockBadges {
    /// What's needed to find an app's tile. Safe to hand to a background thread.
    struct App: Sendable {
        let pid: pid_t
        let path: String
        let launchDate: Date
    }

    private struct Tile {
        let path: String
        let label: String?
    }

    /// Give up on a Dock that isn't answering rather than waiting out the 6 second default.
    private static let timeout: Float = 0.5

    /// Every app that has a Dock tile, including ones the switcher leaves out: a second copy of
    /// an app still takes up a tile, which matters when matching tiles to processes.
    @MainActor static func runningApps() -> [App] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, !app.isTerminated, let url = app.bundleURL else { return nil }
            return App(pid: app.processIdentifier, path: url.standardizedFileURL.path,
                       launchDate: app.launchDate ?? .distantPast)
        }
    }

    /// Badge labels by process. Talks to the Dock, so keep it off the main thread, where a slow
    /// answer would hold up the keyboard tap.
    static func read(for apps: [App]) -> [pid_t: String] {
        let tiles = Dictionary(grouping: runningTiles(), by: \.path)
        var badges: [pid_t: String] = [:]
        for (path, copies) in Dictionary(grouping: apps, by: \.path) {
            // Tiles don't say which process they belong to. Copies of the same app get their
            // tiles in launch order, so pair them up that way. If the counts disagree there's
            // no telling which is which, and no badge beats a wrong one.
            guard let tiles = tiles[path], tiles.count == copies.count else { continue }
            let launched = copies.sorted { ($0.launchDate, $0.pid) < ($1.launchDate, $1.pid) }
            for (app, tile) in zip(launched, tiles) {
                if let label = tile.label, !label.isEmpty { badges[app.pid] = label }
            }
        }
        return badges
    }

    /// The tiles of running apps, in Dock order.
    private static func runningTiles() -> [Tile] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return [] }
        let root = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(root, timeout)

        var tiles: [Tile] = []
        for list in children(of: root) {
            AXUIElementSetMessagingTimeout(list, timeout)
            for item in children(of: list) {
                AXUIElementSetMessagingTimeout(item, timeout)
                var result: CFArray?
                let names = [kAXURLAttribute, "AXIsApplicationRunning", "AXStatusLabel"] as CFArray
                let error = AXUIElementCopyMultipleAttributeValues(item, names, [], &result)
                if error == .cannotComplete { return [] }
                // Attributes an item doesn't have come back as error values, which fail these casts.
                guard error == .success, let values = result as? [AnyObject], values.count == 3,
                      let url = values[0] as? URL, values[1] as? Bool == true else { continue }
                tiles.append(Tile(path: url.standardizedFileURL.path, label: values[2] as? String))
            }
        }
        return tiles
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success
        else { return [] }
        return value as? [AXUIElement] ?? []
    }
}
