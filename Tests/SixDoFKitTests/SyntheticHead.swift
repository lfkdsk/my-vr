import SceneKit
import simd

/// A computer-drawn head with dark glasses in front of a camera. Rendered off screen.
final class SyntheticHead {
    private let renderer: SCNRenderer
    private let head: SCNNode

    init?(horizontalFOV: Double) {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        renderer = SCNRenderer(device: device)
        head = headNode()
        let scene = SCNScene()
        scene.rootNode.addChildNode(head)
        scene.background.contents = NSColor(red: 0.72, green: 0.74, blue: 0.70, alpha: 1)
        func add(_ make: (SCNNode) -> Void) { let n = SCNNode(); make(n); scene.rootNode.addChildNode(n) }
        add { n in
            let c = SCNCamera()
            c.projectionDirection = .horizontal
            c.fieldOfView = horizontalFOV
            c.zNear = 0.02; c.zFar = 20
            n.camera = c
            n.simdOrientation = simd_quatf(angle: .pi, axis: SIMD3(0, 1, 0)) // looks towards the wearer, +z
            renderer.pointOfView = n
        }
        add { n in n.light = SCNLight(); n.light!.type = .ambient; n.light!.intensity = 450 }
        add { n in
            n.light = SCNLight(); n.light!.type = .directional; n.light!.intensity = 650
            n.simdOrientation = simd_quatf(angle: .pi + 0.4, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: -0.6, axis: SIMD3(1, 0, 0))
        }
        renderer.scene = scene
    }

    func picture(neck: SIMD3<Float>, rotation: simd_quatd) -> CGImage {
        head.simdPosition = neck
        head.simdOrientation = simd_quatf(vector: SIMD4<Float>(rotation.vector))
        return renderer.snapshot(atTime: 0, with: CGSize(width: 1280, height: 720), antialiasingMode: .multisampling4X)
            .cgImage(forProposedRect: nil, context: nil, hints: nil)!
    }
}

// Head frame: origin at the neck pivot, +x the wearer's right, +y up, looking along -z. Metres.

private func bump(_ x: Float, _ y: Float, at cx: Float, _ cy: Float, size sx: Float, _ sy: Float) -> Float {
    exp(-(pow((x - cx) / sx, 2) + pow((y - cy) / sy, 2)))
}

/// How far the face stands out from a plain ellipsoid. (0, 0) is between the eyes.
private func relief(_ x: Float, _ y: Float) -> Float {
    var z = 0.021 * bump(x, y, at: 0, -0.031, size: 0.010, 0.013) // nose
    z += 0.012 * bump(x, y, at: 0, -0.012, size: 0.008, 0.022)
    z += 0.006 * bump(x, y, at: 0, -0.060, size: 0.022, 0.005) // lips
    z += 0.007 * bump(x, y, at: 0, -0.070, size: 0.018, 0.006)
    z -= 0.003 * bump(x, y, at: 0, -0.065, size: 0.024, 0.0016)
    z += 0.009 * bump(x, y, at: 0, -0.096, size: 0.018, 0.012) // chin
    for side: Float in [-1, 1] {
        z += 0.007 * bump(x, y, at: side * 0.013, -0.036, size: 0.007, 0.007) // nostrils
        z -= 0.009 * bump(x, y, at: side * 0.031, 0.006, size: 0.017, 0.010) // eye sockets
        z += 0.004 * bump(x, y, at: side * 0.031, 0.022, size: 0.022, 0.006) // brows
    }
    return z
}

private func faceColour(_ x: Float, _ y: Float) -> SIMD3<Float> {
    for side: Float in [-1, 1] {
        if bump(x, y, at: side * 0.011, -0.041, size: 0.0045, 0.0028) > 0.4 { return SIMD3(0.25, 0.12, 0.10) }
        if bump(x, y, at: side * 0.032, 0.024, size: 0.019, 0.0045) > 0.45 { return SIMD3(0.16, 0.10, 0.07) }
    }
    if abs(y + 0.065) < 0.0009, abs(x) < 0.024 { return SIMD3(0.25, 0.08, 0.08) }
    let lips = max(bump(x, y, at: 0, -0.0605, size: 0.024, 0.005), bump(x, y, at: 0, -0.0695, size: 0.021, 0.006))
    return lips > 0.35 ? SIMD3(0.66, 0.32, 0.30) : SIMD3(0.80, 0.60, 0.49)
}

