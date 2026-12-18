import AppKit
import SwiftUI

struct PracticeStepView: View {
    @ObservedObject var model: OnboardingModel
    let exercise: PracticeExercise
    @State private var completed = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 7) {
                Text(exercise.title)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Color.skyInk)
                Text(exercise.capability)
                    .font(.system(size: 15.5))
                    .foregroundStyle(Color.skyInkSecondary)
            }
            .padding(.top, 2)

            Spacer(minLength: 14)

            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.white.opacity(0.92))
                scene
                    .padding(18)
            }
            .frame(width: 900, height: 420)
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.07), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.10), radius: 26, y: 12)

            Spacer(minLength: 14)

            HStack(spacing: 16) {
                HStack(spacing: 8) {
                    Image(systemName: completed ? "checkmark.circle.fill" : "cursorarrow.click.2")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(completed ? Color(red: 0.12, green: 0.65, blue: 0.40) : Color.skyAccent)
                    Text(completed ? "That’s the idea. Give SkyAgent a real task with ⌥Space." : "Preview: click inside the window to see the kind of result SkyAgent produces.")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Color.skyInkSecondary)
                }
                Spacer()
                Button("Continue") {
                    model.advance()
                }
                .buttonStyle(SkyPrimaryButtonStyle(width: 170))
                .disabled(!completed)
                .opacity(completed ? 1 : 0.42)
            }
            .padding(.horizontal, 90)
            .padding(.bottom, 24)
        }
        .onAppear {
            completed = model.isExerciseComplete(exercise.step)
        }
    }

    @ViewBuilder
    private var scene: some View {
        switch exercise.step {
        case .videoSearch:
            VideoSearchScene(completed: completeBinding)
        case .flyerAnnotate:
            FlyerAnnotateScene(completed: completeBinding)
        case .expenseForm:
            ExpenseFormScene(completed: completeBinding)
        case .scheduleMeeting:
            ScheduleMeetingScene(completed: completeBinding)
        case .podcastTrim:
            PodcastTrimScene(completed: completeBinding)
        case .readablePoster:
            ReadablePosterScene(completed: completeBinding)
        case .removeDuplicates:
            RemoveDuplicatesScene(completed: completeBinding)
        default:
            EmptyView()
        }
    }

    private var completeBinding: Binding<Bool> {
        Binding(
            get: { completed },
            set: { newValue in
                guard newValue else { return }
                withAnimation(.spring(response: 0.45, dampingFraction: 0.84)) {
                    completed = true
                }
                model.markExerciseComplete(exercise.step)
            }
        )
    }
}

// MARK: - Shared mock chrome

struct MockToolbar: View {
    let title: String

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 10, height: 10)
                Circle().fill(Color(red: 1.0, green: 0.75, blue: 0.26)).frame(width: 10, height: 10)
                Circle().fill(Color(red: 0.22, green: 0.80, blue: 0.36)).frame(width: 10, height: 10)
            }
            Spacer()
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.skyInkSecondary)
            Spacer()
            Color.clear.frame(width: 42, height: 1)
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(Color(red: 0.955, green: 0.96, blue: 0.975))
    }
}

// MARK: - 1. Video search

struct VideoSearchScene: View {
    @Binding var completed: Bool
    @State private var ink: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            MockToolbar(title: "Video")
            Divider()

