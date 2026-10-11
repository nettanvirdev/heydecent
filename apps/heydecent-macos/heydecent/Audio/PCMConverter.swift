import AVFoundation
import Foundation

/// Streams audio buffers of any format into one target format, keeping resampler state between
/// buffers (no clicks at buffer edges). Not thread-safe: use from one thread at a time.
nonisolated final class PCMStreamConverter {
    let outputFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?

    init(outputFormat: AVAudioFormat) {
        self.outputFormat = outputFormat
    }

    /// Converts one buffer. Returns a newly allocated buffer (never the input), or nil when the
    /// converter produced nothing yet (resampler warm-up) or failed.
    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0 else { return nil }
        if buffer.format == outputFormat { return Self.copy(buffer) }
        if inputFormat != buffer.format || converter == nil {
            converter = AVAudioConverter(from: buffer.format, to: outputFormat)
            converter?.downmix = true
            inputFormat = buffer.format
        }
        guard let converter else { return nil }
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, out.frameLength > 0 else { return nil }
        return out
    }

    /// Drains whatever the resampler still holds (call once at end of stream).
    func flush() -> AVAudioPCMBuffer? {
        guard let converter, let inputFormat else { return nil }
        let ratio = outputFormat.sampleRate / inputFormat.sampleRate
        guard let out = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(4096 * max(ratio, 1)))
        else { return nil }
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            inputStatus.pointee = .endOfStream
            return nil
        }
        converter.reset()
        guard status != .error, out.frameLength > 0 else { return nil }
        return out
    }

    static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let out = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        out.frameLength = buffer.frameLength
        let src = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let dst = UnsafeMutableAudioBufferListPointer(out.mutableAudioBufferList)
        for i in 0..<min(src.count, dst.count) {
            guard let s = src[i].mData, let d = dst[i].mData else { continue }
            memcpy(d, s, Int(min(src[i].mDataByteSize, dst[i].mDataByteSize)))
        }
        return out
    }
}

/// Hands a non-Sendable audio object across threads where we know access is serialized
/// (a dedicated queue, or the main thread).
nonisolated struct AudioUnchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

nonisolated enum AudioPCM {
    /// Mono s16le bytes → Float32 samples.
    static func floats(fromInt16 data: Data) -> [Float] {
        let count = data.count / 2
        var out = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            for i in 0..<count {
                let v = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
                out[i] = Float(v) / 32768
            }
        }
        return out
    }

    /// First channel of a PCM buffer (Float32 or Int16) → mono s16le bytes.
    static func int16Data(from buffer: AVAudioPCMBuffer) -> Data {
        let n = Int(buffer.frameLength)
        guard n > 0 else { return Data() }
        var samples = [Int16](repeating: 0, count: n)
        if let f = buffer.floatChannelData?[0] {
            let stride = buffer.stride
            for i in 0..<n {
                let v = max(-1, min(1, f[i * stride]))
                samples[i] = Int16(v * 32767)
            }
        } else if let s = buffer.int16ChannelData?[0] {
            let stride = buffer.stride
            for i in 0..<n { samples[i] = s[i * stride] }
        } else if let s = buffer.int32ChannelData?[0] {
            let stride = buffer.stride
            for i in 0..<n { samples[i] = Int16(truncatingIfNeeded: s[i * stride] >> 16) }
        }
        return samples.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
