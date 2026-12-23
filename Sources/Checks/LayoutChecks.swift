import CoreGraphics
import Foundation
import Grain

extension Checks {
    static func layoutChecks() throws {
        try expect(WorkspaceLayout.minimum == CGSize(width: 820, height: 500) &&
                   WorkspaceLayout.defaultSize == CGSize(width: 1320, height: 830) &&
                   WorkspaceLayout.Grid.defaultThumbnail == 210 &&
                   WorkspaceLayout.Grid.thumbnailRange == 130...330,
                   "Zig workspace and thumbnail defaults reach the native renderer")
        try expect(WorkspaceLayout.initialSize(available: CGSize(width: 1502, height: 780)) == CGSize(width: 1320, height: 756) &&
                   WorkspaceLayout.initialSize(available: CGSize(width: 1920, height: 1040)) == WorkspaceLayout.defaultSize,
                   "new windows fit shorter screens while retaining the full desktop defaults")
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
        let compact = WorkspaceLayout(size: .zero, leftVisible: true, rightVisible: true)
        let regular = WorkspaceLayout(size: WorkspaceLayout.defaultSize, leftVisible: true, rightVisible: true)
        try expect(compact.compactToolbar && compact.toolbarSpacing == 6 && compact.thumbnailRail == 64 &&
                   compact.canvas == 364 && compact.header == 33 &&
                   !regular.compactToolbar && regular.toolbarSpacing == 11 && regular.thumbnailRail == 88 &&
                   regular.header == 46 && regular.toolbarHeight == 32 &&
                   regular.canvas == 790 && regular.navigator == 163,
                   "compact and standard toolbar metrics share the canvas decision")
        try expect(compact.stripCell == CGSize(width: 50, height: 50) &&
                   compact.stripInset == 8 && compact.strip + compact.statusHeight == 89 &&
                   regular.stripCell == CGSize(width: 76, height: 76) &&
                   regular.stripInset == 15 && regular.strip == 92 && regular.statusHeight == 30,
                   "square filmstrip cells preserve the compact canvas and scale to desktop height")
        try expect(WorkspaceLayout.Grid.resized(320, direction: 1) == 330 &&
                   WorkspaceLayout.Grid.resized(140, direction: -1) == 130 &&
                   WorkspaceLayout.Grid.resized(210, direction: 1) == 230,
                   "thumbnail key steps use the same bounds as the size control")
        let narrow = WorkspaceLayout.Inspector(size: CGSize(width: 268, height: 380), cropping: true)
        let wide = WorkspaceLayout.Inspector(size: CGSize(width: 350, height: 1200), cropping: false)
        let scrolled = WorkspaceLayout.Inspector(size: CGSize(width: 350, height: 1200), cropping: false, panelWidth: 307)
        try expect(narrow.histogram == 41 && narrow.toolbox == 30 && narrow.footer == 32 &&
                   wide.histogram == 113 && wide.toolbox == 36 && wide.footer == 41 &&
                   wide.leading == 10 && wide.trailing == 18 && wide.panelInset == 10 &&
                   wide.detailMagnified == 810 && wide.curveInset == 6 && wide.detailInset == 34,
                   "compact crop tools preserve vertical room for the adjustment panels")
        try expect(narrow.wheel == 84 && wide.wheel == 125 && wide.singleWheel == 212.5 &&
                   scrolled.wheel == 117 && scrolled.singleWheel < wide.singleWheel,
                   "grading wheels reserve space for a persistent scrollbar")
        let size = CGSize(width: 700, height: 600)
        try expect(WorkspaceLayout.stackComparison(size: size, aspect: 1.5) &&
                   !WorkspaceLayout.stackComparison(size: size, aspect: 0.67),
                   "comparison fits landscape and portrait frames to the same viewport")
        let original = WorkspaceLayout.Comparison(size: size, width: 6000, height: 4000, turns: 0)
        let rotated = WorkspaceLayout.Comparison(size: size, width: 6000, height: 4000, turns: 1)
        try expect(original.stacked && !rotated.stacked && original.gap == 2 &&
                   WorkspaceLayout.zoomed(size) == CGSize(width: 1400, height: 1200),
                   "rotated photo comparison and zoom use the measured viewport")
    }
}
