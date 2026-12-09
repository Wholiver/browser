import SwiftUI

private struct BrowserContentCornerRadiusKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var browserContentCornerRadius: CGFloat {
        get { self[BrowserContentCornerRadiusKey.self] }
        set { self[BrowserContentCornerRadiusKey.self] = newValue }
    }
}
