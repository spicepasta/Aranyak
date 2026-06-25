//
//  VoiceMicButton.swift
//  Aranyak
//
//  The mic affordance for voice input. A calm pulsing ring radiates while
//  recording so the listening state reads at a glance.
//

import SwiftUI

struct VoiceMicButton: View {
    let isRecording: Bool
    var size: CGFloat = 56
    var action: () -> Void

    @State private var pulse = false

    var body: some View {
        Button(action: action) {
            ZStack {
                if isRecording {
                    Circle()
                        .fill(Color.accentColor.opacity(0.22))
                        .frame(width: size, height: size)
                        .scaleEffect(pulse ? 1.7 : 1.0)
                        .opacity(pulse ? 0 : 0.7)
                }

                Circle()
                    .fill(isRecording ? Color.red : Color.accentColor)
                    .frame(width: size, height: size)
                    .shadow(color: (isRecording ? Color.red : Color.accentColor).opacity(0.35),
                            radius: 8, y: 3)

                Image(systemName: isRecording ? "stop.fill" : "mic.fill")
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .animation(isRecording ? .easeOut(duration: 1.1).repeatForever(autoreverses: false) : .default,
                   value: pulse)
        .onChange(of: isRecording) { _, recording in
            pulse = recording
        }
        .onAppear { pulse = isRecording }
    }
}
