import Foundation

/// CPU inference for onnx-community/Nemotron-3-Diarization-ONNX.
/// Public references: the community graph/config.json and Hugging Face Transformers
/// modeling_nemotron3_diarization.py, Nemotron3DiarizationSpeakerCache (Apache-2.0,
/// Copyright 2026 HuggingFace Inc.). Follows the offline 340/40 chunk policy, 40-frame
/// FIFO, 300-frame update and 264-frame arrival-order speaker cache.
/// Model weights are separately licensed OpenMDW-1.1.
///
/// Speaker IDs are recording-local arrival-order channels 1..8, not identities.
/// Counting distinct channels is only a threshold-dependent ESTIMATE (at most eight).
/// Independent 0.5 thresholding retains simultaneous speakers; no forced argmax.
/// Cache top-k ties are resolved deterministically by index.
final class NemotronDiarizer {
    struct Turn: Equatable {
        var startMs: Int64, endMs: Int64, speaker: Int
    }
    static let hidden = 512, speakers = 8, factor = 8
    static let chunk = 340, right = 40, fifoSize = 40, cacheSize = 264, update = 300
    private let session: OrtSession
    private let frontend = NemotronFrontend()
    private let lock = NSLock()
    private var cancelled = false
    private var activeRun: OrtRunOptions?

    init(modelDirectory: URL) throws {
        let fm = FileManager.default
        let name = fm.fileExists(atPath: modelDirectory.appendingPathComponent("model_quantized.onnx").path)
            ? "model_quantized.onnx" : "model.onnx"
        let graph = modelDirectory.appendingPathComponent(name), data = modelDirectory.appendingPathComponent(name + "_data")
        guard fm.fileExists(atPath: graph.path), fm.fileExists(atPath: data.path) else {
            throw VoiceSpaceError("Nemotron requires model.onnx and model.onnx_data")
        }
        let options = try OrtSessionOptions(intraThreads: max(1, min(4, ProcessInfo.processInfo.activeProcessorCount)),
                                            interThreads: 1, optimizeAll: true,
                                            // Avoid retaining the largest chunk's allocation arena indefinitely.
                                            disableArena: true, disableMemoryPattern: true)
        session = try OrtSession(path: graph.path, options: options)
        guard session.inputNames.count == 3 else {
            throw VoiceSpaceError("Unsupported Nemotron graph inputs: \(session.inputNames)")
        }
        try Self.require(session.inputs, "input_features", .float, 3, 128)
        try Self.require(session.inputs, "cached_embeds", .float, 3, Self.hidden)
        try Self.require(session.inputs, "attention_mask", .int64, 2, -1)
        try Self.require(session.outputs, "logits", .float, 3, Self.speakers)
        try Self.require(session.outputs, "chunk_embeds", .float, 3, Self.hidden)
        try Self.require(session.outputs, "silence_embeds", .float, 1, Self.hidden)
    }

    private static func require(_ nodes: [String: OrtTensorInfo], _ name: String, _ type: OrtElementType, _ rank: Int, _ last: Int) throws {
        guard let info = nodes[name] else { throw VoiceSpaceError("Missing Nemotron tensor \(name)") }
        guard info.type == type, info.shape.count == rank, last <= 0 || info.shape[rank - 1] == Int64(last) else {
            throw VoiceSpaceError("Unsupported Nemotron tensor \(name)")
        }
    }

    /// Safe from another thread: terminates an in-flight ORT run.
    func cancel() {
        lock.withLock { cancelled = true; activeRun?.terminate() }
    }

    func close() { session.close() }

    private func checkCancelled() throws {
        if lock.withLock({ cancelled }) || Task.isCancelled { throw CancellationError() }
    }