            HStack(spacing: 12) {
                Image(systemName: "chevron.left")
                Image(systemName: "chevron.right")
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.skyInkSecondary)
                    Text("how to make a prop plane in blender")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.skyInk)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(Capsule().fill(Color.black.opacity(0.055)))
                Image(systemName: "person.crop.circle")
                    .foregroundStyle(Color.skyInkSecondary)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.skyInkSecondary)
            .padding(.horizontal, 16)
            .frame(height: 46)

            VStack(alignment: .leading, spacing: 10) {
                poster
                    .frame(height: 206)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("How to Make a Prop Plane in Blender – Full Tutorial")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(Color.skyInk)
                            .lineLimit(1)
                        Text("3D Campus · 184K views · 2 weeks ago")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.skyInkSecondary)
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(completed ? Color.skyAccent.opacity(0.07) : Color.clear)
                    )
                    .overlay(alignment: .leading) {
                        Ellipse()
                            .trim(from: 0, to: ink)
                            .stroke(
                                Color(red: 0.13, green: 0.42, blue: 0.98),
                                style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
                            )
                            .frame(width: 486, height: 56)
                            .padding(.leading, -12)
                            .rotationEffect(.degrees(-1.2))
                            .allowsHitTesting(false)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { completed = true }

                    Spacer()

                    HStack(spacing: 8) {
                        actionChip(symbol: "hand.thumbsup", text: "12K")
                        actionChip(symbol: "arrowshape.turn.up.right", text: "Share")
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 6)
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.black.opacity(0.08), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { completed = true }
        .onAppear {
            if completed { ink = 1 }
        }
        .onChange(of: completed) { _, newValue in
            if newValue {
                withAnimation(.easeOut(duration: 0.65)) { ink = 1 }
            }
        }
    }

    private var poster: some View {
        AnimatedVideoPoster()
            .overlay {
                ZStack {
                    Circle().fill(Color.black.opacity(0.32)).frame(width: 46, height: 46)
                    Image(systemName: "play.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .offset(x: 1.5)
                }
            }
    }

    private func actionChip(symbol: String, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
            Text(text)
                .font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(Color.skyInk)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.black.opacity(0.055)))
    }
}

/// Native animated sunset poster for the mock video card. Replaces the
/// bundled stock-photo poster with a looping motion scene (sun, drifting
/// clouds, birds, layered hills and bokeh) that works offline at any size.
struct AnimatedVideoPoster: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                let rect = CGRect(origin: .zero, size: size)
                context.fill(
                    Path(rect),
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.09, green: 0.11, blue: 0.30),
                            Color(red: 0.34, green: 0.23, blue: 0.55),
                            Color(red: 0.86, green: 0.42, blue: 0.46),
                            Color(red: 1.0, green: 0.73, blue: 0.48)
                        ]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )

                // Slow-setting sun with warm bloom.
                let sunX = size.width * 0.69
                let sunY = size.height * 0.58 + sin(t * 0.4) * 4
                let sunRadius = size.height * 0.17
                let bloom = CGRect(
                    x: sunX - sunRadius * 2.6,
                    y: sunY - sunRadius * 2.6,
                    width: sunRadius * 5.2,
                    height: sunRadius * 5.2
                )
                context.fill(
                    Path(ellipseIn: bloom),
                    with: .radialGradient(
                        Gradient(colors: [Color(red: 1, green: 0.86, blue: 0.62).opacity(0.62), .clear]),
                        center: CGPoint(x: sunX, y: sunY),
                        startRadius: 2,
                        endRadius: sunRadius * 2.6
                    )
                )
                let sunRect = CGRect(
                    x: sunX - sunRadius,
                    y: sunY - sunRadius,
                    width: sunRadius * 2,
                    height: sunRadius * 2
                )
                context.fill(Path(ellipseIn: sunRect), with: .color(Color(red: 1, green: 0.91, blue: 0.72).opacity(0.94)))

                // Drifting translucent cloud bands.
                for i in 0..<7 {
                    let width = size.width * (0.16 + CGFloat(i % 3) * 0.07)
                    let height = size.height * (0.045 + CGFloat(i % 2) * 0.02)
                    let speed = 5.0 + Double(i) * 1.8
                    let travel = size.width + width + 160
                    let x = CGFloat((Double(i) * 173 + t * speed).truncatingRemainder(dividingBy: Double(travel))) - width - 80
                    let y = size.height * (0.20 + CGFloat(i % 4) * 0.09) + CGFloat(sin(t * 0.3 + Double(i)) * 4)
                    let cloud = CGRect(x: x, y: y, width: width, height: height)
                    context.fill(Path(roundedRect: cloud, cornerRadius: height / 2), with: .color(.white.opacity(0.10)))
                }

                // Small birds gliding across the sky.
                for i in 0..<4 {
                    let speed = 18.0 + Double(i) * 4.0
                    let bx = CGFloat((t * speed + Double(i) * 230).truncatingRemainder(dividingBy: Double(size.width + 160))) - 80
                    let by = size.height * (0.22 + CGFloat(i % 3) * 0.075) + CGFloat(sin(t * 0.7 + Double(i)) * 5)
                    let flap = CGFloat(sin(t * 3.2 + Double(i) * 1.4)) * size.height * 0.016
                    var bird = Path()
                    bird.move(to: CGPoint(x: bx - 7, y: by - flap))
                    bird.addQuadCurve(to: CGPoint(x: bx, y: by), control: CGPoint(x: bx - 3, y: by - 2))
                    bird.addQuadCurve(to: CGPoint(x: bx + 7, y: by - flap), control: CGPoint(x: bx + 3, y: by - 2))
                    context.stroke(bird, with: .color(Color(red: 0.10, green: 0.09, blue: 0.22).opacity(0.72)), lineWidth: 1.6)
                }

                // Two smooth hill silhouettes.
                func hillPath(base: CGFloat, amplitude: CGFloat, phase: CGFloat) -> Path {
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: size.height))
                    var x: CGFloat = 0
                    while x <= size.width + 8 {
                        let y = size.height * base
                            + sin(x * 0.011 + phase) * size.height * amplitude
                            + cos(x * 0.022 + phase * 0.6) * size.height * amplitude * 0.35
                        path.addLine(to: CGPoint(x: x, y: y))
                        x += 8
                    }
                    path.addLine(to: CGPoint(x: size.width, y: size.height))
                    path.closeSubpath()
                    return path
                }
                context.fill(hillPath(base: 0.78, amplitude: 0.055, phase: 1.1), with: .color(Color(red: 0.16, green: 0.14, blue: 0.34).opacity(0.88)))
                context.fill(hillPath(base: 0.87, amplitude: 0.040, phase: 2.4), with: .color(Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.95)))

                // Floating bokeh particles.
                for i in 0..<12 {
                    let px = (Double((i * 97) % 311) / 311.0) * size.width + sin(t * 0.25 + Double(i)) * 12
                    let py = (Double((i * 53) % 97) / 97.0) * size.height * 0.72 + cos(t * 0.21 + Double(i)) * 8
                    let radius = 1.4 + Double(i % 4) * 0.9
                    let opacity = 0.12 + 0.12 * (0.5 + 0.5 * sin(t * 1.1 + Double(i)))
                    let dot = CGRect(x: px - radius, y: py - radius, width: radius * 2, height: radius * 2)
                    context.fill(Path(ellipseIn: dot), with: .color(.white.opacity(opacity)))
                }
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 5) {
                    ForEach(0..<4, id: \.self) { bar in
                        let h = 5 + CGFloat(abs(sin(t * 3.4 + Double(bar) * 1.1))) * 11
                        Capsule()
                            .fill(Color.white.opacity(0.82))
                            .frame(width: 3, height: h)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Capsule().fill(Color.black.opacity(0.24)))
                .padding(14)
            }
        }
    }
}

