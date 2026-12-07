//
//  Tactile.swift
//  Aranyak
//
//  The butler's touch: a small, consistent vocabulary of haptics and one
//  pressable motion style, used everywhere. Physical and composed - a
//  capable assistant acknowledging your hand - never decorative flourish.
//
//  Haptic meanings (keep them consistent so the hand learns them):
//    tick     - selection/mode change, small acknowledgments
//    send     - a message leaves
//    success  - something real got done (habit checked, event on the books)
//    firstWord -  the reply has begun (once per reply)
//    warning  - destructive or attention-needed
//

import SwiftUI
import UIKit

enum Haptics {
    static func tick() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func send() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    static func firstWord() {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.7)
    }

    static func warning() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}

/// Buttons depress under the finger - a quick, springy scale that makes every
/// control feel like a physical key. Apply with `.buttonStyle(.pressable)`.
struct PressableButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.95

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.55), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressableButtonStyle {
    static var pressable: PressableButtonStyle { PressableButtonStyle() }
    /// A deeper press for large cards.
    static var pressableCard: PressableButtonStyle { PressableButtonStyle(scale: 0.97) }
}

extension View {
    /// The letterpress shadow: cards sit ON the paper, barely.
    func letterpress() -> some View {
        shadow(color: Color.black.opacity(0.06), radius: 1.5, x: 0, y: 1)
    }
}