private func skull() -> SCNGeometry {
    let n = 200
    var points: [SIMD3<Float>] = [], colours: [SIMD3<Float>] = [], triangles: [Int32] = []
    for i in 0 ... n {
        for j in 0 ... n {
            let down = Float(i) / Float(n) * .pi, around = Float(j) / Float(n) * 2 * .pi
            let d = SIMD3(sin(down) * sin(around), cos(down), -sin(down) * cos(around))
            var p = d * SIMD3(0.076, 0.115, 0.095)
            let jaw = max(0, -p.y) / 0.115
            p.x *= 1 - 0.38 * jaw * jaw
            p.z *= p.z < 0 ? 1 - 0.05 * jaw : 1 - 0.35 * jaw
            var colour = SIMD3<Float>(0.80, 0.60, 0.49)
            if d.z < 0 {
                colour = faceColour(p.x, p.y)
                p.z += relief(p.x, p.y) * d.z
            }
            if p.y > 0.066 || (d.z > -0.15 && p.y > -0.02) || (abs(p.x) > 0.068 && p.y > 0.02) {
                colour = SIMD3(0.10, 0.07, 0.06) // hair
                p *= 1.06
            }
            points.append(p + SIMD3(0, 0.125, -0.015))
            colours.append(colour)
            if i < n, j < n {
                let a = Int32(i * (n + 1) + j), below = a + Int32(n + 1)
                triangles += [a, below, a + 1, a + 1, below, below + 1]
            }
        }
    }
    var normals = [SIMD3<Float>](repeating: .zero, count: points.count)
    for t in stride(from: 0, to: triangles.count, by: 3) {
        let v = (0 ..< 3).map { Int(triangles[t + $0]) }
        let normal = simd_cross(points[v[1]] - points[v[0]], points[v[2]] - points[v[0]])
        for k in v { normals[k] += normal }
    }
    for i in 0 ... n { // the first and last column are the same place
        let a = i * (n + 1), b = a + n
        normals[a] += normals[b]; normals[b] = normals[a]
    }
    let vectors = normals.map { v -> SCNVector3 in
        let u = simd_length(v) > 0 ? simd_normalize(v) : SIMD3(0, 1, 0)
        return SCNVector3(u.x, u.y, u.z)
    }
    let colourSource = SCNGeometrySource(
        data: colours.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .color, vectorCount: colours.count,
        usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
    let g = SCNGeometry(sources: [SCNGeometrySource(vertices: points.map { SCNVector3($0.x, $0.y, $0.z) }),
                                  SCNGeometrySource(normals: vectors), colourSource],
                        elements: [SCNGeometryElement(indices: triangles, primitiveType: .triangles)])
    let m = SCNMaterial()
    m.isDoubleSided = true
    m.lightingModel = .lambert
    g.materials = [m]
    return g
}

private func headNode() -> SCNNode {
    let head = SCNNode()
    head.addChildNode(SCNNode(geometry: skull()))
    @discardableResult
    func add(_ g: SCNGeometry, _ x: Float, _ y: Float, _ z: Float, _ colour: NSColor) -> SCNNode {
        let m = SCNMaterial()
        m.diffuse.contents = colour
        m.lightingModel = .lambert
        g.materials = [m]
        let n = SCNNode(geometry: g)
        n.simdPosition = SIMD3(x, y, z)
        head.addChildNode(n)
        return n
    }
    let skin = NSColor(red: 0.76, green: 0.56, blue: 0.45, alpha: 1), dark = NSColor(white: 0.04, alpha: 1)
    add(SCNCylinder(radius: 0.052, height: 0.14), 0, -0.02, 0.01, skin)
    add(SCNCapsule(capRadius: 0.07, height: 0.42), 0, -0.13, 0.02, NSColor(red: 0.2, green: 0.25, blue: 0.35, alpha: 1))
        .simdEulerAngles.z = .pi / 2
    for side: Float in [-1, 1] {
        add(SCNSphere(radius: 0.018), side * 0.079, 0.118, 0, skin).simdScale = SIMD3(0.4, 1.6, 0.9)
        add(SCNBox(width: 0.062, height: 0.042, length: 0.012, chamferRadius: 0.006), side * 0.036, 0.128, -0.122, dark)
        add(SCNBox(width: 0.006, height: 0.012, length: 0.12, chamferRadius: 0.002), side * 0.080, 0.134, -0.06, dark)
    }
    add(SCNBox(width: 0.155, height: 0.012, length: 0.014, chamferRadius: 0.003), 0, 0.147, -0.12, dark)
    return head
}
