import Foundation

// CPU reference for gliff's colour handling, ported from
// crates/gliff-proto/src/{chroma,color}.rs. The Metal kernel in
// Converter.swift is tested against these.

/// Planar 4:4:4, one byte per sample, stride == width.
public struct Yuv444: Equatable {
    public let width: Int
    public let height: Int
    public var y: [UInt8]
    public var u: [UInt8]
    public var v: [UInt8]

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
        y = [UInt8](repeating: 0, count: width * height)
        u = y
        v = y
    }
}

/// One NV12 frame, tightly packed: Y is w*h, UV is w*(h/2) interleaved.
public struct Nv12: Equatable {
    public let width: Int
    public let height: Int
    public var y: [UInt8]
    public var uv: [UInt8]

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
        y = [UInt8](repeating: 0, count: width * height)
        uv = [UInt8](repeating: 0, count: width * height / 2)
    }
}

public enum Chroma {
    /// Split 4:4:4 into gliff's main and auxiliary NV12 frames.
    public static func split(_ src: Yuv444) -> (main: Nv12, aux: Nv12) {
        let w = src.width, h = src.height
        precondition(w % 2 == 0 && h % 2 == 0, "dimensions must be even")
        var main = Nv12(width: w, height: h)
        var aux = Nv12(width: w, height: h)
        main.y = src.y
        for by in 0..<h / 2 {
            for bx in 0..<w / 2 {
                let s = 2 * by * w + 2 * bx
                let d = by * w + bx * 2
                main.uv[d] = src.u[s]
                main.uv[d + 1] = src.v[s]
                aux.uv[d] = src.u[s + 1]
                aux.uv[d + 1] = src.v[s + 1]
            }
        }
        let half = h / 2
        for y in 0..<half {
            let row = (2 * y + 1) * w
            aux.y.replaceSubrange(y * w..<(y + 1) * w, with: src.u[row..<row + w])
            aux.y.replaceSubrange((half + y) * w..<(half + y + 1) * w, with: src.v[row..<row + w])
        }
        return (main, aux)
    }

    /// Inverse of `split`.
    public static func recombine(main: Nv12, aux: Nv12) -> Yuv444 {
        let w = main.width, h = main.height
        var out = Yuv444(width: w, height: h)
        out.y = main.y
        for by in 0..<h / 2 {
            for bx in 0..<w / 2 {
                let s = 2 * by * w + 2 * bx
                let m = by * w + bx * 2
                out.u[s] = main.uv[m]
                out.v[s] = main.uv[m + 1]
                out.u[s + 1] = aux.uv[m]
                out.v[s + 1] = aux.uv[m + 1]
            }
        }
        let half = h / 2
        for y in 0..<half {
            let row = (2 * y + 1) * w
            out.u.replaceSubrange(row..<row + w, with: aux.y[y * w..<(y + 1) * w])
            out.v.replaceSubrange(row..<row + w, with: aux.y[(half + y) * w..<(half + y + 1) * w])
        }
        return out
    }

    /// Upsample one 4:2:0 frame by repeating each chroma sample over its 2x2 block.
    public static func upsample(_ main: Nv12) -> Yuv444 {
        let w = main.width, h = main.height
        var out = Yuv444(width: w, height: h)
        out.y = main.y
        for y in 0..<h {
            for x in 0..<w {
                let m = (y / 2) * w + (x / 2) * 2
                out.u[y * w + x] = main.uv[m]
                out.v[y * w + x] = main.uv[m + 1]
            }
        }
        return out
    }

    /// BT.709 limited range YUV 4:4:4 to RGBA (alpha 255).
    public static func toRGBA(_ src: Yuv444) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: src.width * src.height * 4)
        for i in 0..<src.width * src.height {
            let yy = Float(src.y[i]) - 16
            let cb = Float(src.u[i]) - 128
            let cr = Float(src.v[i]) - 128
            let r = 1.1644 * yy + 1.7927 * cr
            let g = 1.1644 * yy - 0.2132 * cb - 0.5329 * cr
            let b = 1.1644 * yy + 2.1124 * cb
            out[i * 4] = UInt8(r.rounded().clamped(0, 255))
            out[i * 4 + 1] = UInt8(g.rounded().clamped(0, 255))
            out[i * 4 + 2] = UInt8(b.rounded().clamped(0, 255))
        }
        return out
    }
}

extension Float {
    func clamped(_ lo: Float, _ hi: Float) -> Float { Swift.min(Swift.max(self, lo), hi) }
}
