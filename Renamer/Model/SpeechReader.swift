import AVFoundation
import Speech

/// Hears what is said at the start of a recording, with Apple's on-device speech engine, so a
/// voice memo can be named from its words. Nothing is sent anywhere.
nonisolated enum SpeechReader {
    /// How much of the recording is listened to. The opening says what it is about, and a long
    /// file shouldn't hold up the queue.
    static let listenFor: TimeInterval = 90

    /// The words spoken in the first stretch of the file, or an empty string when there is no
    /// audio, no recognisable speech, or no speech model for the Mac's language.
    @concurrent
    static func transcript(of asset: AVURLAsset) async -> String {
        (try? await transcribe(asset)) ?? ""
    }

    private static func transcribe(_ asset: AVURLAsset) async throws -> String {
        guard let locale = await supportedLocale() else { return "" }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        try await installModelIfNeeded(for: transcriber, locale: locale)
        try Task.checkCancellation()

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { return "" }
        let reader = try await OpeningAudioReader(asset: asset, targetFormat: format, seconds: listenFor)

        let results = Task.detached(priority: .userInitiated) {
            var text = ""
            for try await result in transcriber.results where result.isFinal {
                text += String(result.text.characters)
            }
            return text
        }
        do {
            if let lastSample = try await analyzer.analyzeSequence(AnalyzerInputSequence(reader: reader)) {
                try await analyzer.finalizeAndFinish(through: lastSample)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            await analyzer.cancelAndFinishNow()
            results.cancel()
            throw error
        }
        return try await results.value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The Mac's own language if the engine knows it, otherwise US English.
    private static func supportedLocale() async -> Locale? {
        if let current = await SpeechTranscriber.supportedLocale(equivalentTo: .current) { return current }
        return await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en_US"))
    }

    /// The speech model is a system download shared by every app; fetch it the first time.
    private static func installModelIfNeeded(for transcriber: SpeechTranscriber, locale: Locale) async throws {
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .installed:
            return
        case .unsupported:
            throw SpeechReaderError.unsupported
        case .supported, .downloading:
            break
        @unknown default:
            break
        }
        _ = try? await AssetInventory.reserve(locale: locale)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
    }
}

nonisolated enum SpeechReaderError: Error {
    case noAudioTrack
    case unsupported
    case unreadable
}

/// Decodes the opening of a file's audio (all tracks mixed to mono) into the PCM format the
/// speech analyzer asked for, one buffer at a time.
nonisolated final class OpeningAudioReader: @unchecked Sendable {
    private let reader: AVAssetReader
    private let output: AVAssetReaderAudioMixOutput
    private let readerFormat: AVAudioFormat
    private let targetFormat: AVAudioFormat
    private let converter: AVAudioConverter?
    private let lock = NSLock()

    init(asset: AVAsset, targetFormat: AVAudioFormat, seconds: TimeInterval) async throws {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw SpeechReaderError.noAudioTrack }
        reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: seconds, preferredTimescale: 600))
        let sampleRate = targetFormat.sampleRate
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw SpeechReaderError.unreadable }
        reader.add(output)
        guard let readerFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1,
                                               interleaved: targetFormat.channelCount == 1 ? targetFormat.isInterleaved : true) else {
            throw SpeechReaderError.unreadable
        }
        self.readerFormat = readerFormat
        self.targetFormat = targetFormat
        if readerFormat == targetFormat {
            converter = nil
        } else {
            guard let converter = AVAudioConverter(from: readerFormat, to: targetFormat) else { throw SpeechReaderError.unreadable }
            self.converter = converter
        }
        guard reader.startReading() else { throw SpeechReaderError.unreadable }
    }

    /// The next buffer in the analyzer's format, or nil at the end of the stretch being read.
    func next() throws -> AVAudioPCMBuffer? {
        lock.lock()
        defer { lock.unlock() }
        while true {
            guard let sample = output.copyNextSampleBuffer() else {
                if reader.status == .failed { throw SpeechReaderError.unreadable }
                return nil
            }
            let frames = CMSampleBufferGetNumSamples(sample)
            guard frames > 0 else { continue }
            guard let pcm = AVAudioPCMBuffer(pcmFormat: readerFormat, frameCapacity: AVAudioFrameCount(frames)) else {
                throw SpeechReaderError.unreadable
            }
            pcm.frameLength = AVAudioFrameCount(frames)
            let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: pcm.mutableAudioBufferList)
            guard status == noErr else { throw SpeechReaderError.unreadable }
            guard let converter else { return pcm }

            let ratio = targetFormat.sampleRate / readerFormat.sampleRate
            let capacity = AVAudioFrameCount((Double(frames) * ratio).rounded(.up)) + 64
            guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
                throw SpeechReaderError.unreadable
            }
            var handedOut = false
            var conversionError: NSError?
            let result = converter.convert(to: converted, error: &conversionError) { _, outStatus in
                if handedOut {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                handedOut = true
                outStatus.pointee = .haveData
                return pcm
            }
            if let conversionError { throw conversionError }
            if result == .error { throw SpeechReaderError.unreadable }
            if converted.frameLength == 0 { continue }
            return converted
        }
    }
}

/// Adapts the reader to the async sequence the speech analyzer consumes.
nonisolated struct AnalyzerInputSequence: AsyncSequence, Sendable {
    typealias Element = AnalyzerInput

    let reader: OpeningAudioReader

    func makeAsyncIterator() -> Iterator {
        Iterator(reader: reader)
    }

    struct Iterator: AsyncIteratorProtocol {
        let reader: OpeningAudioReader

        mutating func next() async throws -> AnalyzerInput? {
            try Task.checkCancellation()
            guard let buffer = try reader.next() else { return nil }
            return AnalyzerInput(buffer: buffer)
        }
    }
}
