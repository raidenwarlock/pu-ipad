import AVFoundation
import Combine
import CoreImage
import CoreML
import Metal
import MetalFX
import QuartzCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VideoToolbox

// Video upscaler. Two engines, one button:
//  • Metal: MetalFX spatial scaler + a halo-free sharpen pass (no extra files needed)
//  • AI:    a Core ML image upscaler model the user adds (.mlmodel / .mlpackage)
// The normal player layers keep playing underneath (sound, picture-in-picture, AirPlay); the upscaled picture is
// drawn on top of them from a second copy of the decoded frames, so turning it off is instant.

enum UpscaleMode: Int {
    case off = 0
    case metal = 1
    case ai = 2
}

enum UpscalePrefs {
    private static let modeKey = "video_up_mode"
    private static let sharpKey = "video_up_sharp"
    private static let nameKey = "video_up_model"

    static var mode: UpscaleMode {
        get { UpscaleMode(rawValue: UserDefaults.standard.integer(forKey: modeKey)) ?? .off }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: modeKey) }
    }
    static var sharp: Double {
        get { UserDefaults.standard.object(forKey: sharpKey) == nil ? 0.35 : UserDefaults.standard.double(forKey: sharpKey) }
        set { UserDefaults.standard.set(newValue, forKey: sharpKey) }
    }
    static var modelName: String? {
        get { UserDefaults.standard.string(forKey: nameKey) }
        set { UserDefaults.standard.set(newValue, forKey: nameKey) }
    }
    static var dir: URL {
        let base: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Upscale", isDirectory: true)
    }
    static var compiledURL: URL { return dir.appendingPathComponent("model.mlmodelc", isDirectory: true) }
}

// MARK: - decoded frames of the MKV engine (a second decoder that follows the playing clock)

final class MKVFrameTap {
    private let lock = NSLock()
    private var pending: [CMSampleBuffer] = []
    private var ring: [(ns: Int64, pb: CVPixelBuffer)] = []
    private var synced = false
    private var enabledFlag = false
    private var closed = false
    private var gen = 0
    private var session: VTDecompressionSession? = nil
    private var fmt: CMFormatDescription? = nil
    private let queue = DispatchQueue(label: "pu.up.decode", qos: .userInitiated)
    private var timer: DispatchSourceTimer? = nil
    private let clock: () -> Int64

    init(clock: @escaping () -> Int64) {
        self.clock = clock
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(8))
        t.setEventHandler { [weak self] in self?.step() }
        t.resume()
        timer = t
    }

    var enabled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return enabledFlag }
        set {
            lock.lock()
            enabledFlag = newValue
            pending.removeAll()
            ring.removeAll()
            synced = false
            gen += 1
            lock.unlock()
        }
    }

    func now() -> Int64 { return clock() }

    private static func isKey(_ sb: CMSampleBuffer) -> Bool {
        guard let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false), CFArrayGetCount(atts) > 0 else { return true }
        let dict = unsafeBitCast(CFArrayGetValueAtIndex(atts, 0), to: CFDictionary.self)
        let key = Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque()
        return CFDictionaryGetValue(dict, key) == nil
    }

    private static func ptsNs(_ sb: CMSampleBuffer) -> Int64 {
        let s: Double = CMSampleBufferGetPresentationTimeStamp(sb).seconds
        return s.isFinite ? Int64(s * 1e9) : 0
    }

    /// Called by the engine for every compressed frame it hands to the screen.
    func push(_ sb: CMSampleBuffer) {
        lock.lock()
        defer { lock.unlock() }
        if closed || !enabledFlag { return }
        if !synced {
            if !MKVFrameTap.isKey(sb) { return }
            synced = true
        }
        if pending.count > 600 {
            pending.removeAll()
            synced = false
            return
        }
        pending.append(sb)
    }

    /// The engine jumped (seek): throw everything away and wait for the next key frame.
    func flush() {
        lock.lock()
        pending.removeAll()
        ring.removeAll()
        synced = false
        gen += 1
        lock.unlock()
    }

    func close() {
        lock.lock()
        closed = true
        pending.removeAll()
        ring.removeAll()
        gen += 1
        lock.unlock()
        timer?.cancel()
        timer = nil
        queue.async { [weak self] in
            guard let self = self else { return }
            if let s = self.session { VTDecompressionSessionInvalidate(s) }
            self.session = nil
        }
    }

    /// The newest decoded frame that is due at `ns`.
    func frame(at ns: Int64) -> (id: Int64, pb: CVPixelBuffer)? {
        lock.lock()
        defer { lock.unlock() }
        var pick: Int? = nil
        for (i, e) in ring.enumerated() where e.ns <= ns + 20_000_000 { pick = i }
        guard let p = pick else { return nil }
        let e = ring[p]
        if p > 0 { ring.removeFirst(p) }
        return (e.ns, e.pb)
    }

    // decoder queue

    private func step() {
        let t: Int64 = clock()
        while true {
            lock.lock()
            guard !closed, enabledFlag, let s = pending.first else { lock.unlock(); return }
            if MKVFrameTap.ptsNs(s) > t + 350_000_000 { lock.unlock(); return }
            pending.removeFirst()
            let g: Int = gen
            lock.unlock()
            decode(s, g)
        }
    }

    private func makeSession(_ fd: CMFormatDescription) {
        if let s = session { VTDecompressionSessionInvalidate(s) }
        session = nil
        fmt = fd
        // no pixel format asked for: the decoder hands over its own (8 or 10 bit YUV), nothing is converted or rounded
        let attrs: [String: Any] = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var s: VTDecompressionSession? = nil
        let st: OSStatus = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: fd, decoderSpecification: nil,
                                                        imageBufferAttributes: attrs as CFDictionary, outputCallback: nil,
                                                        decompressionSessionOut: &s)
        if st == noErr { session = s }
    }

    private func decode(_ s: CMSampleBuffer, _ g: Int) {
        guard let fd = CMSampleBufferGetFormatDescription(s) else { return }
        if session == nil || fmt == nil || !CFEqual(fd, fmt!) { makeSession(fd) }
        guard let ses = session else { return }
        var info = VTDecodeInfoFlags()
        let st: OSStatus = VTDecompressionSessionDecodeFrame(
            ses, sampleBuffer: s,
            flags: [._EnableAsynchronousDecompression, ._EnableTemporalProcessing],
            infoFlagsOut: &info
        ) { [weak self] status, _, image, pts, _ in
            guard status == noErr, let img = image, let self = self else { return }
            self.add(img, pts, g)
        }
        if st != noErr {
            VTDecompressionSessionInvalidate(ses)
            session = nil
        }
    }

    private func add(_ img: CVImageBuffer, _ pts: CMTime, _ g: Int) {
        let sec: Double = pts.seconds
        if !sec.isFinite { return }
        lock.lock()
        defer { lock.unlock() }
        if closed || g != gen { return }
        ring.append((Int64(sec * 1e9), img))
        ring.sort { $0.ns < $1.ns }
        if ring.count > 12 { ring.removeFirst(ring.count - 12) }
    }
}

