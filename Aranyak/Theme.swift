//
//  Theme.swift
//  Aranyak
//
//  The forest palette - Aranyak is the forest of the mind, and every surface
//  carries that: pine and moss greens for actions, fog-over-moss backgrounds,
//  paper-warm cards, and a deep canopy dark mode. Views take these semantic
//  tokens (canopy / surface / forestFloor / hairline), never raw hex or
//  system greys, so the aesthetic stays coherent as screens are added.
//
//  The brand accent (deep pine light / moss dark) lives in the asset catalog
//  as AccentColor, so `Color.accentColor` and tinted controls match for free.
//

import SwiftUI
import UIKit

enum Theme {
    /// Deep pine - the primary brand green. Filled controls, the user's
    /// chat bubble, selected states.
    static let canopy = Color(light: UIColor(red: 0.184, green: 0.420, blue: 0.271, alpha: 1),   // #2F6B45
                              dark: UIColor(red: 0.243, green: 0.478, blue: 0.322, alpha: 1))    // #3E7A52

    /// Fresh moss - a lighter green for secondary emphasis (streaks, live
    /// indicators, small highlights).
    static let moss = Color(light: UIColor(red: 0.357, green: 0.588, blue: 0.435, alpha: 1),     // #5B966F
                            dark: UIColor(red: 0.498, green: 0.710, blue: 0.557, alpha: 1))      // #7FB58E

    /// The app background - fog over the forest floor. A quiet green-warm
    /// off-white in light mode; near-black canopy green in dark mode.
    static let forestFloor = Color(light: UIColor(red: 0.937, green: 0.953, blue: 0.925, alpha: 1), // #EFF3EC
                                   dark: UIColor(red: 0.055, green: 0.078, blue: 0.059, alpha: 1))  // #0E140F

    /// Card / bubble / composer surface - warm paper on the floor.
    static let surface = Color(light: UIColor(red: 0.984, green: 0.988, blue: 0.980, alpha: 1),  // #FBFCFA
                               dark: UIColor(red: 0.106, green: 0.137, blue: 0.110, alpha: 1))   // #1B231C

    /// Hairline strokes and quiet fills (card borders, toggle tracks).
    static let hairline = Color(light: UIColor(red: 0.863, green: 0.894, blue: 0.851, alpha: 1), // #DCE4D9
                                dark: UIColor(red: 0.173, green: 0.212, blue: 0.176, alpha: 1))  // #2C362D

    /// Subtle green-tinted fill for chips and soft buttons (fern under the
    /// canopy). Derived from the accent so light/dark track automatically.
    static let fern = Color.accentColor.opacity(0.12)
}

private extension Color {
    /// A dynamic color that resolves per appearance, so every token carries
    /// its own light and dark story without views branching on color scheme.
    init(light: UIColor, dark: UIColor) {
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }
}
