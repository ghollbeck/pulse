import SwiftUI
import UIKit

/// Gesten über der Plotfläche. UIKit statt SwiftUI, weil nur so waagerechtes
/// Ziehen das Diagramm und senkrechtes weiterhin die Seite bewegt.
struct ZoomGestureLayer: UIViewRepresentable {
    let viewport: ZoomViewport
    var onTap: (CGPoint, CGSize) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(viewport: viewport) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        let coordinator = context.coordinator

        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinch(_:)))
        let press = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.press(_:)))
        press.minimumPressDuration = 0.18
        press.allowableMovement = 8
        let double = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tap(_:)))
        tap.require(toFail: double)
        for recognizer in [pan, pinch, press, double, tap] {
            recognizer.delegate = coordinator
            view.addGestureRecognizer(recognizer)
        }
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.viewport = viewport
        context.coordinator.onTap = onTap
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var viewport: ZoomViewport
        var onTap: (CGPoint, CGSize) -> Void = { _, _ in }
        private var lastCenter = CGPoint.zero

        init(viewport: ZoomViewport) { self.viewport = viewport }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view else { return true }
            let velocity = pan.velocity(in: view)
            return abs(velocity.x) > abs(velocity.y) * 1.2
        }

        private func seconds(_ points: CGFloat, in view: UIView) -> Double {
            Double(points / max(view.bounds.width, 1)) * viewport.window.span
        }

        private func time(at point: CGPoint, in view: UIView) -> Double {
            let fraction = min(max(point.x / max(view.bounds.width, 1), 0), 1)
            return viewport.window.start + Double(fraction) * viewport.window.span
        }

        @objc func pan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = recognizer.view else { return }
            switch recognizer.state {
            case .began:
                viewport.beginGesture()
                viewport.selection = nil
            case .changed:
                viewport.pan(by: -seconds(recognizer.translation(in: view).x, in: view))
                recognizer.setTranslation(.zero, in: view)
            case .ended, .cancelled, .failed:
                viewport.endGesture(velocity: -seconds(recognizer.velocity(in: view).x, in: view))
            default:
                break
            }
        }

        @objc func pinch(_ recognizer: UIPinchGestureRecognizer) {
            guard let view = recognizer.view else { return }
            switch recognizer.state {
            case .began:
                viewport.beginGesture()
                viewport.selection = nil
                lastCenter = recognizer.location(in: view)
            case .changed:
                // Hebt sich ein Finger, springt der Mittelpunkt.
                guard recognizer.numberOfTouches >= 2 else { return }
                let center = recognizer.location(in: view)
                let anchor = Double(min(max(center.x / max(view.bounds.width, 1), 0), 1))
                viewport.pinch(by: Double(recognizer.scale), anchor: anchor, shift: -seconds(center.x - lastCenter.x, in: view))
                lastCenter = center
                recognizer.scale = 1
            case .ended, .cancelled, .failed:
                viewport.endGesture(velocity: 0)
            default:
                break
            }
        }

        @objc func press(_ recognizer: UILongPressGestureRecognizer) {
            guard let view = recognizer.view else { return }
            switch recognizer.state {
            case .began:
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                viewport.selection = time(at: recognizer.location(in: view), in: view)
            case .changed:
                viewport.selection = time(at: recognizer.location(in: view), in: view)
            case .ended, .cancelled, .failed:
                viewport.selection = nil
            default:
                break
            }
        }

        @objc func doubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view else { return }
            viewport.selection = nil
            viewport.zoom(by: 2.6, anchor: Double(recognizer.location(in: view).x / max(view.bounds.width, 1)))
        }

        @objc func tap(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view else { return }
            onTap(recognizer.location(in: view), view.bounds.size)
        }
    }
}