// MARK: - 2. Flyer annotate

struct FlyerAnnotateScene: View {
    @Binding var completed: Bool
    @State private var ink: CGFloat = 0

    var body: some View {
        HStack(spacing: 18) {
            VStack(spacing: 0) {
                MockToolbar(title: "Summer Festival Flyer")
                Divider()
                ZStack {
                    Color(red: 0.945, green: 0.95, blue: 0.965)

                    GeometryReader { geo in
                        let w = geo.size.width
                        let h = geo.size.height
                        ZStack(alignment: .topLeading) {
                            Group {
                                if let image = loadImage("SummerFestival@2x", "png") {
                                    Image(nsImage: image)
                                        .resizable()
                                        .interpolation(.high)
                                        .scaledToFit()
                                } else {
                                    RoundedRectangle(cornerRadius: 8).fill(Color.white)
                                }
                            }
                            .frame(width: w, height: h)
                            .shadow(color: Color.black.opacity(0.16), radius: 12, y: 6)

                            Group {
                                anomaly(width: w * 0.27, height: h * 0.085, x: w * 0.48, y: h * 0.43, color: Color(red: 0.94, green: 0.22, blue: 0.22))
                                anomaly(width: w * 0.30, height: h * 0.07, x: w * 0.50, y: h * 0.58, color: Color(red: 0.13, green: 0.42, blue: 0.98))
                                anomaly(width: w * 0.21, height: h * 0.075, x: w * 0.28, y: h * 0.78, color: Color(red: 0.94, green: 0.22, blue: 0.22))
                                anomaly(width: w * 0.19, height: h * 0.07, x: w * 0.72, y: h * 0.78, color: Color(red: 0.13, green: 0.42, blue: 0.98))
                            }
                            .allowsHitTesting(false)
                        }
                    }
                    .aspectRatio(880.0 / 640.0, contentMode: .fit)
                    .padding(18)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.08), lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 12) {
                Text("Markup")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.skyInk)
                HStack(spacing: 10) {
                    colorDot(Color(red: 0.94, green: 0.22, blue: 0.22))
                    colorDot(Color(red: 0.13, green: 0.42, blue: 0.98))
                    colorDot(Color(red: 0.12, green: 0.68, blue: 0.40))
                }
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    checklist("Circle the misspelled title")
                    checklist("Flag the conflicting dates")
                    checklist("Mark the price mismatch")
                }
                Spacer()
                Text(completed ? "4 issues marked" : "Click the flyer to mark it up")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(completed ? Color(red: 0.12, green: 0.65, blue: 0.40) : Color.skyInkSecondary)
            }
            .padding(16)
            .frame(width: 200)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(Color(red: 0.96, green: 0.965, blue: 0.98))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.06), lineWidth: 1)
            )
        }
        .contentShape(Rectangle())
        .onTapGesture { completed = true }
        .onAppear {
            if completed { ink = 1 }
        }
        .onChange(of: completed) { _, newValue in
            if newValue {
                withAnimation(.easeOut(duration: 0.8)) { ink = 1 }
            }
        }
    }

    private func anomaly(width: CGFloat, height: CGFloat, x: CGFloat, y: CGFloat, color: Color) -> some View {
        Ellipse()
            .trim(from: 0, to: ink)
            .stroke(color, style: StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round))
            .frame(width: width, height: height)
            .position(x: x, y: y)
            .rotationEffect(.degrees(-3))
    }

    private func colorDot(_ color: Color) -> some View {
        Circle()
            .fill(color)
            .frame(width: 20, height: 20)
            .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
            .shadow(color: color.opacity(0.3), radius: 4, y: 2)
    }

    private func checklist(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: completed ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(completed ? Color(red: 0.12, green: 0.65, blue: 0.40) : Color.skyInkSecondary.opacity(0.5))
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Color.skyInkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - 3. Expense form

struct ExpenseFormScene: View {
    @Binding var completed: Bool

    var body: some View {
        ZStack {
            Color(red: 0.945, green: 0.95, blue: 0.972)

            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Expense Report")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(Color.skyInk)
                        Text("March 2026 · Design team")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.skyInkSecondary)
                    }
                    Spacer()
                    Text(completed ? "Ready to submit" : "Draft")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(completed ? Color(red: 0.10, green: 0.58, blue: 0.36) : Color.skyInkSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(completed ? Color(red: 0.12, green: 0.65, blue: 0.40).opacity(0.12) : Color.black.opacity(0.06))
                        )
                }

                Divider()

                VStack(spacing: 10) {
                    expenseRow("Merchant", "Blue Bottle Coffee", width: 190)
                    expenseRow("Date", "March 14, 2026", width: 150)
                    expenseRow("Amount", "$18.50", width: 90)
                    expenseRow("Category", "Meals & Entertainment", width: 210)
                    expenseRow("Payment", "Corporate Card •••• 4821", width: 200)
                    expenseRow("Description", "Coffee with the design team", width: 240)
                }

                Spacer(minLength: 0)

                HStack {
                    Text(completed ? "All fields filled from the receipt." : "Click the form to let SkyAgent fill it in.")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.skyInkSecondary)
                    Spacer()
                    HStack(spacing: 6) {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Submit Expense")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        Capsule().fill(completed ? Color.skyAccent : Color.skyAccent.opacity(0.35))
                    )
                }
            }
            .padding(24)
            .frame(width: 560, height: 356)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white)
                    .shadow(color: Color.black.opacity(0.10), radius: 18, y: 8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.06), lineWidth: 1)
            )
        }
        .contentShape(Rectangle())
        .onTapGesture { completed = true }
    }

    private func expenseRow(_ label: String, _ value: String, width: CGFloat) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.skyInkSecondary)
                .frame(width: 92, alignment: .leading)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(red: 0.955, green: 0.962, blue: 0.98))
                    .frame(height: 28)
                Text(value)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.skyInk)
                    .padding(.horizontal, 10)
                    .opacity(completed ? 1 : 0)
                    .offset(y: completed ? 0 : 3)
                if !completed {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.black.opacity(0.08))
                        .frame(width: width * 0.55, height: 8)
                        .padding(.horizontal, 10)
                }
            }
            .frame(height: 28)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 4. Schedule meeting

