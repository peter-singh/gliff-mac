import CoreVideo
import Foundation
import Metal

/// Turns decoded NV12 pictures into an RGBA texture on the GPU: recombines
/// gliff's main and auxiliary streams into full 4:4:4 colour (or upsamples a
/// single 4:2:0 stream), then converts BT.709 limited range to RGB.
public final class Converter {
    public let device: MTLDevice
    public let queue: MTLCommandQueue
    public let library: MTLLibrary
    private let pipeline: MTLComputePipelineState
    private let cache: CVMetalTextureCache

    public static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Params { uint2 size; uint dual; uint pad; };

    // BT.709 limited range, the same constants as gliff-proto's color.rs.
    static float3 yuv_to_rgb(float y, float u, float v) {
        float yy = y - 16.0, cb = u - 128.0, cr = v - 128.0;
        float r = 1.1644 * yy + 1.7927 * cr;
        float g = 1.1644 * yy - 0.2132 * cb - 0.5329 * cr;
        float b = 1.1644 * yy + 2.1124 * cb;
        return clamp(float3(r, g, b) / 255.0, 0.0, 1.0);
    }

    // Layout (gliff-proto chroma.rs): main.Y = Y; main.UV = chroma at even
    // row, even column; aux.UV = chroma at even row, odd column; aux.Y top
    // half = U of odd rows, bottom half = V of odd rows.
    kernel void recombine(texture2d<float, access::read> mainY [[texture(0)]],
                          texture2d<float, access::read> mainUV [[texture(1)]],
                          texture2d<float, access::read> auxY [[texture(2)]],
                          texture2d<float, access::read> auxUV [[texture(3)]],
                          texture2d<float, access::write> out [[texture(4)]],
                          constant Params &P [[buffer(0)]],
                          uint2 p [[thread_position_in_grid]]) {
        if (p.x >= P.size.x || p.y >= P.size.y) return;
        float y = round(mainY.read(p).r * 255.0);
        float2 c;
        if (P.dual == 0) {
            c = mainUV.read(p / 2).rg;
        } else if ((p.y & 1) == 0) {
            uint2 q = p / 2;
            c = (p.x & 1) == 0 ? mainUV.read(q).rg : auxUV.read(q).rg;
        } else {
            uint row = (p.y - 1) / 2;
            c = float2(auxY.read(uint2(p.x, row)).r, auxY.read(uint2(p.x, P.size.y / 2 + row)).r);
        }
        c = round(c * 255.0);
        out.write(float4(yuv_to_rgb(y, c.x, c.y), 1.0), p);
    }

    struct VOut { float4 pos [[position]]; float2 uv; };

    vertex VOut quad_vertex(uint vid [[vertex_id]]) {
        float2 pos[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };
        float2 uv[4] = { float2(0, 1), float2(1, 1), float2(0, 0), float2(1, 0) };
        VOut o;
        o.pos = float4(pos[vid], 0, 1);
        o.uv = uv[vid];
        return o;
    }

