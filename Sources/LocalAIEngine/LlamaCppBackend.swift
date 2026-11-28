import Foundation
import AppCore
import ModelManager
#if canImport(CoreML)
import CoreML
#endif
#if canImport(UIKit)
import UIKit
#endif
#if canImport(LlamaSwift)
import LlamaSwift
private let hasCompiledLlamaBackend = true
#elseif canImport(llama)
import llama
private let hasCompiledLlamaBackend = true
#else
private let hasCompiledLlamaBackend = false
#endif

/// Thread-safe lock-protected instant cancellation flag for C/Metal inference loops.
private final class AtomicCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled: Bool = false

    func reset() {
        lock.lock()
        cancelled = false
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        let v = cancelled
        lock.unlock()
        return v
    }
}

// MARK: - Native llama.cpp + Metal GPU Backend (Section 5, 6, 15)

public final class LlamaCppBackend: AIBackendProtocol, @unchecked Sendable {
    public let backendIdentifier: String = "llama.cpp (Metal GPU + ARM NEON)"

    private let inferenceQueue = DispatchQueue(label: "com.novaseek.llamacpp.inference", qos: .userInitiated)
    private let cancelFlag = AtomicCancelFlag()
    private let stateLock = NSLock()

    private var currentRecord: InstalledModelRecord?
    private var currentContextLength: Int = 4096

    #if canImport(LlamaSwift) || canImport(llama)
    private var modelPtr: OpaquePointer?
    private var contextPtr: OpaquePointer?
    private var cachedKVTokens: [llama_token] = []
    private static let backendInitOnce: Void = {
        llama_backend_init()
    }()
    #endif

    /// Pure-Swift longest-common-prefix helper (reuses cached KV tokens while always re-evaluating at least 1 final token for logits).
    public static func reusablePrefixLength<T: Equatable>(cached: [T], incoming: [T]) -> Int {
        guard !cached.isEmpty, incoming.count > 1 else { return 0 }
        let limit = min(cached.count, incoming.count - 1)
        var i = 0
        while i < limit && cached[i] == incoming[i] {
            i += 1
        }
        return i
    }

    public init() {}

    deinit {
        #if canImport(LlamaSwift) || canImport(llama)
        if let ctx = contextPtr { llama_free(ctx) }
        if let mdl = modelPtr { llama_model_free(mdl) }
        #endif
    }

    public var loadedModel: InstalledModelRecord? {
        get async {
            stateLock.withLock { currentRecord }
        }
    }

    public var isModelLoaded: Bool {
        get async {
            stateLock.withLock { currentRecord != nil }
        }
    }

    public func stopGenerationImmediately() {
        cancelFlag.cancel()
    }

