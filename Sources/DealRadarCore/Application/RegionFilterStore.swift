import Foundation

/// Cross-platform `UserDefaults` persistence for the active `DealRegionFilter`, shared by macOS and iOS stores.
public enum RegionFilterStore {
    public static func load(
        prefix: String,
        defaults: UserDefaults = .standard
    ) -> DealRegionFilter {
        let modeKey = "\(prefix).mode"
        let nameKey = "\(prefix).name"
        let includeNationalKey = "\(prefix).includeNational"

        switch defaults.string(forKey: modeKey) {
        case "nationalOnly":
            return .nationalOnly
        case "region":
            if let name = defaults.string(forKey: nameKey), !name.isEmpty {
                let includeNat = defaults.object(forKey: includeNationalKey) as? Bool ?? true
                return .region(name: name, includeNational: includeNat)
            }
            return .all
        default:
            return .all
        }
    }

    public static func save(
        _ filter: DealRegionFilter,
        prefix: String,
        defaults: UserDefaults = .standard
    ) {
        let modeKey = "\(prefix).mode"
        let nameKey = "\(prefix).name"
        let includeNationalKey = "\(prefix).includeNational"

        switch filter {
        case .all:
            defaults.set("all", forKey: modeKey)
            defaults.removeObject(forKey: nameKey)
        case .nationalOnly:
            defaults.set("nationalOnly", forKey: modeKey)
            defaults.removeObject(forKey: nameKey)
        case .region(let name, let includeNational):
            defaults.set("region", forKey: modeKey)
            defaults.set(name, forKey: nameKey)
            defaults.set(includeNational, forKey: includeNationalKey)
        }
    }
}
