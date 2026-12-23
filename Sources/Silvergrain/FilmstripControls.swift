import SwiftUI

struct ClassicActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.system(size: 13.5)).lineLimit(1).minimumScaleFactor(0.9)
            .foregroundStyle(Color(white: enabled ? 0.75 : 0.45))
            .shadow(color: .black.opacity(0.8), radius: 1, x: 1, y: 1.5)
            .offset(y: pressed ? 1 : 0)
            .frame(maxWidth: .infinity).frame(height: 26)
            .background(ClassicBevel(top: pressed ? 0.19 : 0.33, bottom: pressed ? 0.26 : 0.235))
            .contentShape(Rectangle())
    }
}

private struct ClassicBevel: View {
    let top: Double
    let bottom: Double

    var body: some View {
        Rectangle()
            .fill(LinearGradient(colors: [Color(white: top), Color(white: bottom)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(Rectangle().inset(by: 1).strokeBorder(
                LinearGradient(colors: [.white.opacity(0.11), .clear], startPoint: .topLeading,
                               endPoint: .bottomTrailing), lineWidth: 0.75))
            .border(Color(white: 0.09), width: 1)
    }
}

struct ClassicToolIcon: View {
    let symbol: String
    let active: Bool

    var body: some View {
        Group {
            switch symbol {
            case "rectangle", "rectangle.split.2x1":
                ClassicBevel(top: active ? 0.77 : 0.51, bottom: active ? 0.70 : 0.39)
                    .frame(width: 27, height: 21)
                    .overlay {
                        if symbol == "rectangle" {
                            Rectangle().fill(Color(white: 0.30)).frame(width: 16, height: 11)
                                .border(Color(white: 0.12))
                        } else {
                            Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(Color(white: 0.13))
                        }
                    }
                    .shadow(color: .black.opacity(0.4), radius: 1.5, y: 1)
                    .accessibilityLabel(symbol == "rectangle" ? "Loupe" : "Before and after")
            case "arrow.left", "arrow.right":
                Path { path in
                    path.addLines([CGPoint(x: 0, y: 5), CGPoint(x: 5, y: 5), CGPoint(x: 5, y: 0),
                                   CGPoint(x: 12.5, y: 7.5), CGPoint(x: 5, y: 15),
                                   CGPoint(x: 5, y: 10), CGPoint(x: 0, y: 10)])
                    path.closeSubpath()
                }
                .frame(width: 12.5, height: 15).scaleEffect(x: symbol == "arrow.left" ? -1 : 1)
                .accessibilityLabel(symbol == "arrow.left" ? "Previous photo" : "Next photo")
            case "square.grid.2x2.fill":
                Path { path in
                    for x: CGFloat in [0, 9] {
                        for y: CGFloat in [0, 9] { path.addRect(CGRect(x: x, y: y, width: 6, height: 6)) }
                    }
                }.frame(width: 15, height: 15).accessibilityLabel("Grid")
            default:
                Image(systemName: symbol).font(.system(size: 15))
                    .foregroundStyle(Color(white: active ? 0.87 : 0.63))
            }
        }
        .foregroundStyle(Color(white: active ? 0.77 : 0.32))
        .frame(width: 27, height: 22).contentShape(Rectangle())
    }
}
