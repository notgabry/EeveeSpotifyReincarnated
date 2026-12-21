import Foundation

extension UserDefaults {
    @UserDefault(key: "unstreamOptions", defaultValue: UnstreamOptions.default)
    static var unstreamOptions: UnstreamOptions
}
