import Foundation
import CoreMedia
import VideoToolbox

extension EncoderProbe {
    /// Lazily once per process, with no frame or hardware access on a software test host.
    static let lowLatencyLTR: Bool = {
        if ProcessInfo.processInfo.environment["SILL_TEST_SOFTWARE_ENCODER"] == "1" { return false }
        var session: VTCompressionSession?
        let spec = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true] as CFDictionary
        let status = VTCompressionSessionCreate(allocator: nil, width: 256, height: 256,
                                                codecType: kCMVideoCodecType_HEVC, encoderSpecification: spec,
                                                imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        guard status == noErr, let session else { return false }
        defer { VTCompressionSessionInvalidate(session) }
        return VTSessionSetProperty(session, key: kVTCompressionPropertyKey_EnableLTR, value: kCFBooleanTrue) == noErr
    }()
}