struct ScheduleMeetingScene: View {
    @Binding var completed: Bool

    private let days = ["Mon", "Tue", "Wed", "Thu", "Fri"]
    private let hours = ["9 AM", "10", "11", "12 PM", "1", "2", "3", "4"]
    /// Busy blocks as (column, start slot, length in slots).
    private let busy: [(Int, Int, Int)] = [
        (0, 0, 3), (0, 8, 2),
        (1, 2, 2), (1, 12, 2),
        (2, 0, 2), (2, 14, 2),
        (3, 4, 2), (3, 10, 3),
        (4, 1, 2), (4, 8, 2), (4, 12, 2)
    ]

    var body: some View {
        VStack(spacing: 0) {
            MockToolbar(title: "Calendar")
            Divider()

            HStack(spacing: 16) {
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Text("March 2026")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.skyInk)
                        Spacer()
                        HStack(spacing: 10) {
                            Text("Week").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.skyAccent)
                            Text("Month").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.skyInkSecondary)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 8)

                    HStack(spacing: 6) {
                        Color.clear.frame(width: 44, height: 1)
                        ForEach(days, id: \.self) { day in
                            Text(day)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(day == "Wed" ? Color.skyAccent : Color.skyInkSecondary)
                                .frame(maxWidth: .infinity)
                        }
                    }

