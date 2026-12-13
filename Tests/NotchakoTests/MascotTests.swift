#if NOTCHWHO_EXTENSION
import CoreGraphics
import Foundation
import ImageIO
import NotchWhoContract
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Notchako

/// The NotchWho mascot, drawn by Notchako from phases the companion reports.
@MainActor
struct MascotTests {
    private let rect = CGRect(x: 0, y: 0, width: 64, height: 64)

    /// The approved design: four thick, softly rounded corner brackets.
    @Test func bracketsAreTheApprovedCorners() {
        #expect(MascotBracketsShape.svg == [
            "M17 7 H13 Q7 7 7 13 V17",
            "M47 7 H51 Q57 7 57 13 V17",
            "M57 47 V51 Q57 57 51 57 H47",
            "M17 57 H13 Q7 57 7 51 V47",
        ])
        let bounds = MascotBracketsShape().path(in: rect).boundingRect
        #expect(bounds == CGRect(x: 7, y: 7, width: 50, height: 50))
        // Four separate pieces, each short: no side arcs and no closed frame.
        let pieces = MascotBracketsShape.svg.map { MascotGeometry.path($0).boundingRect }
        #expect(pieces.allSatisfy { $0.width == 10 && $0.height == 10 })
        #expect(MascotGeometry.strokeUnits == 6)
        let style = MascotGeometry.strokeStyle(for: 64)
        #expect(style.lineCap == .round && style.lineJoin == .round && style.lineWidth == 6)
    }

    /// Every face uses the approved eye and mouth paths.
    @Test func expressionsUseTheApprovedPaths() {
        func eyes(_ e: MascotExpression) -> [[CGPoint]] {
            let s = MascotEyes.strokes(for: e)
            return [s.left.points, s.right.points]
        }
        func pair(_ l: String, _ r: String) -> [[CGPoint]] { [StrokePoints(svg: l).points, StrokePoints(svg: r).points] }
        #expect(eyes(.searching) == pair("M22 26 V33", "M42 26 V33"))
        #expect(eyes(.thinking) == pair("M18 29 H26", "M38 25 H46"))
        #expect(eyes(.recognized) == pair("M17 32 Q22 21 27 32", "M37 32 Q42 21 47 32"))
        #expect(eyes(.confused) == pair("M22 24 V32", "M38 29 L46 25"))
        #expect(eyes(.sleepy) == pair("M18 29 Q22 33 26 29", "M38 29 Q42 33 46 29"))
        #expect(eyes(.winking) == pair("M22 25 V33", "M38 25 L46 30 L38 35"))

        func mouth(_ e: MascotExpression) -> (points: [CGPoint], filled: Bool) {
            let m = MascotMouth.shape(for: e)
            return (m.stroke.points, m.filled)
        }
        #expect(mouth(.searching) == (StrokePoints(svg: "M27 43 Q32 47 37 43").points, false))
        #expect(mouth(.thinking) == (StrokePoints(svg: "M29 43 H35").points, false))
        #expect(mouth(.recognized) == (StrokePoints(svg: "M24 41 Q32 53 40 41").points, true))
        #expect(mouth(.confused) == (StrokePoints(svg: "M26 45 Q32 39 38 45").points, false))
        #expect(mouth(.sleepy) == (StrokePoints(svg: "M29 43 Q32 46 35 43").points, false))
        #expect(mouth(.winking) == (StrokePoints(svg: "M24 41 Q32 50 40 41").points, false))
        #expect(mouth(.cool) == (StrokePoints(svg: "M23 47 Q35 56 44 44").points, false))

        #expect(MascotSunglassesShape.svg ==
            "M6 19 Q6 15 12 15 H52 Q58 15 58 19 V27 Q58 37 48 37 H43 Q35 37 34 28 H30 Q29 37 21 37 H16 Q6 37 6 27 Z")
        // Welcome: sunglasses and smirk replace the eyes and the brackets.
        let cool = MascotPose(expression: .cool, phase: .welcome, sparkle: true)
        #expect(cool.eyes == 0 && cool.brackets == 0 && cool.sunglasses == 1 && cool.mouthStroke == 1)
    }

    @Test func phasesMapToTheSameFacesAsBefore() {
        let table: [(NotchWhoPhase, MascotExpression)] = [
            (.idle, .hidden), (.initializing, .sleepy), (.searching, .searching), (.livenessChallenge(.up), .searching),
            (.faceDetected, .attentive), (.verifying, .thinking), (.recognized, .recognized), (.welcome, .cool),
            (.unrecognized, .confused), (.retry, .confused), (.poorLighting, .squint), (.timeout, .sleepy),
            (.cameraUnavailable, .neutral), (.authenticationFallback, .neutral),
        ]
        for (phase, expression) in table { #expect(phase.expression == expression, "\(phase)") }
    }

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
        #expect(midway == CGPoint(x: 44, y: 29.75))   // halfway between (42, 29.5) and (46, 30)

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

    /// Renders every expression offscreen. Set NOTCHAKO_MASCOT_RENDER_DIR to also write PNGs.
    @Test func rendersEveryExpression() throws {
        let directory = ProcessInfo.processInfo.environment["NOTCHAKO_MASCOT_RENDER_DIR"].map(URL.init(fileURLWithPath:))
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
#endif
