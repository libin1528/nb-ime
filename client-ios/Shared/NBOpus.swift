import AVFoundation

/// A single encoder per utterance. Store and replay the encoded packets verbatim.
final class NBOpus {
    enum Failure: Error { case unavailable, conversion }
    private let converter: AVAudioConverter
    private let pcm: AVAudioPCMBuffer
    private let compressed: AVAudioCompressedBuffer
    private static let frame = 320
    private var buffer: [Float] = []

    init() throws {
        var description = AudioStreamBasicDescription(mSampleRate: 16000, mFormatID: kAudioFormatOpus,
            mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 320, mBytesPerFrame: 0,
            mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
        guard let input = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
              let output = AVAudioFormat(streamDescription: &description),
              let converter = AVAudioConverter(from: input, to: output),
              let pcm = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(Self.frame)) else {
            throw Failure.unavailable
        }
        self.converter = converter
        converter.bitRate = 32000
        self.pcm = pcm
        compressed = AVAudioCompressedBuffer(format: output, packetCapacity: 1,
                                              maximumPacketSize: max(1275, converter.maximumOutputPacketSize))
    }

    /// Flush each capture callback immediately. A 1024-frame WebAudio source can
    /// yield six 20 ms packets at once. The gateway permits up to ten per block.
    func append(_ samples: [Float], final: Bool) throws -> [Data] {
        buffer.append(contentsOf: samples)
        var blocks: [Data] = []
        let frame = Self.frame
        guard let channel = pcm.floatChannelData?[0] else { throw Failure.conversion }
        if final && !buffer.isEmpty {
            buffer += Array(repeating: 0, count: (frame - buffer.count % frame) % frame)
        }
        var offset = 0
        var block = Data()
        var packetCount = 0
        while offset + frame <= buffer.count || final {
            let end = offset == buffer.count
            if !end {
                pcm.frameLength = AVAudioFrameCount(frame)
                buffer.withUnsafeBufferPointer { channel.update(from: $0.baseAddress! + offset, count: frame) }
            }
            compressed.packetCount = 0
            compressed.byteLength = 0
            var supplied = false
            var error: NSError?
            let status = converter.convert(to: compressed, error: &error) { [pcm] _, state in
                if end { state.pointee = .endOfStream; return nil }
                if supplied { state.pointee = .noDataNow; return nil }
                supplied = true
                state.pointee = .haveData
                return pcm
            }
            if supplied { offset += frame }
            if let error { throw error }
            guard status != .error else { throw Failure.conversion }
            if compressed.packetCount == 1 {
                let length = Int(compressed.byteLength)
                guard (1...1275).contains(length) else { throw Failure.conversion }
                block.append(UInt8(length >> 8))
                block.append(UInt8(truncatingIfNeeded: length))
                block.append(compressed.data.assumingMemoryBound(to: UInt8.self), count: length)
                packetCount += 1
                if packetCount == 10 {
                    blocks.append(block)
                    block = Data()
                    packetCount = 0
                }
            } else if !supplied {
                guard end && status == .endOfStream else { throw Failure.conversion }
                break
            }
        }
        buffer.removeFirst(offset)
        if !block.isEmpty { blocks.append(block) }
        return blocks
    }
}
