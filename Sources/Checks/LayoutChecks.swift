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
                let occupied = layout.canvas + layout.left + layout.right + CGFloat(mask.nonzeroBitCount)
                try expect(occupied == size.width && layout.canvas >= 360 &&
                           layout.header + layout.strip + 28 + 32 <= size.height - 340 &&
                           (!left || (186...260).contains(layout.left)) &&
                           (!right || (268...350).contains(layout.right)),
                           "workspace \(Int(size.width))×\(Int(size.height)) panel mask \(mask)")
                for preferred in [130.0, 210, 330] {
                    let grid = WorkspaceLayout.Grid(width: layout.canvas, preferred: preferred)
                    let used = CGFloat(grid.columns) * (grid.cell + 3) - 3 + 10
                    guard abs(used - layout.canvas) < 0.001, grid.columns >= 1, grid.cell >= 100 else {
                        throw Failure("Grid overflow or undersized photo cell")
                    }
                }
            }
        }
        let size = CGSize(width: 700, height: 600)
        try expect(WorkspaceLayout.stackComparison(size: size, aspect: 1.5) &&
                   !WorkspaceLayout.stackComparison(size: size, aspect: 0.67),
                   "comparison fits landscape and portrait frames to the same viewport")
    }
}
