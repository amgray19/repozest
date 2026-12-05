import Foundation

/// Brand colors as sRGB hex, kept here so their contrast is tested. Provisional teal until the LL brand pass.
public enum Palette {
    /// Filled accent (prominent buttons). White text sits on it.
    public static let brandFill = 0x0F766E
    /// Accent used as text or symbols.
    public static let brandTextLight = 0x0F766E
    public static let brandTextDark = 0x5EEAD4

    public static func luminance(_ hex: Int) -> Double {
        func channel(_ v: Int) -> Double {
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(hex >> 16 & 0xFF) + 0.7152 * channel(hex >> 8 & 0xFF) + 0.0722 * channel(hex & 0xFF)
    }

    public static func contrast(_ a: Int, _ b: Int) -> Double {
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}
