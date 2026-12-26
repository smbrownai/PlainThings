import Foundation

public enum EditorWidth: String, CaseIterable, Sendable {
    // Keep the original preference value so existing installations retain their selection.
    case full = "All"
    case threeQuarters = "Three-quarters"
    case half = "Half"

    public static let preferenceKey = "editorTextWidth"
    public var label: String {
        switch self {
        case .full: "Full"
        case .threeQuarters: "Medium"
        case .half: "Narrow"
        }
    }

    /// Center the requested window-relative column within the editor's usable space.
    public func extraMargin(windowWidth: CGFloat, available: CGFloat, normalMargin: CGFloat) -> CGFloat {
        guard windowWidth > 0 else { return 0 }
        let target: CGFloat
        switch self {
        case .full: return 0
        case .threeQuarters: target = windowWidth * 0.75
        case .half: target = windowWidth * 0.5
        }
        return max(0, (available - target) / 2 - normalMargin)
    }
}
