import AppKit
import SwiftUI

/// SwiftUI gives every `Window` scene but the first `.fullScreenAuxiliary`, so it has no full screen button.
/// Tiling window managers (Pilot, AeroSpace) take such a window for a dialog and float it.
private struct FullScreenCapable: NSViewRepresentable {
    final class Probe: NSView {
        private var observation: NSKeyValueObservation?

        // Runs before the window is shown, so a tiler sees the button when it first looks.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // SwiftUI may set its own behavior again later; the guard in `apply` ends the recursion.
            observation = window?.observe(\.collectionBehavior, options: [.initial]) { window, _ in
                MainActor.assumeIsolated { Self.apply(to: window) }
            }
        }

        private static func apply(to window: NSWindow) {
            var behavior = window.collectionBehavior
            behavior.remove([.fullScreenAuxiliary, .fullScreenNone])
            behavior.insert(.fullScreenPrimary)
            if behavior != window.collectionBehavior { window.collectionBehavior = behavior }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

extension View {
    /// Gives the window a full screen button, which also lets tiling window managers tile it.
    func tileableWindow() -> some View { background(FullScreenCapable()) }
}
