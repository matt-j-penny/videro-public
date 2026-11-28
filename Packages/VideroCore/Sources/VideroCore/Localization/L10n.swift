public enum L10n {
    /// Marks a model-stored UI label for the localization catalog; the app resolves it with `L10n.string(key:)`.
    public static func key(_ value: StaticString) -> String {
        value.description
    }
}
