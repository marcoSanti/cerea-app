import CereaCore
import SwiftUI

enum CereaCoreDirection {
    static func of(_ text: String) -> LayoutDirection {
        TextDirection.isRightToLeft(text) ? .rightToLeft : .leftToRight
    }
}
