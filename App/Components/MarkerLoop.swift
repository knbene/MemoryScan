import MemoryScanCore
import SwiftUI

/// Kreis wie mit dem Fettstift auf einem Kontaktbogen: leicht unrund, das Ende läuft über den Anfang hinaus.
nonisolated struct MarkerLoop: Shape {
    var progress = 1.0

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let steps = 72
        let turns = 1.12
        var path = Path()
        for step in 0...Int(Double(steps) * max(0, min(1, progress))) {
            let t = Double(step) / Double(steps)
            let angle = -2.2 + t * turns * 2 * .pi
            // Der Radius wandert langsam nach außen und schwankt ein wenig.
            let wobble = 1 + 0.035 * sin(angle * 2 + 0.6) + 0.07 * (t - 0.5)
            let point = CGPoint(x: rect.midX + rect.width / 2 * wobble * cos(angle),
                                y: rect.midY + rect.height / 2 * wobble * sin(angle))
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

/// Zeichnet Markierungen über ein Bild. Das gesuchte Gesicht bekommt den Fettstiftkreis, andere nur einen feinen Rahmen.
struct FaceMarkers: View {
    struct Marker: Identifiable, Equatable {
        let id: Int
        let box: CGRect
        let outcome: Outcome
        let isPrimary: Bool
    }

    let markers: [Marker]
    @State private var drawn = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            ForEach(markers) { marker in
                let frame = CGRect(x: marker.box.minX * proxy.size.width, y: marker.box.minY * proxy.size.height,
                                   width: marker.box.width * proxy.size.width, height: marker.box.height * proxy.size.height)
                Group {
                    if marker.isPrimary {
                        let line = max(2.5, min(7, frame.width * 0.045))
                        MarkerLoop(progress: drawn ? 1 : 0)
                            .stroke(marker.outcome.color, style: StrokeStyle(
                                lineWidth: line, lineCap: .round, lineJoin: .round,
                                dash: marker.outcome == .uncertain ? [line * 2.6, line * 2.2] : []))
                            .shadow(color: .black.opacity(0.35), radius: 1.5)
                            .padding(-frame.width * 0.18)
                    } else {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(.white.opacity(0.75), lineWidth: 1)
                            .shadow(color: .black.opacity(0.4), radius: 1)
                    }
                }
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.45)) { drawn = true }
        }
    }
}
