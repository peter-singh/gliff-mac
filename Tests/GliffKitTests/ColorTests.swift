@testable import GliffKit
import VideoToolbox
import XCTest

final class ChromaTests: XCTestCase {
    func random444(_ w: Int, _ h: Int, seed: UInt64) -> Yuv444 {
        var g = SplitMix(seed)
        var f = Yuv444(width: w, height: h)
        for i in 0..<w * h {
            f.y[i] = g.byte()
            f.u[i] = g.byte()
            f.v[i] = g.byte()
        }
        return f
    }

    func testSplitRecombineIsBitExact() {
        let src = random444(64, 36, seed: 1)
        let (main, aux) = Chroma.split(src)
        XCTAssertEqual(Chroma.recombine(main: main, aux: aux), src)
    }

    /// The Metal kernel must reproduce the CPU reference: recombine, then
    /// BT.709 limited range to RGB, within one step of rounding.
    func testMetalRecombineMatchesCPU() throws {
        guard let converter = Converter() else { throw XCTSkip("no Metal device (e.g. a CI virtual machine)") }
        // Odd multiples of 16 catch row-stride and thread-grid edge mistakes.
        for (w, h) in [(64, 36), (1922 / 2 * 2, 18), (250, 142)] {
            let src = random444(w, h, seed: UInt64(w * h))
            let (main, aux) = Chroma.split(src)
            let pm = try XCTUnwrap(Converter.pixelBuffer(main))
            let pa = try XCTUnwrap(Converter.pixelBuffer(aux))
            let got = try XCTUnwrap(converter.convertToRGBA(main: pm, aux: pa))
            XCTAssertEqual(got.width, w)
            XCTAssertEqual(got.height, h)
            assertClose(got.rgba, Chroma.toRGBA(src), "\(w)x\(h) dual")

            // Single 4:2:0 stream: chroma repeated over each 2x2 block.
            let single = try XCTUnwrap(converter.convertToRGBA(main: pm, aux: nil))
            assertClose(single.rgba, Chroma.toRGBA(Chroma.upsample(main)), "\(w)x\(h) single")
        }
    }

    func assertClose(_ a: [UInt8], _ b: [UInt8], _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.count, b.count, what, file: file, line: line)
        var worst = 0
        for i in 0..<min(a.count, b.count) { worst = max(worst, abs(Int(a[i]) - Int(b[i]))) }
        XCTAssertLessThanOrEqual(worst, 1, "\(what): largest channel difference \(worst)", file: file, line: line)
    }
}

/// Encodes a few frames with VideoToolbox's H.264 encoder and checks that
/// H264Decoder gets pictures back from the Annex B stream gliff would send.
final class DecoderTests: XCTestCase {
    func testDecodesAnnexBStream() throws {
        let (w, h) = (320, 180)
        let units = try encodeAnnexB(width: w, height: h, frames: 5)
        XCTAssertEqual(units.count, 5)
        let decoder = H264Decoder()
        var pictures = 0
        for (i, au) in units.enumerated() {
            if let pb = try decoder.decode(au) {
                pictures += 1
                XCTAssertEqual(CVPixelBufferGetWidth(pb), w)
                XCTAssertEqual(CVPixelBufferGetHeight(pb), h)
                XCTAssertEqual(CVPixelBufferGetPixelFormatType(pb), kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            } else {
                XCTFail("access unit \(i) gave no picture: the decoder is holding frames back")
            }
        }
        XCTAssertEqual(pictures, 5)
    }

    func testSliceBeforeParameterSetsFails() throws {
        let units = try encodeAnnexB(width: 64, height: 64, frames: 2)
        // Strip SPS/PPS from the first access unit.
        var slicesOnly: [UInt8] = []
        for nal in AnnexB.nalUnits(units[0]) where (nal.first! & 0x1f) == 5 {
            slicesOnly += [0, 0, 0, 1] + Array(nal)
        }
        XCTAssertFalse(slicesOnly.isEmpty)
        XCTAssertThrowsError(try H264Decoder().decode(slicesOnly))
    }

    /// Annex B access units, SPS and PPS in front of the keyframe, as the
    /// gliff server writes them.
    func encodeAnnexB(width: Int, height: Int, frames: Int) throws -> [[UInt8]] {
        var session: VTCompressionSession?
        XCTAssertEqual(VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
                                                  codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
                                                  imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                  outputCallback: nil, refcon: nil, compressionSessionOut: &session), noErr)
        let s = try XCTUnwrap(session)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
        var out: [[UInt8]] = []
        for i in 0..<frames {
            var g = SplitMix(UInt64(i + 1))
            var frame = Nv12(width: width, height: height)
            for k in 0..<frame.y.count { frame.y[k] = UInt8(16 + (k + i * 7) % 200) }
            for k in 0..<frame.uv.count { frame.uv[k] = 100 + g.byte() % 40 }
            let pb = try XCTUnwrap(Converter.pixelBuffer(frame))
            let done = expectation(description: "frame \(i)")
            VTCompressionSessionEncodeFrame(s, imageBuffer: pb, presentationTimeStamp: CMTime(value: Int64(i), timescale: 30),
                                            duration: .invalid, frameProperties: nil, infoFlagsOut: nil) { status, _, sample in
                defer { done.fulfill() }
                guard status == noErr, let sample else { return }
                out.append(Self.annexB(sample))
            }
            wait(for: [done], timeout: 5)
        }
        VTCompressionSessionInvalidate(s)
        return out
    }

    static func annexB(_ sample: CMSampleBuffer) -> [UInt8] {
        var bytes: [UInt8] = []
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let keyframe = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        if keyframe, let fmt = CMSampleBufferGetFormatDescription(sample) {
            for i in 0..<2 {
                var ptr: UnsafePointer<UInt8>?
                var size = 0
                CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: i, parameterSetPointerOut: &ptr,
                                                                   parameterSetSizeOut: &size, parameterSetCountOut: nil,
                                                                   nalUnitHeaderLengthOut: nil)
                if let ptr { bytes += [0, 0, 0, 1] + Array(UnsafeBufferPointer(start: ptr, count: size)) }
            }
        }
        let block = CMSampleBufferGetDataBuffer(sample)!
        var data = [UInt8](repeating: 0, count: CMBlockBufferGetDataLength(block))
        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: data.count, destination: &data)
        var i = 0
        while i + 4 <= data.count {
            let n = Int(data[i]) << 24 | Int(data[i + 1]) << 16 | Int(data[i + 2]) << 8 | Int(data[i + 3])
            bytes += [0, 0, 0, 1] + data[i + 4..<i + 4 + n]
            i += 4 + n
        }
        return bytes
    }
}

struct SplitMix {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func byte() -> UInt8 { UInt8(truncatingIfNeeded: next()) }
}
