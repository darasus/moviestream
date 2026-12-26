import SwiftUI

/// The pull scrubs one continuous playhead. After lift, integrate a velocity
/// that starts at the finger's speed and decays toward the looping speed.
private struct FilmMotion {
    static let threshold = 98.0
    static let restingHeight = 111.0
    static let rate = 0.012

    let started = Date()
    let distance: Double
    let velocity: Double

    func playhead(at date: Date) -> Double {
        let t = max(0, date.timeIntervalSince(started))
        let cruise = 1.12
        let decay = 0.135
        let speed = min(1100, max(-1100, velocity)) * Self.rate
        return distance * Self.rate + cruise * t + (speed - cruise) * decay * (1 - exp(-t / decay))
    }

    static func height(_ distance: Double) -> Double {
        guard distance > threshold else { return distance }
        return threshold + 68 * (1 - exp(-(distance - threshold) / 68))
    }
}

struct FilmstripScrollView<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var dragging = false
    @State private var top: CGFloat = 0
    @State private var origin: CGFloat?
    @State private var distance: CGFloat = 0
    @State private var flight: FilmMotion?
    @State private var success: Bool?
    @State private var height: CGFloat = 0
    @Namespace private var viewport

    let refresh: () async -> Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            // Compensate for the system rubber band only while drawing our own pull.
            // Measure outside the offset so this never feeds back into the gesture.
            content()
                .offset(y: height > 0 ? height - max(0, top) : 0)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    max(-1, proxy.frame(in: .named(viewport)).minY)
                } action: { top = $0 }
        }
        .coordinateSpace(name: viewport)
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollDismissesKeyboard(.interactively)
        .simultaneousGesture(pull)
        .onChange(of: dragging) {
            if !dragging {
                origin = nil
                if flight == nil && height > 0 { reset() }
            }
        }
        .overlay(alignment: .top) {
            if height > 0 {
                indicator.frame(height: height).clipped().allowsHitTesting(false)
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: distance >= FilmMotion.threshold) { _, ready in ready }
        .task(id: flight?.started) {
            guard let flight else { return }
            let updated = await refresh()
            // Give fast LAN responses time to show the release without delaying the fetch.
            let remaining = 0.55 + flight.started.timeIntervalSinceNow
            if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { success = updated }
            try? await Task.sleep(for: .milliseconds(620))
            guard !Task.isCancelled else { return }
            reset()
        }
        .onDisappear {
            flight = nil
            success = nil
            height = 0
            distance = 0
            origin = nil
        }
    }

    private var pull: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { value in
                guard flight == nil else { return }
                let delta = value.translation.height
                guard top >= 0, delta > 0, delta > abs(value.translation.width) else {
                    origin = nil
                    distance = 0
                    height = 0
                    return
                }
                // A gesture can reach the top after scrolling through the library.
                if origin == nil { origin = max(0, delta - max(10, top * 2)) }
                distance = max(0, delta - (origin ?? 0))
                height = FilmMotion.height(distance)
            }
            .onEnded { value in
                origin = nil
                guard flight == nil else { return }
                guard distance > 0 else { return }
                guard distance >= FilmMotion.threshold else { reset(); return }
                flight = FilmMotion(distance: distance, velocity: value.velocity.height)
                withAnimation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.16)) {
                    height = FilmMotion.restingHeight
                }
            }
    }

    private func reset() {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) {
            height = 0
            distance = 0
        }
        flight = nil
        success = nil
    }

    private var message: String {
        if let success { return success ? "Library updated" : "Refresh failed" }
        if flight != nil { return "Refreshing library…" }
        return distance >= FilmMotion.threshold ? "Release to refresh" : "Pull to refresh"
    }

    private var indicator: some View {
        let progress = min(1, distance / FilmMotion.threshold)
        return ZStack {
            if !reduceMotion {
                TimelineView(.animation(paused: flight == nil)) { clock in
                    let time = flight?.playhead(at: clock.date) ?? distance * FilmMotion.rate
                    Filmstrip(time: time, progress: progress)
                        .frame(maxWidth: 430).frame(height: 84)
                        .mask(LinearGradient(stops: [
                            .init(color: .clear, location: 0), .init(color: .white, location: 0.11),
                            .init(color: .white, location: 0.89), .init(color: .clear, location: 1)
                        ], startPoint: .leading, endPoint: .trailing))
                }
                .scaleEffect(x: success == nil ? 1 : 0.1, y: 1)
                .opacity(success == nil ? 1 : 0)
            }
            if let success {
                Image(systemName: success ? "checkmark" : "exclamationmark.triangle")
                    .font(.largeTitle.bold()).foregroundStyle(success ? Color.cyan : .orange)
                    .transition(.scale.combined(with: .opacity))
            } else {
                MovieStreamMark().frame(width: 46, height: 46)
                    .scaleEffect(0.52 + 0.48 * progress)
                    .shadow(color: .purple.opacity(0.55), radius: 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .offset(y: -10 * progress)
        .overlay(alignment: .bottom) {
            Text(message).font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                .padding(.bottom, 5).opacity(min(1, max(0, (height - 62) / 16)))
                .accessibilityIdentifier("library-refresh")
        }
    }
}

private struct Filmstrip: View {
    let time: Double
    let progress: Double

    var body: some View {
        Canvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2)
            for side in [-1.0, 1.0] {
                var wing = context
                wing.scaleBy(x: side, y: 1)
                draw(&wing, width: size.width / 2, side: side)
            }
        }.accessibilityHidden(true)
    }

    private func draw(_ context: inout GraphicsContext, width: Double, side: Double) {
        let phase = time * 3.4
        guard width > 28 else { return }
        let start = 22.0
        let end = start + (width - start) * (1 - pow(1 - progress, 1.32))
        guard end > start else { return }
        let colors: [Color] = side < 0 ? [.purple, .blue, .cyan, .blue] : [.purple, .pink, .orange, .pink]
        let ink = GraphicsContext.Shading.linearGradient(Gradient(colors: colors),
            startPoint: CGPoint(x: start, y: 0), endPoint: CGPoint(x: width, y: 0))
        func point(_ x: Double, _ edge: Double) -> CGPoint {
            let taper = min(1, max(0, (x - start) / 38))
            let wave = 11 * sin((x - 30) * 0.044 - phase) + 5 * sin(x * 0.021 + phase * 0.65)
            let thickness = 6 + 8 * sin(x / width * .pi) + 3 * sin(x * 0.056 - phase + 0.9)
            return CGPoint(x: x, y: (side * wave + edge * thickness) * taper * progress)
        }
        func band(_ a: Double, _ b: Double, _ edge: Double) -> Path {
            Path { path in
                path.move(to: point(a, -edge))
                for x in stride(from: a, to: b, by: 3) { path.addLine(to: point(x, -edge)) }
                path.addLine(to: point(b, -edge))
                for x in stride(from: b, to: a, by: -3) { path.addLine(to: point(x, edge)) }
                path.addLine(to: point(a, edge))
                path.closeSubpath()
            }
        }
        context.opacity = progress
        let strip = band(start, end, 1)
        var glow = context
        glow.addFilter(.shadow(color: colors[1], radius: 6))
        glow.stroke(strip, with: ink, lineWidth: 1.3)
        context.opacity = 0.35 * progress
        context.fill(strip, with: ink)
        context.stroke(band(start, end, 1.3), with: ink, lineWidth: 0.6)
        let shift = (time * side * 62).truncatingRemainder(dividingBy: 32)
        for x in stride(from: shift - 32, to: end, by: 32) {
            guard x + 30 > start else { continue }
            let frame = band(max(start, x), min(x + 30, end), 0.62)
            context.fill(frame, with: ink)
            context.stroke(frame, with: .color(.white), lineWidth: 0.7)
            for hole in 0..<5 {
                let position = x + Double(hole) * 6.4
                guard position > 32, position < end - 2 else { continue }
                for edge in [-0.82, 0.82] {
                    let p = point(position, edge)
                    context.fill(Path(CGRect(x: p.x - 1.5, y: p.y - 0.8, width: 3, height: 1.6)), with: .color(.white))
                }
            }
        }
        for i in 1...28 {
            let seed = Double(i)
            let x = 28 + (seed * 71.79 + time * side * 28 + 2010).truncatingRemainder(dividingBy: width - 28)
            guard x < end else { continue }
            let y = sin(seed * 342.3) * 33 + cos(seed + phase) * 4
            let radius = i.isMultiple(of: 6) ? 1.4 : 0.8
            context.opacity = (0.6 + 0.35 * sin(seed * 3 + phase)) * progress
            context.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius,
                                               width: 2 * radius, height: 2 * radius)), with: ink)
        }
    }
}
