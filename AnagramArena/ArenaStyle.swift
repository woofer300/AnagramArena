import SwiftUI

enum Ink {
    static let deep = Color.arenaNight
    static let surface = Color(red: 0.084, green: 0.206, blue: 0.223)
    static let edge = Color(red: 0.22, green: 0.35, blue: 0.36)
    static let ivory = Color(red: 1, green: 0.98, blue: 0.92)
    static let secondary = Color(red: 0.69, green: 0.79, blue: 0.78)
    static let mint = Color(red: 0.42, green: 0.91, blue: 0.78)
    static let lime = Color.accentColor
    static let coral = Color(red: 1, green: 0.58, blue: 0.46)
}

extension Font {
    static func arena(_ size: CGFloat) -> Font {
        .custom("AvenirNext-DemiBold", fixedSize: size)
    }

    static func arenaBold(_ size: CGFloat) -> Font {
        .custom("AvenirNext-Bold", fixedSize: size)
    }

    static func numerals(_ size: CGFloat, weight: Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }
}

struct ArenaBackdrop: View {
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                LinearGradient(colors: [Ink.surface, Ink.deep, Color(red: 0.02, green: 0.075, blue: 0.09)],
                               startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Ink.mint.opacity(0.13), .clear],
                               center: UnitPoint(x: 0.5, y: 0.24),
                               startRadius: 0, endRadius: geometry.size.height * 0.42)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

struct TrackLines: View {
    var body: some View {
        Canvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.rotate(by: .degrees(-14))
            for lane in 0...4 {
                let inset = CGFloat(lane) * 11
                let oval = CGRect(x: -size.width * 0.62, y: -size.width * 0.225,
                                  width: size.width * 1.24, height: size.width * 0.45)
                    .insetBy(dx: -inset, dy: -inset)
                let path = Path(ellipseIn: oval)
                context.stroke(path, with: .color(Ink.mint.opacity(0.115 - Double(lane) * 0.02)),
                               lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

enum KeyTone {
    case dark, ivory, lime, disabled

    var text: Color {
        switch self {
        case .dark: Ink.ivory
        case .ivory, .lime: Ink.deep
        case .disabled: Color(white: 0.73)
        }
    }

    var colors: [Color] {
        switch self {
        case .dark: [Color(red: 0.16, green: 0.29, blue: 0.30), Ink.surface]
        case .ivory: [.white, Ink.ivory]
        case .lime: [Color(red: 0.85, green: 1, blue: 0.48), Ink.lime]
        case .disabled: [Color(red: 0.27, green: 0.32, blue: 0.33), Color(red: 0.21, green: 0.25, blue: 0.26)]
        }
    }

    var edge: Color {
        switch self {
        case .dark: Ink.deep
        case .ivory: Color(red: 0.68, green: 0.73, blue: 0.69)
        case .lime: Color(red: 0.49, green: 0.70, blue: 0.19)
        case .disabled: Color(red: 0.14, green: 0.17, blue: 0.18)
        }
    }
}

struct KeyFace: View {
    let tone: KeyTone
    let radius: CGFloat
    let depth: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(tone.edge)
            shape.fill(LinearGradient(colors: tone.colors, startPoint: .top, endPoint: .bottom))
                .overlay {
                    shape.strokeBorder(.white.opacity(tone == .dark || tone == .disabled ? 0.12 : 0.42))
                }
                .padding(.bottom, depth)
        }
        .shadow(color: .black.opacity(0.22), radius: 2, y: 2)
    }
}

struct KeyStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var tone: KeyTone = .lime
    var height: CGFloat = 64
    var radius: CGFloat = 19
    var depth: CGFloat = 5
    var deferDimming = false

    func makeBody(configuration: Configuration) -> some View {
        let color = isEnabled || deferDimming ? tone : .disabled
        let press = configuration.isPressed ? depth * 0.65 : 0
        configuration.label
            .font(.arenaBold(23))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(color.text)
            .padding(.bottom, depth)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .offset(y: press)
            .background {
                KeyFace(tone: color, radius: radius, depth: depth - press)
                    .padding(.top, press)
            }
            .contentShape(.rect)
    }
}

struct IconKey: View {
    let symbol: String
    let label: String
    var active = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(active ? Ink.ivory : Ink.secondary)
                .frame(width: 40, height: 40)
                .background { Circle().fill(Ink.deep.opacity(0.36)) }
                .overlay(Circle().strokeBorder(.white.opacity(0.12)))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel(label)
        .buttonStyle(.plain)
    }
}

struct ArenaCaption: View {
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            cap
            Text(text.uppercased())
                .font(.arenaBold(14))
                .tracking(2)
                .foregroundStyle(Ink.lime)
            cap.scaleEffect(x: -1)
        }
    }

    private var cap: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Capsule().frame(width: 24, height: 2)
            Capsule().frame(width: 16, height: 2)
        }
        .foregroundStyle(Ink.lime.opacity(0.62))
    }
}