// MARK: - Metal drawing (YUV → float16 → MetalFX → sharpen + dither)

private let upscaleShader = """
#include <metal_stdlib>
using namespace metal;

struct U { float2 scale; float sharp; float pad; };
struct YU { float4 rowR; float4 rowG; float4 rowB; float4 range; float4 misc; };
struct V { float4 pos [[position]]; float2 uv; };

vertex V up_vtx(uint vid [[vertex_id]], constant U &u [[buffer(0)]]) {
    float2 p[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };
    float2 t[4] = { float2(0, 1), float2(1, 1), float2(0, 0), float2(1, 0) };
    V o;
    o.pos = float4(p[vid] * u.scale, 0, 1);
    o.uv = t[vid];
    return o;
}

// 8 or 10 bit 4:2:0 video straight to float16 RGB (colours stay as encoded, nothing is rounded to 8 bit)
fragment half4 yuv_frag(V in [[stage_in]], texture2d<float> yT [[texture(0)]], texture2d<float> cT [[texture(1)]],
                        constant YU &u [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float ts = u.misc.x;
    float y = yT.sample(s, in.uv).r * ts;
    float2 c = cT.sample(s, in.uv).rg * ts;
    float Y = (y - u.range.x) * u.range.y;
    float cb = (c.x - u.range.z) * u.range.w;
    float cr = (c.y - u.range.z) * u.range.w;
    float3 yc = float3(Y, cb, cr);
    float3 rgb = float3(dot(u.rowR.xyz, yc), dot(u.rowG.xyz, yc), dot(u.rowB.xyz, yc));
    return half4(half3(clamp(rgb, 0.0, 1.0)), 1.0h);
}

fragment half4 rgb_frag(V in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    return half4(half3(tex.sample(s, in.uv).rgb), 1.0h);
}

fragment float4 up_frag(V in [[stage_in]], texture2d<float> tex [[texture(0)]], constant U &u [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 c = tex.sample(s, in.uv).rgb;
    float3 outc = c;
    if (u.sharp > 0.001) {
        float2 px = 1.0 / float2(tex.get_width(), tex.get_height());
        float3 n = tex.sample(s, in.uv + float2(0, -px.y)).rgb;
        float3 so = tex.sample(s, in.uv + float2(0, px.y)).rgb;
        float3 e = tex.sample(s, in.uv + float2(px.x, 0)).rgb;
        float3 w = tex.sample(s, in.uv + float2(-px.x, 0)).rgb;
        float3 avg = (n + so + e + w) * 0.25;
        float3 sh = c + (c - avg) * (u.sharp * 2.0);
        float3 mn = min(min(min(n, so), min(e, w)), c);
        float3 mx = max(max(max(n, so), max(e, w)), c);
        outc = clamp(sh, mn, mx);
    }
    // a whisper of noise so smooth gradients (sky, fades) don't band when squeezed into 8 bit
    float g = fract(52.9829189 * fract(dot(in.pos.xy, float2(0.06711056, 0.00583715)))) - 0.5;
    outc += g / 255.0;
    return float4(clamp(outc, 0.0, 1.0), 1);
}
"""

private struct UpU {
    var scale: SIMD2<Float>
    var sharp: Float
    var pad: Float = 0
}

private struct UpYU {
    var rowR: SIMD4<Float>
    var rowG: SIMD4<Float>
    var rowB: SIMD4<Float>
    var range: SIMD4<Float>
    var misc: SIMD4<Float>
}

