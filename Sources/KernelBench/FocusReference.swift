import Foundation
import Grain

extension Imaging {
    static func swiftFocus(_ pixels: [UInt8], width w: Int, height h: Int, stride: Int) -> Double {
        guard w > 2, h > 2 else { return 0 }
        var sum = 0.0, squared = 0.0
        for y in 1..<(h-1) {
            for x in 1..<(w-1) {
                let i = y * stride + x
                let dx = Int(pixels[i-1]) + Int(pixels[i+1])
                let dy = Int(pixels[i-stride]) + Int(pixels[i+stride])
                let value = Double(dx + dy - 4 * Int(pixels[i]))
                sum += value
                squared += value * value
            }
        }
        let n = Double((w-2) * (h-2))
        return squared/n - pow(sum/n, 2)
    }

    // Matched Swift baseline for the Zig kernel. The Laplacian sum telescopes
    // to edge differences. Only the sum of squares needs a full image pass.
    static func optimizedFocus(_ pixels: [UInt8], width w: Int, height h: Int, stride: Int) -> Double {
        guard w > 2, h > 2 else { return 0 }
        return pixels.withUnsafeBytes { bytes -> Double in
            @inline(__always) func load(_ offset: Int) -> SIMD16<Int16> {
                SIMD16<Int16>(truncatingIfNeeded: bytes.loadUnaligned(fromByteOffset: offset, as: SIMD16<UInt8>.self))
            }
            @inline(__always) func edge(_ a: Int, _ b: Int) -> Int {
                Int(bytes[a]) - Int(bytes[b])
            }
            let bottom = (h - 1) * stride
            var sum = 0, squares = 0
            for x in 1..<(w - 1) {
                sum += edge(x, x + stride) + edge(bottom + x, bottom + x - stride)
            }
            for y in 1..<(h - 1) {
                let row = y * stride
                sum += edge(row, row + 1) + edge(row + w - 1, row + w - 2)
                var i = row + 1
                let end = row + w - 1
                while i + 16 <= end {
                    // At most 2048 * 1020² per signed 32-bit lane.
                    let limit = min(i + 2048 * 16, end)
                    var acc = SIMD16<Int32>.zero
                    while i + 16 <= limit {
                        let neighbours = (load(i - 1) &+ load(i + 1)) &+ (load(i - stride) &+ load(i + stride))
                        let v = SIMD16<Int32>(truncatingIfNeeded: neighbours &- (load(i) &* 4))
                        acc &+= v &* v
                        i += 16
                    }
                    squares += Int(SIMD16<Int64>(truncatingIfNeeded: acc).wrappedSum())
                }
                while i < end {
                    let v = edge(i - 1, i) + edge(i + 1, i) + edge(i - stride, i) + edge(i + stride, i)
                    squares += v * v
                    i += 1
                }
            }
            let n = Double((w - 2) * (h - 2)), mean = Double(sum) / n
            return Double(squares) / n - mean * mean
        }
    }
}
