import Flutter
import Photos
import PhotosUI
import UniformTypeIdentifiers
import UIKit

/// PHPicker 仅访问用户选中的资源，无需扫描或申请整个照片图库。
final class LivePhotoHandler: NSObject, PHPickerViewControllerDelegate {
  static let shared = LivePhotoHandler()

  private final class ExportBatch {
    let id: String
    let requestId: String
    let generation: UInt64
    let rootURL: URL
    var items: [String: URL] = [:]

    init(id: String, requestId: String, generation: UInt64, rootURL: URL) {
      self.id = id
      self.requestId = requestId
      self.generation = generation
      self.rootURL = rootURL
    }
  }

  private struct PendingPick {
    let requestId: String
    let generation: UInt64
    let pickerId: ObjectIdentifier
    let result: FlutterResult
  }

  private static let exportsRootFolderName = "live_photo_exports"
  private static let batchPrefix = "batch_"
  private static let legacyTempPrefix = "live_photo_"

  private weak var presenter: UIViewController?
  private var channel: FlutterMethodChannel?
  /// 以下两字段仅在主线程读写，将当前活跃 picker 实例对象身份与 (requestId, generation) 精确绑定。
  private var pendingPick: PendingPick?
  private weak var activePicker: PHPickerViewController?

  private let stateQueue = DispatchQueue(label: "com.fluxdo.live-photo.state")
  private let exportQueue = DispatchQueue(label: "com.fluxdo.live-photo.export", qos: .userInitiated)
  private let ioQueue = DispatchQueue(label: "com.fluxdo.live-photo.io", qos: .utility)
  private var registrationGeneration: UInt64 = 0
  private var activeBatches: [String: ExportBatch] = [:]
  private var inProgressBatchFolders: Set<String> = []
  private var tokenToBatchId: [String: String] = [:]
  private var didCleanupStaleBatches = false

