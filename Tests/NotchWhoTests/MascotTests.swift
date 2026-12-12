import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import NotchWho

@MainActor
struct MascotTests {
    private let rect = CGRect(x: 0, y: 0, width: 64, height: 64)

    @Test func parsesSupportedSVGCommands() {
        let commands = MascotGeometry.parse("M17 7 H13 Q7 7 7 13 V17")
        #expect(commands == [
            .move(CGPoint(x: 17, y: 7)), .line(CGPoint(x: 13, y: 7)),
            .quad(CGPoint(x: 7, y: 13), control: CGPoint(x: 7, y: 7)), .line(CGPoint(x: 7, y: 17)),
        ])
        #expect(MascotGeometry.parse(MascotSunglassesShape.svg).last == .close)
        #expect(MascotGeometry.parse("M1 2 X 3").count == 1)   // unsupported input stops, never guesses
    }

    @Test func strokeWidthAndGeometryScaleWithSize() {
        #expect(MascotGeometry.strokeWidth(for: 32) == 3)
        #expect(MascotGeometry.strokeWidth(for: 64) == 6)
        #expect(MascotGeometry.strokeWidth(for: 128) == 12)
        let small = MascotBracketsShape().path(in: CGRect(x: 0, y: 0, width: 32, height: 32)).boundingRect
        let large = MascotBracketsShape().path(in: CGRect(x: 0, y: 0, width: 128, height: 128)).boundingRect
        #expect(abs(small.minX - 3.5) < 0.001 && abs(small.maxX - 28.5) < 0.001)
        #expect(abs(large.width - small.width * 4) < 0.001)
        // Non-square rects center the square canvas.
        let wide = MascotBracketsShape().path(in: CGRect(x: 0, y: 0, width: 128, height: 64)).boundingRect
        #expect(abs(wide.midX - 64) < 0.001 && abs(wide.midY - 32) < 0.001)
    }

    @Test func strokeConversionPreservesShapes() {
        let line = StrokePoints(svg: "M22 26 V33").points
        #expect(line.first == CGPoint(x: 22, y: 26) && line.last == CGPoint(x: 22, y: 33))
        #expect(line.allSatisfy { $0.x == 22 })
        let chevron = StrokePoints(svg: "M38 25 L46 30 L38 35").points
        #expect(chevron[2] == CGPoint(x: 46, y: 30))
        // Quadratic split keeps the original curve's midpoint (t = 0.5).
        let curve = StrokePoints(svg: "M17 32 Q22 21 27 32").points
        #expect(curve[2] == CGPoint(x: 22, y: 26.5))
    }

    @Test func everyExpressionDrawsExceptHidden() {
        for expression in MascotExpression.allCases {
            let paths = MascotPose(expression: expression, sparkle: true).visiblePaths(in: rect)
            if expression == .hidden {
                #expect(paths.isEmpty)
            } else {
                #expect(!paths.isEmpty, "\(expression) drew nothing")
                for path in paths {
                    let bounds = path.boundingRect
                    #expect(rect.insetBy(dx: -0.5, dy: -0.5).contains(bounds), "\(expression) leaves the canvas")
                }
            }
        }
        let cool = MascotPose(expression: .cool, sparkle: true)
        #expect(cool.eyes == 0 && cool.brackets == 0 && cool.sunglasses == 1 && cool.sparkle == 1)
        #expect(MascotPose(expression: .recognized).mouthFill == 1)
    }

    @Test func animatableInterpolationHitsEndpoints() {
        let from = MascotEyesShape(left: MascotEyes.strokes(for: .searching).left, right: MascotEyes.strokes(for: .searching).right)
        let to = MascotEyesShape(left: MascotEyes.strokes(for: .winking).left, right: MascotEyes.strokes(for: .winking).right)
        func interpolated(_ t: Double) -> MascotEyesShape {
            var delta = to.animatableData - from.animatableData
            delta.scale(by: t)
            var shape = from
            shape.animatableData = from.animatableData + delta
            return shape
        }
        #expect(interpolated(0).path(in: rect) == from.path(in: rect))
        #expect(interpolated(1).path(in: rect) == to.path(in: rect))
        let midway = interpolated(0.5).right.points[2]
        #expect(midway == CGPoint(x: 44, y: 30))   // halfway between (42, 30) and (46, 30)

        var mouth = MascotMouthShape(stroke: MascotMouth.shape(for: .searching).stroke)
        let target = MascotMouth.shape(for: .cool).stroke
        mouth.animatableData = target
        #expect(mouth.stroke == target)
        #expect(StrokePoints.zero.magnitudeSquared == 0)
    }

    @Test func successSequenceFiresOnlyOnRecognizedToWelcome() {
        #expect(MascotMotion.cue(from: .recognized, to: .welcome) == .successSequence)
        #expect(MascotMotion.cue(from: .verifying, to: .welcome) == nil)
        #expect(MascotMotion.cue(from: .welcome, to: .welcome) == nil)
        #expect(MascotMotion.cue(from: .recognized, to: .idle) == nil)
        #expect(MascotMotion.cue(from: nil, to: .welcome) == nil)
        #expect(MascotMotion.cue(from: .unrecognized, to: .retry) == .shake)
        #expect(MascotMotion.cue(from: .retry, to: .retry) == nil)

        let steps = MascotMotion.successSteps(from: MascotPose(expression: .recognized),
                                              to: MascotPose(expression: .cool, phase: .welcome, sparkle: true))
        #expect(steps.count == 4)
        #expect(steps.last?.pose.sparkle == 1 && steps[2].pose.sparkle == 0 && steps[2].pose.sunglasses == 1)
    }

    @Test func glanceRunsOnlyWhileLooking() {
        #expect(MascotMotion.glances(in: .searching))
        #expect(MascotMotion.glances(in: .livenessChallenge(.left)))
        for phase: NotchWhoPhase? in [nil, .idle, .verifying, .welcome, .timeout, .faceDetected] {
            #expect(!MascotMotion.glances(in: phase))
        }
        #expect(MascotPose(expression: .searching, phase: .livenessChallenge(.left)).gaze.width < 0)
        #expect(MascotPose(expression: .searching, phase: .livenessChallenge(.up)).gaze.height < 0)
        #expect(MascotMotion.glancePlan(for: .livenessChallenge(.right)).vector.width > 0)
    }

    @Test func contentWidthGrowsWithMessage() {
        let phases: [NotchWhoPhase] = [.idle, .welcome, .searching, .poorLighting, .authenticationFallback]
        let sorted = phases.sorted { $0.message.count < $1.message.count }
        let widths = sorted.map(NotchWhoActivityView.contentWidth(for:))
        #expect(zip(widths, widths.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(widths.first! > NotchWhoActivityView.mascotSize)   // label alone still fits
        #expect(NotchWhoActivityView.contentHeight == 52)
    }

    /// Renders every expression. Set NOTCHWHO_MASCOT_RENDER_DIR to also write PNGs.
    @Test func rendersEveryExpression() throws {
        let directory = ProcessInfo.processInfo.environment["NOTCHWHO_MASCOT_RENDER_DIR"].map(URL.init(fileURLWithPath:))
        if let directory { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        for size: CGFloat in [32, 128] {
            let images = MascotGallery.renderAll(size: size, background: .black)
            #expect(images.count == MascotExpression.allCases.count)
            guard let directory else { continue }
            for (expression, image) in images {
                try write(image, to: directory.appendingPathComponent("\(expression.rawValue)-\(Int(size)).png"))
            }
        }
        if let directory {
            let row = HStack(spacing: 0) {
                ForEach(MascotExpression.allCases) { NotchWhoMascot(expression: $0, size: 64, sparkle: $0 == .cool, entrance: false).padding(12) }
            }.background(.black)
            let renderer = ImageRenderer(content: row)
            renderer.scale = 2
            try write(try #require(renderer.cgImage), to: directory.appendingPathComponent("sheet.png"))
            for phase: NotchWhoPhase in [.searching, .welcome, .poorLighting] {
                let renderer = ImageRenderer(content: NotchWhoActivityView(phase: phase)
                    .frame(width: NotchWhoActivityView.contentWidth(for: phase)).background(.black))
                renderer.scale = 2
                try write(try #require(renderer.cgImage), to: directory.appendingPathComponent("activity-\(phase.message.count).png"))
            }
        }
    }

    private func write(_ image: CGImage, to url: URL) throws {
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}