final class UpscaleRenderer {
    enum Result { case drawn(Int, Int, Bool), skipped, hdr, failed }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private var cache: CVMetalTextureCache?
    private var pipeYUV: MTLRenderPipelineState?
    private var pipeRGB: MTLRenderPipelineState?
    private var pipeFinal: MTLRenderPipelineState?
    private var scaler: MTLFXSpatialScaler? = nil
    private var scalerKey: [Int] = []
    private var rgbTex: MTLTexture? = nil
    private var outTex: MTLTexture? = nil
    private var frames = 0
    private var tagged = -1
    let fxSupported: Bool

    init?() {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { return nil }
        device = d
        queue = q
        fxSupported = MTLFXSpatialScalerDescriptor.supportsDevice(d)
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, d, nil, &cache)
        guard cache != nil, let lib = try? d.makeLibrary(source: upscaleShader, options: nil),
              let v = lib.makeFunction(name: "up_vtx"), let fy = lib.makeFunction(name: "yuv_frag"),
              let fr = lib.makeFunction(name: "rgb_frag"), let ff = lib.makeFunction(name: "up_frag") else { return nil }
        func make(_ frag: MTLFunction, _ fmt: MTLPixelFormat) -> MTLRenderPipelineState? {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = v
            desc.fragmentFunction = frag
            desc.colorAttachments[0].pixelFormat = fmt
            return try? d.makeRenderPipelineState(descriptor: desc)
        }
        pipeYUV = make(fy, .rgba16Float)
        pipeRGB = make(fr, .rgba16Float)
        pipeFinal = make(ff, .bgra8Unorm)
        if pipeYUV == nil || pipeRGB == nil || pipeFinal == nil { return nil }
    }

    // MARK: picture facts

    private static func attachment(_ pb: CVPixelBuffer, _ key: CFString) -> String? {
        return CVBufferGetAttachment(pb, key, nil)?.takeUnretainedValue() as? String
    }

    /// 0 = BT.601, 1 = BT.709, 2 = BT.2020
    private static func matrix(_ pb: CVPixelBuffer) -> Int {
        if let m = attachment(pb, kCVImageBufferYCbCrMatrixKey) {
            if m == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String) { return 2 }
            if m == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) { return 0 }
            if m == (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String) { return 1 }
        }
        return CVPixelBufferGetHeight(pb) >= 720 ? 1 : 0
    }

    private static func isHDR(_ pb: CVPixelBuffer) -> Bool {
        guard let t = attachment(pb, kCVImageBufferTransferFunctionKey) else { return false }
        return t == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) || t == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
    }

    private func yuParams(_ fmt: OSType, _ matrix: Int) -> UpYU {
        let ten: Bool = fmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || fmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        let full: Bool = fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || fmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        var range: SIMD4<Float>
        if ten {
            range = full ? SIMD4<Float>(0, 1, 512.0 / 1023.0, 1) : SIMD4<Float>(64.0 / 1023.0, 1023.0 / 876.0, 512.0 / 1023.0, 1023.0 / 896.0)
        } else {
            range = full ? SIMD4<Float>(0, 1, 128.0 / 255.0, 1) : SIMD4<Float>(16.0 / 255.0, 255.0 / 219.0, 128.0 / 255.0, 255.0 / 224.0)
        }
        let ts: Float = ten ? 65535.0 / 65472.0 : 1
        switch matrix {
        case 2:
            return UpYU(rowR: SIMD4(1, 0, 1.4746, 0), rowG: SIMD4(1, -0.164553, -0.571353, 0), rowB: SIMD4(1, 1.8814, 0, 0), range: range, misc: SIMD4(ts, 0, 0, 0))
        case 0:
            return UpYU(rowR: SIMD4(1, 0, 1.402, 0), rowG: SIMD4(1, -0.344136, -0.714136, 0), rowB: SIMD4(1, 1.772, 0, 0), range: range, misc: SIMD4(ts, 0, 0, 0))
        default:
            return UpYU(rowR: SIMD4(1, 0, 1.5748, 0), rowG: SIMD4(1, -0.187324, -0.468124, 0), rowB: SIMD4(1, 1.8556, 0, 0), range: range, misc: SIMD4(ts, 0, 0, 0))
        }
    }

    // MARK: textures

    private func floatTexture(_ w: Int, _ h: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    private func ensureRGB(_ w: Int, _ h: Int) -> MTLTexture? {
        if let t = rgbTex, t.width == w, t.height == h { return t }
        rgbTex = floatTexture(w, h)
        scaler = nil
        return rgbTex
    }

    private func ensureScaler(_ rgb: MTLTexture, _ outW: Int, _ outH: Int) -> Bool {
        let key: [Int] = [rgb.width, rgb.height, outW, outH]
        if scaler != nil && key == scalerKey && outTex != nil { return true }
        scaler = nil
        guard fxSupported else { return false }
        let d = MTLFXSpatialScalerDescriptor()
        d.inputWidth = rgb.width
        d.inputHeight = rgb.height
        d.outputWidth = outW
        d.outputHeight = outH
        d.colorTextureFormat = .rgba16Float
        d.outputTextureFormat = .rgba16Float
        d.colorProcessingMode = .perceptual
        guard let s = d.makeSpatialScaler(device: device), let o = floatTexture(outW, outH) else { return false }
        outTex = o
        scaler = s
        scalerKey = key
        return true
    }

    private func setColorSpace(_ layer: CAMetalLayer, _ matrix: Int) {
        if tagged == matrix { return }
        tagged = matrix
        layer.colorspace = CGColorSpace(name: matrix == 2 ? CGColorSpace.itur_2020 : CGColorSpace.itur_709)
    }

    /// gravity: 0 fit, 2 fill, anything else stretch. `tag` is the original decoded frame (its colour info is used).
    func draw(_ pb: CVPixelBuffer, tag: CVPixelBuffer, to layer: CAMetalLayer, gravity: Int, sharp: Float, useFX: Bool) -> Result {
        guard let pipeYUV = pipeYUV, let pipeRGB = pipeRGB, let pipeFinal = pipeFinal, let cache = cache else { return .failed }
        if UpscaleRenderer.isHDR(tag) { return .hdr }
        let w: Int = CVPixelBufferGetWidth(pb)
        let h: Int = CVPixelBufferGetHeight(pb)
        let dw: CGFloat = layer.drawableSize.width
        let dh: CGFloat = layer.drawableSize.height
        if w < 2 || h < 2 || dw < 2 || dh < 2 { return .failed }
        var sx: Float = 1
        var sy: Float = 1
        if gravity == 0 || gravity == 2 {
            let sc: CGFloat = gravity == 0 ? min(dw / CGFloat(w), dh / CGFloat(h)) : max(dw / CGFloat(w), dh / CGFloat(h))
            sx = Float(CGFloat(w) * sc / dw)
            sy = Float(CGFloat(h) * sc / dh)
        }
        let outW: Int = max(Int((CGFloat(sx) * dw).rounded()), 2)
        let outH: Int = max(Int((CGFloat(sy) * dh).rounded()), 2)
        // already as big as the screen: nothing to gain, the normal layer looks the same or better
        if useFX && outW <= w + w / 20 && outH <= h + h / 20 { return .skipped }

        let fmt: OSType = CVPixelBufferGetPixelFormatType(pb)
        let isBGRA: Bool = fmt == kCVPixelFormatType_32BGRA
        let isYUV: Bool = fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            || fmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || fmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        if !isBGRA && !isYUV { return .failed }
        let mtx: Int = UpscaleRenderer.matrix(tag)

        guard let cb = queue.makeCommandBuffer() else { return .failed }
        var keep: [CVMetalTexture] = []
        var sample: MTLTexture
        let needFloat: Bool = isYUV || useFX

        if needFloat {
            guard let rgb = ensureRGB(w, h) else { return .failed }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = rgb
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return .failed }
            var u0 = UpU(scale: SIMD2<Float>(1, 1), sharp: 0)
            enc.setVertexBytes(&u0, length: MemoryLayout<UpU>.size, index: 0)
            if isYUV {
                let ten: Bool = fmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || fmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
                var yTex: CVMetalTexture? = nil
                var cTex: CVMetalTexture? = nil
                let cw: Int = CVPixelBufferGetWidthOfPlane(pb, 1)
                let ch: Int = CVPixelBufferGetHeightOfPlane(pb, 1)
                let s0: CVReturn = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, pb, nil, ten ? .r16Unorm : .r8Unorm, w, h, 0, &yTex)
                let s1: CVReturn = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, pb, nil, ten ? .rg16Unorm : .rg8Unorm, cw, ch, 1, &cTex)
                guard s0 == kCVReturnSuccess, s1 == kCVReturnSuccess, let yc = yTex, let cc = cTex,
                      let yt = CVMetalTextureGetTexture(yc), let ct = CVMetalTextureGetTexture(cc) else { enc.endEncoding(); return .failed }
                keep = [yc, cc]
                var yu: UpYU = yuParams(fmt, mtx)
                enc.setRenderPipelineState(pipeYUV)
                enc.setFragmentBytes(&yu, length: MemoryLayout<UpYU>.size, index: 0)
                enc.setFragmentTexture(yt, index: 0)
                enc.setFragmentTexture(ct, index: 1)
            } else {
                var t: CVMetalTexture? = nil
                let s0: CVReturn = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, pb, nil, .bgra8Unorm, w, h, 0, &t)
                guard s0 == kCVReturnSuccess, let tc = t, let tt = CVMetalTextureGetTexture(tc) else { enc.endEncoding(); return .failed }
                keep = [tc]
                enc.setRenderPipelineState(pipeRGB)
                enc.setFragmentTexture(tt, index: 0)
            }
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            enc.endEncoding()
            sample = rgb
            if useFX, ensureScaler(rgb, min(outW, 8192), min(outH, 8192)), let s = scaler, let to = outTex {
                s.colorTexture = rgb
                s.outputTexture = to
                s.inputContentWidth = w
                s.inputContentHeight = h
                s.encode(commandBuffer: cb)
                sample = to
            }
        } else {
            // 8-bit picture (AI result) drawn as it is
            var t: CVMetalTexture? = nil
            let s0: CVReturn = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, pb, nil, .bgra8Unorm, w, h, 0, &t)
            guard s0 == kCVReturnSuccess, let tc = t, let tt = CVMetalTextureGetTexture(tc) else { return .failed }
            keep = [tc]
            sample = tt
        }
        let usedFX: Bool = sample === outTex

        guard let drawable = layer.nextDrawable() else { return .failed }
        setColorSpace(layer, mtx)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return .failed }
        var u = UpU(scale: SIMD2<Float>(sx, sy), sharp: sharp)
        enc.setRenderPipelineState(pipeFinal)
        enc.setVertexBytes(&u, length: MemoryLayout<UpU>.size, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<UpU>.size, index: 0)
        enc.setFragmentTexture(sample, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
        cb.present(drawable)
        let keepPB: CVPixelBuffer = pb
        cb.addCompletedHandler { _ in _ = keep; _ = keepPB }
        cb.commit()
        frames += 1
        if frames % 120 == 0 { CVMetalTextureCacheFlush(cache, 0) }
        return .drawn(outW, outH, usedFX)
    }
}