                    HStack(alignment: .top, spacing: 6) {
                        VStack(spacing: 0) {
                            ForEach(hours, id: \.self) { hour in
                                Text(hour)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(Color.skyInkSecondary.opacity(0.75))
                                    .frame(width: 44, height: 32, alignment: .trailing)
                            }
                        }

                        ForEach(0..<5, id: \.self) { column in
                            ZStack(alignment: .top) {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color(red: 0.96, green: 0.965, blue: 0.98))
                                VStack(spacing: 0) {
                                    ForEach(0..<16, id: \.self) { slot in
                                        Rectangle()
                                            .fill(Color.clear)
                                            .frame(height: 16)
                                            .overlay(alignment: .bottom) {
                                                if slot % 2 == 1 {
                                                    Rectangle().fill(Color.black.opacity(0.035)).frame(height: 0.5)
                                                }
                                            }
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                                ForEach(Array(busy.enumerated()), id: \.offset) { _, item in
                                    if item.0 == column {
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(Color(red: 0.82, green: 0.85, blue: 0.92))
                                            .frame(height: CGFloat(item.2) * 16 - 3)
                                            .padding(.horizontal, 3)
                                            .offset(y: CGFloat(item.1) * 16 + 1.5)
                                    }
                                }

                                if completed && column == 2 {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color.skyAccent)
                                        .overlay(
                                            Text("Team sync")
                                                .font(.system(size: 8.5, weight: .semibold))
                                                .foregroundStyle(.white)
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.7)
                                                .padding(.horizontal, 2)
                                        )
                                        .frame(height: 30)
                                        .padding(.horizontal, 2)
                                        .offset(y: 11 * 16 + 2)
                                        .shadow(color: Color.skyAccent.opacity(0.4), radius: 6, y: 3)
                                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                                }
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(height: 256)
                    .padding(.bottom, 8)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 14)
                .padding(.bottom, 4)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.08), lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: 12) {
                    Text("Find a time")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.skyInk)
                    Text("Team offsite planning")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.skyInkSecondary)

                    HStack(spacing: -6) {
                        ForEach(["AL", "MK", "JP", "SR"], id: \.self) { initials in
                            Text(initials)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(Color.skyAccent.opacity(0.85)))
                                .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
                        }
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 8) {
                        infoRow(symbol: "clock", text: "30 minutes")
                        infoRow(symbol: "video", text: "Video call")
                        infoRow(symbol: "person.3", text: "4 attendees")
                    }

                    Spacer()

                    if completed {
                        HStack(spacing: 7) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color(red: 0.12, green: 0.65, blue: 0.40))
                            Text("Wed · 2:30–3:00 PM\nEveryone is free")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Color.skyInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Text("Click the calendar to find a slot when everyone is free.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.skyInkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
                .frame(width: 196)
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .background(Color(red: 0.96, green: 0.965, blue: 0.98))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.06), lineWidth: 1)
                )
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(red: 0.945, green: 0.95, blue: 0.972))
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { completed = true }
    }

    private func infoRow(symbol: String, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.skyInkSecondary)
                .frame(width: 16)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Color.skyInk)
        }
    }
}