  private var exportsRootURL: URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(Self.exportsRootFolderName, isDirectory: true)
  }

  func attach(viewController: UIViewController) { presenter = viewController }

  @discardableResult
  func register(registrar: FlutterPluginRegistrar) -> UInt64 {
    let generation = register(messenger: registrar.messenger())
    registrar.publish(LivePhotoLifecycleBridge(generation: generation))
    return generation
  }

  @discardableResult
  func register(messenger: FlutterBinaryMessenger) -> UInt64 {
    let oldChannel = channel
    let (newGeneration, staleURLs): (UInt64, [URL]) = stateQueue.sync {
      registrationGeneration &+= 1
      let nextGeneration = registrationGeneration
      let removed = removeBatchesLocked { $0.generation != nextGeneration }
      return (nextGeneration, removed)
    }

    oldChannel?.setMethodCallHandler(nil)
    settleStalePendingOnMain(exceptGeneration: newGeneration)
    removeDirectoriesAsync(staleURLs)

    let channel = FlutterMethodChannel(name: "com.fluxdo/live_photo", binaryMessenger: messenger)
    self.channel = channel
    cleanupStaleBatchesOnce()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(FlutterMethodNotImplemented); return }
      switch call.method {
      case "pickImages":
        self.handlePickImages(generation: newGeneration, result: result)
      case "releaseItem":
        if let token = call.arguments as? String, !token.isEmpty {
          self.release(tokens: [token], expectedGeneration: newGeneration)
        }
        result(nil)
      case "releaseItems":
        if let tokens = call.arguments as? [String], !tokens.isEmpty {
          self.release(tokens: tokens, expectedGeneration: newGeneration)
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    return newGeneration
  }

  /// 引擎真正销毁时推进代次、结算旧引擎 pending 并清理旧引擎已登记批次。
  func detach(forGeneration generation: UInt64) {
    let staleURLs: [URL] = stateQueue.sync {
      if generation == registrationGeneration {
        registrationGeneration &+= 1
      }
      return removeBatchesLocked { $0.generation == generation }
    }
    removeDirectoriesAsync(staleURLs)
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      if !self.isGenerationCurrent(generation),
         let pending = self.pendingPick,
         pending.generation == generation {
        self.pendingPick = nil
        if let picker = self.activePicker, ObjectIdentifier(picker) == pending.pickerId {
          self.activePicker = nil
          picker.dismiss(animated: false)
        }
        pending.result([])
      }
    }
  }

  private func isGenerationCurrent(_ generation: UInt64) -> Bool {
    stateQueue.sync { registrationGeneration == generation }
  }

  /// 必须在 stateQueue 内调用。
  private func removeBatchesLocked(where predicate: (ExportBatch) -> Bool) -> [URL] {
    var urls: [URL] = []
    let matchedIds = activeBatches.values.filter(predicate).map(\.id)
    for batchId in matchedIds {
      guard let batch = activeBatches.removeValue(forKey: batchId) else { continue }
      for token in batch.items.keys {
        tokenToBatchId.removeValue(forKey: token)
      }
      urls.append(batch.rootURL)
    }
    return urls
  }

  private func removeDirectoriesAsync(_ urls: [URL]) {
    guard !urls.isEmpty else { return }
    ioQueue.async {
      for url in urls {
        try? FileManager.default.removeItem(at: url)
      }
    }
  }

  private func settleStalePendingOnMain(exceptGeneration currentGeneration: UInt64) {
    let work = { [weak self] in
      guard let self else { return }
      if let pending = self.pendingPick, pending.generation != currentGeneration {
        self.pendingPick = nil
        if let picker = self.activePicker, ObjectIdentifier(picker) == pending.pickerId {
          self.activePicker = nil
          picker.dismiss(animated: false)
        }
        pending.result([])
      }
    }
    if Thread.isMainThread {
      work()
    } else {
      DispatchQueue.main.async(execute: work)
    }
  }

  private func handlePickImages(generation: UInt64, result: @escaping FlutterResult) {
    guard isGenerationCurrent(generation) else {
      result([])
      return
    }
    guard let presenter = self.presenter else {
      result(FlutterError(code: "NO_PRESENTER", message: nil, details: nil))
      return
    }
    if let existingPending = self.pendingPick, existingPending.generation != generation {
      self.pendingPick = nil
      if let picker = self.activePicker, ObjectIdentifier(picker) == existingPending.pickerId {
        self.activePicker = nil
        picker.dismiss(animated: false)
      }
      existingPending.result([])
    }
    guard self.pendingPick == nil, presenter.presentedViewController == nil else {
      result(FlutterError(code: "PICKER_BUSY", message: nil, details: nil))
      return
    }
    var configuration = PHPickerConfiguration()
    configuration.filter = .images
    configuration.selectionLimit = 0
    configuration.selection = .ordered
    configuration.preferredAssetRepresentationMode = .current
    let picker = PHPickerViewController(configuration: configuration)
    picker.delegate = self
    self.pendingPick = PendingPick(
      requestId: UUID().uuidString,
      generation: generation,
      pickerId: ObjectIdentifier(picker),
      result: result
    )
    self.activePicker = picker
    presenter.present(picker, animated: true)
  }

  /// 冷启清理上个进程遗留在专属目录 `live_photo_exports/batch_*`
  /// 以及旧版 `tmp/live_photo_<UUID>` 的遗留目录：
  /// 严格先枚举磁盘候选，再校验创建时间早于本次扫描启动前，最后在 stateQueue 锁内复核非活跃/非进行中才删除。
  private func cleanupStaleBatchesOnce() {
    let shouldRun: Bool = stateQueue.sync {
      guard !didCleanupStaleBatches else { return false }
      didCleanupStaleBatches = true
      return true
    }
    guard shouldRun else { return }
    let scanStartedAt = Date()
    let rootURL = exportsRootURL
    let tempRoot = FileManager.default.temporaryDirectory
    ioQueue.async { [weak self] in
      guard let self else { return }
      var candidates: [URL] = []

      if let contents = try? FileManager.default.contentsOfDirectory(
        at: rootURL,
        includingPropertiesForKeys: [.isDirectoryKey, .creationDateKey, .contentModificationDateKey],
        options: []
      ) {
        for url in contents {
          let name = url.lastPathComponent
          guard name.hasPrefix(Self.batchPrefix) else { continue }
          let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
          // 创建与修改时间均不可读（nil）或晚于等于扫描启动时间时一律跳过不删。
          guard let createdAt = values?.creationDate ?? values?.contentModificationDate,
                createdAt < scanStartedAt else {
            continue
          }
          candidates.append(url)
        }
      }

      // 历史版本迁移清理：仅严格匹配 tmp/live_photo_<UUID> 目录，绝不误删其他文件或目录。
      if let tempContents = try? FileManager.default.contentsOfDirectory(
        at: tempRoot,
        includingPropertiesForKeys: [.isDirectoryKey, .creationDateKey, .contentModificationDateKey],
        options: []
      ) {
        for url in tempContents {
          let name = url.lastPathComponent
          guard name.hasPrefix(Self.legacyTempPrefix) else { continue }
          let suffix = String(name.dropFirst(Self.legacyTempPrefix.count))
          guard UUID(uuidString: suffix) != nil else { continue }
          let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .creationDateKey, .contentModificationDateKey])
          guard values?.isDirectory == true else { continue }
          guard let createdAt = values?.creationDate ?? values?.contentModificationDate,
                createdAt < scanStartedAt else {
            continue
          }
          candidates.append(url)
        }
      }

      // 枚举完成后再逐项在 stateQueue 锁内复核保护表，杜绝“快照后、枚举前新建批次被误删”。
      for url in candidates {
        let folderName = url.lastPathComponent
        let safeToDelete: Bool = self.stateQueue.sync {
          if self.inProgressBatchFolders.contains(folderName) {
            return false
          }
          let isActive = self.activeBatches.values.contains {
            $0.rootURL.lastPathComponent == folderName
          }
          return !isActive
        }
        if safeToDelete {
          try? FileManager.default.removeItem(at: url)
        }
      }
    }
  }

  private func release(tokens: [String], expectedGeneration: UInt64) {
    let urlsToRemove: [URL] = stateQueue.sync {
      guard registrationGeneration == expectedGeneration else { return [] }
      var urls: [URL] = []
      var emptyBatchIds: [String] = []
      for token in tokens {
        guard !token.isEmpty,
              let batchId = tokenToBatchId.removeValue(forKey: token),
              let batch = activeBatches[batchId],
              batch.generation == expectedGeneration else {
          continue
        }
        if let itemURL = batch.items.removeValue(forKey: token) {
          urls.append(itemURL)
        }
        if batch.items.isEmpty {
          emptyBatchIds.append(batchId)
        }
      }
      for batchId in emptyBatchIds {
        if let batch = activeBatches.removeValue(forKey: batchId) {
          urls.append(batch.rootURL)
        }
      }
      return urls
    }
    removeDirectoriesAsync(urlsToRemove)
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    let incomingPickerId = ObjectIdentifier(picker)
    guard let current = pendingPick,
          current.pickerId == incomingPickerId else {
      // 迟到的旧 picker 实例回调：仅关闭旧 picker 并忽略结果，绝不消费新 picker 的状态。
      return
    }
    if activePicker === picker {
      activePicker = nil
    }
    guard isGenerationCurrent(current.generation) else {
      pendingPick = nil
      current.result([])
      return
    }
    // 取消或空选不创建批次目录。
    guard !results.isEmpty else {
      finish([], expectedRequestId: current.requestId, expectedGeneration: current.generation)
      return
    }
    let batchId = UUID().uuidString
    let batchFolderName = "\(Self.batchPrefix)\(batchId)"
    let batchRoot = exportsRootURL
      .appendingPathComponent(batchFolderName, isDirectory: true)
    let stillValid: Bool = stateQueue.sync {
      guard registrationGeneration == current.generation else { return false }
      inProgressBatchFolders.insert(batchFolderName)
      return true
    }
    guard stillValid else {
      finish([], expectedRequestId: current.requestId, expectedGeneration: current.generation)
      return
    }
    do {
      try FileManager.default.createDirectory(at: batchRoot, withIntermediateDirectories: true)
    } catch {
      stateQueue.sync {
        inProgressBatchFolders.remove(batchFolderName)
      }
      finish(
        FlutterError(code: "PHOTO_EXPORT_FAILED", message: nil, details: nil),
        expectedRequestId: current.requestId,
        expectedGeneration: current.generation
      )
      return
    }
    let batch = ExportBatch(
      id: batchId,
      requestId: current.requestId,
      generation: current.generation,
      rootURL: batchRoot
    )
    exportQueue.async {
      self.export(results, index: 0, batch: batch, output: [])
    }
  }

  private func finish(
    _ value: Any,
    expectedRequestId: String,
    expectedGeneration: UInt64,
    committedBatchId: String? = nil
  ) {
    DispatchQueue.main.async {
      guard self.isGenerationCurrent(expectedGeneration),
            let pending = self.pendingPick,
            pending.requestId == expectedRequestId,
            pending.generation == expectedGeneration else {
        // 若切回主线程间隙引擎已切换/销毁或已被新请求替代，立刻回滚刚登记的批次目录，绝不向旧/错引擎交付。
        if let batchId = committedBatchId {
          let staleURLs: [URL] = self.stateQueue.sync {
            self.removeBatchesLocked { $0.id == batchId }
          }
          self.removeDirectoriesAsync(staleURLs)
        }
        return
      }
      self.pendingPick = nil
      pending.result(value)
    }
  }

  private func discardExpiredBatch(_ batch: ExportBatch) {
    let rootURL = batch.rootURL
    let folderName = rootURL.lastPathComponent
    ioQueue.async { [weak self] in
      try? FileManager.default.removeItem(at: rootURL)
      self?.stateQueue.sync {
        self?.inProgressBatchFolders.remove(folderName)
      }
    }
  }

  private func rollbackBatch(_ batch: ExportBatch) {
    discardExpiredBatch(batch)
    finish(
      FlutterError(code: "PHOTO_EXPORT_FAILED", message: nil, details: nil),
      expectedRequestId: batch.requestId,
      expectedGeneration: batch.generation
    )
  }

  private func export(
    _ items: [PHPickerResult],
    index: Int,
    batch: ExportBatch,
    output: [[String: String]]
  ) {
    guard isGenerationCurrent(batch.generation) else {
      discardExpiredBatch(batch)
      return
    }

    guard index < items.count else {
      let committed: Bool = stateQueue.sync {
        guard registrationGeneration == batch.generation else {
          return false
        }
        activeBatches[batch.id] = batch
        inProgressBatchFolders.remove(batch.rootURL.lastPathComponent)
        for token in batch.items.keys {
          tokenToBatchId[token] = batch.id
        }
        return true
      }
      guard committed else {
        discardExpiredBatch(batch)
        return
      }
      finish(
        output,
        expectedRequestId: batch.requestId,
        expectedGeneration: batch.generation,
        committedBatchId: batch.id
      )
      return
    }

    let provider = items[index].itemProvider
    let token = UUID().uuidString
    let directory = batch.rootURL
      .appendingPathComponent("item_\(index)_\(token)", isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    } catch {
      rollbackBatch(batch)
      return
    }

    let complete: (Result<[String: String], Error>) -> Void = { [weak self] value in
      guard let self else { return }
      self.exportQueue.async {
        guard self.isGenerationCurrent(batch.generation) else {
          self.discardExpiredBatch(batch)
          return
        }
        switch value {
        case .success(let item):
          batch.items[token] = directory
          self.export(items, index: index + 1, batch: batch, output: output + [item])
        case .failure:
          self.rollbackBatch(batch)
        }
      }
    }

    if provider.canLoadObject(ofClass: PHLivePhoto.self) {
      provider.loadObject(ofClass: PHLivePhoto.self) { object, error in
        guard let photo = object as? PHLivePhoto else {
          complete(.failure(error ?? ExportError.missingResource))
          return
        }
        self.exportLive(photo, directory: directory, token: token, complete: complete)
      }
    } else {
      guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else {
        complete(.failure(ExportError.missingResource))
        return
      }
      provider.loadFileRepresentation(forTypeIdentifier: type) { source, error in
        guard let source else {
          complete(.failure(error ?? ExportError.missingResource))
          return
        }
        // 必须在回调返回前完成对临时源文件的读取，退出 autoreleasepool 后再进入下一项。
        let outcome: Result<[String: String], Error>
        do {
          let target: URL
          if UTType(type)?.conforms(to: .heic) == true || UTType(type)?.conforms(to: .heif) == true {
            target = directory.appendingPathComponent("cover.jpg")
            try autoreleasepool {
              guard let image = UIImage(contentsOfFile: source.path),
                    let data = image.jpegData(compressionQuality: 1) else {
                throw ExportError.missingResource
              }
              try data.write(to: target, options: .atomic)
            }
          } else {
            target = directory.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.copyItem(at: source, to: target)
          }
          outcome = .success([
            "path": target.path,
            "name": provider.suggestedName ?? source.lastPathComponent,
            "token": token,
          ])
        } catch {
          outcome = .failure(error)
        }
        complete(outcome)
      }
    }
  }

  private func exportLive(
    _ photo: PHLivePhoto,
    directory: URL,
    token: String,
    complete: @escaping (Result<[String: String], Error>) -> Void
  ) {
    let resources = PHAssetResource.assetResources(for: photo)
    guard let still = resources.first(where: { $0.type == .fullSizePhoto }) ?? resources.first(where: { $0.type == .photo }),
          let motion = resources.first(where: { $0.type == .fullSizePairedVideo }) ?? resources.first(where: { $0.type == .pairedVideo }) else {
      complete(.failure(ExportError.missingResource))
      return
    }
    let original = directory.appendingPathComponent("original").appendingPathExtension((still.originalFilename as NSString).pathExtension)
    let movie = directory.appendingPathComponent("motion.mov")
    let cover = directory.appendingPathComponent("cover.jpg")
    let options = PHAssetResourceRequestOptions()
    options.isNetworkAccessAllowed = true
    PHAssetResourceManager.default().writeData(for: still, toFile: original, options: options) { error in
      if let error {
        complete(.failure(error))
        return
      }
      do {
        try autoreleasepool {
          guard let image = UIImage(contentsOfFile: original.path),
                let data = image.jpegData(compressionQuality: 1) else {
            throw ExportError.missingResource
          }
          try data.write(to: cover, options: .atomic)
        }
        try? FileManager.default.removeItem(at: original)
      } catch {
        try? FileManager.default.removeItem(at: original)
        complete(.failure(error))
        return
      }
      PHAssetResourceManager.default().writeData(for: motion, toFile: movie, options: options) { error in
        if let error {
          complete(.failure(error))
          return
        }
        complete(.success([
          "path": cover.path,
          "name": still.originalFilename,
          "motionPath": movie.path,
          "token": token,
        ]))
      }
    }
  }

  private enum ExportError: Error { case missingResource }
}

private final class LivePhotoLifecycleBridge: NSObject, FlutterPlugin {
  private let generation: UInt64

  init(generation: UInt64) {
    self.generation = generation
    super.init()
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    // 由 LivePhotoHandler.register(registrar:) 显式发布，不走自动注册。
  }

  func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    LivePhotoHandler.shared.detach(forGeneration: generation)
  }
}
