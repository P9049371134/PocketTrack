//
//  EmeraldPlasmaMetalRenderer.swift
//  PocketTrack
//
//  Real-time GPU Metal fragment shader renderer for EmeraldPlasmaView.
//  Compiles the procedural MSL shader via `MTLDevice.makeLibrary(source:options:)` once
//  and caches the pipeline state per device, avoiding external Xcode MetalToolchain
//  requirements and allocating zero per-frame buffers or intermediate textures.
//

import Metal
import MetalKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Uniform payload matching `EmeraldPlasmaUniforms` in the MSL fragment shader.
/// Size: 64 bytes (passed inline via `setFragmentBytes`, zero per-frame allocations).
struct EmeraldPlasmaUniforms {
    var resolutionAndTime: SIMD4<Float>   // x: width, y: height, z: elapsed phase, w: errorAccentMix
    var focusAndDrive: SIMD4<Float>       // x: focusX, y: focusY, z: flowX, w: flowY
    var energyParams: SIMD4<Float>        // x: cyanMix, y: sapphireMix, z: membraneGain, w: compression
    var runtimeParams: SIMD4<Float>       // x: audioLevel, y: pulseWave, z: lowCostMode, w: isDark
}

/// Shared Metal device + compiled shader pipeline cache with safe failure fallback.
@MainActor
final class EmeraldPlasmaPipelineCache {
    static let shared = EmeraldPlasmaPipelineCache()

