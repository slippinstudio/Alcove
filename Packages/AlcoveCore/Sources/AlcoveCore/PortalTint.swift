/// A stable sRGB color used to tint one portal's material surface.
public struct PortalTintColor: Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    fileprivate init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// The built-in low-saturation tint choices for one portal.
/// Each case supplies separately tuned light and dark base colors plus a
/// contrasting wireframe stroke color so surfaces and colors stay orthogonal.
public enum PortalTint: String, CaseIterable, Sendable {
    case `default`
    case sand
    case slate
    case sage
    case mist
    case clay

    /// Decodes a persisted tint identifier, mapping retired rainbow values to
    /// their closest low-saturation replacement while rejecting unknown values.
    public static func fromPersistedRawValue(_ rawValue: String) -> PortalTint? {
        if let tint = PortalTint(rawValue: rawValue) {
            return tint
        }
        switch rawValue {
        case "red", "orange":
            return .clay
        case "yellow":
            return .sand
        case "green":
            return .sage
        case "blue":
            return .slate
        case "indigo", "purple":
            return .mist
        default:
            return nil
        }
    }

    public func resolvedColor(forDarkAppearance isDarkAppearance: Bool) -> PortalTintColor {
        switch (self, isDarkAppearance) {
        case (.default, false):
            PortalTintColor(red: 0.961, green: 0.961, blue: 0.969)
        case (.default, true):
            PortalTintColor(red: 0.110, green: 0.110, blue: 0.118)
        case (.sand, false):
            PortalTintColor(red: 0.957, green: 0.941, blue: 0.910)
        case (.sand, true):
            PortalTintColor(red: 0.145, green: 0.133, blue: 0.118)
        case (.slate, false):
            PortalTintColor(red: 0.925, green: 0.945, blue: 0.965)
        case (.slate, true):
            PortalTintColor(red: 0.102, green: 0.129, blue: 0.169)
        case (.sage, false):
            PortalTintColor(red: 0.929, green: 0.953, blue: 0.933)
        case (.sage, true):
            PortalTintColor(red: 0.106, green: 0.141, blue: 0.122)
        case (.mist, false):
            PortalTintColor(red: 0.945, green: 0.937, blue: 0.965)
        case (.mist, true):
            PortalTintColor(red: 0.129, green: 0.122, blue: 0.165)
        case (.clay, false):
            PortalTintColor(red: 0.957, green: 0.925, blue: 0.918)
        case (.clay, true):
            PortalTintColor(red: 0.149, green: 0.122, blue: 0.118)
        }
    }

    /// High-contrast stroke color derived from this tint for pure wireframe panels.
    public func wireframeColor(forDarkAppearance isDarkAppearance: Bool) -> PortalTintColor {
        switch (self, isDarkAppearance) {
        case (.default, false):
            PortalTintColor(red: 0.173, green: 0.173, blue: 0.188)
        case (.default, true):
            PortalTintColor(red: 0.922, green: 0.922, blue: 0.941)
        case (.sand, false):
            PortalTintColor(red: 0.431, green: 0.365, blue: 0.275)
        case (.sand, true):
            PortalTintColor(red: 0.902, green: 0.851, blue: 0.773)
        case (.slate, false):
            PortalTintColor(red: 0.243, green: 0.329, blue: 0.431)
        case (.slate, true):
            PortalTintColor(red: 0.780, green: 0.847, blue: 0.922)
        case (.sage, false):
            PortalTintColor(red: 0.247, green: 0.369, blue: 0.282)
        case (.sage, true):
            PortalTintColor(red: 0.776, green: 0.871, blue: 0.788)
        case (.mist, false):
            PortalTintColor(red: 0.325, green: 0.290, blue: 0.439)
        case (.mist, true):
            PortalTintColor(red: 0.835, green: 0.808, blue: 0.910)
        case (.clay, false):
            PortalTintColor(red: 0.431, green: 0.290, blue: 0.267)
        case (.clay, true):
            PortalTintColor(red: 0.898, green: 0.808, blue: 0.788)
        }
    }
}
