import Flutter
import Photos
import PhotosUI
import UniformTypeIdentifiers
import UIKit

/// PHPicker 仅访问用户选中的资源，无需扫描或申请整个照片图库。
final class LivePhotoHandler: NSObject, PHPickerViewControllerDelegate {
  static let shared = LivePhotoHandler()
  private weak var presenter: UIViewController?
  private var pending: FlutterResult?

  func attach(viewController: UIViewController) { presenter = viewController }

  func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "com.fluxdo/live_photo", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "pickImages" else { result(FlutterMethodNotImplemented); return }
      guard let self, let presenter = self.presenter else {
        result(FlutterError(code: "NO_PRESENTER", message: nil, details: nil)); return
      }
      guard self.pending == nil, presenter.presentedViewController == nil else {
        result(FlutterError(code: "PICKER_BUSY", message: nil, details: nil)); return
      }
      self.pending = result
      var configuration = PHPickerConfiguration()
      configuration.filter = .images
      configuration.selectionLimit = 0
      configuration.selection = .ordered
      configuration.preferredAssetRepresentationMode = .current
      let picker = PHPickerViewController(configuration: configuration)
      picker.delegate = self
      presenter.present(picker, animated: true)
    }
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    export(results, index: 0, output: [])
  }

  private func finish(_ value: Any) {
    DispatchQueue.main.async {
      let result = self.pending
      self.pending = nil
      result?(value)
    }
  }

  private func export(_ items: [PHPickerResult], index: Int, output: [[String: String]]) {
    guard index < items.count else { finish(output); return }
    let provider = items[index].itemProvider
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("live_photo_\(UUID().uuidString)")
    do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    catch { finish(FlutterError(code: "PHOTO_EXPORT_FAILED", message: nil, details: nil)); return }
    let complete: (Result<[String: String], Error>) -> Void = { value in
      switch value {
      case .success(let item): self.export(items, index: index + 1, output: output + [item])
      case .failure:
        try? FileManager.default.removeItem(at: directory)
        self.finish(FlutterError(code: "PHOTO_EXPORT_FAILED", message: nil, details: nil))
      }
    }
    if provider.canLoadObject(ofClass: PHLivePhoto.self) {
      provider.loadObject(ofClass: PHLivePhoto.self) { object, error in
        guard let photo = object as? PHLivePhoto else {
          complete(.failure(error ?? ExportError.missingResource)); return
        }
        self.exportLive(photo, directory: directory, complete: complete)
      }
    } else {
      guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else {
        complete(.failure(ExportError.missingResource)); return
      }
      provider.loadFileRepresentation(forTypeIdentifier: type) { source, error in
        guard let source else { complete(.failure(error ?? ExportError.missingResource)); return }
        do {
          let target: URL
          if UTType(type)?.conforms(to: .heic) == true || UTType(type)?.conforms(to: .heif) == true {
            target = directory.appendingPathComponent("cover.jpg")
            guard let data = UIImage(contentsOfFile: source.path)?.jpegData(compressionQuality: 1) else { throw ExportError.missingResource }
            try data.write(to: target, options: .atomic)
          } else {
            target = directory.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.copyItem(at: source, to: target)
          }
          complete(.success(["path": target.path, "name": provider.suggestedName ?? source.lastPathComponent]))
        } catch { complete(.failure(error)) }
      }
    }
  }

  private func exportLive(_ photo: PHLivePhoto, directory: URL, complete: @escaping (Result<[String: String], Error>) -> Void) {
    let resources = PHAssetResource.assetResources(for: photo)
    guard let still = resources.first(where: { $0.type == .fullSizePhoto }) ?? resources.first(where: { $0.type == .photo }),
          let motion = resources.first(where: { $0.type == .fullSizePairedVideo }) ?? resources.first(where: { $0.type == .pairedVideo }) else {
      complete(.failure(ExportError.missingResource)); return
    }
    let original = directory.appendingPathComponent("original").appendingPathExtension((still.originalFilename as NSString).pathExtension)
    let movie = directory.appendingPathComponent("motion.mov")
    let cover = directory.appendingPathComponent("cover.jpg")
    let options = PHAssetResourceRequestOptions()
    options.isNetworkAccessAllowed = true
    PHAssetResourceManager.default().writeData(for: still, toFile: original, options: options) { error in
      if let error { complete(.failure(error)); return }
      do {
        guard let image = UIImage(contentsOfFile: original.path), let data = image.jpegData(compressionQuality: 1) else {
          throw ExportError.missingResource
        }
        try data.write(to: cover, options: .atomic)
        try? FileManager.default.removeItem(at: original)
      } catch { complete(.failure(error)); return }
      PHAssetResourceManager.default().writeData(for: motion, toFile: movie, options: options) { error in
        if let error { complete(.failure(error)); return }
        complete(.success(["path": cover.path, "name": still.originalFilename, "motionPath": movie.path]))
      }
    }
  }

  private enum ExportError: Error { case missingResource }
}
