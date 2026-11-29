import Foundation

/// Minimal Swift wrapper over the ONNX Runtime C API (CPU only, no accelerator registration).
struct OrtError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum ORT {
    static let api: OrtApi = {
        guard let base = OrtGetApiBase(), let api = base.pointee.GetApi(UInt32(ORT_API_VERSION)) else {
            fatalError("ONNX Runtime API version \(ORT_API_VERSION) unavailable")
        }
        return api.pointee
    }()

    /// Process-wide environment; deliberately never released.
    static let env: OpaquePointer = {
        var env: OpaquePointer?
        try! check(api.CreateEnv(ORT_LOGGING_LEVEL_WARNING, "voicespace", &env))
        return env!
    }()

    static let allocator: UnsafeMutablePointer<OrtAllocator> = {
        var allocator: UnsafeMutablePointer<OrtAllocator>?
        try! check(api.GetAllocatorWithDefaultOptions(&allocator))
        return allocator!
    }()

    static let cpuMemory: OpaquePointer = {
        var info: OpaquePointer?
        try! check(api.CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &info))
        return info!
    }()

    static func check(_ status: OpaquePointer?) throws {
        guard let status else { return }
        let message = api.GetErrorMessage(status).map { String(cString: $0) } ?? "ONNX Runtime error"
        api.ReleaseStatus(status)
        throw OrtError(message: message)
    }
}

enum OrtElementType: Equatable {
    case float, int64, int32, other(UInt32)
    init(_ raw: ONNXTensorElementDataType) {
        switch raw {
        case ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT: self = .float
        case ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64: self = .int64
        case ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32: self = .int32
        default: self = .other(raw.rawValue)
        }
    }
}

struct OrtTensorInfo {
    let type: OrtElementType
    let shape: [Int64]
}

final class OrtSessionOptions {
    let handle: OpaquePointer
    init(intraThreads: Int, interThreads: Int = 1, sequential: Bool = false, optimizeAll: Bool = false,
         disableArena: Bool = false, disableMemoryPattern: Bool = false) throws {
        var options: OpaquePointer?
        try ORT.check(ORT.api.CreateSessionOptions(&options))
        handle = options!
        try ORT.check(ORT.api.SetIntraOpNumThreads(handle, Int32(intraThreads)))
        try ORT.check(ORT.api.SetInterOpNumThreads(handle, Int32(interThreads)))
        if sequential { try ORT.check(ORT.api.SetSessionExecutionMode(handle, ORT_SEQUENTIAL)) }
        if optimizeAll { try ORT.check(ORT.api.SetSessionGraphOptimizationLevel(handle, ORT_ENABLE_ALL)) }
        if disableArena { try ORT.check(ORT.api.DisableCpuMemArena(handle)) }
        if disableMemoryPattern { try ORT.check(ORT.api.DisableMemPattern(handle)) }
    }
    deinit { ORT.api.ReleaseSessionOptions(handle) }
}

final class OrtRunOptions {
    let handle: OpaquePointer
    init() throws {
        var options: OpaquePointer?
        try ORT.check(ORT.api.CreateRunOptions(&options))
        handle = options!
    }
    func terminate() { _ = try? ORT.check(ORT.api.RunOptionsSetTerminate(handle)) }
    deinit { ORT.api.ReleaseRunOptions(handle) }
}

/// Owns its input buffer for the lifetime of the OrtValue.
final class OrtTensor {
    let handle: OpaquePointer
    private let buffer: UnsafeMutableRawPointer

    private init<T>(_ values: [T], shape: [Int64], type: ONNXTensorElementDataType) throws {
        let bytes = max(1, values.count * MemoryLayout<T>.stride)
        let storage = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 16)
        values.withUnsafeBytes { source in
            if let base = source.baseAddress { storage.copyMemory(from: base, byteCount: source.count) }
        }
        var value: OpaquePointer?
        do {
            try shape.withUnsafeBufferPointer { dims in
                try ORT.check(ORT.api.CreateTensorWithDataAsOrtValue(ORT.cpuMemory, storage,
                    values.count * MemoryLayout<T>.stride, dims.baseAddress, shape.count, type, &value))
            }
        } catch {
            storage.deallocate()
            throw error
        }
        buffer = storage
        handle = value!
    }

    convenience init(floats: [Float], shape: [Int64]) throws {
        try self.init(floats, shape: shape, type: ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT)
    }
    convenience init(int64s: [Int64], shape: [Int64]) throws {
        try self.init(int64s, shape: shape, type: ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64)
    }
    convenience init(int32s: [Int32], shape: [Int64]) throws {
        try self.init(int32s, shape: shape, type: ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32)
    }
    deinit {
        ORT.api.ReleaseValue(handle)
        buffer.deallocate()
    }
}

final class OrtOutput {
    let handle: OpaquePointer
    let info: OrtTensorInfo
    let count: Int

    init(_ handle: OpaquePointer) throws {
        self.handle = handle
        var shapeInfo: OpaquePointer?
        do {
            try ORT.check(ORT.api.GetTensorTypeAndShape(handle, &shapeInfo))
        } catch {
            ORT.api.ReleaseValue(handle)
            throw error
        }
        defer { ORT.api.ReleaseTensorTypeAndShapeInfo(shapeInfo) }
        info = try OrtSession.tensorInfo(shapeInfo!)
        var elements = 0
        try ORT.check(ORT.api.GetTensorShapeElementCount(shapeInfo, &elements))
        count = elements
    }
    deinit { ORT.api.ReleaseValue(handle) }

