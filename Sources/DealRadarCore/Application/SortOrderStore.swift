import Foundation

/// Cross-platform `UserDefaults` persistence for the active `DealSortOrder`, shared by macOS and iOS stores.
public enum SortOrderStore {
    public static func load(
        key: String,
        defaults: UserDefaults = .standard
    ) -> DealSortOrder {
        guard let rawValue = defaults.string(forKey: key),
              let parsed = DealSortOrder(rawValue: rawValue) else {
            return .newest
        }
        return parsed
    }

    public static func save(
        _ sortOrder: DealSortOrder,
        key: String,
        defaults: UserDefaults = .standard
    ) {
        defaults.set(sortOrder.rawValue, forKey: key)
    }
}
