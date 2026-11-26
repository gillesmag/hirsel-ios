import Foundation
import Metal
import MetalKit
import SwiftUI
import UIKit
import simd

struct HirselMetalConfig: Equatable {
    let canvasId: String
    let shader: UInt8
    let palette: UInt8
    let speed: Float
    let detail: Float
    let yaw: Float
    let pitch: Float
    let paused: Bool
}

// MARK: - Uniforms shared with Metal Shading Language

private struct ShaderUniforms {
    var mvp: simd_float4x4
    var model: simd_float4x4
    var resolution: SIMD2<Float>
    var time: Float
    var detail: Float
    var yaw: Float
    var pitch: Float
    var palette: UInt32
    var pad: UInt32
}

private struct MeshVertex {
    var position: SIMD3<Float>
    var normal: SIMD3<Float>
    var bary: SIMD3<Float>
}

// MARK: - Embedded Metal Shading Language (compiled at runtime by MTLDevice)

private let hirselMetalSource = #"""
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float4x4 mvp;
    float4x4 model;
    float2 resolution;
    float time;
    float detail;
    float yaw;
    float pitch;
    uint palette;
    uint pad;
};

struct FullscreenOut {
    float4 position [[position]];
    float2 uv;
};

vertex FullscreenOut vs_fullscreen(uint vid [[vertex_id]]) {
    float2 pos[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    FullscreenOut out;
    out.position = float4(pos[vid], 0.0, 1.0);
    out.uv = pos[vid] * 0.5 + 0.5;
    return out;
}

static float3 paletteColor(float t, uint p) {
    float3 a, b, c, d;
    if (p == 0) { // Nebula (indigo / cyan / magenta)
        a = float3(0.45, 0.35, 0.65);
        b = float3(0.45, 0.45, 0.35);
        c = float3(1.00, 1.00, 1.00);
        d = float3(0.05, 0.25, 0.55);
    } else if (p == 1) { // Sunset (coral / amber / violet)
        a = float3(0.55, 0.32, 0.38);
        b = float3(0.45, 0.38, 0.35);
        c = float3(1.00, 0.90, 0.80);
        d = float3(0.00, 0.15, 0.40);
    } else if (p == 2) { // Emerald (teal / mint / deep ocean)
        a = float3(0.18, 0.52, 0.48);
        b = float3(0.22, 0.42, 0.38);
        c = float3(1.00, 1.00, 0.90);
        d = float3(0.15, 0.05, 0.30);
    } else { // Gold (obsidian / warm gold / champagne)
        a = float3(0.52, 0.42, 0.22);
        b = float3(0.45, 0.35, 0.20);
        c = float3(1.00, 0.95, 0.85);
        d = float3(0.02, 0.08, 0.18);
    }
    return clamp(a + b * cos(6.28318 * (c * t + d)), 0.0, 1.0);
}

// =========================================================================
// Shader 0: Real-time 3D SDF Raymarched Metaballs + Torus
// =========================================================================

static float smin(float a, float b, float k) {
    float h = clamp(0.5 + 0.5 * (b - a) / k, 0.0, 1.0);
    return mix(b, a, h) - k * h * (1.0 - h);
}

static float sdTorus(float3 p, float2 t) {
    float2 q = float2(length(p.xz) - t.x, p.y);
    return length(q) - t.y;
}

static float2x2 rot2(float a) {
    float c = cos(a), s = sin(a);
    return float2x2(c, -s, s, c);
}

static float mapScene(float3 p, float time, float detail) {
    float t = time * 0.9;
    float blend = mix(0.65, 0.28, clamp((detail - 0.5) / 2.5, 0.0, 1.0));
    float d = length(p) - 0.62;

    float3 q = p;
    q.xy = rot2(t * 0.6) * q.xy;
    q.yz = rot2(t * 0.4) * q.yz;
    float torus = sdTorus(q, float2(1.12, 0.16));
    d = smin(d, torus, blend);

    int count = 4;
    for (int i = 0; i < count; i++) {
        float fi = float(i) * 1.5707963;
        float r = 0.95 + 0.25 * sin(t * 1.3 + fi);
        float3 c = float3(
            cos(t * (0.9 + 0.15 * float(i)) + fi) * r,
            sin(t * (1.1 + 0.12 * float(i)) + fi * 1.7) * 0.72,
            sin(t * (0.8 + 0.1 * float(i)) + fi * 2.1) * r
        );
        d = smin(d, length(p - c) - 0.34, blend);
    }
    return d;
}

static float3 calcNormal(float3 p, float time, float detail) {
    float2 e = float2(0.0025, -0.0025);
    return normalize(
        e.xyy * mapScene(p + e.xyy, time, detail) +
        e.yyx * mapScene(p + e.yyx, time, detail) +
        e.yxy * mapScene(p + e.yxy, time, detail) +
        e.xxx * mapScene(p + e.xxx, time, detail)
    );
}

fragment float4 fs_raymarch(FullscreenOut in [[stage_in]], constant Uniforms& u [[buffer(0)]]) {
    float2 uv = (in.uv * 2.0 - 1.0);
    uv.x *= u.resolution.x / max(u.resolution.y, 1.0);

    // Camera orbit controlled by Hirsel yaw/pitch + gentle auto-drift
    float yaw = u.yaw + u.time * 0.22;
    float pitch = clamp(u.pitch, -1.1, 1.1);
    float camDist = 3.6;
    float3 ro = float3(
        sin(yaw) * cos(pitch) * camDist,
        sin(pitch) * camDist,
        cos(yaw) * cos(pitch) * camDist
    );
    float3 target = float3(0.0);
    float3 fw = normalize(target - ro);
    float3 rt = normalize(cross(float3(0.0, 1.0, 0.0), fw));
    float3 up = cross(fw, rt);
    float3 rd = normalize(fw * 1.65 + rt * uv.x + up * uv.y);

    // Deep studio gradient background
    float bgGrad = clamp(0.5 + 0.5 * rd.y, 0.0, 1.0);
    float3 bgLow = paletteColor(0.85, u.palette) * 0.14;
    float3 bgHigh = paletteColor(0.25, u.palette) * 0.22;
    float3 col = mix(bgLow, bgHigh, bgGrad) + float3(0.03, 0.035, 0.055);

    // Subtle radial halo
    float centerGlow = exp(-2.2 * length(uv));
    col += paletteColor(0.35 + u.time * 0.05, u.palette) * centerGlow * 0.16;

    float t = 0.0;
    bool hit = false;
    for (int i = 0; i < 64; i++) {
        float3 p = ro + rd * t;
        float d = mapScene(p, u.time, u.detail);
        if (d < 0.002) {
            hit = true;
            break;
        }
        if (t > 9.0) break;
        t += d;
    }

    if (hit) {
        float3 p = ro + rd * t;
        float3 n = calcNormal(p, u.time, u.detail);
        float3 v = -rd;
        float3 l1 = normalize(float3(2.2, 3.0, 2.5));
        float3 l2 = normalize(float3(-2.5, -1.0, -1.8));

        float diff1 = max(dot(n, l1), 0.0);
        float diff2 = max(dot(n, l2), 0.0);
        float3 h1 = normalize(l1 + v);
        float spec = pow(max(dot(n, h1), 0.0), 48.0);
        float fresnel = pow(1.0 - max(dot(n, v), 0.0), 3.2);

        // Quick 2-tap ambient occlusion
        float ao = clamp(0.5 + 0.5 * mapScene(p + n * 0.18, u.time, u.detail) / 0.18, 0.25, 1.0);

        float shadeIdx = 0.18 * dot(p, float3(0.7, 0.9, 0.5)) + 0.35 * fresnel + u.time * 0.06;
        float3 baseCol = paletteColor(shadeIdx, u.palette);
        float3 rimCol = paletteColor(shadeIdx + 0.35, u.palette);

        col = baseCol * (0.22 + 0.85 * diff1) * ao;
        col += rimCol * (0.35 * diff2 + 0.95 * fresnel);
        col += float3(1.0, 0.98, 0.95) * spec * 0.9;
    }

    // Tone map & sRGB gamma
    col = col / (col + 0.85);
    col = pow(clamp(col, 0.0, 1.0), float3(1.0 / 2.2));
    return float4(col, 1.0);
}

// =========================================================================
// Shader 1: True 3D Indexed Vertex + Fragment Pipeline (Lit Faceted Crystal)
// =========================================================================

struct MeshIn {
    float3 position [[attribute(0)]];
    float3 normal [[attribute(1)]];
    float3 bary [[attribute(2)]];
};

struct MeshOut {
    float4 position [[position]];
    float3 worldNormal;
    float3 worldPos;
    float3 bary;
};

vertex MeshOut vs_mesh3d(MeshIn in [[stage_in]], constant Uniforms& u [[buffer(0)]]) {
    MeshOut out;
    // Dynamic breathing morph controlled by detail slider
    float pulse = 1.0 + 0.12 * (u.detail - 1.0) * sin(u.time * 2.4 + in.position.y * 3.0);
    float4 localPos = float4(in.position * pulse, 1.0);
    out.position = u.mvp * localPos;
    out.worldPos = (u.model * localPos).xyz;
    out.worldNormal = normalize((u.model * float4(in.normal, 0.0)).xyz);
    out.bary = in.bary;
    return out;
}

fragment float4 fs_mesh3d(MeshOut in [[stage_in]], constant Uniforms& u [[buffer(0)]]) {
    float3 n = normalize(in.worldNormal);
    float3 v = normalize(float3(0.0, 0.0, 4.2) - in.worldPos);
    float3 l1 = normalize(float3(2.4, 3.2, 3.0));
    float3 l2 = normalize(float3(-2.5, -1.8, 1.2));

    float diff1 = max(dot(n, l1), 0.0);
    float diff2 = max(dot(n, l2), 0.0);
    float spec = pow(max(dot(n, normalize(l1 + v)), 0.0), 40.0);
    float fresnel = pow(1.0 - max(dot(n, v), 0.0), 2.5);

    float colorT = 0.25 * (n.x + n.y) + 0.2 * u.time * 0.3 + 0.4 * fresnel;
    float3 baseCol = paletteColor(colorT, u.palette);
    float3 edgeCol = paletteColor(colorT + 0.42, u.palette);

    // Crisp barycentric wireframe edge highlight
    float edgeDist = min(in.bary.x, min(in.bary.y, in.bary.z));
    float edgeLine = 1.0 - smoothstep(0.015, 0.055, edgeDist);

    float3 col = baseCol * (0.24 + 0.82 * diff1) + edgeCol * (0.32 * diff2 + 0.65 * fresnel);
    col += float3(1.0) * spec * 0.85;
    col = mix(col, edgeCol * 1.45 + float3(0.35), edgeLine * 0.72);

    col = col / (col + 0.85);
    col = pow(clamp(col, 0.0, 1.0), float3(1.0 / 2.2));
    return float4(col, 1.0);
}

// =========================================================================
// Shader 2: Iridescent Domain-Warped Fluid Plasma
// =========================================================================

fragment float4 fs_plasma(FullscreenOut in [[stage_in]], constant Uniforms& u [[buffer(0)]]) {
    float2 uv = (in.uv * 2.0 - 1.0);
    uv.x *= u.resolution.x / max(u.resolution.y, 1.0);

    float scale = mix(1.4, 4.0, clamp((u.detail - 0.5) / 2.5, 0.0, 1.0));
    float2 p = uv * scale + float2(u.yaw * 0.6, u.pitch * 0.6);
    float t = u.time * 0.55;

    for (int i = 1; i <= 4; i++) {
        float fi = float(i);
        p.x += (0.55 / fi) * sin(fi * 2.1 * p.y + t * 1.4 + fi);
        p.y += (0.55 / fi) * cos(fi * 2.0 * p.x - t * 1.2 + fi * 1.3);
    }

    float v = 0.5 + 0.5 * sin(p.x + p.y + cos(length(p) * 1.4 - t));
    float ridge = pow(1.0 - abs(sin(p.x * 1.2 - p.y * 1.1)), 4.0);
    float3 col = paletteColor(v * 0.85 + t * 0.08, u.palette);
    col += paletteColor(v + 0.45, u.palette) * ridge * 0.55;

    // Gentle vignette
    float vig = clamp(1.12 - 0.28 * dot(uv, uv), 0.35, 1.0);
    col *= vig;
    col = pow(clamp(col, 0.0, 1.0), float3(1.0 / 2.2));
    return float4(col, 1.0);
}
"""#

// MARK: - Math Helpers

private func makePerspective(fovY: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
    let y = 1.0 / tan(fovY * 0.5)
    let x = y / max(aspect, 0.001)
    let z = far / (near - far)
    return simd_float4x4(columns: (
        SIMD4<Float>(x, 0, 0, 0),
        SIMD4<Float>(0, y, 0, 0),
        SIMD4<Float>(0, 0, z, -1),
        SIMD4<Float>(0, 0, z * near, 0)
    ))
}

private func makeTranslation(_ x: Float, _ y: Float, _ z: Float) -> simd_float4x4 {
    var m = matrix_identity_float4x4
    m.columns.3 = SIMD4<Float>(x, y, z, 1)
    return m
}

private func makeRotationY(_ a: Float) -> simd_float4x4 {
    let c = cos(a), s = sin(a)
    return simd_float4x4(columns: (
        SIMD4<Float>(c, 0, -s, 0),
        SIMD4<Float>(0, 1, 0, 0),
        SIMD4<Float>(s, 0, c, 0),
        SIMD4<Float>(0, 0, 0, 1)
    ))
}

private func makeRotationX(_ a: Float) -> simd_float4x4 {
    let c = cos(a), s = sin(a)
    return simd_float4x4(columns: (
        SIMD4<Float>(1, 0, 0, 0),
        SIMD4<Float>(0, c, s, 0),
        SIMD4<Float>(0, -s, c, 0),
        SIMD4<Float>(0, 0, 0, 1)
    ))
}

// Build a faceted icosahedron mesh (60 vertices = 20 crisp flat-shaded triangles with barycentrics)
private func buildIcosahedronVertices() -> [MeshVertex] {
    let phi: Float = (1.0 + sqrt(5.0)) * 0.5
    let rawPts: [SIMD3<Float>] = [
        SIMD3(-1,  phi, 0), SIMD3( 1,  phi, 0), SIMD3(-1, -phi, 0), SIMD3( 1, -phi, 0),
        SIMD3( 0, -1,  phi), SIMD3( 0,  1,  phi), SIMD3( 0, -1, -phi), SIMD3( 0,  1, -phi),
        SIMD3( phi, 0, -1), SIMD3( phi, 0,  1), SIMD3(-phi, 0, -1), SIMD3(-phi, 0,  1),
    ].map { simd_normalize($0) * 1.28 }

    let faces: [(Int, Int, Int)] = [
        (0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11),
        (1, 5, 9), (5, 11, 4), (11, 10, 2), (10, 7, 6), (7, 1, 8),
        (3, 9, 4), (3, 4, 2), (3, 2, 6), (3, 6, 8), (3, 8, 9),
        (4, 9, 5), (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1),
    ]

    var verts: [MeshVertex] = []
    verts.reserveCapacity(faces.count * 3)
    for (i0, i1, i2) in faces {
        let p0 = rawPts[i0], p1 = rawPts[i1], p2 = rawPts[i2]
        let n = simd_normalize(simd_cross(p1 - p0, p2 - p0))
        verts.append(MeshVertex(position: p0, normal: n, bary: SIMD3(1, 0, 0)))
        verts.append(MeshVertex(position: p1, normal: n, bary: SIMD3(0, 1, 0)))
        verts.append(MeshVertex(position: p2, normal: n, bary: SIMD3(0, 0, 1)))
    }
    return verts
}

// MARK: - MTKViewDelegate Coordinator

final class HirselMetalCoordinator: NSObject, MTKViewDelegate {
    var config: HirselMetalConfig

    private let device: MTLDevice?
    private let queue: MTLCommandQueue?
    private var raymarchPipeline: MTLRenderPipelineState?
    private var plasmaPipeline: MTLRenderPipelineState?
    private var meshPipeline: MTLRenderPipelineState?
    private var depthState: MTLDepthStencilState?
    private var vertexBuffer: MTLBuffer?
    private var vertexCount: Int = 0

    private var simTime: Float = 0.0
    private var lastFrameTimestamp: CFTimeInterval = CACurrentMediaTime()
    private var lastDragPoint: CGPoint?

    init(config: HirselMetalConfig) {
        self.config = config
        self.device = MTLCreateSystemDefaultDevice()
        self.queue = device?.makeCommandQueue()
        super.init()
        buildPipelines()
    }

    private func buildPipelines() {
        guard let device else { return }
        do {
            let library = try device.makeLibrary(source: hirselMetalSource, options: nil)
            let vsFull = library.makeFunction(name: "vs_fullscreen")!
            let fsRay = library.makeFunction(name: "fs_raymarch")!
            let fsPlas = library.makeFunction(name: "fs_plasma")!

            let fullDesc = MTLRenderPipelineDescriptor()
            fullDesc.vertexFunction = vsFull
            fullDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
            fullDesc.depthAttachmentPixelFormat = .depth32Float

            fullDesc.fragmentFunction = fsRay
            raymarchPipeline = try device.makeRenderPipelineState(descriptor: fullDesc)

            fullDesc.fragmentFunction = fsPlas
            plasmaPipeline = try device.makeRenderPipelineState(descriptor: fullDesc)

            // 3D Mesh pipeline with vertex descriptor + depth test
            let vDesc = MTLVertexDescriptor()
            vDesc.attributes[0].format = .float3
            vDesc.attributes[0].offset = MemoryLayout<MeshVertex>.offset(of: \.position)!
            vDesc.attributes[0].bufferIndex = 1

            vDesc.attributes[1].format = .float3
            vDesc.attributes[1].offset = MemoryLayout<MeshVertex>.offset(of: \.normal)!
            vDesc.attributes[1].bufferIndex = 1

            vDesc.attributes[2].format = .float3
            vDesc.attributes[2].offset = MemoryLayout<MeshVertex>.offset(of: \.bary)!
            vDesc.attributes[2].bufferIndex = 1

            vDesc.layouts[1].stride = MemoryLayout<MeshVertex>.stride

            let meshDesc = MTLRenderPipelineDescriptor()
            meshDesc.vertexFunction = library.makeFunction(name: "vs_mesh3d")
            meshDesc.fragmentFunction = library.makeFunction(name: "fs_mesh3d")
            meshDesc.vertexDescriptor = vDesc
            meshDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
            meshDesc.depthAttachmentPixelFormat = .depth32Float
            meshPipeline = try device.makeRenderPipelineState(descriptor: meshDesc)

            let depthDesc = MTLDepthStencilDescriptor()
            depthDesc.depthCompareFunction = .less
            depthDesc.isDepthWriteEnabled = true
            depthState = device.makeDepthStencilState(descriptor: depthDesc)

            let verts = buildIcosahedronVertices()
            vertexCount = verts.count
            vertexBuffer = device.makeBuffer(
                bytes: verts,
                length: MemoryLayout<MeshVertex>.stride * verts.count,
                options: .storageModeShared
            )
        } catch {
            NSLog("HirselMetalCoordinator pipeline error: %@", "\(error)")
        }
    }

    @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
        let pt = gesture.location(in: gesture.view)
        switch gesture.state {
        case .began:
            lastDragPoint = pt
        case .changed:
            if let prev = lastDragPoint {
                let dx = Float(pt.x - prev.x) * 0.012
                let dy = Float(pt.y - prev.y) * 0.012
                HirselEvents.sendCanvasDrag(canvasId: config.canvasId, dx: dx, dy: dy)
            }
            lastDragPoint = pt
        default:
            lastDragPoint = nil
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let dt = Float(min(max(now - lastFrameTimestamp, 0.0), 0.1))
        lastFrameTimestamp = now
        if !config.paused {
            simTime += dt * config.speed
        }

        guard let queue,
              let rpd = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let cmdBuf = queue.makeCommandBuffer() else { return }

        // Deep rich clear color for the 3D mesh viewport
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0.05, green: 0.055, blue: 0.09, alpha: 1.0)
        guard let enc = cmdBuf.makeRenderCommandEncoder(descriptor: rpd) else { return }

        let size = view.drawableSize
        let aspect = Float(size.width / max(size.height, 1.0))
        let proj = makePerspective(fovY: .pi / 3.4, aspect: aspect, near: 0.1, far: 50.0)
        let viewMat = makeTranslation(0, 0, -4.1)
        let modelMat = makeRotationY(config.yaw + simTime * 0.75) * makeRotationX(config.pitch + simTime * 0.45)

        var uniforms = ShaderUniforms(
            mvp: proj * viewMat * modelMat,
            model: modelMat,
            resolution: SIMD2<Float>(Float(size.width), Float(size.height)),
            time: simTime,
            detail: config.detail,
            yaw: config.yaw,
            pitch: config.pitch,
            palette: UInt32(config.palette),
            pad: 0
        )

        switch config.shader {
        case 1:
            if let meshPipeline, let vertexBuffer {
                enc.setRenderPipelineState(meshPipeline)
                if let depthState { enc.setDepthStencilState(depthState) }
                enc.setFrontFacing(.counterClockwise)
                enc.setCullMode(.none)
                enc.setVertexBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
                enc.setFragmentBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
                enc.setVertexBuffer(vertexBuffer, offset: 0, index: 1)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertexCount)
            }
        case 2:
            if let plasmaPipeline {
                enc.setRenderPipelineState(plasmaPipeline)
                enc.setFragmentBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
        default:
            if let raymarchPipeline {
                enc.setRenderPipelineState(raymarchPipeline)
                enc.setFragmentBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
        }

        enc.endEncoding()
        cmdBuf.present(drawable)
        cmdBuf.commit()
    }
}

// MARK: - SwiftUI Wrapper

struct HirselMetalView: UIViewRepresentable {
    let config: HirselMetalConfig

    func makeCoordinator() -> HirselMetalCoordinator {
        HirselMetalCoordinator(config: config)
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = MTLCreateSystemDefaultDevice()
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.preferredFramesPerSecond = 60
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.layer.cornerRadius = 20
        view.layer.cornerCurve = .continuous
        view.clipsToBounds = true
        view.delegate = context.coordinator

        let pan = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(HirselMetalCoordinator.handlePan(_:))
        )
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.config = config
    }
}
