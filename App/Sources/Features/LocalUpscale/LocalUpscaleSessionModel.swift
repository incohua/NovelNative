import Foundation
import NovelCore
import Observation

/// 单次本地放大半屏面板的状态机 Model（工作台与图库大图页单源复用）。
@MainActor
@Observable
final class LocalUpscaleSessionModel {
    private enum PreferenceKey {
        static let scale = "com.incohua.novelnative.localUpscale.scale"
        static let preset = "com.incohua.novelnative.localUpscale.preset"
        static let denoiseLevel = "com.incohua.novelnative.localUpscale.denoiseLevel"
    }

    var scale: LocalUpscaleScale {
        didSet {
            guard !isLoadingPreferences else { return }
            userDefaults.set(scale.rawValue, forKey: PreferenceKey.scale)
        }
    }

    var preset: LocalUpscalePreset {
        didSet {
            guard !isLoadingPreferences else { return }
            userDefaults.set(preset.rawValue, forKey: PreferenceKey.preset)
        }
    }

    var denoiseLevel: LocalUpscaleDenoiseLevel {
        didSet {
            guard !isLoadingPreferences else { return }
            userDefaults.set(denoiseLevel.rawValue, forKey: PreferenceKey.denoiseLevel)
        }
    }

    private(set) var phase: LocalUpscalePhase = .idle
    private(set) var modelStatuses: [LocalUpscalerModelID: LocalUpscalerModelStatus] = [:]

    let target: LocalUpscaleTarget
    private let modelStore: any LocalUpscalerModelManaging
    private let engine: any LocalUpscalerExecuting
    private let userDefaults: UserDefaults
    private let backgroundGuard: BackgroundExecutionGuard
    private var isLoadingPreferences = false
    private var activeTask: Task<Void, Never>?
    private var activeRunID: UUID?

    init(
        target: LocalUpscaleTarget,
        modelStore: any LocalUpscalerModelManaging,
        engine: any LocalUpscalerExecuting,
        userDefaults: UserDefaults,
        backgroundGuard: BackgroundExecutionGuard
    ) {
        self.target = target
        self.modelStore = modelStore
        self.engine = engine
        self.userDefaults = userDefaults
        self.backgroundGuard = backgroundGuard

        isLoadingPreferences = true
        let savedScale = userDefaults.integer(forKey: PreferenceKey.scale)
        self.scale = LocalUpscaleScale(rawValue: savedScale) ?? .x2
        if let rawPreset = userDefaults.string(forKey: PreferenceKey.preset),
            let parsedPreset = LocalUpscalePreset(rawValue: rawPreset)
        {
            self.preset = parsedPreset
        } else {
            self.preset = .animeFast
        }
        if let rawDenoise = userDefaults.string(forKey: PreferenceKey.denoiseLevel),
            let parsedDenoise = LocalUpscaleDenoiseLevel(rawValue: rawDenoise)
        {
            self.denoiseLevel = parsedDenoise
        } else {
            self.denoiseLevel = .off
        }
        isLoadingPreferences = false
    }

    var outputWidth: Int {
        target.width * scale.rawValue
    }

    var outputHeight: Int {
        target.height * scale.rawValue
    }

    var exceedsDeviceLimit: Bool {
        let maxPixels = engine.maxOutputPixels()
        let maxEdge = engine.maxOutputEdge()
        return outputWidth > maxEdge || outputHeight > maxEdge || outputWidth * outputHeight > maxPixels
    }

    var requiredModelSpecs: [LocalUpscalerModelSpec] {
        LocalUpscalerModelCatalog.requiredSpecs(
            preset: preset,
            scale: scale,
            denoiseLevel: denoiseLevel
        )
    }

    var missingModelSpecs: [LocalUpscalerModelSpec] {
        requiredModelSpecs.filter { !(modelStatuses[$0.id]?.isInstalled ?? false) }
    }

    var missingDownloadBytes: Int64 {
        missingModelSpecs.reduce(0) { $0 + $1.archiveSizeBytes }
    }

    var canStart: Bool {
        !phase.isRunning && !exceedsDeviceLimit && target.width > 0 && target.height > 0
    }

    func refreshModelStatuses() async {
        modelStatuses = await modelStore.allStatuses()
    }

    func status(for id: LocalUpscalerModelID) -> LocalUpscalerModelStatus {
        modelStatuses[id] ?? .notInstalled
    }