// MARK: - AI upscaler (Core ML)

final class AIScaler {
    enum Size {
        case free
        case fixed(Int, Int)
        case choices([(Int, Int)])
        case range(ClosedRange<Int>, ClosedRange<Int>)
    }

    struct Failure: Error { let text: String }

    private let model: MLModel
    private let inName: String
    private let outName: String
    private let size: Size
    private let ci = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
    private var scale = 0
    var lastError = ""

    init(compiled url: URL) throws {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        let m = try MLModel(contentsOf: url, configuration: cfg)
        let desc = m.modelDescription
        guard let iName = desc.inputDescriptionsByName.first(where: { $0.value.type == .image })?.key,
              let iDesc = desc.inputDescriptionsByName[iName] else {
            throw Failure(text: "This model doesn't take a picture as input.")
        }
        guard let oName = desc.outputDescriptionsByName.first(where: { $0.value.type == .image })?.key else {
            throw Failure(text: "This model doesn't give a picture back, so it can't upscale video.")
        }
        model = m
        inName = iName
        outName = oName
        var sz: Size = .free
        if let c = iDesc.imageConstraint {
            let sc = c.sizeConstraint
            switch sc.type {
            case .range:
                let wr: NSRange = sc.pixelsWideRange
                let hr: NSRange = sc.pixelsHighRange
                sz = .range(wr.location...(wr.location + max(wr.length, 0)), hr.location...(hr.location + max(hr.length, 0)))
            case .enumerated:
                let list: [(Int, Int)] = sc.enumeratedImageSizes.map { ($0.pixelsWide, $0.pixelsHigh) }
                if list.count == 1 { sz = .fixed(list[0].0, list[0].1) }
                else if list.count > 1 { sz = .choices(list) }
            default:
                if c.pixelsWide > 0 && c.pixelsHigh > 0 { sz = .fixed(c.pixelsWide, c.pixelsHigh) }
            }
        }
        size = sz
    }

