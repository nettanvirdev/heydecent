import AVFoundation

/// Plays synthesized speech in order and reports progress so the bubble can reveal text in sync.
/// STUB — replaced by the real implementation (AVAudioEngine + AVAudioPlayerNode).
@Observable
final class SpeechPlayer {
    static let shared = SpeechPlayer()

    /// Output level 0…1 of what's playing (drives the notch "Speaking" bars).
    private(set) var outputLevel: Float = 0
    private(set) var isPlaying = false

    /// Called on the main actor as an utterance plays: (utteranceID, characters of its text spoken so far).
    var onProgress: ((Int, Int) -> Void)?
    /// Called on the main actor when an utterance finished playing (or failed): utteranceID.
    var onFinished: ((Int) -> Void)?

    /// Queues an utterance. Utterances play strictly in the order `play` is called; synthesis
    /// (the stream) may still be running while earlier ones play. Without character timings,
    /// progress is estimated from the audio duration.
    func play(id: Int, text: String, audio: AsyncThrowingStream<TTSChunk, Error>) {
        onFinished?(id)
    }

    /// Resolves when everything queued so far has played (or `stop()` was called).
    func waitUntilIdle() async {}

    /// Stops immediately and drops the queue.
    func stop() {}
}
