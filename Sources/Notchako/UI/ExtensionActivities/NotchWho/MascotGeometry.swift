import CoreGraphics
import SwiftUI

/// The mascot is drawn on a normalized 64×64 unit canvas and scaled proportionally,
/// so a 32pt render has ~3pt strokes. Monochrome #FAFAFA on transparent: no outline,
/// shadows, glow or gradients.
enum MascotGeometry {
    static let canvas: CGFloat = 64
    static let strokeUnits: CGFloat = 6
    static let foreground = Color(red: 250 / 255, green: 250 / 255, blue: 250 / 255)
    /// Electric green, used only for the post-success sparkle.
    static let sparkleColor = Color(red: 0.22, green: 1, blue: 0.45)

    static func scale(for size: CGFloat) -> CGFloat { size / canvas }
    static func strokeWidth(for size: CGFloat) -> CGFloat { strokeUnits * scale(for: size) }
    static func strokeStyle(for size: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: strokeWidth(for: size), lineCap: .round, lineJoin: .round)
    }

    /// Maps the unit canvas into the largest centered square inside `rect`.
    static func transform(into rect: CGRect) -> CGAffineTransform {
        let side = min(rect.width, rect.height)
        let scale = side / canvas
        return CGAffineTransform(translationX: rect.midX - side / 2, y: rect.midY - side / 2).scaledBy(x: scale, y: scale)
    }

    // MARK: - Minimal SVG path support (absolute M, L, H, V, Q, Z only)

    enum Command: Equatable, Sendable {
        case move(CGPoint), line(CGPoint), quad(CGPoint, control: CGPoint), close
    }

    static func parse(_ svg: String) -> [Command] {
        var tokens: [String] = []
        var number = ""
        func flush() { if !number.isEmpty { tokens.append(number); number = "" } }
        for character in svg {
            if character.isLetter { flush(); tokens.append(String(character)) }
            else if character == " " || character == "," { flush() }
            else if character == "-" { flush(); number = "-" }
            else { number.append(character) }
        }
        flush()

        var commands: [Command] = []
        var index = 0, op = "", current = CGPoint.zero, start = CGPoint.zero
        func value() -> CGFloat? {
            guard index < tokens.count, let number = Double(tokens[index]) else { return nil }
            index += 1
            return CGFloat(number)
        }
        while index < tokens.count {
            if tokens[index].first?.isLetter == true { op = tokens[index]; index += 1 }
            switch op {
            case "M":
                guard let x = value(), let y = value() else { return commands }
                current = CGPoint(x: x, y: y); start = current
                commands.append(.move(current))
                op = "L"   // SVG: extra coordinate pairs after M are implicit line-tos
            case "L":
                guard let x = value(), let y = value() else { return commands }
                current = CGPoint(x: x, y: y); commands.append(.line(current))
            case "H":
                guard let x = value() else { return commands }
                current.x = x; commands.append(.line(current))
            case "V":
                guard let y = value() else { return commands }
                current.y = y; commands.append(.line(current))
            case "Q":
                guard let cx = value(), let cy = value(), let x = value(), let y = value() else { return commands }
                current = CGPoint(x: x, y: y)
                commands.append(.quad(current, control: CGPoint(x: cx, y: cy)))
            case "Z":
                commands.append(.close); current = start; op = ""
            default:
                return commands   // unsupported or malformed input: stop rather than guess
            }
        }
        return commands
    }

    /// Path in unit-canvas coordinates.
    static func path(_ commands: [Command]) -> Path {
        var path = Path()
        for command in commands {
            switch command {
            case .move(let point): path.move(to: point)
            case .line(let point): path.addLine(to: point)
            case .quad(let point, let control): path.addQuadCurve(to: point, control: control)
            case .close: path.closeSubpath()
            }
        }
        return path
    }

    static func path(_ svg: String) -> Path { path(parse(svg)) }
}
