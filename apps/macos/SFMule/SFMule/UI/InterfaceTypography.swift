import SwiftUI

enum InterfaceTypography {
    static let messageSize: CGFloat = 15
    static let message = Font.system(size: messageSize)
    static let primary = Font.system(size: 14)
    static let secondary = Font.system(size: 13)
    static let metadata = Font.system(size: 12)
    static let code = Font.system(size: 13, design: .monospaced)
}
