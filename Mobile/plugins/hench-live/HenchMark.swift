import SwiftUI

/// Hench's mark: the gate from its icon (design/logo/icon/make_icon.py, the rounded variant, whose numbers these are),
/// drawn here so it's sharp at any size and takes the colour around it.
struct HenchMark: Shape {
  private static let w = 0.45, h = 0.56, g = 0.14, door = 0.04, notch = 0.30
  /// Its corners (y up, counterclockwise), each with its radius: no corner is sharp.
  private static let corners: [(x: Double, y: Double, r: Double)] = [
    (-w, -h, 0.10), (-g, -h, 0.05), (-g, door, g), (g, door, g), (g, -h, 0.05), (w, -h, 0.10),
    (w, h, 0.10), (g, h, 0.05), (g, notch, g), (-g, notch, g), (-g, h, 0.05), (-w, h, 0.10),
  ]
  /// Width over height.
  static let aspect = w / h

  func path(in rect: CGRect) -> Path {
    let scale = min(rect.width / (2 * Self.w), rect.height / (2 * Self.h))
    func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: rect.midX + x * scale, y: rect.midY - y * scale) }
    var path = Path()
    path.move(to: point(-Self.w, 0))
    let corners = Self.corners
    for index in corners.indices {
      let corner = corners[index], next = corners[(index + 1) % corners.count]
      path.addArc(tangent1End: point(corner.x, corner.y), tangent2End: point(next.x, next.y), radius: corner.r * scale)
    }
    path.closeSubpath()
    return path
  }
}

extension HenchMark {
  /// The mark at a text's height.
  static func sized(_ height: CGFloat) -> some View {
    HenchMark().frame(width: height * aspect, height: height)
  }
}