    var describe: String {
        switch size {
        case .free: return "any size"
        case .fixed(let w, let h): return "\(w)×\(h) pieces"
        case .choices(let l): return l.map { "\($0.0)×\($0.1)" }.joined(separator: ", ")
        case .range: return "flexible size"
        }
    }

    private func tile(_ vw: Int, _ vh: Int) -> (Int, Int) {
        func up8(_ v: Int) -> Int { return ((v + 7) / 8) * 8 }
        switch size {
        case .free: return (up8(vw), up8(vh))
        case .fixed(let w, let h): return (w, h)
        case .choices(let list):
            // the smallest size that holds the whole frame (no cutting into pieces); otherwise the biggest, in pieces
            let fits: [(Int, Int)] = list.filter { $0.0 >= vw && $0.1 >= vh }
            if let f = fits.min(by: { $0.0 * $0.1 < $1.0 * $1.1 }) { return f }
            return list.max(by: { $0.0 * $0.1 < $1.0 * $1.1 }) ?? (vw, vh)
        case .range(let wr, let hr):
            return (min(max(up8(vw), wr.lowerBound), wr.upperBound), min(max(up8(vh), hr.lowerBound), hr.upperBound))
        }
    }

    private func buffer(_ w: Int, _ h: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer? = nil
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        let st: CVReturn = CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
        return st == kCVReturnSuccess ? pb : nil
    }

    private func predict(_ pb: CVPixelBuffer) -> CVPixelBuffer? {
        do {
            let fp = try MLDictionaryFeatureProvider(dictionary: [inName: MLFeatureValue(pixelBuffer: pb)])
            let r = try model.prediction(from: fp)
            return r.featureValue(for: outName)?.imageBufferValue
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    /// One frame in, the bigger frame out (cut into pieces when the model only takes a fixed size).
    func run(_ src: CVPixelBuffer) -> CVPixelBuffer? {
        let vw: Int = CVPixelBufferGetWidth(src)
        let vh: Int = CVPixelBufferGetHeight(src)
        let (tw, th) = tile(vw, vh)
        if tw < 8 || th < 8 { return nil }
        let clamped: CIImage = CIImage(cvPixelBuffer: src).clampedToExtent()
        var canvas: CIImage? = nil
        var sc: Int = scale
        var y = 0
        while y < vh {
            var x = 0
            while x < vw {
                let rect = CGRect(x: x, y: y, width: tw, height: th)
                let piece: CIImage = clamped.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -CGFloat(x), y: -CGFloat(y)))
                guard let tin = buffer(tw, th) else { return nil }
                ci.render(piece, to: tin)
                guard let out = predict(tin) else { return nil }
                if sc == 0 {
                    sc = max(1, Int((Double(CVPixelBufferGetWidth(out)) / Double(tw)).rounded()))
                    scale = sc
                }
                let placed: CIImage = CIImage(cvPixelBuffer: out).transformed(by: CGAffineTransform(translationX: CGFloat(x * sc), y: CGFloat(y * sc)))
                if let c = canvas { canvas = placed.composited(over: c) } else { canvas = placed }
                x += tw
            }
            y += th
        }
        guard let c = canvas else { return nil }
        let ow: Int = vw * sc
        let oh: Int = vh * sc
        guard let dst = buffer(ow, oh) else { return nil }
        ci.render(c.cropped(to: CGRect(x: 0, y: 0, width: ow, height: oh)), to: dst)
        return dst
    }
}