// MARK: - 5. Podcast trim

struct PodcastTrimScene: View {
    @Binding var completed: Bool

    private let bars: [CGFloat] = (0..<96).map { index in
        let x = Double(index)
        let base = 0.22 + 0.42 * abs(sin(x * 0.37 + 0.4)) + 0.30 * abs(sin(x * 0.13 + 1.1))
        return min(1.0, max(0.12, base))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "waveform")
                    .foregroundStyle(Color.skyAccent)
                Text("Episode 12 — Untitled")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.skyInk)
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "scissors")
                        .font(.system(size: 10, weight: .semibold))
                    Text(completed ? "Silence trimmed" : "Trim Silence")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(completed ? Color(red: 0.12, green: 0.65, blue: 0.40) : Color.skyAccent))
            }
            .padding(.horizontal, 18)
            .frame(height: 46)
            .background(Color(red: 0.955, green: 0.96, blue: 0.978))
            Divider()

            VStack(spacing: 16) {
                HStack(spacing: 10) {
                    Text("00:00")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.skyInkSecondary)
                    Text(completed ? "0:08.4" : "0:12.2")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.skyInk)
                    Spacer()
                    Text("trim-practice.m4a · 48 kHz")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.skyInkSecondary)
                }

                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(red: 0.965, green: 0.972, blue: 0.99))

                    HStack(alignment: .center, spacing: 2.4) {
                        ForEach(Array(bars.enumerated()), id: \.offset) { index, value in
                            let inSilence = index < 18 || index >= 78
                            let hidden = completed && inSilence
                            Capsule()
                                .fill(barColor(index: index, inSilence: inSilence, hidden: hidden))
                                .frame(width: 3.2, height: max(6, value * 146))
                                .opacity(hidden ? 0.22 : 1)
                                .scaleEffect(y: hidden ? 0.35 : 1, anchor: .center)
                        }
                    }
                    .padding(.horizontal, 18)

                    if completed {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.skyAccent.opacity(0.55), lineWidth: 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.skyAccent.opacity(0.05))
                            )
                            .padding(.horizontal, 122)
                            .padding(.vertical, 20)
                            .transition(.opacity)
                    } else {
                        Rectangle()
                            .fill(Color.skyAccent.opacity(0.55))
                            .frame(width: 1.5)
                            .overlay(alignment: .top) {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(Color.skyAccent)
                                    .frame(width: 9, height: 24)
                                    .offset(y: -18)
                            }
                            .padding(.leading, 92)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(height: 190)

                HStack(spacing: 16) {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(Color.skyAccent)
                            .frame(width: 32, height: 32)
                            .overlay(
                                Image(systemName: "play.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .offset(x: 1)
                            )
                        Text("Trim the silence and save")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.skyInkSecondary)
                    }
                    Spacer()
                    Text(completed ? "00:08 · 2 silence regions removed" : "2 silence regions detected")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(completed ? Color(red: 0.12, green: 0.65, blue: 0.40) : Color.skyInkSecondary)
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.black.opacity(0.08), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { completed = true }
    }

    private func barColor(index: Int, inSilence: Bool, hidden: Bool) -> Color {
        if completed && !inSilence {
            return Color.skyAccent.opacity(0.85)
        }
        if inSilence {
            return Color.skyInkSecondary.opacity(completed ? 0.35 : 0.45)
        }
        return Color(red: 0.45, green: 0.54, blue: 0.72)
    }
}

