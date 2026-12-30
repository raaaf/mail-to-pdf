import SwiftUI

/// Pure black so the drop zone reads as part of the hardware notch; no token has this value
/// (DESIGN.md, "Notch surface is black").
enum NotchSurface {
    static let fill = Color.black
}