// MARK: - the upscaler the player owns

@MainActor
final class Upscaler: ObservableObject {
    @Published var mode: UpscaleMode = UpscalePrefs.mode
    @Published var sharp: Double = UpscalePrefs.sharp
    @Published var status = ""
    @Published var modelName: String? = UpscalePrefs.modelName
    @Published var importing = false

    var gravity = 0 { didSet { if gravity != oldValue { dirty = true } } }
    private var dirty = true

    private weak var layer: CAMetalLayer? = nil
    private var renderer: UpscaleRenderer? = nil
    private var rendererFailed = false
    private var link: CADisplayLink? = nil
    private let target = UpscaleLinkTarget()

    // sources
    private weak var item: AVPlayerItem? = nil
    private var output: AVPlayerItemVideoOutput? = nil
    private var lastAV: CVPixelBuffer? = nil
    private var avCount: Int64 = 0
    private var avFormatIdx = 0
    private var avAttachedAt: Double = 0
    private let avFormats: [OSType] = [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_32BGRA]
    private var tap: MKVFrameTap? = nil

    // pictures
    private var lastId: Int64 = -1
    private var showing = false

    // AI
    private var ai: AIScaler? = nil
    private var aiLoadTried = false
    private var aiBusy = false
    private var aiLastIn: Int64 = -1
    private var aiFrame: CVPixelBuffer? = nil
    private var aiFresh = false
    private var aiSlow = 0
    private let aiQueue = DispatchQueue(label: "pu.up.ai", qos: .userInitiated)

    init() {
        target.owner = self
    }

    // MARK: wiring (called by the player)

    func bind(layer: CAMetalLayer) {
        self.layer = layer
        layer.isHidden = true
        showing = false
        dirty = true
        if mode != .off { startLink() }
    }

    func layoutChanged() { dirty = true }

    func setItem(_ it: AVPlayerItem?) {
        detachOutput()
        item = it
        lastAV = nil
        resetPictures()
        if mode != .off { attachOutput() }
    }

    func bind(engine: MKVEngine?) {
        tap?.close()
        tap = nil
        resetPictures()
        guard let e = engine else { return }
        let t = MKVFrameTap(clock: { [weak e] in e?.currentNs ?? 0 })
        t.enabled = mode != .off
        e.videoTap = { [weak t] sb in t?.push(sb) }
        e.flushTap = { [weak t] in t?.flush() }
        tap = t
    }

    func stop() {
        link?.invalidate()
        link = nil
        detachOutput()
        tap?.close()
        tap = nil
        layer?.isHidden = true
        showing = false
    }

    // MARK: settings

    func setMode(_ m: UpscaleMode) {
        mode = m
        UpscalePrefs.mode = m
        dirty = true
        resetPictures()
        if m == .off {
            link?.invalidate()
            link = nil
            detachOutput()
            tap?.enabled = false
            layer?.isHidden = true
            showing = false
            status = ""
            return
        }
        attachOutput()
        tap?.enabled = true
        if m == .ai { loadModelIfNeeded() }
        startLink()
        status = m == .ai ? (ai == nil ? "Choose an AI model below." : "") : ""
    }

    func setSharp(_ v: Double) {
        sharp = v
        UpscalePrefs.sharp = v
        dirty = true
    }

    // MARK: sources

    private func attachOutput() {
        guard output == nil, let it = item else { return }
        // 10-bit YUV first (keeps every bit of 8 and 10 bit video); plain 8-bit RGB only if the system can't deliver that
        let o = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: avFormats[min(avFormatIdx, avFormats.count - 1)],
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        it.add(o)
        output = o
        avAttachedAt = CACurrentMediaTime()
    }

    private func detachOutput() {
        if let o = output { item?.remove(o) }
        output = nil
    }

    private func resetPictures() {
        lastId = -1
        aiLastIn = -1
        aiFrame = nil
        aiFresh = false
        dirty = true
        if showing {
            layer?.isHidden = true
            showing = false
        }
    }