    public func unloadModel() async {
        cancelFlag.cancel()
        await withCheckedContinuation { continuation in
            inferenceQueue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                self.freeNativeHandles()
                self.stateLock.lock()
                self.currentRecord = nil
                self.stateLock.unlock()
                continuation.resume()
            }
        }
    }

    public func clearKVCache() async {
        await withCheckedContinuation { continuation in
            inferenceQueue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                #if canImport(LlamaSwift) || canImport(llama)
                if let ctx = self.contextPtr, let mem = llama_get_memory(ctx) {
                    llama_memory_clear(mem, true)
                }
                self.cachedKVTokens.removeAll(keepingCapacity: true)
                #endif
                continuation.resume()
            }
        }
    }

    public func loadModel(
        _ record: InstalledModelRecord,
        modelFileURL: URL,
        contextLength: Int,
        gpuLayers: Int32,
        threads: Int
    ) async throws {
        // Verify hardware RAM headroom before allocating multi-GB buffers (Section 5 & 15)
        let currentLoadedBytes = (await loadedModel)?.verifiedFileSize ?? 0
        let verdict = DeviceHardwareMonitor.assessCompatibility(
            for: record.descriptor,
            isAlreadyDownloaded: true,
            currentlyLoadedModelBytes: currentLoadedBytes
        )
        if case .incompatibleRAM(let avail, let req) = verdict {
            let availStr = ByteCountFormatter.string(fromByteCount: avail, countStyle: .memory)
            let reqStr = ByteCountFormatter.string(fromByteCount: req, countStyle: .memory)
            throw NovaSeekError.modelIncompatibleWithDevice("Доступно \(availStr), требуется минимум \(reqStr).")
        }

        _ = try GGUFFileValidator.validateGGUFFile(at: modelFileURL)
        let adaptedCtx = DeviceHardwareMonitor.recommendedContextLength(
            for: record.descriptor,
            requestedContext: contextLength
        )

        cancelFlag.cancel()

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            inferenceQueue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                #if canImport(LlamaSwift) || canImport(llama)
                _ = Self.backendInitOnce
                self.freeNativeHandles()

                var mparams = llama_model_default_params()
                let snapshot = DeviceHardwareMonitor.captureSnapshot()
                #if targetEnvironment(simulator)
                mparams.n_gpu_layers = 0
                #else
                mparams.n_gpu_layers = snapshot.hasMetalGPU ? gpuLayers : 0
                #endif

                guard let loadedModel = llama_model_load_from_file(modelFileURL.path, mparams) else {
                    continuation.resume(throwing: NovaSeekError.modelLoadFailed("llama_model_load_from_file вернул nil для \(record.descriptor.name)."))
                    return
                }

                var cparams = llama_context_default_params()
                cparams.n_ctx = UInt32(max(512, adaptedCtx))
                cparams.n_batch = 1024
                cparams.n_ubatch = 512
                let safeThreads = Int32(max(2, min(8, threads)))
                cparams.n_threads = safeThreads
                cparams.n_threads_batch = safeThreads
                #if !targetEnvironment(simulator)
                if snapshot.hasMetalGPU {
                    cparams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
                    cparams.offload_kqv = true
                    cparams.op_offload = true
                    cparams.type_k = GGML_TYPE_Q8_0
                    cparams.type_v = GGML_TYPE_Q8_0
                }
                #endif

                guard let ctx = llama_init_from_model(loadedModel, cparams) else {
                    llama_model_free(loadedModel)
                    continuation.resume(throwing: NovaSeekError.modelLoadFailed("Недостаточно непрерывной ОЗУ для инициализации KV-кэша (\(adaptedCtx) токенов)."))
                    return
                }

                self.modelPtr = loadedModel
                self.contextPtr = ctx
                self.cachedKVTokens.removeAll(keepingCapacity: true)
                self.stateLock.lock()
                self.currentRecord = record
                self.currentContextLength = adaptedCtx
                self.stateLock.unlock()
                continuation.resume()
                #else
                continuation.resume(throwing: NovaSeekError.modelLoadFailed("Библиотека LlamaSwift (XCFramework llama.cpp) не подключена к текущей сборке."))
                #endif
            }
        }
    }

    public func generateStream(
        turns: [PromptTurn],
        parameters: GenerationParameters,
        forceReasoningPrefix: Bool
    ) -> AsyncThrowingStream<GenerationStreamEvent, Error> {
        cancelFlag.reset()

        return AsyncThrowingStream { continuation in
            inferenceQueue.async { [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }

                self.stateLock.lock()
                let activeRecord = self.currentRecord
                let activeCtxLimit = self.currentContextLength
                self.stateLock.unlock()

                guard let record = activeRecord else {
                    continuation.finish(throwing: NovaSeekError.noInstalledModels)
                    return
                }

                #if canImport(LlamaSwift) || canImport(llama)
                guard let model = self.modelPtr,
                      let ctx = self.contextPtr,
                      let vocab = llama_model_get_vocab(model) else {
                    continuation.finish(throwing: NovaSeekError.modelLoadFailed("Контекст модели выгружен."))
                    return
                }

                let startWall = CFAbsoluteTimeGetCurrent()
                let shouldForceThink = forceReasoningPrefix && record.descriptor.supportsReasoningTokens
                let formatted = ChatPromptFormatter.format(
                    turns: turns,
                    style: record.descriptor.templateStyle,
                    forceReasoningPrefix: shouldForceThink
                )

                // Tokenize prompt
                let utf8Bytes = Array(formatted.prompt.utf8CString)
                let maxTokenCapacity = Int32(utf8Bytes.count + 32)
                var promptTokens = [llama_token](repeating: 0, count: Int(maxTokenCapacity))
                let tokenCount: Int32 = formatted.prompt.withCString { cStr in
                    llama_tokenize(
                        vocab,
                        cStr,
                        Int32(formatted.prompt.utf8.count),
                        &promptTokens,
                        maxTokenCapacity,
                        true,
                        true
                    )
                }

                guard tokenCount > 0 else {
                    continuation.finish(throwing: NovaSeekError.inferenceFailed("Не удалось токенизировать запрос."))
                    return
                }
                promptTokens.removeSubrange(Int(tokenCount)..<promptTokens.count)

                // Ensure prompt fits inside n_ctx with room for generation
                let maxPromptAllowed = max(256, activeCtxLimit - min(parameters.maxTokens, activeCtxLimit / 3))
                if promptTokens.count > maxPromptAllowed {
                    let headCount = min(192, maxPromptAllowed / 4)
                    let tailCount = maxPromptAllowed - headCount
                    let head = Array(promptTokens.prefix(headCount))
                    let tail = Array(promptTokens.suffix(tailCount))
                    promptTokens = head + tail
                }

                // FAST PATH: Reuse warm Metal KV-cache prefix across turns & instant Regenerate!
                var commonPrefix = Self.reusablePrefixLength(cached: self.cachedKVTokens, incoming: promptTokens)
                if let mem = llama_get_memory(ctx) {
                    if commonPrefix > 0 {
                        let trimmedOK = llama_memory_seq_rm(mem, 0, llama_pos(commonPrefix), -1)
                        if !trimmedOK {
                            llama_memory_clear(mem, true)
                            self.cachedKVTokens.removeAll(keepingCapacity: true)
                            commonPrefix = 0
                        } else {
                            self.cachedKVTokens = Array(self.cachedKVTokens.prefix(commonPrefix))
                        }
                    } else {
                        llama_memory_clear(mem, true)
                        self.cachedKVTokens.removeAll(keepingCapacity: true)
                    }
                } else {
                    commonPrefix = 0
                    self.cachedKVTokens.removeAll(keepingCapacity: true)
                }

                // Evaluate ONLY the new suffix tokens in 1024-token batches!
                let batchCapacity: Int32 = 1024
                var batch = llama_batch_init(batchCapacity, 0, 1)
                defer { llama_batch_free(batch) }

                var evaluatedPos: Int32 = Int32(commonPrefix)
                var offset = commonPrefix
                while offset < promptTokens.count {
                    if self.cancelFlag.isCancelled || Task.isCancelled {
                        let metrics = GenerationMetrics(
                            modelID: record.id,
                            modelName: record.descriptor.name,
                            timeToFirstTokenMs: (CFAbsoluteTimeGetCurrent() - startWall) * 1000,
                            tokensPerSecond: 0,
                            promptTokens: offset,
                            completionTokens: 0,
                            memoryUsedBytes: DeviceHardwareMonitor.currentResidentMemoryBytes(),
                            wasStoppedByUser: true
                        )
                        continuation.yield(.completed(metrics))
                        continuation.finish()
                        return
                    }

                    let chunkLen = min(Int(batchCapacity), promptTokens.count - offset)
                    batch.n_tokens = Int32(chunkLen)
                    for i in 0..<chunkLen {
                        batch.token[i] = promptTokens[offset + i]
                        batch.pos[i] = evaluatedPos + Int32(i)
                        batch.n_seq_id[i] = 1
                        batch.seq_id[i]![0] = 0
                        let isVeryLastPromptToken = (offset + i == promptTokens.count - 1)
                        batch.logits[i] = isVeryLastPromptToken ? 1 : 0
                    }

                    let decodeStatus = llama_decode(ctx, batch)
                    if decodeStatus != 0 {
                        self.cachedKVTokens.removeAll(keepingCapacity: true)
                        continuation.finish(throwing: NovaSeekError.inferenceFailed("Ошибка llama_decode на этапе prefill (код \(decodeStatus)). Попробуйте уменьшить размер контекста в настройках."))
                        return
                    }
                    self.cachedKVTokens.append(contentsOf: promptTokens[offset..<(offset + chunkLen)])
                    evaluatedPos += Int32(chunkLen)
                    offset += chunkLen
                }

                // Configure Sampler Chain
                let sparams = llama_sampler_chain_default_params()
                guard let sampler = llama_sampler_chain_init(sparams) else {
                    continuation.finish(throwing: NovaSeekError.inferenceFailed("Не удалось инициализировать цепочку сэмплеров."))
                    return
                }
                defer { llama_sampler_free(sampler) }

                let nVocab = llama_vocab_n_tokens(vocab)
                llama_sampler_chain_add(
                    sampler,
                    llama_sampler_init_penalties(nVocab, 64, parameters.repeatPenalty, 0.0, 0.0)
                )
                if parameters.temperature <= 0.01 {
                    llama_sampler_chain_add(sampler, llama_sampler_init_greedy())
                } else {
                    llama_sampler_chain_add(sampler, llama_sampler_init_top_k(parameters.topK))
                    llama_sampler_chain_add(sampler, llama_sampler_init_top_p(parameters.topP, 1))
                    llama_sampler_chain_add(sampler, llama_sampler_init_min_p(0.05, 1))
                    llama_sampler_chain_add(sampler, llama_sampler_init_temp(parameters.temperature))
                    let seed = parameters.seed ?? UInt32.random(in: 1...UInt32.max)
                    llama_sampler_chain_add(sampler, llama_sampler_init_dist(seed))
                }

                var utf8Accumulator = UTF8ByteAccumulator()
                var streamParser = ReasoningStreamParser(startsInsideThink: formatted.prefilledInsideThink)
                var generatedTokens = 0
                var ttftMs: Double = 0
                var decodeStartWall = CFAbsoluteTimeGetCurrent()
                var rollingTail = ""
                var stoppedByUser = false

                let hardMaxTokens = min(parameters.maxTokens, max(128, activeCtxLimit - Int(evaluatedPos) - 4))
                var pieceBuffer = [CChar](repeating: 0, count: 256)

                while generatedTokens < hardMaxTokens {
                    if self.cancelFlag.isCancelled || Task.isCancelled {
                        stoppedByUser = true
                        break
                    }

                    let newToken = llama_sampler_sample(sampler, ctx, -1)
                    llama_sampler_accept(sampler, newToken)

                    if llama_vocab_is_eog(vocab, newToken) {
                        break
                    }

                    if generatedTokens == 0 {
                        ttftMs = (CFAbsoluteTimeGetCurrent() - startWall) * 1000.0
                        decodeStartWall = CFAbsoluteTimeGetCurrent()
                        continuation.yield(.promptEvaluated(promptTokens: promptTokens.count, timeToFirstTokenMs: ttftMs))
                    }

                    let pieceLen = llama_token_to_piece(vocab, newToken, &pieceBuffer, Int32(pieceBuffer.count), 0, false)
                    if pieceLen > 0 {
                        let rawBytes = pieceBuffer.prefix(Int(pieceLen)).map { UInt8(bitPattern: $0) }
                        let decodedText = utf8Accumulator.append(rawBytes)
                        if !decodedText.isEmpty {
                            rollingTail = String((rollingTail + decodedText).suffix(64))
                            // Check textual stop sequences
                            if formatted.stopSequences.contains(where: { rollingTail.hasSuffix($0) }) {
                                break
                            }
                            let chunks = streamParser.feed(decodedText)
                            for chunk in chunks {
                                switch chunk {
                                case .reasoning(let r): continuation.yield(.reasoningToken(r))
                                case .answer(let a): continuation.yield(.answerToken(a))
                                }
                            }
                        }
                    }

                    generatedTokens += 1

                    // Decode next token into KV cache
                    batch.n_tokens = 1
                    batch.token[0] = newToken
                    batch.pos[0] = evaluatedPos
                    batch.n_seq_id[0] = 1
                    batch.seq_id[0]![0] = 0
                    batch.logits[0] = 1
                    evaluatedPos += 1

                    if llama_decode(ctx, batch) != 0 {
                        self.cachedKVTokens.removeAll(keepingCapacity: true)
                        break
                    }
                    self.cachedKVTokens.append(newToken)
                }

                let leftoverUTF8 = utf8Accumulator.flushRemaining()
                if !leftoverUTF8.isEmpty {
                    for chunk in streamParser.feed(leftoverUTF8) {
                        switch chunk {
                        case .reasoning(let r): continuation.yield(.reasoningToken(r))
                        case .answer(let a): continuation.yield(.answerToken(a))
                        }
                    }
                }
                for chunk in streamParser.finish() {
                    switch chunk {
                    case .reasoning(let r): continuation.yield(.reasoningToken(r))
                    case .answer(let a): continuation.yield(.answerToken(a))
                    }
                }

                let genElapsed = max(0.001, CFAbsoluteTimeGetCurrent() - decodeStartWall)
                let tokPerSec = generatedTokens > 0 ? Double(generatedTokens) / genElapsed : 0

                let metrics = GenerationMetrics(
                    modelID: record.id,
                    modelName: record.descriptor.name,
                    timeToFirstTokenMs: ttftMs > 0 ? ttftMs : (CFAbsoluteTimeGetCurrent() - startWall) * 1000.0,
                    tokensPerSecond: tokPerSec,
                    promptTokens: promptTokens.count,
                    completionTokens: generatedTokens,
                    reasoningDurationSeconds: streamParser.reasoningDurationSeconds,
                    memoryUsedBytes: DeviceHardwareMonitor.currentResidentMemoryBytes(),
                    wasStoppedByUser: stoppedByUser
                )
                continuation.yield(.completed(metrics))
                continuation.finish()
                #else
                continuation.finish(throwing: NovaSeekError.inferenceFailed("LlamaSwift XCFramework не слинкован."))
                #endif
            }
        }
    }

    private func freeNativeHandles() {
        #if canImport(LlamaSwift) || canImport(llama)
        cachedKVTokens.removeAll(keepingCapacity: false)
        if let ctx = contextPtr {
            llama_free(ctx)
            contextPtr = nil
        }
        if let mdl = modelPtr {
            llama_model_free(mdl)
            modelPtr = nil
        }
        #endif
    }
}