// MARK: - 6. Readable poster

struct ReadablePosterScene: View {
    @Binding var completed: Bool

    var body: some View {
        HStack(spacing: 26) {
            ZStack {
                Color(red: 0.945, green: 0.95, blue: 0.965)
                poster
                    .frame(width: 330, height: 342)
                    .shadow(color: Color.black.opacity(0.14), radius: 16, y: 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    Image(systemName: "textformat.size")
                        .foregroundStyle(Color.skyAccent)
                    Text("Readability")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.skyInk)
                }

                toggleRow("Larger text", on: completed)
                toggleRow("Shorter lines", on: completed)
                toggleRow("Stronger contrast", on: completed)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Text size")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.skyInkSecondary)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.black.opacity(0.08)).frame(height: 5)
                            Circle()
                                .fill(Color.white)
                                .frame(width: 16, height: 16)
                                .overlay(Circle().strokeBorder(Color.skyAccent, lineWidth: 2))
                                .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                                .offset(x: completed ? geo.size.width - 16 : 0)
                        }
                        .frame(height: 16)
                    }
                    .frame(height: 16)
                }
                .padding(.top, 4)

                Spacer()

                Text(completed ? "This poster is easier to read at a glance." : "Click the poster to make it more readable.")
                    .font(.system(size: 12))
                    .foregroundStyle(completed ? Color(red: 0.12, green: 0.65, blue: 0.40) : Color.skyInkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(22)
            .frame(width: 265)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(Color(red: 0.96, green: 0.965, blue: 0.98))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.06), lineWidth: 1)
            )
        }
        .padding(2)
        .contentShape(Rectangle())
        .onTapGesture { completed = true }
    }

    private var poster: some View {
        ZStack {
            LinearGradient(
                colors: completed
                    ? [Color(red: 0.99, green: 0.95, blue: 0.86), Color(red: 0.97, green: 0.86, blue: 0.68)]
                    : [Color(red: 0.94, green: 0.90, blue: 0.82), Color(red: 0.88, green: 0.82, blue: 0.73)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            VStack(alignment: .leading, spacing: completed ? 14 : 6) {
                Text("SUMMER FESTIVAL")
                    .font(.system(size: completed ? 27 : 12, weight: .heavy))
                    .foregroundStyle(completed ? Color(red: 0.16, green: 0.12, blue: 0.08) : Color(red: 0.34, green: 0.30, blue: 0.26))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)

                Rectangle()
                    .fill(Color(red: 0.35, green: 0.25, blue: 0.14).opacity(completed ? 0.55 : 0.25))
                    .frame(height: completed ? 2 : 1)

                if completed {
                    Text("Live music, food & art all weekend")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(red: 0.20, green: 0.15, blue: 0.10))
                    Text("July 12–14 · Riverside Park\nGates open at 11 AM · Tickets $10")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(red: 0.30, green: 0.24, blue: 0.17))
                        .lineSpacing(5)
                } else {
                    Text("Live music, food & art all weekend long, featuring local artists and vendors from across the city")
                        .font(.system(size: 6.5, weight: .regular))
                        .foregroundStyle(Color(red: 0.42, green: 0.37, blue: 0.31))
                        .lineSpacing(1)
                    Text("July 12–14 · Riverside Park · Gates open at 11 AM · Tickets $10 · Rain or shine · Family friendly · Free parking")
                        .font(.system(size: 6, weight: .regular))
                        .foregroundStyle(Color(red: 0.46, green: 0.41, blue: 0.35))
                        .lineSpacing(1)
                    Text("Presented by the Riverside Arts Council in partnership with the Downtown Business Alliance and community volunteers")
                        .font(.system(size: 5.5, weight: .regular))
                        .foregroundStyle(Color(red: 0.50, green: 0.45, blue: 0.39))
                        .lineSpacing(1)
                }

                Spacer()

                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color(red: 0.35, green: 0.25, blue: 0.14).opacity(completed ? 0.18 : 0.12))
                            .frame(width: completed ? 40 : 22, height: completed ? 7 : 4)
                    }
                }
            }
            .padding(completed ? 24 : 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func toggleRow(_ title: String, on: Bool) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.skyInk)
            Spacer()
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule()
                    .fill(on ? Color.skyAccent : Color.black.opacity(0.14))
                    .frame(width: 32, height: 19)
                Circle()
                    .fill(Color.white)
                    .frame(width: 15, height: 15)
                    .padding(2)
                    .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
            }
            .frame(width: 32, height: 19)
        }
    }
}

