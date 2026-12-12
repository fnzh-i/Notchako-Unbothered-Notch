import AppKit
import CoreVideo
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
import Vision
@testable import NotchWho

/// QA-only micro-benchmarks and static renders. Skipped unless `NOTCHWHO_QA_DIR` names an
/// output directory, so normal test runs stay fast and write nothing to disk.
/// Numbers here are synthetic-input timings only: no real camera, face, ANE or energy.
private let qaDirectory = ProcessInfo.processInfo.environment["NOTCHWHO_QA_DIR"].map { URL(fileURLWithPath: $0) }

private enum QA {
    /// Median wall time per iteration in microseconds, after a short warm-up.
    static func measure(_ iterations: Int, warmup: Int = 5, _ body: () throws -> Void) rethrows -> Double {
        for _ in 0..<warmup { try body() }
        let clock = ContinuousClock()
        var samples: [Double] = []
        samples.reserveCapacity(iterations)
        for _ in 0..<iterations {
            let start = clock.now
            try body()
            let elapsed = clock.now - start
            samples.append(Double(elapsed.components.attoseconds) / 1e12 + Double(elapsed.components.seconds) * 1e6)
        }
        samples.sort()
        return samples[samples.count / 2]
    }

    static func log(_ line: String) {
        print("QA-BENCH \(line)")
        guard let qaDirectory else { return }
        let url = qaDirectory.appendingPathComponent("benchmarks.txt")
        let data = Data((line + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(data); try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    /// 640×480 4:2:0 bi-planar buffer (the camera's format) with a textured luma plane.
    static func cameraBuffer(width: Int = 640, height: Int = 480) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes, &buffer)
        let pixel = buffer!
        CVPixelBufferLockBaseAddress(pixel, [])
        let luma = CVPixelBufferGetBaseAddressOfPlane(pixel, 0)!.assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRowOfPlane(pixel, 0)
        for y in 0..<height { for x in 0..<width { luma[y * row + x] = UInt8(truncatingIfNeeded: (x * 7 + y * 13) ^ (x * y)) } }
        let chroma = CVPixelBufferGetBaseAddressOfPlane(pixel, 1)!.assumingMemoryBound(to: UInt8.self)
        memset(chroma, 128, CVPixelBufferGetBytesPerRowOfPlane(pixel, 1) * CVPixelBufferGetHeightOfPlane(pixel, 1))
        CVPixelBufferUnlockBaseAddress(pixel, [])
        return pixel
    }

    static func unitVector(_ seed: Int, dimension: Int) -> [Float] {
        var generator = SplitMix(seed: UInt64(seed + 1))
        let raw = (0..<dimension).map { _ in Float(generator.next() % 2000) / 1000 - 1 }
        let norm = sqrt(raw.reduce(0) { $0 + $1 * $1 })
        return raw.map { $0 / norm }
    }

    struct SplitMix {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    @MainActor
    static func writePNG(_ image: CGImage?, _ name: String) {
        guard let image, let qaDirectory else { return }
        let url = qaDirectory.appendingPathComponent(name) as CFURL
        guard let destination = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }
}

@Suite(.enabled(if: qaDirectory != nil, "Set NOTCHWHO_QA_DIR to run QA benchmarks and renders"), .serialized)
struct QABenchmarkTests {
    // MARK: Vision / quality math

    @Test func qualityMathOn640x480() throws {
        let buffer = QA.cameraBuffer()
        let face = CGRect(x: 0.3, y: 0.25, width: 0.35, height: 0.45)
        let luma = QA.measure(500) { _ = LumaStatistics.luminance(buffer, in: face) }
        let sharp = QA.measure(500) { _ = LumaStatistics.sharpness(buffer, in: face) }
        let full = QA.measure(500) { _ = LumaStatistics.luminance(buffer, in: CGRect(x: 0, y: 0, width: 1, height: 1)) }
        let evaluator = FaceQualityEvaluator()
        let sample = FaceSample(timestamp: 1, faceCount: 1, boundingBox: face, yaw: 0.1, pitch: 0, roll: 0,
                                captureQuality: 0.8, luminance: 120, sharpness: 50)
        let evidence = LandmarkEvidence(confidence: 0.9, hasEyes: true, hasNose: true, hasMouth: true)
        let verdict = QA.measure(5000) { _ = evaluator.verdict(for: sample, landmarks: evidence) }
        QA.log(String(format: "quality.luminance(faceROI 640x480) median_us=%.2f", luma))
        QA.log(String(format: "quality.sharpness(faceROI 640x480) median_us=%.2f", sharp))
        QA.log(String(format: "quality.luminance(full frame 640x480) median_us=%.2f", full))
        QA.log(String(format: "quality.verdict(pure) median_us=%.3f", verdict))
    }

    @Test func faceAnalyzerOnSyntheticFrame() throws {
        // No real face in the buffer: measures detection + whole-frame luma (the no-face path).
        let buffer = QA.cameraBuffer()
        let analyzer = FaceAnalyzer()
        let first = ContinuousClock().measure { _ = try? analyzer.analyze(buffer, at: 0, embedding: nil, liveness: nil) }
        let steady = try QA.measure(60) { _ = try analyzer.analyze(buffer, at: 1, embedding: nil, liveness: nil) }
        QA.log("faceAnalyzer.analyze(no-face 640x480) first_call=\(first)")
        QA.log(String(format: "faceAnalyzer.analyze(no-face 640x480) median_us=%.1f", steady))
    }

    @Test func alignmentWarpPerFrame() throws {
        let buffer = QA.cameraBuffer()
        let alignment = FaceAlignment()
        let face = VNFaceObservation(boundingBox: CGRect(x: 0.3, y: 0.25, width: 0.35, height: 0.45))
        let embedding = PreprocessingConfiguration(width: 112, height: 112, alignment: .scaledBoundingBox, cropScale: 1.2,
                                                   channelOrder: .rgb, mean: [0], scale: [1])
        let liveness = PreprocessingConfiguration(width: 80, height: 80, alignment: .scaledBoundingBox, cropScale: 2.7,
                                                  channelOrder: .bgr, mean: [0], scale: [1])
        #expect(alignment.crop(buffer, face: face, configuration: embedding) != nil)
        let crop112 = QA.measure(200) { _ = alignment.crop(buffer, face: face, configuration: embedding) }
        let crop80 = QA.measure(200) { _ = alignment.crop(buffer, face: face, configuration: liveness) }
        let template = FaceAlignment.template(width: 112, height: 112)
        let source = template.map { CGPoint(x: $0.x * 2.1 + 200, y: $0.y * 2.1 + 120) }
        let solve = QA.measure(20_000) { _ = FaceAlignment.estimateSimilarity(from: source, to: template) }
        QA.log(String(format: "alignment.crop(112x112 CI render from 640x480) median_us=%.1f", crop112))
        QA.log(String(format: "alignment.crop(80x80 liveness CI render) median_us=%.1f", crop80))
        QA.log(String(format: "alignment.estimateSimilarity(5pt) median_us=%.3f", solve))
    }

    // MARK: Matching

    @Test(arguments: [128, 512])
    func cosineMatchingAgainstTwelveTemplates(dimension: Int) throws {
        let matcher = CosineMatcher()
        let templates = (0..<12).map { QA.unitVector($0, dimension: dimension) }
        let probe = QA.unitVector(99, dimension: dimension)
        var best: Float = -1
        let perProbe = QA.measure(2000) { best = templates.map { matcher.similarity($0, probe) }.max()! }
        #expect(best <= 1)
        // Full decision: 12 evidence frames × 12 templates (the policy's worst case).
        let calibration = Fixtures.calibration
        let template = try BiometricTemplate(calibration: calibration, embeddings: templates)
        let session = UUID()
        let evidence = (0..<12).map { index in
            VerificationPolicy.Evidence(sessionID: session, embedding: templates[0], livenessScore: 0.9,
                                        timestamp: 10 + Double(index) * 0.1, sample: Fixtures.sample(10 + Double(index) * 0.1))
        }
        let policy = VerificationPolicy(calibration: calibration, matcher: matcher, sessionID: session, startedAt: 10)
        var decision = VerificationPolicy.Decision.nativeFallback
        let decide = QA.measure(300) {
            decision = policy.decide(template: template, evidence: evidence, challenge: .passed, evaluatedAt: 12)
        }
        QA.log(String(format: "cosine.1probe-vs-12templates(d=%d) median_us=%.2f", dimension, perProbe))
        QA.log(String(format: "policy.decide(12 frames x 12 templates, d=%d) median_us=%.1f decision=%@",
                      dimension, decide, "\(decision)"))
    }

    // MARK: Model checksum (runs on every catalog refresh: launch, each test and each setup)

    @Test func modelChecksumOfTwentyMegabytes() throws {
        let directory = qaDirectory!.appendingPathComponent("checksum.mlmodelc", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(count: 20 << 20).write(to: directory.appendingPathComponent("weight.bin"))
        let hash = try QA.measure(5, warmup: 1) { _ = try ModelChecksum.sha256(of: directory) }
        QA.log(String(format: "modelChecksum.sha256(20 MiB .mlmodelc) median_us=%.0f", hash))
    }

    // MARK: Mascot rendering

    @MainActor
    @Test func mascotRenderTime() throws {
        for size in [CGFloat(28), 128] {
            var total = 0.0
            for expression in MascotExpression.allCases {
                total += QA.measure(30, warmup: 2) {
                    _ = MascotGallery.image(expression, size: size, sparkle: expression == .cool, scale: 2)
                }
            }
            QA.log(String(format: "mascot.ImageRenderer(%.0fpt @2x) mean-of-medians_us=%.0f",
                          size, total / Double(MascotExpression.allCases.count)))
        }
        let activity = QA.measure(30, warmup: 2) {
            let renderer = ImageRenderer(content: NotchWhoActivityView(phase: .verifying).frame(width: 320).background(.black))
            renderer.scale = 2
            _ = renderer.cgImage
        }
        QA.log(String(format: "activityView.ImageRenderer(320pt @2x) median_us=%.0f", activity))
    }

    // MARK: Idle footprint

    @MainActor
    @Test func controllerIdleFootprint() async throws {
        for enabled in [false, true] {
            let world = World(enabled: enabled, template: try Fixtures.template())
            let controller = world.controller()
            #expect(controller.enabled == enabled)
            #expect(controller.phase == .idle)
            #expect(!controller.isBusy)
            #expect(!controller.hasActiveResources)          // no engine, capture, coordinator, stops, preview
            #expect(controller.enrollmentPreviewSession == nil)
            #expect(world.sources.isEmpty)                   // no camera ever created
            #expect(world.prompts.isEmpty)
            #expect(world.analyzer.calls.get() == 0)
            QA.log("controller.idle(enabled=\(enabled)) busy=\(controller.isBusy) resources=\(controller.hasActiveResources) cameras=\(world.sources.count) prompts=\(world.prompts.count)")
        }
    }

    // MARK: Visual renders

    @MainActor
    @Test func renderMascotGallery() throws {
        for size in [CGFloat(24), 32, 128] {
            for expression in MascotExpression.allCases {
                let image = MascotGallery.image(expression, size: size, sparkle: expression == .cool,
                                                background: .black, scale: 4)
                QA.writePNG(image, "mascot-\(Int(size))pt-\(expression.rawValue).png")
            }
            // Contact sheet at 1x and 2x for a "real pixels" readability check.
            for scale in [CGFloat(1), 2] {
                let sheet = HStack(spacing: size * 0.5) {
                    ForEach(MascotExpression.allCases) {
                        NotchWhoMascot(expression: $0, size: size, sparkle: $0 == .cool, entrance: false)
                    }
                }
                .padding(size * 0.5)
                .background(.black)
                let renderer = ImageRenderer(content: sheet)
                renderer.scale = scale
                QA.writePNG(renderer.cgImage, "sheet-\(Int(size))pt@\(Int(scale))x.png")
            }
        }
    }

    @MainActor
    @Test func renderSuccessKeyframes() throws {
        let start = MascotPose(expression: .recognized, phase: .recognized)
        let target = MascotPose(expression: .cool, phase: .welcome, sparkle: true)
        let steps = [start] + MascotMotion.successSteps(from: start, to: target).map(\.pose)
        let frames = HStack(spacing: 24) {
            ForEach(Array(steps.enumerated()), id: \.offset) { PoseView(pose: $0.element, size: 64) }
        }
        .padding(24)
        .background(.black)
        let renderer = ImageRenderer(content: frames)
        renderer.scale = 2
        QA.writePNG(renderer.cgImage, "success-keyframes.png")
    }

    @MainActor
    @Test func renderActivityInNotch() throws {
        let phases: [NotchWhoPhase] = [.initializing, .searching, .faceDetected, .verifying, .livenessChallenge(.left),
                                       .livenessChallenge(.up), .recognized, .welcome, .unrecognized, .retry,
                                       .poorLighting, .timeout, .cameraUnavailable, .authenticationFallback]
        let notch = CGSize(width: 200, height: 32)   // typical 14" MacBook Pro hardware notch
        for phase in phases {
            let width = min(640, max(notch.width + 120, NotchWhoActivityView.contentWidth(for: phase)))
            let view = ZStack(alignment: .top) {
                UnevenRoundedRectangle(bottomLeadingRadius: 22, bottomTrailingRadius: 22).fill(.black)
                // Hardware notch marker: content must never draw inside this strip.
                Rectangle().stroke(Color.red.opacity(0.8), lineWidth: 1)
                    .frame(width: notch.width, height: notch.height)
                VStack(spacing: 0) {
                    Color.clear.frame(height: notch.height)
                    NotchWhoActivityView(phase: phase).frame(maxWidth: .infinity)
                        .frame(height: NotchWhoActivityView.contentHeight)
                }
            }
            .frame(width: width, height: notch.height + NotchWhoActivityView.contentHeight)
            .padding(12)
            .background(Color(white: 0.85))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let name = "\(phase)".replacingOccurrences(of: "(", with: "-").replacingOccurrences(of: ")", with: "")
                .replacingOccurrences(of: ".", with: "")
            QA.writePNG(renderer.cgImage, "activity-\(name).png")
            QA.log("activity.width(\(phase))=\(width) contentWidth=\(NotchWhoActivityView.contentWidth(for: phase))")
        }
    }
}

/// Static replica of the mascot's layer stack for one pose (keyframe stills only).
private struct PoseView: View {
    let pose: MascotPose
    let size: CGFloat
    var body: some View {
        let style = MascotGeometry.strokeStyle(for: size)
        let ink = MascotGeometry.foreground
        let unit = MascotGeometry.scale(for: size)
        ZStack {
            MascotBracketsShape().stroke(ink, style: style).scaleEffect(1.15 - 0.15 * pose.brackets).opacity(pose.brackets)
            ZStack {
                MascotEyesShape(left: pose.leftEye, right: pose.rightEye).stroke(ink, style: style).opacity(pose.eyes)
                    .offset(x: pose.gaze.width * unit, y: pose.gaze.height * unit)
                MascotMouthShape(stroke: pose.mouth).stroke(ink, style: style).opacity(pose.mouthStroke)
                MascotMouthShape(stroke: pose.mouth, closed: true).fill(ink)
                    .overlay(MascotMouthShape(stroke: pose.mouth, closed: true).stroke(ink, style: style)).opacity(pose.mouthFill)
            }
            .rotationEffect(.degrees(pose.tilt))
            MascotSunglassesShape().fill(ink).offset(y: -(1 - pose.sunglasses) * 14 * unit).opacity(pose.sunglasses)
            MascotSparkleShape().fill(MascotGeometry.sparkleColor)
                .scaleEffect(0.3 + 0.7 * pose.sparkle, anchor: MascotSparkleShape.anchor).opacity(pose.sparkle)
        }
        .frame(width: size, height: size)
        .opacity(pose.visibility)
    }
}