    /// 启动「按需下载缺失模型 → 准备 → 分块推理」完整流程，完成后通过 `onCompleted` 交由宿主入库并收口。
    func start(onCompleted: @escaping @MainActor (LocalUpscaleOutput) -> Void) {
        guard canStart else { return }

        let selectedPreset = preset
        let selectedScale = scale
        let selectedDenoise = denoiseLevel
        let requiredSpecs = requiredModelSpecs

        let runID = UUID()
        activeRunID = runID
        activeTask?.cancel()
        backgroundGuard.begin(name: "NovelNative.LocalUpscale")

        activeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.activeRunID == runID {
                    self.backgroundGuard.end()
                    self.activeRunID = nil
                    self.activeTask = nil
                }
            }

            // 1. 串联下载尚未安装的模型
            for spec in requiredSpecs {
                if Task.isCancelled {
                    self.finishAsCancelled(runID: runID)
                    return
                }
                let currentStatus = await self.modelStore.status(for: spec.id)
                self.modelStatuses[spec.id] = currentStatus
                if currentStatus.isInstalled {
                    continue
                }
                let title = LocalUpscaleLabels.modelDisplayName(spec.id)
                self.phase = .downloadingModels(modelTitle: title, progress: 0)
                do {
                    let installed = try await self.modelStore.install(spec.id) { [weak self] status in
                        Task { @MainActor [weak self] in
                            guard let self, self.activeRunID == runID else { return }
                            self.modelStatuses[spec.id] = status
                            switch status {
                            case .downloading(let progress, _, _):
                                // 单调进度守卫：防止乱序 Task 回调倒推阶段或令下载进度回退
                                switch self.phase {
                                case .downloadingModels(let currentTitle, let currentProgress)
                                where currentTitle == title:
                                    if progress >= currentProgress {
                                        self.phase = .downloadingModels(modelTitle: title, progress: progress)
                                    }
                                case .downloadingModels:
                                    self.phase = .downloadingModels(modelTitle: title, progress: progress)
                                default:
                                    break
                                }
                            case .verifying:
                                if case .downloadingModels = self.phase {
                                    self.phase = .preparingModel
                                }
                            default:
                                break
                            }
                        }
                    }
                    self.modelStatuses[spec.id] = installed
                } catch LocalUpscalerModelError.cancelled {
                    self.finishAsCancelled(runID: runID)
                    return
                } catch let error as LocalUpscalerModelError {
                    if self.activeRunID == runID {
                        self.modelStatuses[spec.id] = .failed(error)
                        self.phase = .failed(message: LocalUpscaleLabels.errorMessage(for: error))
                    }
                    return
                } catch {
                    if self.activeRunID == runID {
                        self.modelStatuses[spec.id] = .failed(.ioFailed)
                        self.phase = .failed(message: LocalUpscaleLabels.errorMessage(for: .ioFailed))
                    }
                    return
                }
            }

            if Task.isCancelled {
                self.finishAsCancelled(runID: runID)
                return
            }

            // 2. 编译准备与 Core ML 分块推理
            self.phase = .preparingModel
            do {
                let output = try await self.engine.upscale(
                    imageData: self.target.sourceData,
                    preset: selectedPreset,
                    scale: selectedScale,
                    denoiseLevel: selectedDenoise,
                    outputFormat: self.target.preferredOutputFormat
                ) { [weak self] stage, progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeRunID == runID else { return }
                        if case .processing(let currentStage, let currentProgress) = self.phase,
                            currentStage == stage,
                            progress < currentProgress
                        {
                            return
                        }
                        self.phase = .processing(stage: stage, progress: progress)
                    }
                }
                guard !Task.isCancelled, self.activeRunID == runID else {
                    self.finishAsCancelled(runID: runID)
                    return
                }
                self.phase = .idle
                onCompleted(output)
            } catch LocalUpscaleError.cancelled {
                self.finishAsCancelled(runID: runID)
            } catch let error as LocalUpscaleError {
                if self.activeRunID == runID {
                    self.phase = .failed(message: LocalUpscaleLabels.errorMessage(for: error))
                }
            } catch {
                if self.activeRunID == runID {
                    self.phase = .failed(message: LocalUpscaleLabels.errorMessage(for: .inferenceFailed))
                }
            }
        }
    }

    func cancel() {
        let missing = requiredModelSpecs
        activeRunID = nil
        activeTask?.cancel()
        activeTask = nil
        backgroundGuard.end()
        phase = .idle
        Task { [weak self] in
            guard let self else { return }
            for spec in missing {
                await self.modelStore.cancelDownload(for: spec.id)
            }
            await self.refreshModelStatuses()
        }
    }

    private func finishAsCancelled(runID: UUID) {
        if activeRunID == runID {
            phase = .idle
        }
    }
}