// MARK: - 7. Remove duplicates

struct RemoveDuplicatesScene: View {
    @Binding var completed: Bool

    struct Charge: Identifiable {
        let id: Int
        let merchant: String
        let date: String
        let amount: String
        let duplicate: Bool
    }

    private let charges: [Charge] = [
        .init(id: 0, merchant: "Blue Bottle Coffee", date: "Mar 14", amount: "$18.50", duplicate: false),
        .init(id: 1, merchant: "Figma", date: "Mar 12", amount: "$15.00", duplicate: false),
        .init(id: 2, merchant: "Blue Bottle Coffee", date: "Mar 14", amount: "$18.50", duplicate: true),
        .init(id: 3, merchant: "Uber", date: "Mar 13", amount: "$24.40", duplicate: false),
        .init(id: 4, merchant: "Figma", date: "Mar 12", amount: "$15.00", duplicate: true),
        .init(id: 5, merchant: "Notion", date: "Mar 10", amount: "$10.00", duplicate: false)
    ]

    var body: some View {
        VStack(spacing: 0) {
            MockToolbar(title: "Card statement — March")
            Divider()

            VStack(spacing: 0) {
                HStack {
                    Text("Recent charges")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.skyInk)
                    Spacer()
                    if completed {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark.circle.fill")
                            Text("2 duplicate charges removed")
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.12, green: 0.65, blue: 0.40))
                        .transition(.opacity)
                    } else {
                        Text("Review for duplicates")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.skyInkSecondary)
                    }
                }
                .padding(.horizontal, 22)
                .frame(height: 44)

                Divider().padding(.horizontal, 22)

                VStack(spacing: 8) {
                    ForEach(charges) { charge in
                        if !(completed && charge.duplicate) {
                            chargeRow(charge)
                                .transition(.asymmetric(
                                    insertion: .opacity,
                                    removal: .move(edge: .top).combined(with: .opacity)
                                ))
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
                .animation(.spring(response: 0.42, dampingFraction: 0.86), value: completed)

                Spacer(minLength: 0)

                Divider().padding(.horizontal, 22)

                HStack {
                    Text(completed ? "4 charges" : "6 charges")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.skyInkSecondary)
                    Spacer()
                    Text(completed ? "$67.90" : "$101.40")
                        .font(.system(size: 17, weight: .bold).monospacedDigit())
                        .foregroundStyle(Color.skyInk)
                        .contentTransition(.numericText())
                }
                .padding(.horizontal, 22)
                .frame(height: 50)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.black.opacity(0.08), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { completed = true }
    }

    private func chargeRow(_ charge: Charge) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.skyAccent.opacity(0.10))
                    .frame(width: 32, height: 32)
                Text(String(charge.merchant.prefix(1)))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.skyAccent)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(charge.merchant)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.skyInk)
                Text(charge.date)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.skyInkSecondary)
            }
            Spacer()
            if charge.duplicate {
                Text("Duplicate")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.86, green: 0.25, blue: 0.22))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color(red: 0.98, green: 0.30, blue: 0.27).opacity(0.10)))
                    .overlay(
                        Capsule().strokeBorder(Color(red: 0.94, green: 0.26, blue: 0.22).opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    )
            }
            Text(charge.amount)
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color.skyInk)
                .frame(width: 66, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(charge.duplicate ? Color(red: 0.98, green: 0.30, blue: 0.27).opacity(0.055) : Color(red: 0.96, green: 0.965, blue: 0.98))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    charge.duplicate ? Color(red: 0.94, green: 0.26, blue: 0.22).opacity(0.30) : Color.clear,
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                )
        )
    }
}

// MARK: - Helpers

func loadImage(_ name: String, _ ext: String) -> NSImage? {
    guard let url = SkyResources.url(name, ext) else { return nil }
    return NSImage(contentsOf: url)
}
