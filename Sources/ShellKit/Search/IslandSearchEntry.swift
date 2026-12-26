import Foundation

/// One global shortcut as the search shows it. The app lends the live list (PortKit owns the bindings), so a rebound
/// key is never shown with its old combination.
public struct SearchShortcut: Equatable, Sendable {
    public let id: String
    public let title: String
    /// "⌃⌥⌘K", in the person's own keyboard layout.
    public let keys: String
    /// False when the combination is saved but switched off (or its feature is off): pressing it does nothing.
    public let isActive: Bool
    /// The Settings page where it is set.
    public let pageID: String
    /// The catalog commands this shortcut fires. Empty: the shortcut gets a result of its own.
    public let commandIDs: [String]

    public init(id: String, title: String, keys: String, isActive: Bool, pageID: String, commandIDs: [String] = []) {
        self.id = id
        self.title = title
        self.keys = keys
        self.isActive = isActive
        self.pageID = pageID
        self.commandIDs = commandIDs
    }
}

/// One thing the island's search can find.
public struct IslandSearchEntry: Identifiable, Equatable, Sendable {
    public enum Target: Equatable, Sendable {
        /// A command of `ShellContext.dockCatalog()`.
        case command(String)
        /// A page of the Settings window.
        case settings(pageID: String)
    }

    public enum Kind: Int, Sendable { case command, page, shortcut, setting, toggle }

    public let id: String
    public let title: String
    public let subtitle: String
    public let symbol: String
    public let keywords: [String]
    public let kind: Kind
    public let target: Target
    public let shortcut: SearchShortcut?

    public init(id: String, title: String, subtitle: String, symbol: String, keywords: [String] = [], kind: Kind,
                target: Target, shortcut: SearchShortcut? = nil) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.keywords = keywords
        self.kind = kind
        self.target = target
        self.shortcut = shortcut
    }
}
