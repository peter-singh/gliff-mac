import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

public enum AnnexB {
    public static let nalSlice: UInt8 = 1
    public static let nalIDR: UInt8 = 5
    public static let nalSPS: UInt8 = 7
    public static let nalPPS: UInt8 = 8

    /// Split an Annex B byte stream at its start codes. Each unit starts at
    /// its header byte; zero bytes before the next start code (the leading
    /// zero of a 4-byte code, trailing_zero_8bits) are dropped, which is safe
    /// because a NAL unit never ends in a zero byte.
    public static func nalUnits(_ d: [UInt8]) -> [ArraySlice<UInt8>] {
        var starts: [(code: Int, nal: Int)] = []
        var i = 0
        while i + 2 < d.count {
            if d[i] == 0, d[i + 1] == 0, d[i + 2] == 1 {
                starts.append((i, i + 3))
                i += 3
            } else {
                i += 1
            }
        }
        var units: [ArraySlice<UInt8>] = []
        for (k, s) in starts.enumerated() {
            var end = k + 1 < starts.count ? starts[k + 1].code : d.count
            while end > s.nal, d[end - 1] == 0 { end -= 1 }
            if end > s.nal { units.append(d[s.nal..<end]) }
        }
        return units
    }
}

public enum DecodeError: Error, CustomStringConvertible {
    case noParameterSets
    case format(OSStatus)
    case session(OSStatus)
    case buffer(OSStatus)
    case decode(OSStatus)

    public var description: String {
        switch self {
        case .noParameterSets: return "slice before any SPS/PPS"
        case let .format(s): return "format description failed (\(s))"
        case let .session(s): return "decoder session failed (\(s))"
        case let .buffer(s): return "sample buffer failed (\(s))"
        case let .decode(s): return "decode failed (\(s))"
        }
    }
}

/// Decodes one H.264 stream of Annex B access units with VideoToolbox into
/// NV12 (video range) pixel buffers that Metal can read. The server sends
/// SPS and PPS in front of every IDR, so a stream starts at a keyframe.
public final class H264Decoder {
    private var sps: [UInt8]?
    private var pps: [UInt8]?
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    public private(set) var hardware = false

    public init() {}

    deinit { invalidate() }

    public func invalidate() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
    }

    /// Decode one access unit. Returns nil when it held no picture.
    public func decode(_ accessUnit: [UInt8]) throws -> CVPixelBuffer? {
        var slices: [ArraySlice<UInt8>] = []
        var newSPS: [UInt8]?
        var newPPS: [UInt8]?
        for nal in AnnexB.nalUnits(accessUnit) {
            switch nal.first! & 0x1f {
            case AnnexB.nalSPS: newSPS = Array(nal)
            case AnnexB.nalPPS: newPPS = Array(nal)
            case AnnexB.nalSlice, AnnexB.nalIDR: slices.append(nal)
            default: break
            }
        }
        if (newSPS != nil && newSPS != sps) || (newPPS != nil && newPPS != pps) {
            sps = newSPS ?? sps
            pps = newPPS ?? pps
            try rebuild()
        }
        guard !slices.isEmpty else { return nil }
        guard let session, let format else { throw DecodeError.noParameterSets }

        // AVCC: each NAL unit behind a 4-byte big-endian length.
        let total = slices.reduce(0) { $0 + 4 + $1.count }
        var avcc = [UInt8]()
        avcc.reserveCapacity(total)
        for nal in slices {
            let n = UInt32(nal.count)
            avcc += [UInt8(n >> 24), UInt8(truncatingIfNeeded: n >> 16), UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)]
            avcc += nal
        }

        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: total,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: total, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard status == noErr, let block else { throw DecodeError.buffer(status) }
        status = avcc.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: total)
        }
        guard status == noErr else { throw DecodeError.buffer(status) }

        var sample: CMSampleBuffer?
        var size = total
        status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw DecodeError.buffer(status) }

        let result = DecodeResult()
        status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            st, _, image, _, _ in
            result.status = st
            result.image = image
        }
        if status == noErr { VTDecompressionSessionWaitForAsynchronousFrames(session) }
        if status == kVTInvalidSessionErr { invalidate(); try rebuild() }
        guard status == noErr else { throw DecodeError.decode(status) }
        guard result.status == noErr else { throw DecodeError.decode(result.status) }
        return result.image
    }

    private func rebuild() throws {
        invalidate()
        format = nil
        guard let sps, let pps else { return }
        var fmt: CMVideoFormatDescription?
        let status = sps.withUnsafeBufferPointer { s in
            pps.withUnsafeBufferPointer { p in
                let pointers = [s.baseAddress!, p.baseAddress!]
                let sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &fmt)
            }
        }
        guard status == noErr, let fmt else { throw DecodeError.format(status) }
        format = fmt

        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
        ]
        let spec: [CFString: Any] = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true]
        var s: VTDecompressionSession?
        let st = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault, formatDescription: fmt,
            decoderSpecification: spec as CFDictionary, imageBufferAttributes: attrs as CFDictionary,
            outputCallback: nil, decompressionSessionOut: &s)
        guard st == noErr, let s else { throw DecodeError.session(st) }
        VTSessionSetProperty(s, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        var hw: CFTypeRef?
        VTSessionCopyProperty(s, key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
                              allocator: kCFAllocatorDefault, valueOut: &hw)
        hardware = (hw as? Bool) ?? false
        session = s
    }
}

private final class DecodeResult {
    var status: OSStatus = noErr
    var image: CVImageBuffer?
}