    func diarize(_ audio: [Float], progress: ((String) -> Void)?) throws -> [Turn] {
        let hidden = Self.hidden, speakers = Self.speakers, factor = Self.factor
        try checkCancelled()
        var turns: [Turn] = []
        if audio.isEmpty { return turns }
        var state = State() // once per recording, NEVER once per chunk
        let validFeatures = audio.count / NemotronFrontend.hop
        let totalFeatures = validFeatures + 1 // public frontend retains one zero, masked terminal frame
        let totalEmbeds = (totalFeatures + factor - 1) / factor
        var starts = [Int64](repeating: -1, count: speakers)
        let durationMs = Int64(audio.count) * 1000 / 16000
        for start in stride(from: 0, to: totalEmbeds, by: Self.chunk) {
            try checkCancelled()
            let count = min(Self.chunk, totalEmbeds - start)
            let inputEmbeds = min(count + Self.right, totalEmbeds - start)
            let featureCount = min(inputEmbeds * factor, totalFeatures - start * factor)
            let features = try frontend.extract(audio, firstFrame: start * factor, frames: featureCount)
            let cached = state.embeds + state.fifo
            let cachedFrames = cached.count / hidden
            var mask = [Int64](repeating: 1, count: cachedFrames + inputEmbeds)
            for i in 0..<inputEmbeds { mask[cachedFrames + i] = (start + i) * factor < validFeatures ? 1 : 0 }
            progress?("Diarization \(Int64(start) * 100 / Int64(totalEmbeds))%")
            let run = try OrtRunOptions()
            try lock.withLock {
                if cancelled { throw CancellationError() }
                activeRun = run
            }
            defer { lock.withLock { activeRun = nil } }
            let result = try session.run([
                "input_features": OrtTensor(floats: features, shape: [1, Int64(featureCount), 128]),
                "cached_embeds": OrtTensor(floats: cached, shape: [1, Int64(cachedFrames), Int64(hidden)]),
                "attention_mask": OrtTensor(int64s: mask, shape: [1, Int64(mask.count)])
            ], outputs: ["logits", "chunk_embeds", "silence_embeds"], options: run)
            try checkCancelled()
            let logits = try Self.tensor(result, "logits", (cachedFrames + inputEmbeds) * factor * speakers)
            let chunk = try Self.tensor(result, "chunk_embeds", inputEmbeds * hidden)
            let silence = try Self.tensor(result, "silence_embeds", hidden)
            var f = 0
            while f < count * factor && start * factor + f < validFeatures {
                let time = Int64(start * factor + f) * 10
                for s in 0..<speakers {
                    let logit = logits[(cachedFrames * factor + f) * speakers + s]
                    guard logit.isFinite else { throw VoiceSpaceError("Non-finite Nemotron logits") }
                    let on = logit > 0 // sigmoid(logit) > .5
                    if on && starts[s] < 0 { starts[s] = time }
                    if !on && starts[s] >= 0 {
                        turns.append(Turn(startMs: starts[s], endMs: min(time, durationMs), speaker: s + 1)); starts[s] = -1
                    }
                }
                f += 1
            }
            state.update(chunk: chunk, logits: logits, silence: silence, mask: mask, count: count, cachedFrames: cachedFrames)
        }
        for s in 0..<speakers where starts[s] >= 0 { turns.append(Turn(startMs: starts[s], endMs: durationMs, speaker: s + 1)) }
        turns.sort { $0.startMs != $1.startMs ? $0.startMs < $1.startMs : $0.speaker < $1.speaker }
        try checkCancelled()
        progress?("Diarization 100%")
        return turns
    }

    private static func tensor(_ result: [String: OrtOutput], _ name: String, _ expected: Int) throws -> [Float] {
        guard let value = result[name] else { throw VoiceSpaceError("Missing output \(name)") }
        let values = try value.floats()
        guard values.count == expected else { throw VoiceSpaceError("Unexpected output size for \(name)") }
        return values
    }

    /// AOSC uses pre-transformer embeddings, not transformer output or averaged speaker vectors.
    struct State {
        var embeds: [Float] = [], probs: [Float] = [], fifo: [Float] = []
        var compressed = false

