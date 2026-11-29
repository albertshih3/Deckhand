/// Namespace for facts about the Dockge server this module talks to.
///
/// `DockgeClient` is Foundation-only: keep Apple-only frameworks out so it builds on Linux.
public enum Dockge {
    /// The Dockge release this client is developed and integration-tested against.
    /// Deckhand supports the latest Dockge release only.
    public static let supportedVersion = "1.5.0"
}
