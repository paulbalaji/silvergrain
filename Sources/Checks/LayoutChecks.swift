import CoreGraphics
import Foundation
import Grain

extension Checks {
    static func layoutChecks() throws {
        for size in [WorkspaceLayout.minimum, CGSize(width: 1024, height: 580),
                     CGSize(width: 1320, height: 830), CGSize(width: 980, height: 1440),
                     CGSize(width: 2560, height: 1440), CGSize(width: 3440, height: 700)] {
            for mask in 0..<4 {
                let left = mask & 1 != 0, right = mask & 2 != 0
                let layout = WorkspaceLayout(size: size, leftVisible: left, rightVisible: right)
                let occupied = layout.canvas + layout.left + layout.right + CGFloat(mask.nonzeroBitCount) * layout.gap
                try expect(occupied == size.width && layout.canvas >= 360 &&
                           layout.header + layout.strip + layout.statusHeight + layout.toolbarHeight <= size.height - 340 &&
                           layout.stripCell.height + layout.stripGap + layout.stripInset == layout.strip &&
                           layout.stripCell.width == layout.stripCell.height && (8...15).contains(layout.stripInset) &&
                           layout.stripGap == 1 && layout.gap == 1 &&
                           (left ? layout.navigator >= 80 : layout.navigator == 0) &&
                           (!left || (186...260).contains(layout.left)) &&
                           (!right || (268...350).contains(layout.right)),
                           "workspace \(Int(size.width))×\(Int(size.height)) panel mask \(mask)")
                for preferred in [130.0, 210, 330] {
                    let grid = WorkspaceLayout.Grid(width: layout.canvas, preferred: preferred)
                    let used = CGFloat(grid.columns) * (grid.cell + grid.gap) - grid.gap + 2 * grid.inset
                    guard abs(used - layout.canvas) < 0.001, grid.columns >= 1, grid.cell >= 100,
                          grid.height == grid.cell * 0.72, grid.gap == 3, grid.inset == 5 else {
                        throw Failure("Grid overflow or undersized photo cell")
                    }
                }
            }
        }
        for width in stride(from: 820, through: 1502, by: 2) {
            let layout = WorkspaceLayout(size: CGSize(width: width, height: 500), leftVisible: true, rightVisible: true)
            let viewport = 500 - layout.header - layout.statusHeight - layout.strip - layout.toolbarHeight
            for (style, rows) in [0.0, 23, 42].enumerated() {
                let grid = WorkspaceLayout.Grid(width: layout.canvas, preferred: 330, height: viewport, style: UInt8(style))
                guard grid.height + rows + 2 * grid.inset <= viewport else {
                    throw Failure("Clipped thumbnail at \(width)×500 in grid style \(style)")
                }
            }
        }
        print("PASS largest preview and captions fit short workspaces in all three grid styles")
    }
}