// MARK: - Core ML Stateful Causal LM Backend (Section 2 & 5)

public final class CoreMLInferenceBackend: AIBackendProtocol, @unchecked Sendable {
    public let backendIdentifier: String = "Apple Core ML (Neural Engine + GPU)"
    private let cancelFlag = AtomicCancelFlag()
    private let lock = NSLock()
    private var currentRecord: InstalledModelRecord?
    #if canImport(CoreML)
    private var mlModel: MLModel?
    #endif

    public init() {}

    public var loadedModel: InstalledModelRecord? {
        get async {
            lock.withLock { currentRecord }
        }
    }

    public var isModelLoaded: Bool {
        get async {
            lock.withLock { currentRecord != nil }
        }
    }

    public func stopGenerationImmediately() {
        cancelFlag.cancel()
    }

    public func loadModel(
        _ record: InstalledModelRecord,
        modelFileURL: URL,
        contextLength: Int,
        gpuLayers: Int32,
        threads: Int
    ) async throws {
        #if canImport(CoreML)
        let config = MLModelConfiguration()
        config.computeUnits = .all // Neural Engine + Metal GPU + CPU
        let loaded = try await MLModel.load(contentsOf: modelFileURL, configuration: config)
        lock.withLock {
            self.mlModel = loaded
            self.currentRecord = record
        }
        #else
        throw NovaSeekError.modelLoadFailed("Core ML недоступен на данной платформе.")
        #endif
    }