    private func currentFrame() -> (id: Int64, pb: CVPixelBuffer)? {
        if let t = tap { return t.frame(at: t.now()) }
        guard let o = output else { return nil }
        if avCount == 0 && avFormatIdx + 1 < avFormats.count && CACurrentMediaTime() - avAttachedAt > 2.5 {
            avFormatIdx += 1
            detachOutput()
            attachOutput()
            return nil
        }
        let t: CMTime = o.itemTime(forHostTime: CACurrentMediaTime())
        if o.hasNewPixelBuffer(forItemTime: t), let pb = o.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) {
            avCount += 1
            lastAV = pb
            return (avCount, pb)
        }
        if let pb = lastAV { return (avCount, pb) }
        return nil
    }

    // MARK: draw loop

    private func startLink() {
        if link != nil { return }
        if renderer == nil && !rendererFailed {
            renderer = UpscaleRenderer()
            if renderer == nil {
                rendererFailed = true
                status = "This iPad can't run the upscaler."
            }
        }
        guard renderer != nil else { return }
        layer?.device = renderer?.device
        layer?.pixelFormat = .bgra8Unorm
        layer?.framebufferOnly = true
        let l = CADisplayLink(target: target, selector: #selector(UpscaleLinkTarget.tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 120, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
    }

    fileprivate func tick() {
        guard mode != .off, let layer = layer, let r = renderer else { return }
        if layer.device == nil { layer.device = r.device }
        guard let frame = currentFrame() else {
            if showing { layer.isHidden = true; showing = false }
            return
        }
        var pb: CVPixelBuffer = frame.pb
        var useFX: Bool = mode == .metal
        let isNew: Bool = frame.id != lastId

        if mode == .ai, let ai = ai {
            if isNew && !aiBusy {
                aiBusy = true
                aiLastIn = frame.id
                let t0: Double = CACurrentMediaTime()
                let src: CVPixelBuffer = frame.pb
                let inId: Int64 = frame.id
                aiQueue.async { [weak self] in
                    let out: CVPixelBuffer? = ai.run(src)
                    let dt: Double = CACurrentMediaTime() - t0
                    let err: String = ai.lastError
                    Task { @MainActor in self?.aiDone(out, dt, inId, err) }
                }
            }
            lastId = frame.id
            guard let a = aiFrame else {
                if showing { layer.isHidden = true; showing = false }
                return
            }
            if !aiFresh && !dirty { return }
            pb = a
            useFX = false
        } else {
            if mode == .ai && ai == nil { useFX = true }      // no model yet: fall back to the Metal scaler
            if !isNew && !dirty { return }
            lastId = frame.id
        }
        dirty = false
        aiFresh = false
        let res: UpscaleRenderer.Result = r.draw(pb, tag: frame.pb, to: layer, gravity: gravity, sharp: Float(sharp), useFX: useFX)
        switch res {
        case .drawn(let w, let h, let fx):
            if !showing { layer.isHidden = false; showing = true }
            let src: String = "\(CVPixelBufferGetHeight(frame.pb))p"
            let how: String = mode == .ai && ai != nil ? "AI" : (fx ? "MetalFX" : "smooth + sharpen")
            let line: String = "\(src) → \(h)p · \(how)"
            _ = w
            if status != line { status = line }
        case .skipped:
            if showing { layer.isHidden = true; showing = false }
            let line = "Already as sharp as the screen, nothing to upscale."
            if status != line { status = line }
        case .hdr:
            if showing { layer.isHidden = true; showing = false }
            let line = "HDR video: the upscaler stays off so the HDR picture is kept."
            if status != line { status = line }
        case .failed:
            break
        }
    }

    private func aiDone(_ out: CVPixelBuffer?, _ dt: Double, _ inId: Int64, _ err: String) {
        aiBusy = false
        guard mode == .ai else { return }
        guard let o = out else {
            status = err.isEmpty ? "The AI model couldn't process this video, using Metal instead." : "AI model error: \(err). Using Metal instead."
            setMode(.metal)
            return
        }
        aiFrame = o
        aiFresh = true
        if dt > 0.4 { aiSlow += 1 } else { aiSlow = 0 }
        if aiSlow >= 6 {
            aiSlow = 0
            setMode(.metal)
            status = "This AI model is too slow for this video, so Metal is used. Try a smaller video or a lighter model."
        }
    }

    // MARK: AI model

    func loadModelIfNeeded() {
        if ai != nil || aiLoadTried { return }
        aiLoadTried = true
        let url: URL = UpscalePrefs.compiledURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        Task {
            do {
                let m: AIScaler = try await Task.detached(priority: .userInitiated) { try AIScaler(compiled: url) }.value
                self.ai = m
                self.dirty = true
            } catch {
                self.status = "Couldn't load the saved model: \(error.localizedDescription)"
            }
        }
    }

    func importModel(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let src = urls.first else { return }
        importing = true
        status = "Preparing the model…"
        Task {
            let ok: Bool = src.startAccessingSecurityScopedResource()
            defer { if ok { src.stopAccessingSecurityScopedResource() } }
            do {
                let fm = FileManager.default
                try fm.createDirectory(at: UpscalePrefs.dir, withIntermediateDirectories: true)
                let tmp: URL = UpscalePrefs.dir.appendingPathComponent("import-" + src.lastPathComponent)
                try? fm.removeItem(at: tmp)
                try fm.copyItem(at: src, to: tmp)
                var compiled: URL = tmp
                if tmp.pathExtension.lowercased() != "mlmodelc" { compiled = try await MLModel.compileModel(at: tmp) }
                let dest: URL = UpscalePrefs.compiledURL
                try? fm.removeItem(at: dest)
                try fm.copyItem(at: compiled, to: dest)
                if compiled != tmp { try? fm.removeItem(at: compiled) }
                try? fm.removeItem(at: tmp)
                let m: AIScaler = try await Task.detached(priority: .userInitiated) { try AIScaler(compiled: dest) }.value
                self.ai = m
                self.aiLoadTried = true
                let name: String = src.deletingPathExtension().lastPathComponent
                UpscalePrefs.modelName = name
                self.modelName = name
                self.status = "Model ready (\(m.describe))."
                self.dirty = true
            } catch let e as AIScaler.Failure {
                try? FileManager.default.removeItem(at: UpscalePrefs.compiledURL)
                self.status = e.text
            } catch {
                try? FileManager.default.removeItem(at: UpscalePrefs.compiledURL)
                self.status = "Couldn't use this file: \(error.localizedDescription)"
            }
            self.importing = false
        }
    }

    func removeModel() {
        try? FileManager.default.removeItem(at: UpscalePrefs.compiledURL)
        UpscalePrefs.modelName = nil
        modelName = nil
        ai = nil
        aiLoadTried = false
        aiFrame = nil
        if mode == .ai { setMode(.metal) }
        status = "Model removed."
    }
}

