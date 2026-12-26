import CoreImage
import GrainZig

package struct CurvePoint: Codable, Hashable, Sendable {
    package var x, y: Double
    package init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

package struct PointCurve: Codable, Hashable, Sendable {
    package private(set) var points = [CurvePoint(0, 0), CurvePoint(1, 1)]
    package init() {}

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let knots = try container.decode([CurvePoint].self, forKey: .points)
        guard knots.first?.x == 0, knots.last?.x == 1, knots.allSatisfy({ (0...1).contains($0.y) }),
              zip(knots, knots.dropFirst()).allSatisfy({ $1.x > $0.x }) else {
            throw DecodingError.dataCorruptedError(forKey: .points, in: container, debugDescription: "Invalid curve knots")
        }
        points = knots
    }

    // Endpoints move vertically. Each intermediate knot has at least one code
    // value of space on either side, even if the pointer leaves the graph.
    @discardableResult
    package mutating func place(_ point: CurvePoint, at existing: Int? = nil) -> Int {
        let point = CurvePoint(max(0, min(point.x, 1)), max(0, min(point.y, 1)))
        let gap = 1.0 / 255
        let index: Int
        if let existing, points.indices.contains(existing) {
            index = existing
        } else if let near = points.firstIndex(where: { abs($0.x - point.x) < gap - 1e-12 }) {
            index = near
        } else {
            index = points.firstIndex(where: { $0.x > point.x }) ?? points.count - 1
            points.insert(point, at: index)
        }
        let lo = index == 0 ? 0 : points[index - 1].x + gap
        let hi = index == points.count - 1 ? 1 : points[index + 1].x - gap
        let x = index == 0 ? 0 : index == points.count - 1 ? 1 : max(lo, min(hi, point.x))
        points[index] = CurvePoint(x, point.y)
        return index
    }

    package mutating func remove(_ index: Int) {
        if index > 0 && index < points.count - 1 { points.remove(at: index) }
    }

    fileprivate var knots: [sg_curve_point] { points.map { sg_curve_point(x: $0.x, y: $0.y) } }

    // Shape-preserving cubic Hermite interpolation, shared with the lookup table in Zig/curve.zig.
    package func sample(_ input: Double) -> Double {
        var result = 0.0
        let status = knots.withUnsafeBufferPointer {
            sg_curve_sample($0.baseAddress, $0.count, input, &result)
        }
        return status == 0 ? result : input
    }
}

package struct CurveEdits: Codable, Hashable, Sendable {
    package var shadows = 0.0, darks = 0.0, lights = 0.0, highlights = 0.0
    package var shadowSplit = 25.0, midtoneSplit = 50.0, highlightSplit = 75.0
    package var composite = PointCurve(), red = PointCurve(), green = PointCurve(), blue = PointCurve()
    package init() {}

    package mutating func setXMP(_ key: String, value: Double) -> Bool {
        guard (-100...100).contains(value) else { return false }
        switch key {
        case "ParametricShadows": shadows = value
        case "ParametricDarks": darks = value
        case "ParametricLights": lights = value
        case "ParametricHighlights": highlights = value
        case "ParametricShadowSplit" where (1...99).contains(value): shadowSplit = value
        case "ParametricMidtoneSplit" where (1...99).contains(value): midtoneSplit = value
        case "ParametricHighlightSplit" where (1...99).contains(value): highlightSplit = value
        default: return false
        }
        return true
    }

    package var splits: [Double] {
        let a = max(1, min(shadowSplit, 97))
        let b = max(a + 1, min(midtoneSplit, 98))
        return [0, a, b, max(b + 1, min(highlightSplit, 99)), 100]
    }

    package var parametric: PointCurve {
        var curve = PointCurve()
        let bounds = splits
        // Place each control at the midpoint of its region. Keeping the output
        // inside that region preserves tonal order even at opposite extremes.
        for (i, amount) in [shadows, darks, lights, highlights].enumerated() {
            let center = (bounds[i] + bounds[i+1]) / 200
            let span = (bounds[i+1] - bounds[i]) / 100
            curve.place(CurvePoint(center, center + span * 0.45 * amount / 100))
        }
        return curve
    }

    var hasParametricAdjustments: Bool {
        shadows != 0 || darks != 0 || lights != 0 || highlights != 0
    }

    package func apply(_ image: CIImage) throws -> CIImage {
        let linear = PointCurve()
        let neutral = !hasParametricAdjustments
        guard !neutral || composite != linear || red != linear || green != linear || blue != linear else { return image }
        // An empty regions curve skips the parametric stage.
        let curves = [neutral ? [] : parametric.knots, composite.knots, red.knots, green.knots, blue.knots]
        let knots = curves.flatMap { $0 }
        let counts = curves.map(\.count)
        var samples = [Float](repeating: 0, count: 1024 * 3)
        let status = samples.withUnsafeMutableBufferPointer { output in
            knots.withUnsafeBufferPointer { points in
                sg_curve_lut(points.baseAddress, points.count, counts, counts.count, output.baseAddress, output.count)
            }
        }
        guard status == 0 else { throw Failure("Could not apply the tone curve.") }
        return image.applyingFilter("CIColorCurves", parameters: [
            "inputCurvesData": samples.withUnsafeBytes { Data($0) },
            "inputColorSpace": Imaging.rgb
        ])
    }
}