    public func unloadModel() async {
        cancelFlag.cancel()
        lock.withLock {
            #if canImport(CoreML)
            mlModel = nil
            #endif
            currentRecord = nil
        }
    }

    public func clearKVCache() async {}

    public func generateStream(
        turns: [PromptTurn],
        parameters: GenerationParameters,
        forceReasoningPrefix: Bool
    ) -> AsyncThrowingStream<GenerationStreamEvent, Error> {
        cancelFlag.reset()
        return AsyncThrowingStream { continuation in
            lock.lock()
            let rec = currentRecord
            #if canImport(CoreML)
            let model = mlModel
            #endif
            lock.unlock()

            guard let rec else {
                continuation.finish(throwing: NovaSeekError.noInstalledModels)
                return
            }
            #if canImport(CoreML)
            guard let model else {
                continuation.finish(throwing: NovaSeekError.modelLoadFailed("Модель Core ML не инициализирована."))
                return
            }
            // Validate expected input signature (`input_ids`) of causal LM Core ML package
            let inputs = model.modelDescription.inputDescriptionsByName
            guard inputs["input_ids"] != nil else {
                continuation.finish(throwing: NovaSeekError.inferenceFailed("Пакет Core ML «\(rec.descriptor.name)» не содержит входного тензора input_ids для авторегрессивной генерации. Используйте совместимую GGUF-модель через движок llama.cpp."))
                return
            }
            #endif
            continuation.finish(throwing: NovaSeekError.inferenceFailed("Для модели «\(rec.descriptor.name)» требуется подключённый токенизатор Core ML. Рекомендуется использовать формат GGUF (включает встроенный словарь и токенизатор)."))
        }
    }
}