        mutating func update(chunk: [Float], logits: [Float], silence: [Float], mask: [Int64], count: Int, cachedFrames: Int) {
            let hidden = NemotronDiarizer.hidden, speakers = NemotronDiarizer.speakers, factor = NemotronDiarizer.factor
            let oldCache = embeds.count / hidden, oldFifo = fifo.count / hidden
            var pooled = [Float](repeating: 0, count: mask.count * speakers)
            for f in 0..<mask.count { for s in 0..<speakers {
                var sum = 0.0
                for k in 0..<factor { sum += 1 / (1 + exp(-Double(logits[(f * factor + k) * speakers + s]))) }
                pooled[f * speakers + s] = mask[f] == 0 ? 0 : Float(sum / Double(factor))
            } }
            var nextFifo = fifo + chunk[0..<(count * hidden)]
            let fifoFrames = oldFifo + count
            if fifoFrames > NemotronDiarizer.fifoSize {
                let popped = min(fifoFrames, max(NemotronDiarizer.update, fifoFrames - NemotronDiarizer.fifoSize))
                let fifoProbs = Array(pooled[(oldCache * speakers)..<((oldCache + oldFifo) * speakers)])
                    + pooled[(cachedFrames * speakers)..<((cachedFrames + count) * speakers)]
                let priorProbs = compressed ? probs : Array(pooled[0..<(oldCache * speakers)])
                embeds += nextFifo[0..<(popped * hidden)]
                probs = priorProbs + fifoProbs[0..<(popped * speakers)]
                nextFifo = Array(nextFifo[(popped * hidden)...])
                if embeds.count / hidden > NemotronDiarizer.cacheSize { compress(silence); compressed = true }
            }
            fifo = nextFifo
        }

        mutating func compress(_ silence: [Float]) {
            let hidden = NemotronDiarizer.hidden, speakers = NemotronDiarizer.speakers, cache = NemotronDiarizer.cacheSize
            let frames = embeds.count / hidden
            let width = frames + 1
            var scores = [Double](repeating: 0, count: speakers * width)
            for s in 0..<speakers {
                var positives = 0
                for f in 0..<frames {
                    let p = Double(probs[f * speakers + s])
                    var complements = 0.0
                    for k in 0..<speakers { complements += log(max(0.25, 1 - Double(probs[f * speakers + k]))) }
                    let score = log(max(0.25, p)) - log(max(0.25, 1 - p)) + complements - log(0.5)
                    scores[s * width + f] = p > 0.5 ? score : -Double.infinity
                    if scores[s * width + f] > 0 { positives += 1 }
                }
                // (264/8 - 1) * .5 = 16 positive frames per speaker.
                for f in 0..<frames {
                    if positives >= 16 && scores[s * width + f] <= 0 { scores[s * width + f] = -Double.infinity }
                    if f >= cache { scores[s * width + f] += 0.05 }
                }
                Self.boost(&scores, offset: s * width, frames: frames, top: 24, amount: -2 * log(0.5))
                Self.boost(&scores, offset: s * width, frames: frames, top: 48, amount: -log(0.5))
                scores[s * width + frames] = Double.infinity // one learned silence slot per speaker
            }
            let ranked = (0..<(speakers * width)).sorted { scores[$0] != scores[$1] ? scores[$0] > scores[$1] : $0 < $1 }
            var selected = (0..<cache).map { scores[ranked[$0]] == -Double.infinity ? ranked.count : ranked[$0] }
            selected.sort() // speaker-major, chronological within each speaker
            var nextEmbeds = [Float](repeating: 0, count: cache * hidden), nextProbs = [Float](repeating: 0, count: cache * speakers)
            for i in 0..<cache {
                let frame = selected[i] == ranked.count ? frames : selected[i] % width
                if frame == frames {
                    nextEmbeds.replaceSubrange((i * hidden)..<((i + 1) * hidden), with: silence)
                } else {
                    nextEmbeds.replaceSubrange((i * hidden)..<((i + 1) * hidden), with: embeds[(frame * hidden)..<((frame + 1) * hidden)])
                    nextProbs.replaceSubrange((i * speakers)..<((i + 1) * speakers), with: probs[(frame * speakers)..<((frame + 1) * speakers)])
                }
            }
            embeds = nextEmbeds; probs = nextProbs
        }

        private static func boost(_ scores: inout [Double], offset: Int, frames: Int, top: Int, amount: Double) {
            let indices = (0..<frames).sorted { scores[offset + $0] != scores[offset + $1] ? scores[offset + $0] > scores[offset + $1] : $0 < $1 }
            for i in 0..<min(top, frames) { scores[offset + indices[i]] += amount }
        }
    }
}