    private func data() throws -> UnsafeMutableRawPointer {
        var pointer: UnsafeMutableRawPointer?
        try ORT.check(ORT.api.GetTensorMutableData(handle, &pointer))
        guard let pointer else { throw OrtError(message: "Tensor without data") }
        return pointer
    }

    func floats() throws -> [Float] {
        guard info.type == .float else { throw OrtError(message: "Expected FP32 tensor") }
        if count == 0 { return [] }
        let pointer = try data().bindMemory(to: Float.self, capacity: count)
        return Array(UnsafeBufferPointer(start: pointer, count: count))
    }

    func scalarInt() throws -> Int {
        guard count == 1 else { throw OrtError(message: "Expected integer length vector [1]") }
        switch info.type {
        case .int32: return Int(try data().load(as: Int32.self))
        case .int64: return Int(try data().load(as: Int64.self))
        default: throw OrtError(message: "Expected integer tensor")
        }
    }
}

final class OrtSession {
    private var handle: OpaquePointer?
    let inputNames: [String]
    let outputNames: [String]
    private(set) var inputs: [String: OrtTensorInfo] = [:]
    private(set) var outputs: [String: OrtTensorInfo] = [:]

    init(path: String, options: OrtSessionOptions) throws {
        var session: OpaquePointer?
        try ORT.check(ORT.api.CreateSession(ORT.env, path, options.handle, &session))
        handle = session
        do {
            inputNames = try Self.names(session!, input: true)
            outputNames = try Self.names(session!, input: false)
            for (index, name) in inputNames.enumerated() {
                inputs[name] = try Self.typeInfo(session!, index: index, input: true)
            }
            for (index, name) in outputNames.enumerated() {
                outputs[name] = try Self.typeInfo(session!, index: index, input: false)
            }
        } catch {
            ORT.api.ReleaseSession(session)
            handle = nil
            throw error
        }
    }

    func close() {
        if let handle { ORT.api.ReleaseSession(handle) }
        handle = nil
    }
    deinit { close() }

    func run(_ feeds: [String: OrtTensor], outputs requested: [String], options: OrtRunOptions? = nil) throws -> [String: OrtOutput] {
        guard let handle else { throw OrtError(message: "Session is closed") }
        let inputKeys = Array(feeds.keys)
        let inputC = inputKeys.map { strdup($0) }
        let outputC = requested.map { strdup($0) }
        defer { (inputC + outputC).forEach { free($0) } }
        let inputNamePointers: [UnsafePointer<CChar>?] = inputC.map { UnsafePointer($0) }
        let outputNamePointers: [UnsafePointer<CChar>?] = outputC.map { UnsafePointer($0) }
        let values: [OpaquePointer?] = inputKeys.map { feeds[$0]!.handle }
        var results = [OpaquePointer?](repeating: nil, count: requested.count)
        let status = inputNamePointers.withUnsafeBufferPointer { inNames in
            values.withUnsafeBufferPointer { inValues in
                outputNamePointers.withUnsafeBufferPointer { outNames in
                    results.withUnsafeMutableBufferPointer { outValues in
                        ORT.api.Run(handle, options?.handle, inNames.baseAddress, inValues.baseAddress,
                                    inputKeys.count, outNames.baseAddress, requested.count, outValues.baseAddress)
                    }
                }
            }
        }
        try ORT.check(status)
        var mapped: [String: OrtOutput] = [:]
        var failure: Error?
        for (index, name) in requested.enumerated() {
            guard let value = results[index] else { continue }
            if failure != nil { ORT.api.ReleaseValue(value); continue }
            do { mapped[name] = try OrtOutput(value) } catch { failure = error }
        }
        if let failure { throw failure }
        return mapped
    }

    private static func names(_ session: OpaquePointer, input: Bool) throws -> [String] {
        var count = 0
        try ORT.check(input ? ORT.api.SessionGetInputCount(session, &count) : ORT.api.SessionGetOutputCount(session, &count))
        return try (0..<count).map { index in
            var name: UnsafeMutablePointer<CChar>?
            try ORT.check(input ? ORT.api.SessionGetInputName(session, index, ORT.allocator, &name)
                                : ORT.api.SessionGetOutputName(session, index, ORT.allocator, &name))
            defer { _ = ORT.api.AllocatorFree(ORT.allocator, name) }
            return String(cString: name!)
        }
    }

    private static func typeInfo(_ session: OpaquePointer, index: Int, input: Bool) throws -> OrtTensorInfo? {
        var typeInfo: OpaquePointer?
        try ORT.check(input ? ORT.api.SessionGetInputTypeInfo(session, index, &typeInfo)
                            : ORT.api.SessionGetOutputTypeInfo(session, index, &typeInfo))
        defer { ORT.api.ReleaseTypeInfo(typeInfo) }
        var tensor: OpaquePointer?
        try ORT.check(ORT.api.CastTypeInfoToTensorInfo(typeInfo, &tensor))
        guard let tensor else { return nil }
        return try tensorInfo(tensor)
    }

    static func tensorInfo(_ info: OpaquePointer) throws -> OrtTensorInfo {
        var type = ONNX_TENSOR_ELEMENT_DATA_TYPE_UNDEFINED
        try ORT.check(ORT.api.GetTensorElementType(info, &type))
        var rank = 0
        try ORT.check(ORT.api.GetDimensionsCount(info, &rank))
        var shape = [Int64](repeating: 0, count: rank)
        try ORT.check(ORT.api.GetDimensions(info, &shape, rank))
        return OrtTensorInfo(type: OrtElementType(type), shape: shape)
    }
}
