import Foundation

/// Offline CPU greedy RNNT for istupakov/gigaam-v3-onnx exports.
/// Public contract: onnx-asr/models/gigaam.py and asr.py at
/// a2fd7530c01a78727422e592bc67ab98d96a9697; HF v3_e2e_rnnt.yaml/vocab at
/// 322c3b29492673eb7d0b434bfa9dfb8653e34d02. See GigaAmFrontend for MIT notice.
///
/// Word spans are EMISSION estimates: first subword's encoder frame * 40 ms,
/// through last subword's frame + 40 ms, clamped to the real chunk duration.
/// They are not forced alignments. Long inputs use independent <=20 s chunks,
/// preferring the lowest-energy 100 ms region in the last 3 s (not VAD; no audio discarded).
final class GigaAmRecognizer {
    private static let rate = 16000, maxChunk = 20 * 16000, hidden = 320
    private let frontend = GigaAmFrontend()
    private var vocab = [String?](repeating: nil, count: 1025)
    private var blank = -1
    private let encoder: OrtSession, decoder: OrtSession, joint: OrtSession

    init(modelDirectory: URL) throws {
        let fm = FileManager.default
        func required(_ name: String) throws -> String {
            let path = modelDirectory.appendingPathComponent(name).path
            let size = (try? fm.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue ?? 0
            guard size > 0 else { throw VoiceSpaceError("Missing model file: \(name)") }
            return path
        }
        try Self.readVocabulary(required("v3_e2e_rnnt_vocab.txt"), into: &vocab, blank: &blank)
        let options = try OrtSessionOptions(intraThreads: Self.encoderThreads(), interThreads: 1, sequential: true)
        // Predictor and joint are tiny and called per step: extra workers only add wake-ups and spinning.
        let small = try OrtSessionOptions(intraThreads: 1, interThreads: 1, sequential: true)
        let encoderName = fm.fileExists(atPath: modelDirectory.appendingPathComponent("v3_e2e_rnnt_encoder.int8.onnx").path)
            ? "v3_e2e_rnnt_encoder.int8.onnx" : "v3_e2e_rnnt_encoder.onnx"
        encoder = try OrtSession(path: required(encoderName), options: options)
        decoder = try OrtSession(path: required("v3_e2e_rnnt_decoder.onnx"), options: small)
        joint = try OrtSession(path: required("v3_e2e_rnnt_joint.onnx"), options: small)
        try Self.requireNames(encoder, ["audio_signal", "length"], ["encoded", "encoded_len"])
        try Self.requireNames(decoder, ["x", "h.1", "c.1"], ["dec", "h", "c"])
        try Self.requireNames(joint, ["enc", "dec"], ["joint"])
    }

    func close() { joint.close(); decoder.close(); encoder.close() }

    func recognize(_ audio: [Float], progress: ((String) -> Void)?) throws -> [Segment] {
        for (i, sample) in audio.enumerated() {
            if i & 16383 == 0 { try Task.checkCancellation() }
            guard sample.isFinite, abs(sample) <= 1.001 else {
                throw VoiceSpaceError("Expected finite normalized [-1,1] mono PCM at 16 kHz")
            }
        }
        var result: [Segment] = []
        var start = 0
        while start < audio.count {
            try Task.checkCancellation()
            let end = try AsrBoundary.offlineEnd(audio, start: start)
            progress?("GigaAM: \(Int64(start) * 100 / Int64(audio.count))%")
            // Conservative measured-signal guard only: below ~-100 dBFS RMS
            // AND ~-90 dBFS peak. Not a speech detector, no synthetic transcript.
            var square = 0.0
            var peak: Float = 0
            for i in start..<end { square += Double(audio[i]) * Double(audio[i]); peak = max(peak, abs(audio[i])) }
            if square / Double(end - start) > 1e-10 || peak > 3.1623e-5 {
                let length = end - start
                var source = audio, offset = start
                if length < GigaAmFrontend.window {
                    source = Array(audio[start..<min(audio.count, start + GigaAmFrontend.window)])
                    source += [Float](repeating: 0, count: GigaAmFrontend.window - source.count)
                    offset = 0
                }
                let analysis = max(length, GigaAmFrontend.window)
                let features = try frontend.extract(source, offset: offset, length: analysis)
                try decodeChunk(features, frames: 1 + (analysis - 320) / 160, sampleOffset: start, samples: length, output: &result)
            }
            start = end
        }
        try Task.checkCancellation()
        progress?("GigaAM: 100%")
        return result
    }

    private func decodeChunk(_ features: [Float], frames: Int, sampleOffset: Int, samples: Int, output: inout [Segment]) throws {
        let audioTensor = try OrtTensor(floats: features, shape: [1, 64, Int64(frames)])
        let lengthTensor = try integer(encoder, "length", Int64(frames), shape: [1])
        try Task.checkCancellation()
        let encoded = try encoder.run(["audio_signal": audioTensor, "length": lengthTensor], outputs: ["encoded", "encoded_len"])
        try Task.checkCancellation()
        guard let encoding = encoded["encoded"], let lengths = encoded["encoded_len"] else { throw VoiceSpaceError("Missing encoder output") }
        let shape = encoding.info.shape
        guard shape.count == 3, shape[0] == 1, shape[1] == 768, shape[2] >= 1, shape[2] <= 501 else {
            throw VoiceSpaceError("Unexpected GigaAM encoded shape \(shape)")
        }
        let steps = Int(shape[2])
        let validSteps = try lengths.scalarInt()
        guard validSteps >= 0, validSteps <= steps else { throw VoiceSpaceError("Invalid encoded_len \(validSteps)") }
        let values = try encoding.floats()
        var prediction = try predict(blank, h: [Float](repeating: 0, count: Self.hidden), c: [Float](repeating: 0, count: Self.hidden))
        var emissions: [(token: String, frame: Int)] = []
        var frame = [Float](repeating: 0, count: 768)
        var last = -1
        for t in 0..<validSteps {
            try Task.checkCancellation()
            for c in 0..<768 { frame[c] = values[c * steps + t] }
            // Public adapter default: at most three nonblank tokens per frame.
            for _ in 0..<3 {
                let token = try join(frame, prediction.dec, blankBias: Self.blankBias(samples: samples, frame: t, lastEmission: last))
                if token == blank { break } // Keep prediction + recurrent state cached on blank.
                emissions.append((vocab[token]!, t)); last = t
                // Commit h/c only on emission, and consume the emitted token.
                prediction = try predict(token, h: prediction.h, c: prediction.c)
            }
        }
        Self.words(emissions, offset: sampleOffset, samples: samples, output: &output)
    }

    private func predict(_ token: Int, h: [Float], c: [Float]) throws -> (dec: [Float], h: [Float], c: [Float]) {
        try Task.checkCancellation()
        let x = try integer(decoder, "x", Int64(token), shape: [1, 1])
        let result = try decoder.run(["x": x, "h.1": OrtTensor(floats: h, shape: [1, 1, Int64(Self.hidden)]),
                                      "c.1": OrtTensor(floats: c, shape: [1, 1, Int64(Self.hidden)])], outputs: ["dec", "h", "c"])
        guard let dec = try result["dec"]?.floats(), let nh = try result["h"]?.floats(), let nc = try result["c"]?.floats(),
              dec.count == Self.hidden, nh.count == Self.hidden, nc.count == Self.hidden else {
            throw VoiceSpaceError("Unexpected GigaAM prediction dimensions")
        }
        return (dec, nh, nc)
    }

    /// Greedy only. Inside running speech (a token in the last 200 ms) on windows over the live cap,
    /// prefer advancing over one more uncertain token. The first token after a pause is never biased.
    static func blankBias(samples: Int, frame: Int, lastEmission: Int) -> Float {
        samples > AsrBoundary.liveMax && lastEmission >= 0 && frame - lastEmission < 5 ? 0.75 : 0
    }

    /// Encoder workers: performance cores (all cores when unknown), leaving two for the system, clamped to 2..4.
    static func encoderThreads() -> Int {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let fast = sysctlbyname("hw.perflevel0.physicalcpu", &value, &size, nil, 0) == 0 && value > 0 ? Int(value) : cores
        return max(2, min(4, min(fast, cores - 2)))
    }

    private func join(_ enc: [Float], _ dec: [Float], blankBias: Float) throws -> Int {
        try Task.checkCancellation()
        // Decoder dec is [1,1,320]; transpose to [1,320,1] leaves flattened data unchanged.
        let result = try joint.run(["enc": OrtTensor(floats: enc, shape: [1, 768, 1]),
                                    "dec": OrtTensor(floats: dec, shape: [1, Int64(Self.hidden), 1])], outputs: ["joint"])
        guard var logits = try result["joint"]?.floats(), logits.count == vocab.count else {
            throw VoiceSpaceError("Expected 1025 RNNT classes")
        }
        // Modest preference for advancing the frame without emitting; see blankBias.
        logits[blank] += blankBias
        var best = 0
        for i in 0..<logits.count {
            guard logits[i].isFinite else { throw VoiceSpaceError("Nonfinite RNNT logits") }
            if logits[i] > logits[best] { best = i }
        }
        return best
    }

    static func words(_ emissions: [(token: String, frame: Int)], offset: Int, samples: Int, output: inout [Segment]) {
        var word = "", first = 0, last = 0
        func flush() {
            guard !word.isEmpty else { return }
            let start = min(Int64(samples), Int64(first) * 640), end = min(Int64(samples), Int64(last + 1) * 640)
            output.append(Segment(startMs: (Int64(offset) + start) * 1000 / Int64(rate),
                                  endMs: (Int64(offset) + end) * 1000 / Int64(rate), speaker: "", text: word))
            word = ""
        }
        for emission in emissions {
            var token = emission.token.replacingOccurrences(of: "\u{2581}", with: " ")
            // Treat unknowns as the explicit replacement character, never an invented word.
            if token == "<unk>" { token = "\u{FFFD}" }
            for ch in token {
                if ch.isWhitespace { flush() } else {
                    if word.isEmpty { first = emission.frame }
                    last = emission.frame
                    word.append(ch)
                }
            }
        }
        flush()
    }

    private static func readVocabulary(_ path: String, into vocab: inout [String?], blank: inout Int) throws {
        let text = try String(contentsOfFile: path, encoding: .utf8)
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
            guard let split = line.lastIndex(of: " "), split > line.startIndex,
                  let id = Int(line[line.index(after: split)...]) else { throw VoiceSpaceError("Malformed GigaAM vocabulary line") }
            guard id >= 0, id < vocab.count, vocab[id] == nil else { throw VoiceSpaceError("Invalid vocabulary id \(id)") }
            vocab[id] = String(line[..<split])
            if vocab[id] == "<blk>" { blank = id }
        }
        guard !vocab.contains(where: { $0 == nil }) else { throw VoiceSpaceError("Incomplete GigaAM vocabulary") }
        guard blank == 1024 else { throw VoiceSpaceError("Not the v3 E2E RNNT vocabulary: expected <blk> 1024") }
    }

    private static func requireNames(_ session: OrtSession, _ inputs: [String], _ outputs: [String]) throws {
        guard Set(inputs).isSubset(of: session.inputNames), Set(outputs).isSubset(of: session.outputNames) else {
            throw VoiceSpaceError("Incompatible GigaAM graph inputs/outputs")
        }
    }

    private func integer(_ session: OrtSession, _ input: String, _ value: Int64, shape: [Int64]) throws -> OrtTensor {
        switch session.inputs[input]?.type {
        case .int64: return try OrtTensor(int64s: [value], shape: shape)
        case .int32: return try OrtTensor(int32s: [Int32(value)], shape: shape)
        default: throw VoiceSpaceError("Expected integer input \(input)")
        }
    }
}
