import AppKit
import SwiftUI

// Pontos em que a versão para macOS 13 (ARTT_MACOS13, ver Package.swift) usa a forma antiga de
// uma API do macOS 14. Na versão para macOS 15 cada um chama exatamente a API de sempre.

extension View {
    /// `.onChange(of:)` que entrega o valor novo. A forma com valor antigo e novo é do macOS 14.
    func onChangeValue<V: Equatable>(of value: V, _ action: @escaping (V) -> Void) -> some View {
        #if ARTT_MACOS13
        onChange(of: value, perform: action)
        #else
        onChange(of: value) { _, new in action(new) }
        #endif
    }
}

extension NSMenuItem {
    /// Título de seção num menu. `NSMenuItem.sectionHeader(title:)` é do macOS 14.
    static func sectionTitle(_ title: String) -> NSMenuItem {
        #if ARTT_MACOS13
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
        #else
        return .sectionHeader(title: title)
        #endif
    }
}