// MARK: - Unified Local AI Engine Coordinator with iOS Lifecycle & Memory Safety (Section 15 & 16)

public final class LocalAICoordinator: AIBackendProtocol, @unchecked Sendable {
    private let llamaBackend: LlamaCppBackend
    private let coreMLBackend: CoreMLInferenceBackend
    private let lock = NSLock()
    private var activeBackend: AIBackendProtocol

    public var onMemoryPressureWarning: (@Sendable () -> Void)?

    public init(
        llamaBackend: LlamaCppBackend = LlamaCppBackend(),
        coreMLBackend: CoreMLInferenceBackend = CoreMLInferenceBackend()
    ) {
        self.llamaBackend = llamaBackend
        self.coreMLBackend = coreMLBackend
        self.activeBackend = llamaBackend
        registerSystemLifecycleHooks()
    }

    public var backendIdentifier: String {
        lock.lock()
        defer { lock.unlock() }
        return activeBackend.backendIdentifier
    }

    public var loadedModel: InstalledModelRecord? {
        get async {
            let backend = currentBackend()
            return await backend.loadedModel
        }
    }

    public var isModelLoaded: Bool {
        get async {
            let backend = currentBackend()
            return await backend.isModelLoaded
        }
    }

    public func loadModel(
        _ record: InstalledModelRecord,
        modelFileURL: URL,
        contextLength: Int,
        gpuLayers: Int32,
        threads: Int
    ) async throws {
        // Unload previous backend first so peak RAM never doubles during model switch!
        await llamaBackend.unloadModel()
        await coreMLBackend.unloadModel()

        let target: AIBackendProtocol = (record.descriptor.format == .coreML) ? coreMLBackend : llamaBackend
        lock.withLock {
            activeBackend = target
        }

        try await target.loadModel(
            record,
            modelFileURL: modelFileURL,
            contextLength: contextLength,
            gpuLayers: gpuLayers,
            threads: threads
        )
    }