    fragment float4 quad_fragment(VOut in [[stage_in]],
                                  texture2d<float> tex [[texture(0)]],
                                  sampler s [[sampler(0)]]) {
        return tex.sample(s, in.uv);
    }
    """

    public init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device, let queue = device.makeCommandQueue() else { return nil }
        do {
            library = try device.makeLibrary(source: Converter.shaderSource, options: nil)
            guard let fn = library.makeFunction(name: "recombine") else { return nil }
            pipeline = try device.makeComputePipelineState(function: fn)
        } catch {
            FileHandle.standardError.write("Metal shader failed: \(error)\n".data(using: .utf8)!)
            return nil
        }
        var c: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &c) == kCVReturnSuccess, let c else {
            return nil
        }
        self.device = device
        self.queue = queue
        cache = c
    }

    public func makeOutput(width: Int, height: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .shared
        return device.makeTexture(descriptor: d)
    }

    private func texture(_ pb: CVPixelBuffer, plane: Int, format: MTLPixelFormat) -> CVMetalTexture? {
        var t: CVMetalTexture?
        let w = CVPixelBufferGetWidthOfPlane(pb, plane)
        let h = CVPixelBufferGetHeightOfPlane(pb, plane)
        guard CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, pb, nil, format, w, h, plane, &t) == kCVReturnSuccess
        else { return nil }
        return t
    }

    /// Encode the conversion of `main` (and `aux`, for dual-stream 4:4:4)
    /// into `out`, which must match the main picture's size. Returns false
    /// when a picture could not be bound.
    @discardableResult
    public func encode(main: CVPixelBuffer, aux: CVPixelBuffer?, into out: MTLTexture, commandBuffer: MTLCommandBuffer) -> Bool {
        guard let my = texture(main, plane: 0, format: .r8Unorm),
              let muv = texture(main, plane: 1, format: .rg8Unorm) else { return false }
        var holds = [my, muv]
        var ay = my, auv = muv
        if let aux {
            guard CVPixelBufferGetWidth(aux) == CVPixelBufferGetWidth(main),
                  CVPixelBufferGetHeight(aux) == CVPixelBufferGetHeight(main),
                  let y = texture(aux, plane: 0, format: .r8Unorm),
                  let uv = texture(aux, plane: 1, format: .rg8Unorm) else { return false }
            ay = y
            auv = uv
            holds += [y, uv]
        }
        guard let enc = commandBuffer.makeComputeCommandEncoder() else { return false }
        var params: (UInt32, UInt32, UInt32, UInt32) = (UInt32(out.width), UInt32(out.height), aux == nil ? 0 : 1, 0)
        enc.setComputePipelineState(pipeline)
        enc.setTexture(CVMetalTextureGetTexture(my), index: 0)
        enc.setTexture(CVMetalTextureGetTexture(muv), index: 1)
        enc.setTexture(CVMetalTextureGetTexture(ay), index: 2)
        enc.setTexture(CVMetalTextureGetTexture(auv), index: 3)
        enc.setTexture(out, index: 4)
        enc.setBytes(&params, length: MemoryLayout.size(ofValue: params), index: 0)
        let tg = MTLSize(width: 16, height: 16, depth: 1)
        enc.dispatchThreads(MTLSize(width: out.width, height: out.height, depth: 1), threadsPerThreadgroup: tg)
        enc.endEncoding()
        // The Core Video textures must outlive the GPU's use of them.
        commandBuffer.addCompletedHandler { _ in _ = holds }
        return true
    }

    /// Convert synchronously and read the result back as RGBA bytes.
    public func convertToRGBA(main: CVPixelBuffer, aux: CVPixelBuffer?) -> (width: Int, height: Int, rgba: [UInt8])? {
        let w = CVPixelBufferGetWidth(main), h = CVPixelBufferGetHeight(main)
        guard let out = makeOutput(width: w, height: h), let cb = queue.makeCommandBuffer(),
              encode(main: main, aux: aux, into: out, commandBuffer: cb) else { return nil }
        cb.commit()
        cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        out.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return (w, h, bytes)
    }

    /// An NV12 (video range) pixel buffer holding `frame`, as the decoder
    /// would produce. Used by tests and the self-check.
    public static func pixelBuffer(_ frame: Nv12) -> CVPixelBuffer? {
        let attrs: [CFString: Any] = [
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
        ]
        var pb: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, frame.width, frame.height,
                                  kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs as CFDictionary, &pb) == kCVReturnSuccess,
              let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        for (plane, src, rows) in [(0, frame.y, frame.height), (1, frame.uv, frame.height / 2)] {
            let dst = CVPixelBufferGetBaseAddressOfPlane(pb, plane)!
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, plane)
            src.withUnsafeBytes { s in
                for r in 0..<rows {
                    (dst + r * stride).copyMemory(from: s.baseAddress! + r * frame.width, byteCount: frame.width)
                }
            }
        }
        return pb
    }
}
