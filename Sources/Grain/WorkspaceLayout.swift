import Foundation

/// Dimensions in window points. Reserve the middle for the photo and let
/// the surrounding tools grow only while the extra space is useful.
package struct WorkspaceLayout {
    package static let minimum = CGSize(width: 820, height: 500)
    package let left, right, navigator, header, strip: CGFloat
    package let canvas: CGFloat

    package init(size: CGSize, leftVisible: Bool, rightVisible: Bool) {
        let width = max(Self.minimum.width, size.width)
        let height = max(Self.minimum.height, size.height)
        left = leftVisible ? min(260, max(186, (width * 0.17).rounded())) : 0
        right = rightVisible ? min(350, max(268, (width * 0.23).rounded())) : 0
        canvas = width - left - right - (leftVisible ? 1 : 0) - (rightVisible ? 1 : 0)
        navigator = min(left * 0.74, max(80, (height * 0.25 - 45).rounded()))
        header = min(46, max(33, (height * 0.056).rounded()))
        strip = min(112, max(54, (height * 0.1).rounded()))
    }

    package struct Grid {
        package let columns: Int
        package let cell: CGFloat

        package init(width: CGFloat, preferred: CGFloat) {
            let available = max(1, width - 10)
            columns = max(1, Int(((available + 3) / (preferred + 3)).rounded()))
            cell = (available + 3) / CGFloat(columns) - 3
        }
    }

    /// Split along the axis that gives two fitted frames the larger area.
    package static func stackComparison(size: CGSize, aspect: CGFloat) -> Bool {
        size.width < size.height * aspect
    }
}