@MainActor
final class UpscaleLinkTarget: NSObject {
    weak var owner: Upscaler?
    @objc func tick() { owner?.tick() }
}

// MARK: - the layer the picture is drawn on

final class UpscaleHostView: UIView {
    override class var layerClass: AnyClass { return CAMetalLayer.self }
    var metalLayer: CAMetalLayer { return layer as! CAMetalLayer }
    weak var upscaler: Upscaler?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let s: CGFloat = window?.screen.scale ?? UIScreen.main.scale
        metalLayer.contentsScale = s
        let size = CGSize(width: max(bounds.width * s, 1), height: max(bounds.height * s, 1))
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
        upscaler?.layoutChanged()
    }
}

// MARK: - button and panel

struct PlayerUpscaleButton: View {
    @ObservedObject var up: Upscaler
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "sparkles")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(up.mode != .off ? VP.accent : Color.white)
                .frame(width: 46, height: 46)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

private struct UpPill: View {
    let label: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Capsule().fill(on ? VP.accent : Color.white.opacity(0.16)))
        }
        .buttonStyle(.plain)
    }
}

struct UpscalePanel: View {
    @ObservedObject var model: PlayerModel
    @ObservedObject var up: Upscaler
    let container: CGSize
    @State private var picking = false

    private let dim = Color(hex: 0xB0B8C4)

    private var blurb: String {
        switch up.mode {
        case .off: return "Plays the video as it is."
        case .metal: return "Apple’s MetalFX scaler plus a sharpen pass. Smooth on any video, no extra files."
        case .ai: return "A Core ML upscaler model you add. Works best on small videos (480p or lower); if it can’t keep up, Metal takes over."
        }
    }

    var body: some View {
        let w: CGFloat = min(container.width * 0.92, 480)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Upscale").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                    Spacer()
                    Button { model.showUpscale = false; model.hudBump += 1 } label: {
                        Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 44, height: 44).contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
                HStack(spacing: 8) {
                    UpPill(label: "Off", on: up.mode == .off) { up.setMode(.off) }
                    UpPill(label: "Metal", on: up.mode == .metal) { up.setMode(.metal) }
                    UpPill(label: "AI", on: up.mode == .ai) { up.setMode(.ai) }
                }
                Text(blurb).font(.system(size: 14)).foregroundStyle(dim)
                if up.mode != .off {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Sharpness").font(.system(size: 15)).foregroundStyle(.white)
                            Spacer()
                            Text("\(Int((up.sharp * 100).rounded()))%").font(.system(size: 14).monospacedDigit()).foregroundStyle(dim)
                        }
                        Slider(value: Binding(get: { up.sharp }, set: { up.setSharp($0) }), in: 0...1)
                            .tint(VP.accent)
                    }
                }
                if up.mode == .ai {
                    Divider().overlay(Color.white.opacity(0.15))
                    Text(up.modelName.map { "Model: \($0)" } ?? "No model added yet").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    Text("Add a Core ML image upscaler (.mlmodel or .mlpackage) from Files. It must take a picture in and give a bigger picture out.")
                        .font(.system(size: 13)).foregroundStyle(dim)
                    HStack(spacing: 8) {
                        UpPill(label: up.importing ? "Preparing…" : (up.modelName == nil ? "Choose model" : "Replace model"), on: false) {
                            if !up.importing { picking = true }
                        }
                        if up.modelName != nil {
                            UpPill(label: "Remove", on: false) { up.removeModel() }
                        }
                    }
                }
                if !up.status.isEmpty {
                    Text(up.status).font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.8))
                }
                if model.inPip {
                    Text("The upscaled picture isn’t shown in picture-in-picture.").font(.system(size: 13)).foregroundStyle(dim)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 18).padding(.top, 4)
        }
        .frame(width: w)
        .frame(maxHeight: min(container.height * 0.85, 560))
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(hex: 0x111114))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.16), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 8)
        .contentShape(Rectangle())
        .onTapGesture { }
        .background(
            Color.clear.fileImporter(isPresented: $picking, allowedContentTypes: [.item, .folder], allowsMultipleSelection: false) { r in
                up.importModel(r)
            }
        )
    }
}