    nonisolated static let shaderSource: String = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct EmeraldPlasmaUniforms {
        float4 resolutionAndTime;
        float4 focusAndDrive;
        float4 energyParams;
        float4 runtimeParams;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex VertexOut emeraldPlasmaVertex(uint vertexID [[vertex_id]]) {
        constexpr float2 positions[4] = {
            float2(-1.0, -1.0),
            float2( 1.0, -1.0),
            float2(-1.0,  1.0),
            float2( 1.0,  1.0)
        };
        constexpr float2 uvs[4] = {
            float2(0.0, 1.0),
            float2(1.0, 1.0),
            float2(0.0, 0.0),
            float2(1.0, 0.0)
        };
        VertexOut out;
        out.position = float4(positions[vertexID], 0.0, 1.0);
        out.uv = uvs[vertexID];
        return out;
    }

    fragment half4 emeraldPlasmaFragment(
        VertexOut in [[stage_in]],
        constant EmeraldPlasmaUniforms &u [[buffer(0)]]
    ) {
        float time = u.resolutionAndTime.z;
        float errorMix = clamp(u.resolutionAndTime.w, 0.0, 1.0);

        // View bounds are 1.44x visual sphere diameter so subtle outer flares decay smoothly
        // to alpha == 0 well inside the drawable edges with zero rectangular seams.
        float compression = clamp(u.energyParams.w, 0.80, 1.25);
        float baseRadiusNorm = (1.0 / 1.44) * compression;
        float2 centered = (in.uv * 2.0 - 1.0);
        // Preserve circular aspect if viewport momentarily differs
        float aspect = max(u.resolutionAndTime.x, 1.0) / max(u.resolutionAndTime.y, 1.0);
        centered.x *= aspect;

        float2 p = centered / baseRadiusNorm;
        float rSq = dot(p, p);

        if (rSq > 2.02) {
            return half4(0.0h);
        }

        float r = sqrt(rSq);
        float radialFalloff = 1.0 - smoothstep(1.02, 1.38, r);
        if (radialFalloff <= 0.0001) {
            return half4(0.0h);
        }

        float cyanMix = clamp(u.energyParams.x, 0.0, 1.0);
        float sapphireMix = clamp(u.energyParams.y, 0.0, 1.0);
        float membraneGain = clamp(u.energyParams.z, 0.5, 2.2);

        float audioLevel = clamp(u.runtimeParams.x, 0.0, 1.0);
        float pulseWave = u.runtimeParams.y;
        float lowCostMode = u.runtimeParams.z;
        float isDark = u.runtimeParams.w;

        float clampedRSq = min(rSq, 0.9999);
        float z = sqrt(max(0.0, 1.0 - clampedRSq));

        float2 directionalFlow = u.focusAndDrive.zw * (time * 0.42);
        float2 selectionBias = u.focusAndDrive.xy * 0.24;
        float3 q = float3(p * (1.0 + 0.34 * (1.0 - z)), z);
        q.xy -= directionalFlow + selectionBias;

        float tA = time * 0.52;
        float tB = time * -0.41;
        float tC = time * 0.33;

        float2 warp;
        warp.x = sin(q.y * 2.6 + tA) * cos(q.z * 2.1 - tB) * 0.42
               + 0.14 * sin(q.x * 3.7 + q.y * 2.1 - tC);
        warp.y = cos(q.x * 2.4 - tB) * sin(q.z * 2.2 + tA) * 0.42
               + 0.14 * cos(q.y * 3.4 - q.x * 2.0 + tC);

        float g1 = sin(q.x * 2.95 - q.y * 2.10 + warp.x * 2.55 + tA * 0.85)
                 + 0.52 * cos(q.y * 3.85 + q.z * 2.75 - tB);
        float m1 = exp(-abs(g1) * 4.1);
        float f1 = exp(-abs(g1) * 14.0);

        float g2 = cos(q.x * 2.15 + q.y * 3.20 - warp.y * 2.45 - tB * 1.05)
                 + 0.48 * sin(q.z * 3.35 - q.x * 2.65 + tC);
        float m2 = exp(-abs(g2) * 3.75);
        float f2 = exp(-abs(g2) * 12.5);

        float m3 = 0.0;
        float filamentMask = 0.92;
        if (lowCostMode < 0.5) {
            float g3 = sin((q.x + q.y) * 4.15 + warp.x * 2.85 - tC * 1.25)
                     + 0.44 * cos((q.x - q.y) * 3.25 + q.z * 3.10 + tA);
            m3 = exp(-abs(g3) * 5.6);

            float microA = sin(q.x * 31.0 + q.y * 23.0 + warp.x * 6.5 + tA * 1.5);
            float microB = cos(q.y * 28.0 - q.z * 24.0 - tB * 1.2);
            filamentMask = 0.78 + 0.22 * microA * microB;
        }

        float angle = atan2(p.y, p.x);
        float rimDistort = sin(angle * 3.0 + tA * 0.75) * 0.017
                         + cos(angle * 5.0 - tB * 0.88) * 0.010;
        float rLimb = r + rimDistort;

        float sphereMask = 1.0 - smoothstep(0.955, 1.028, rLimb);
        float crossIntersection = m1 * m2 * 1.75;

        float voiceBoost = 1.0 + audioLevel * 0.68;
        float internalMembranes = (m1 * 0.60 + m2 * 0.50 + m3 * 0.34)
                                * filamentMask * sphereMask * membraneGain * voiceBoost;
        float filamentCrests = (f1 * 0.52 + f2 * 0.40 + crossIntersection * 0.48)
                             * sphereMask * membraneGain * voiceBoost;

        float fresnel = pow(clamp(1.0 - z, 0.0, 1.0), 2.15) * sphereMask;
        float limbWaveMod = 0.46 + 0.58 * clamp(m1 * 1.15 + m2 * 0.92 + m3 * 0.50, 0.0, 1.35);

        float focusStrength = length(u.focusAndDrive.xy);
        float focusDot = 0.0;
        if (focusStrength > 0.001) {
            float2 pDir = normalize(p + float2(1e-4, 0.0));
            focusDot = clamp(dot(pDir, normalize(u.focusAndDrive.xy)), 0.0, 1.0) * focusStrength;
        }

        float rimEnergy = fresnel * (limbWaveMod + focusDot * 0.75) * membraneGain * (1.0 + audioLevel * 0.45);

        float flareDecay = exp(-max(0.0, rLimb - 0.96) * 8.4) * radialFalloff;
        float asymmetricMask = 0.74 + 0.26 * sin(angle * 2.0 - tA * 0.65 + m1 * 2.4);
        float escapingCorona = flareDecay * (0.12 + 0.40 * m1 + 0.26 * m2) * asymmetricMask * (0.85 + audioLevel * 0.55);
        float softOuterHalo = exp(-max(0.0, r - 0.94) * 9.8) * radialFalloff * (isDark > 0.5 ? 0.20 : 0.14);

        float successPulse = 0.0;
        if (pulseWave > 0.001) {
            float waveDelta = r - pulseWave * 1.08;
            float envelope = 1.0 - smoothstep(0.75, 1.18, pulseWave);
            successPulse = exp(-(waveDelta * waveDelta) * 42.0) * envelope * radialFalloff * 0.68;
        }

        half3 deepCore = half3(0.008h, 0.110h, 0.098h);       // #021C19
        half3 darkEmerald = half3(0.024h, 0.306h, 0.231h);    // #064E3B
        half3 emerald = half3(0.063h, 0.725h, 0.506h);        // #10B981
        half3 electricMint = half3(0.204h, 0.827h, 0.600h);   // #34D399
        half3 luminousMint = half3(0.435h, 1.000h, 0.878h);   // #6FFFE0
        half3 cyanHighlight = half3(0.133h, 0.827h, 0.933h);  // #22D3EE
        half3 sapphireAccent = half3(0.145h, 0.388h, 0.922h); // #2563EB
        half3 warningAmber = half3(0.984h, 0.749h, 0.141h);   // #FBBF24

        half3 rgb = deepCore * half(0.95);
        rgb = mix(rgb, darkEmerald, half(clamp(0.14 + m2 * 0.42 + (1.0 - z) * 0.18, 0.0, 0.85)));

        half sapphireAmount = half(clamp((m2 * 0.48 + (1.0 - m1) * 0.22) * (0.34 + sapphireMix * 0.46), 0.0, 0.65));
        rgb = mix(rgb, sapphireAccent, sapphireAmount * half(sphereMask * 0.55));

        rgb += emerald * half(internalMembranes * 0.82 + escapingCorona * 0.75 + softOuterHalo * 0.50);
        rgb += electricMint * half(internalMembranes * 0.46 + rimEnergy * 0.76 + escapingCorona * 0.42 + successPulse * 0.75);

        half cyanShare = half(clamp(0.20 + cyanMix * 0.55 + audioLevel * 0.28, 0.0, 0.82));
        half crestPower = half(clamp(filamentCrests * 0.85 + rimEnergy * 0.58 + successPulse * 0.65, 0.0, 1.35));
        half3 crestColor = mix(luminousMint, cyanHighlight, cyanShare * half(0.68));
        rgb += crestColor * crestPower;

        rgb += luminousMint * half(focusDot * fresnel * 0.45);

        if (errorMix > 0.01) {
            rgb = mix(rgb, warningAmber, half(clamp((filamentCrests + rimEnergy * 0.75) * errorMix * 0.85, 0.0, 0.85)));
        }

        float coreOpacity = isDark > 0.5
            ? mix(0.86, 0.99, clamp(internalMembranes + rimEnergy * 0.75, 0.0, 1.0))
            : mix(0.92, 0.995, clamp(internalMembranes + rimEnergy * 0.75, 0.0, 1.0));

        float coronaOpacity = clamp(
            escapingCorona * (isDark > 0.5 ? 0.76 : 0.42)
            + softOuterHalo * (isDark > 0.5 ? 0.68 : 0.30)
            + successPulse * 0.65,
            0.0,
            0.95
        );

        float alpha = clamp(max(sphereMask * coreOpacity, coronaOpacity) * radialFalloff, 0.0, 1.0);
        half3 premultiplied = clamp(rgb, 0.0h, 1.0h) * half(alpha);
        return half4(premultiplied, half(alpha));
    }
    """#

    let device: (any MTLDevice)?
    let commandQueue: (any MTLCommandQueue)?
    let pipelineState: (any MTLRenderPipelineState)?
    let lastCompileErrorDescription: String?

    var isSupported: Bool {
        device != nil && commandQueue != nil && pipelineState != nil
    }

    private init() {
        guard let mtlDevice = MTLCreateSystemDefaultDevice(),
              let queue = mtlDevice.makeCommandQueue() else {
            self.device = nil
            self.commandQueue = nil
            self.pipelineState = nil
            self.lastCompileErrorDescription = "No Metal device available."
            return
        }

        self.device = mtlDevice
        self.commandQueue = queue

        do {
            let library = try Self.compileLibrary(on: mtlDevice)
            guard let vertexFn = library.makeFunction(name: "emeraldPlasmaVertex"),
                  let fragmentFn = library.makeFunction(name: "emeraldPlasmaFragment") else {
                self.pipelineState = nil
                self.lastCompileErrorDescription = "Compiled Metal library missing plasma entrypoints."
                return
            }

            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFn
            descriptor.fragmentFunction = fragmentFn
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            descriptor.colorAttachments[0].isBlendingEnabled = false

            self.pipelineState = try mtlDevice.makeRenderPipelineState(descriptor: descriptor)
            self.lastCompileErrorDescription = nil
        } catch {
            self.pipelineState = nil
            self.lastCompileErrorDescription = error.localizedDescription
        }
    }

    nonisolated static func compileLibrary(on device: any MTLDevice) throws -> any MTLLibrary {
        let options = MTLCompileOptions()
        options.mathMode = .fast
        return try device.makeLibrary(source: shaderSource, options: options)
    }
}

#if canImport(UIKit)
/// On-demand Metal view (`isPaused = true`, `enableSetNeedsDisplay = false`) driven synchronously
/// from SwiftUI updates or bounded `TimelineView` frames, completely transparent outside the plasma glow.
struct EmeraldPlasmaMetalSurface: UIViewRepresentable {
    var uniforms: EmeraldPlasmaUniforms

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> MTKView {
        let cache = EmeraldPlasmaPipelineCache.shared
        let view = MTKView(frame: .zero, device: cache.device)
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.framebufferOnly = true
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.layer.isOpaque = false
        view.isUserInteractionEnabled = false
        view.delegate = context.coordinator
        context.coordinator.uniforms = uniforms
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.uniforms = uniforms
        guard uiView.bounds.width > 1, uiView.bounds.height > 1 else { return }
        let scale = max(uiView.contentScaleFactor, 1.0)
        let targetSize = CGSize(
            width: (uiView.bounds.width * scale).rounded(),
            height: (uiView.bounds.height * scale).rounded()
        )
        if uiView.drawableSize != targetSize && targetSize.width > 1 && targetSize.height > 1 {
            uiView.drawableSize = targetSize
        }
        uiView.draw()
    }

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        var uniforms = EmeraldPlasmaUniforms(
            resolutionAndTime: .zero,
            focusAndDrive: .zero,
            energyParams: SIMD4<Float>(0.22, 0.34, 1.0, 1.0),
            runtimeParams: SIMD4<Float>(0, 0, 0, 1)
        )

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            let cache = EmeraldPlasmaPipelineCache.shared
            guard let pipeline = cache.pipelineState,
                  let queue = cache.commandQueue,
                  let descriptor = view.currentRenderPassDescriptor,
                  let drawable = view.currentDrawable,
                  let commandBuffer = queue.makeCommandBuffer(),
                  let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
                return
            }

            var currentUniforms = uniforms
            currentUniforms.resolutionAndTime.x = Float(max(view.drawableSize.width, 1))
            currentUniforms.resolutionAndTime.y = Float(max(view.drawableSize.height, 1))

            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&currentUniforms, length: MemoryLayout<EmeraldPlasmaUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()

            commandBuffer.present(drawable)
            commandBuffer.commit()
        }
    }
}
#endif
