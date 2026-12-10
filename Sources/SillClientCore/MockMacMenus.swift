#if DEBUG
import StreamProtocol
@_spi(iOSApp) public struct MockMacMenus {
    public let topLevel: MacMenu
    public let tree: [String: [MacMenuItem]]
    /// How long a fetch waits for its answer; nil: for ever (`timeout`).
    public let fetchDelay: Double?
    public let refusesChoices: Bool

    /// The answer to a kind 27, as a host sends it: at most 500 items, `more` for the rest.
    public func answer(_ r: FetchMenu) -> MacMenu {
        let items = tree[r.id ?? ""] ?? []
        let sent = Array(items.prefix(500))
        return MacMenu(version: topLevel.version, answering: r.token, menu: r.id, items: sent,
                       more: items.count > sent.count ? items.count - sent.count : nil)
    }

    /// The answer to a kind 25.
    public func answer(_ r: PressMenuItem) -> MacMenu {
        refusesChoices
            ? MacMenu(version: topLevel.version, answering: r.token, pressed: false, note: MacMenuState.changedNote)
            : MacMenu(version: topLevel.version, answering: r.token, pressed: true)
    }

    public init(
        topLevel: MacMenu,
        tree: [String: [MacMenuItem]],
        fetchDelay: Double? = nil,
        refusesChoices: Bool
    ) {
        self.topLevel = topLevel
        self.tree = tree
        self.fetchDelay = fetchDelay
        self.refusesChoices = refusesChoices
    }
}
#endif
