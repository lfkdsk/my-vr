import CoreGraphics
import CoreVideo
import Vision
import simd

struct FaceSighting: Sendable {
    var pose: FacePose
    var confidence: Double
}

/// Follows one face through a series of pictures with Apple's on-device Vision. Keeps no pictures. Use from one queue.
///
/// Face detection only finds the face and checks on it now and then. In between, the landmark model is pointed
/// at a box computed from the last fitted pose. On rendered test heads this halved the depth error compared with
/// using the detector's box, whose size changes with head rotation and glasses, and it keeps working in
/// poses where the detector no longer sees a face behind dark glasses.
final class FaceTracker {
    /// Pictures between checks with the face detector.
    static let checkEvery = 6
    /// Checks in a row that found no face before it is given up, about 3 s.
    static let maxMisses = 15
    /// The detector's box is about 0.65 of ours. Far outside this, the fit has locked on to the wrong size.
    static let plausibleSize = 0.42 ... 0.95

    private var pose: FacePose?
    private var frames = 0
    private var misses = 0

    func reset() { pose = nil; misses = 0; frames = 0 }

    func track(_ buffer: CVPixelBuffer, camera: CameraCalibration, headRotation: simd_quatd?) -> FaceSighting? {
        track(VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up),
              aspect: Double(CVPixelBufferGetHeight(buffer)) / Double(CVPixelBufferGetWidth(buffer)),
              camera: camera, headRotation: headRotation)
    }

    func track(_ image: CGImage, camera: CameraCalibration, headRotation: simd_quatd?) -> FaceSighting? {
        track(VNImageRequestHandler(cgImage: image), aspect: Double(image.height) / Double(image.width),
              camera: camera, headRotation: headRotation)
    }

    private func track(_ handler: VNImageRequestHandler, aspect: Double, camera: CameraCalibration,
                       headRotation: simd_quatd?) -> FaceSighting? {
        // The glasses know the rotation to a few degrees; without them, assume roughly facing the Mac.
        let prior = headRotation.map { FaceSolver.RotationPrior(rotation: $0, sigma: SIMD3(repeating: 0.05)) }
            ?? FaceSolver.RotationPrior(rotation: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), sigma: SIMD3(0.15, 0.3, 0.15))
        func fit(_ box: CGRect) -> FaceSighting? {
            guard let m = Self.landmarks(handler, box: box, aspect: aspect),
                  let p = FaceSolver.solve(m, camera: camera, prior: prior) else { return nil }
            return FaceSighting(pose: p, confidence: m.confidence)
        }

        frames += 1
        if let last = pose, let box = Self.box(around: last, camera: camera, aspect: aspect) {
            var wrong = false
            if frames % Self.checkEvery == 0 {
                let near = Self.faces(handler).filter { $0.contains(CGPoint(x: box.midX, y: box.midY)) }
                misses = near.isEmpty ? misses + 1 : 0
                wrong = !near.isEmpty && !near.contains { Self.plausibleSize.contains($0.width / box.width) }
            }
            if !wrong, misses < Self.maxMisses, let s = fit(box) {
                pose = s.pose
                return s
            }
            reset()
        }
        guard let face = Self.faces(handler).max(by: { $0.width < $1.width }), var found = fit(face) else { return nil }
        for _ in 0 ..< 2 {
            guard let box = Self.box(around: found.pose, camera: camera, aspect: aspect), let s = fit(box) else { return nil }
            found = s
        }
        guard let box = Self.box(around: found.pose, camera: camera, aspect: aspect),
              Self.plausibleSize.contains(face.width / box.width) else { return nil }
        pose = found.pose
        return found
    }

    /// A square box the size of a face, 0...1 image coordinates.
    private static func box(around p: FacePose, camera: CameraCalibration, aspect: Double) -> CGRect? {
        guard let c = camera.project(p.eyes + p.rotation.act(SIMD3(0, -0.03, 0) * camera.faceScale)) else { return nil }
        let w = 0.195 * camera.faceScale * camera.focal / p.eyes.z
        let box = CGRect(x: c.x + 0.5 - w / 2, y: (c.y - w / 2) / aspect + 0.5, width: w, height: w / aspect)
        return CGRect(x: 0, y: 0, width: 1, height: 1).contains(CGPoint(x: box.midX, y: box.midY)) ? box : nil
    }

    private static func faces(_ handler: VNImageRequestHandler) -> [CGRect] {
        let request = VNDetectFaceRectanglesRequest()
        request.revision = VNDetectFaceRectanglesRequestRevision3
        try? handler.perform([request])
        return (request.results ?? []).map(\.boundingBox)
    }

    private static func landmarks(_ handler: VNImageRequestHandler, box: CGRect, aspect: Double) -> FaceMeasurement? {
        let request = VNDetectFaceLandmarksRequest()
        request.revision = VNDetectFaceLandmarksRequestRevision3
        request.inputFaceObservations = [VNFaceObservation(
            requestRevision: VNDetectFaceRectanglesRequestRevision3, boundingBox: box, roll: 0, yaw: 0, pitch: 0)]
        try? handler.perform([request])
        guard let face = request.results?.first, let marks = face.landmarks else { return nil }
        let used = face.boundingBox
        var points: [(FaceModel.Point, SIMD2<Double>)] = []
        for (region, model) in [(marks.nose, FaceModel.nose), (marks.noseCrest, FaceModel.noseCrest),
                                (marks.outerLips, FaceModel.outerLips)] {
            guard let region, region.pointCount == model.count else { continue }
            for (p, m) in zip(region.normalizedPoints, model) {
                points.append((m, SIMD2(used.minX + p.x * used.width - 0.5,
                                        (used.minY + p.y * used.height - 0.5) * aspect)))
            }
        }
        return FaceMeasurement(points: points, width: used.width, confidence: Double(marks.confidence))
    }
}
