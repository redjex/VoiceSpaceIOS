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
    // 2.56s commit stride and 640ms lookahead.
    static let liveChunk = 32, liveRight = 8
    fileprivate let session: OrtSession
    private let frontend = NemotronFrontend()
    fileprivate let lock = NSLock()
    fileprivate var cancelled = false
    fileprivate var activeRun: OrtRunOptions?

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

    fileprivate func checkCancelled() throws {
        if lock.withLock({ cancelled }) || Task.isCancelled { throw CancellationError() }
    }

    typealias FeatureSource = (Int64, Int) throws -> [Float]

    func diarize(_ audio: [Float], progress: ((String) -> Void)?) throws -> [Turn] {
        try diarize(samples: Int64(audio.count), source: { try self.frontend.extract(audio, firstFrame: Int($0), frames: $1) }, progress: progress)
    }

    /// Diarize a finalized PCM16 LE mono 16 kHz file whose samples start dataOffset bytes in (0 or a recorder WAV header).
    func diarize(file: URL, dataOffset: Int = 0, progress: ((String) -> Void)?) throws -> [Turn] {
        let pcm = try FileHandle(forReadingFrom: file)
        defer { try? pcm.close() }
        let bytes = Int64(try pcm.seekToEnd()) - Int64(dataOffset)
        guard bytes >= 0, bytes & 1 == 0 else { throw VoiceSpaceError("Incomplete PCM16 sample") }
        let samples = bytes / 2
        return try diarize(samples: samples, source: {
            try self.frontend.extract(pcm, dataOffset: dataOffset, samples: samples, firstFrame: $0, frames: $1)
        }, progress: progress)
    }

    private func diarize(samples: Int64, source: FeatureSource, progress: ((String) -> Void)?) throws -> [Turn] {
        try checkCancelled()
        let stream = Stream(owner: self)
        let validFeatures = samples / Int64(NemotronFrontend.hop)
        var start: Int64 = 0
        while start * Int64(Self.factor) < validFeatures {
            try checkCancelled()
            progress?("Diarization \(start * Int64(Self.factor) * 100 / validFeatures)%")
            try stream.step(start: start, chunk: Self.chunk, right: Self.right, samples: samples, source: source,
                            needCache: (start + Int64(Self.chunk)) * Int64(Self.factor) < validFeatures)
            start += Int64(Self.chunk)
        }
        try checkCancelled()
        progress?("Diarization 100%")
        return stream.snapshot(durationMs: samples / 16)
    }

    /// Follow one fresh PcmRecorder WAV. `finished` must become true only after the final write.
    /// The listener receives a detached, sorted cumulative snapshot; an active turn ends at the processed frontier.
    func follow(wav: URL, finished: () -> Bool, listener: ([Turn]) -> Void,
                chunk: Int = NemotronDiarizer.liveChunk, right: Int = NemotronDiarizer.liveRight) async throws {
        while !FileManager.default.fileExists(atPath: wav.path) {
            try checkCancelled()
            if finished() && !FileManager.default.fileExists(atPath: wav.path) { throw VoiceSpaceError("Recording file missing") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let input = try FileHandle(forReadingFrom: wav)
        defer { try? input.close() }
        let stream = Stream(owner: self)
        var start: Int64 = 0, previousBytes: Int64 = 0
        let factor = Int64(Self.factor), hop = Int64(NemotronFrontend.hop)
        while true {
            try checkCancelled()
            let done = finished()
            let bytes = Int64((try? FileManager.default.attributesOfItem(atPath: wav.path)[.size] as? NSNumber)?.int64Value ?? 0)
            if bytes < previousBytes || (done && (bytes < 44 || bytes & 1 != 0)) { throw VoiceSpaceError("Truncated recorder WAV") }
            previousBytes = bytes
            let samples = max(0, bytes - 44) / 2
            // Don't pad a temporary EOF: even the last lookahead mel needs its full STFT window.
            let needed = ((start + Int64(chunk + right)) * factor - 1) * hop + Int64(NemotronFrontend.window / 2)
            if !done && samples < needed { try await Task.sleep(nanoseconds: 50_000_000); continue }
            let valid = samples / hop
            let last = done && (start + Int64(chunk)) * factor >= valid
            if start * factor < valid {
                try stream.step(start: start, chunk: chunk, right: right, samples: samples, source: {
                    try self.frontend.extract(input, dataOffset: 44, samples: samples, firstFrame: $0, frames: $1)
                }, needCache: !last)
            }
            start += Int64(chunk)
            listener(stream.snapshot(durationMs: last ? samples / 16 : start * factor * 10))
            if last { return }
        }
    }

    private final class Stream {
        unowned let owner: NemotronDiarizer
        var state = State()
        var turns: [Turn] = []
        var starts = [Int64](repeating: -1, count: NemotronDiarizer.speakers)
        var lookahead: [Float]?
        var lookaheadFrame: Int64 = 0

        init(owner: NemotronDiarizer) { self.owner = owner }

        // A frame depends only on its absolute position, so the previous step's lookahead is reused as is.
        func features(_ source: FeatureSource, first: Int64, count: Int) throws -> [Float] {
            let mels = NemotronFrontend.mels
            let kept = lookahead.map { lookaheadFrame + Int64($0.count / mels) - first } ?? 0
            let reused = kept <= 0 || first < lookaheadFrame ? 0 : Int(min(Int64(count), kept))
            var features: [Float]
            if reused == 0 { features = try source(first, count) } else {
                features = [Float](repeating: 0, count: count * mels)
                let offset = Int(first - lookaheadFrame) * mels
                features.replaceSubrange(0..<(reused * mels), with: lookahead![offset..<(offset + reused * mels)])
                if reused < count {
                    features.replaceSubrange((reused * mels)..<(count * mels), with: try source(first + Int64(reused), count - reused))
                }
            }
            lookahead = features; lookaheadFrame = first
            return features
        }

        func step(start: Int64, chunk: Int, right: Int, samples: Int64, source: FeatureSource, needCache: Bool) throws {
            let hidden = NemotronDiarizer.hidden, speakers = NemotronDiarizer.speakers, factor = NemotronDiarizer.factor
            let durationMs = samples / 16, validFeatures = samples / Int64(NemotronFrontend.hop)
            let totalFeatures = validFeatures + 1, totalEmbeds = (totalFeatures + Int64(factor) - 1) / Int64(factor)
            let count = Int(min(Int64(chunk), totalEmbeds - start))
            let inputEmbeds = Int(min(Int64(count + right), totalEmbeds - start))
            let featureCount = Int(min(Int64(inputEmbeds * factor), totalFeatures - start * Int64(factor)))
            let features = try self.features(source, first: start * Int64(factor), count: featureCount)
            let cached = state.embeds + state.fifo
            let cachedFrames = cached.count / hidden
            var mask = [Int64](repeating: 1, count: cachedFrames + inputEmbeds)
            for i in 0..<inputEmbeds { mask[cachedFrames + i] = (start + Int64(i)) * Int64(factor) < validFeatures ? 1 : 0 }
            let run = try OrtRunOptions()
            try owner.lock.withLock {
                if owner.cancelled { throw CancellationError() }
                owner.activeRun = run
            }
            defer { owner.lock.withLock { owner.activeRun = nil } }
            let result = try owner.session.run([
                "input_features": OrtTensor(floats: features, shape: [1, Int64(featureCount), 128]),
                "cached_embeds": OrtTensor(floats: cached, shape: [1, Int64(cachedFrames), Int64(hidden)]),
                "attention_mask": OrtTensor(int64s: mask, shape: [1, Int64(mask.count)])
            ], outputs: needCache ? ["logits", "chunk_embeds", "silence_embeds"] : ["logits"], options: run)
            try owner.checkCancelled()
            let logits = try NemotronDiarizer.tensor(result, "logits", (cachedFrames + inputEmbeds) * factor * speakers)
            var f = 0
            while f < count * factor && start * Int64(factor) + Int64(f) < validFeatures {
                let time = (start * Int64(factor) + Int64(f)) * 10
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
            if needCache {
                state.update(chunk: try NemotronDiarizer.tensor(result, "chunk_embeds", inputEmbeds * hidden), logits: logits,
                             silence: try NemotronDiarizer.tensor(result, "silence_embeds", hidden), mask: mask, count: count, cachedFrames: cachedFrames)
            }
        }

        func snapshot(durationMs: Int64) -> [Turn] {
            var out = turns
            for s in 0..<NemotronDiarizer.speakers where starts[s] >= 0 { out.append(Turn(startMs: starts[s], endMs: durationMs, speaker: s + 1)) }
            out.sort { $0.startMs != $1.startMs ? $0.startMs < $1.startMs : $0.speaker < $1.speaker }
            return out
        }
    }

    fileprivate static func tensor(_ result: [String: OrtOutput], _ name: String, _ expected: Int) throws -> [Float] {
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