    public func unloadModel() async {
        await llamaBackend.unloadModel()
        await coreMLBackend.unloadModel()
    }

    public func clearKVCache() async {
        await currentBackend().clearKVCache()
    }

    public func generateStream(
        turns: [PromptTurn],
        parameters: GenerationParameters,
        forceReasoningPrefix: Bool
    ) -> AsyncThrowingStream<GenerationStreamEvent, Error> {
        currentBackend().generateStream(
            turns: turns,
            parameters: parameters,
            forceReasoningPrefix: forceReasoningPrefix
        )
    }

    public func stopGenerationImmediately() {
        llamaBackend.stopGenerationImmediately()
        coreMLBackend.stopGenerationImmediately()
    }

    private func currentBackend() -> AIBackendProtocol {
        lock.lock()
        defer { lock.unlock() }
        return activeBackend
    }

    private func registerSystemLifecycleHooks() {
        #if canImport(UIKit) && os(iOS)
        // Crucial iOS safeguard: halt active Metal GPU command submission before entering background
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.stopGenerationImmediately()
        }

        // Handle iOS memory warnings immediately to prevent Jetsam process termination
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.stopGenerationImmediately()
            self.onMemoryPressureWarning?()
            Task {
                await self.clearKVCache()
            }
        }
        #endif
    }
}
