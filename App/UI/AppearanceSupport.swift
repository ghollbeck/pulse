import SwiftUI
import UIKit

/// Setzt das gewählte Erscheinungsbild am Fenster statt per
/// `preferredColorScheme`: so gilt es sofort und auch für Sheets, Dialoge,
/// Menüs und die Karte, und „System“ gibt die Kontrolle sauber an iOS zurück.
struct AppearanceApplier: UIViewRepresentable {
    let appearance: PulseAppearance

    func makeUIView(context: Context) -> StyleView { StyleView() }

    func updateUIView(_ view: StyleView, context: Context) {
        view.style = appearance.interfaceStyle
    }

    final class StyleView: UIView {
        var style = UIUserInterfaceStyle.unspecified {
            didSet { apply() }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        private func apply() {
            guard let window, window.overrideUserInterfaceStyle != style else { return }
            window.overrideUserInterfaceStyle = style
        }
    }
}

extension PulseAppearance {
    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
}

extension View {
    /// Neutrale Flächen für Form und List statt der bläulichen Systemgraus.
    func themedList() -> some View {
        scrollContentBackground(.hidden)
            .background(Theme.bg)
    }

    /// Zeilenfarbe; gehört an die Abschnitte innerhalb von Form oder List.
    func themedRows() -> some View {
        listRowBackground(Theme.card)
            .listRowSeparatorTint(Theme.stroke)
    }
}
