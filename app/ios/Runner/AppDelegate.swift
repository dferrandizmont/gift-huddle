import Flutter
import UIKit
import UniformTypeIdentifiers
import AVFoundation
import CommonCrypto
import CryptoKit
import Network

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate,
  UIDocumentPickerDelegate
{
  /// Tope un poco por encima del tamano maximo de un sobre (2 MiB); Flutter
  /// rechaza lo que se pase.
  private static let maxIncomingBytes = 2 * 1024 * 1024 + 1024
  /// Tope de un fichero de recuperación (ADR 0008).
  private static let maxRecoveryBytes = 512
  private static let pinKdfQueue = DispatchQueue(
    label: "com.dferrandizmont.regalos.pin_kdf", qos: .userInitiated)
  private static let ed25519Queue = DispatchQueue(
    label: "com.dferrandizmont.regalos.ed25519", qos: .userInitiated)

  private var incomingChannel: FlutterMethodChannel?
  /// Copias que llegan antes de que Flutter escuche, en orden.
  let incomingFiles = IncomingFiles()
  private var cameraRequests: [(FlutterResult, Bool)] = []

  /// Selector de ficheros abierto para el fichero de recuperación (ADR 0008):
  /// uno a la vez. Cancelar devuelve nil, no un error.
  private var pickerResult: FlutterResult?
  private var pickerMaxBytes = 0
  /// Copia temporal que se exporta al guardar; se borra al terminar.
  private var pickerExport: URL?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Una copia del fichero de recuperación que quedara de un cierre abrupto
    // con el selector abierto (ADR 0008): aquí todavía no hay ninguno abierto.
    AppDelegate.clearRecoveryExport()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    AppDelegate.registerPinKdf(messenger)
    AppDelegate.registerEd25519(messenger)
    FlutterEventChannel(
      name: "com.dferrandizmont.regalos/sync_connectivity", binaryMessenger: messenger
    ).setStreamHandler(SyncConnectivityEvents())
    let channel = FlutterMethodChannel(
      name: "com.dferrandizmont.regalos/incoming",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return result(nil) }
      switch call.method {
      case "cameraPermission":
        result(AVCaptureDevice.authorizationStatus(for: .video) == .authorized)
      case "requestCameraPermission", "requestCameraPermissionStatus":
        self.requestCamera(result, asStatus: call.method == "requestCameraPermissionStatus")
      case "openAppSettings":
        guard let url = URL(string: UIApplication.openSettingsURLString) else {
          return result(false)
        }
        UIApplication.shared.open(url, options: [:]) { opened in result(opened) }
      case "takeInitialFile":
        // Dart ya escucha. La copia que abrió la app y las siguientes van por
        // el mismo canal y en orden, como en Android.
        result(nil)
        self.incomingFiles.connect(
          onFile: { [weak self] bytes in
            self?.incomingChannel?.invokeMethod(
              "onFile", arguments: FlutterStandardTypedData(bytes: bytes))
          },
          onRejected: { [weak self] count in
            self?.incomingChannel?.invokeMethod("onFileRejected", arguments: count)
          })
      case "excludeFromBackup":
        // NSURLIsExcludedFromBackupKey: el documento cifrado no va a iCloud ni
        // a las copias del iPhone.
        guard let path = call.arguments as? String else {
          return result(FlutterError(code: "bad_args", message: "falta la ruta", details: nil))
        }
        var url = URL(fileURLWithPath: path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
          try url.setResourceValues(values)
          result(nil)
        } catch {
          result(FlutterError(code: "exclude_failed", message: error.localizedDescription, details: nil))
        }
      case "deviceModel":
        // "iPhone" o "iPad": el nombre que puso la persona al móvil no se lee.
        result(UIDevice.current.model)
      case "openUrl":
        // Abre un enlace https en el navegador del sistema (la politica de
        // privacidad de Acerca de) o un mailto: en la app de correo (el
        // soporte). La app no se conecta a nada.
        guard let text = call.arguments as? String,
          // Validate the original authority, including any explicit :443.
          text.hasPrefix("mailto:") || text.range(
            of: #"^https://gifthuddle\.app(?:[/?#]|$)"#,
            options: [.regularExpression, .caseInsensitive]
          ) != nil,
          let url = URL(string: text),
          url.scheme == "https" || url.scheme == "mailto"
        else { return result(false) }
        UIApplication.shared.open(url, options: [:]) { opened in
          result(opened)
        }
      case "openUserUrl":
        // Vuelve a validar la autoridad original del enlace de regalo y
        // excluye el dominio de los Universal Links.
        let shape = #"\Ahttps://(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+"#
          + #"(?:[A-Za-z]{2,63}|[Xx][Nn]--[A-Za-z0-9-]{0,58}[A-Za-z0-9])(?:[/?#].*)?\z"#
        guard let text = call.arguments as? String,
          text.utf16.count <= 2048,
          text.range(
            of: #"[\\\p{Z}\p{Cf}\u0000-\u001f\u007f-\u009f]"#,
            options: .regularExpression
          ) == nil,
          text.range(of: shape, options: .regularExpression) != nil,
          let url = URL(string: text),
          url.scheme == "https",
          let host = url.host?.lowercased(),
          host != "gifthuddle.app",
          !host.hasSuffix(".gifthuddle.app")
        else { return result(false) }
        UIApplication.shared.open(url, options: [:]) { opened in
          result(opened)
        }
      case "saveDocument":
        self.saveDocument(call.arguments, result: result)
      case "openDocument":
        self.openDocument(call.arguments, result: result)
      case "normalizeNfc":
        // NFC de la contraseña del fichero de recuperación, sin recortar ni
        // cambiar nada más.
        guard let text = call.arguments as? String else {
          return result(FlutterError(code: "bad_args", message: nil, details: nil))
        }
        result(text.precomposedStringWithCanonicalMapping)
      case "clearRecoveryExport":
        // Arranque: la copia del fichero de recuperación que exporta el
        // selector, si un cierre abrupto la dejó (ADR 0008).
        AppDelegate.clearRecoveryExport()
        result(nil)
      case "clearInbox":
        // "Borrar todo": las copias de los .regalos abiertos con la app que
        // quedaran en Documents/Inbox.
        AppDelegate.clearInbox()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    incomingChannel = channel
  }

  private static func registerEd25519(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "com.dferrandizmont.regalos/ed25519", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: FlutterStandardTypedData]
      let seed = args?["seed"]?.data
      let message = args?["message"]?.data
      let publicKey = args?["publicKey"]?.data
      let signature = args?["signature"]?.data
      let method = call.method
      ed25519Queue.async {
        do {
          switch method {
          case "publicKey":
            guard let seed = seed, seed.count == 32
            else { return result(FlutterError(code: "bad_args", message: nil, details: nil)) }
            var seedBytes = [UInt8](seed)
            defer {
              _ = seedBytes.withUnsafeMutableBytes {
                $0.initializeMemory(as: UInt8.self, repeating: 0)
              }
            }
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seedBytes)
            result(FlutterStandardTypedData(bytes: key.publicKey.rawRepresentation))
          case "verify":
            guard let publicKey = publicKey,
              let signature = signature, signature.count == 64, let message = message
            else { return result(false) }
            verifyEd25519(
              publicKey: publicKey, signature: signature, message: message, result: result)
          default:
            result(FlutterMethodNotImplemented)
          }
        } catch {
          result(FlutterError(code: "ed25519_failed", message: nil, details: nil))
        }
      }
    }
  }

  static func verifyEd25519(
    publicKey: Data, signature: Data, message: Data, result: FlutterResult
  ) {
    guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
    else { return result(false) }
    result(key.isValidSignature(signature, for: message))
  }

  private static func registerPinKdf(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "com.dferrandizmont.regalos/pin_kdf", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "derive" else { return result(FlutterMethodNotImplemented) }
      guard let args = call.arguments as? [String: Any],
        let pin = args["pin"] as? String, (4...6).contains(pin.utf8.count),
        pin.utf8.allSatisfy({ (48...57).contains($0) }),
        let salt = args["salt"] as? FlutterStandardTypedData,
        let count = args["rounds"] as? Int, let rounds = UInt32(exactly: count), rounds > 0
      else { return result(FlutterError(code: "bad_args", message: nil, details: nil)) }
      let saltData = salt.data
      pinKdfQueue.async {
        guard let hash = AppDelegate.derivePin(pin, salt: saltData, rounds: rounds) else {
          return result(FlutterError(code: "pbkdf2_failed", message: nil, details: nil))
        }
        result(FlutterStandardTypedData(bytes: hash))
      }
    }
  }

  static func derivePin(_ pin: String, salt: Data, rounds: UInt32) -> Data? {
    let hashBytes = 32
    var hash = Data(count: hashBytes)
    let status = pin.withCString { password in
      salt.withUnsafeBytes { (saltBytes: UnsafeRawBufferPointer) in
        hash.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
          guard let saltAddress = saltBytes.bindMemory(to: UInt8.self).baseAddress,
            let outputAddress = output.bindMemory(to: UInt8.self).baseAddress
          else { return Int32(kCCParamError) }
          return CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), password, pin.utf8.count, saltAddress, saltBytes.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds,
            outputAddress, hashBytes)
        }
      }
    }
    return status == Int32(kCCSuccess) ? hash : nil
  }

  /// Resolve permission before creating the QR view. iOS never prompts again
  /// after denial; restrictions need separate Screen Time / MDM guidance.
  private func requestCamera(_ result: @escaping FlutterResult, asStatus: Bool) {
    let status = AVCaptureDevice.authorizationStatus(for: .video)
    guard status == .notDetermined else {
      let outcome: String
      switch status {
      case .authorized: outcome = "granted"
      case .denied: outcome = "permanentlyDenied"
      case .restricted: outcome = "restricted"
      default: outcome = "cancelled"
      }
      if asStatus { result(outcome) } else { result(status == .authorized) }
      return
    }
    // Retries while the system prompt is open share its answer.
    cameraRequests.append((result, asStatus))
    guard cameraRequests.count == 1 else { return }
    AVCaptureDevice.requestAccess(for: .video) { granted in
      DispatchQueue.main.async {
        let requests = self.cameraRequests
        self.cameraRequests = []
        for (callback, wantsStatus) in requests {
          if wantsStatus {
            callback(granted ? "granted" : "permanentlyDenied")
          } else {
            callback(granted)
          }
        }
      }
    }
  }

  // MARK: - Fichero de recuperación (ADR 0008)

  /// Guarda con UIDocumentPickerViewController(forExporting:): escribe una
  /// copia temporal en tmp/recovery-export, la exporta y relee el destino
  /// elegido (con acceso de seguridad y coordinación) con lectura acotada.
  private func saveDocument(_ arguments: Any?, result: @escaping FlutterResult) {
    guard pickerResult == nil else {
      return result(FlutterError(code: "busy", message: nil, details: nil))
    }
    guard let args = arguments as? [String: Any],
      let data = (args["bytes"] as? FlutterStandardTypedData)?.data,
      let name = args["name"] as? String, !name.isEmpty, !name.contains("/"),
      !name.hasPrefix("."),
      let max = args["maxReadBytes"] as? Int, max > 0, max <= AppDelegate.maxIncomingBytes
    else {
      return result(FlutterError(code: "bad_args", message: nil, details: nil))
    }
    guard let presenter = AppDelegate.topViewController() else {
      return result(FlutterError(code: "unavailable", message: nil, details: nil))
    }
    let files = FileManager.default
    let folder = files.temporaryDirectory.appendingPathComponent(
      "recovery-export", isDirectory: true)
    let url = folder.appendingPathComponent(name)
    do {
      try files.createDirectory(at: folder, withIntermediateDirectories: true)
      try data.write(to: url, options: [.atomic, .completeFileProtection])
    } catch {
      try? files.removeItem(at: url)
      return result(FlutterError(code: "write_failed", message: nil, details: nil))
    }
    let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
    picker.delegate = self
    pickerResult = result
    pickerMaxBytes = max
    pickerExport = url
    presenter.present(picker, animated: true)
  }

  /// Abre con el document picker en el sitio (sin copia: un fichero grande
  /// no llega a copiarse) y lo lee solo si mide como mucho maxBytes.
  private func openDocument(_ arguments: Any?, result: @escaping FlutterResult) {
    guard pickerResult == nil else {
      return result(FlutterError(code: "busy", message: nil, details: nil))
    }
    guard let args = arguments as? [String: Any],
      let max = args["maxBytes"] as? Int, max > 0, max <= AppDelegate.maxIncomingBytes
    else {
      return result(FlutterError(code: "bad_args", message: nil, details: nil))
    }
    guard let presenter = AppDelegate.topViewController() else {
      return result(FlutterError(code: "unavailable", message: nil, details: nil))
    }
    let picker = UIDocumentPickerViewController(
      forOpeningContentTypes: [UTType.data], asCopy: false)
    picker.allowsMultipleSelection = false
    picker.delegate = self
    pickerResult = result
    pickerMaxBytes = max
    pickerExport = nil
    presenter.present(picker, animated: true)
  }

  func documentPicker(
    _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
  ) {
    guard let result = pickerResult else { return }
    let max = pickerMaxBytes
    let export = pickerExport
    pickerResult = nil
    pickerExport = nil
    guard let url = urls.first else {
      if let export = export { try? FileManager.default.removeItem(at: export) }
      return result(nil)
    }
    DispatchQueue.global(qos: .userInitiated).async {
      let outcome = AppDelegate.readBounded(url, max: max)
      if let export = export { try? FileManager.default.removeItem(at: export) }
      DispatchQueue.main.async {
        switch outcome {
        case .success(let data):
          result(FlutterStandardTypedData(bytes: data))
        case .failure(let failure):
          result(FlutterError(code: failure.code, message: nil, details: nil))
        }
      }
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    guard let result = pickerResult else { return }
    if let export = pickerExport { try? FileManager.default.removeItem(at: export) }
    pickerResult = nil
    pickerExport = nil
    result(nil)
  }

  private enum ReadFailure: Error {
    case tooLarge
    case unreadable

    var code: String { self == .tooLarge ? "too_large" : "read_failed" }
  }

  /// Lee url con acceso de seguridad y NSFileCoordinator, solo si mide como
  /// mucho max bytes: mira antes el tamaño y nunca lee más de max + 1.
  private static func readBounded(_ url: URL, max: Int) -> Result<Data, ReadFailure> {
    let scoped = url.startAccessingSecurityScopedResource()
    defer {
      if scoped { url.stopAccessingSecurityScopedResource() }
    }
    var outcome: Result<Data, ReadFailure> = .failure(.unreadable)
    var coordination: NSError?
    NSFileCoordinator(filePresenter: nil).coordinate(
      readingItemAt: url, options: [.withoutChanges], error: &coordination
    ) { readURL in
      if let size = try? readURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
        size > max
      {
        outcome = .failure(.tooLarge)
        return
      }
      guard let handle = try? FileHandle(forReadingFrom: readURL) else { return }
      defer { try? handle.close() }
      do {
        let data = try handle.read(upToCount: max + 1) ?? Data()
        outcome = data.count > max ? .failure(.tooLarge) : .success(data)
      } catch {
        outcome = .failure(.unreadable)
      }
    }
    return outcome
  }

  /// El controlador visible desde el que presentar el selector.
  private static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let windows = scenes.flatMap { $0.windows }
    var top = (windows.first(where: { $0.isKeyWindow }) ?? windows.first)?.rootViewController
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }

  /// Un fichero .regalos abierto desde Archivos, WhatsApp, etc. (sin escenas).
  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if url.isFileURL {
      deliverIncomingFile(url)
      return true
    }
    return super.application(app, open: url, options: options)
  }

  /// Lee el fichero y se lo pasa a Flutter. Lo usa tambien SceneDelegate.
  ///
  /// Con LSSupportsOpeningDocumentsInPlace = false iOS no da el fichero
  /// original sino una copia dentro de la app (Documents/Inbox), que nadie
  /// mas borra: entraria en las copias de iCloud y sobreviviria a "Borrar
  /// todo". Se borra aqui, nada mas leerla (tambien si no se pudo leer o
  /// pesa demasiado o no cabe en la cola). Un fichero de fuera del contenedor
  /// no se toca.
  func deliverIncomingFile(_ url: URL) {
    let scoped = url.startAccessingSecurityScopedResource()
    defer {
      if scoped { url.stopAccessingSecurityScopedResource() }
    }
    // Lectura acotada, nunca el fichero entero de golpe: se lee en memoria
    // antes de borrar la copia de Inbox.
    let data = AppDelegate.readIncoming(url)
    AppDelegate.removeIfInInbox(url)
    incomingFiles.offer(data)
  }

  /// Mira primero la magia: un fichero de recuperación (GHK) se corta en
  /// 513 bytes (Flutter lo rechaza por grande) sin leer el resto; un sobre se
  /// lee solo si mide como mucho maxIncomingBytes.
  private static func readIncoming(_ url: URL) -> Data? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    do {
      var data = try handle.read(upToCount: 3) ?? Data()
      let recovery = data.count == 3 && data[data.startIndex] == 0x47
        && data[data.startIndex + 1] == 0x48 && data[data.startIndex + 2] == 0x4B
      let limit = recovery ? AppDelegate.maxRecoveryBytes : AppDelegate.maxIncomingBytes
      if !recovery,
        let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
        size > limit
      {
        return nil
      }
      if data.count == 3, let rest = try handle.read(upToCount: limit + 1 - 3) {
        data.append(rest)
      }
      if data.count > limit {
        return recovery ? data : nil
      }
      return data
    } catch {
      return nil
    }
  }

  /// Borra la copia temporal que exporta el selector del fichero de
  /// recuperación (tmp/recovery-export).
  private static func clearRecoveryExport() {
    let files = FileManager.default
    let export = files.temporaryDirectory.appendingPathComponent(
      "recovery-export", isDirectory: true)
    try? files.removeItem(at: export)
  }

  /// Las carpetas de la app donde iOS deja la copia de un fichero que se
  /// abre con ella: Documents/Inbox y, segun la version, tmp/<bundle>-Inbox.
  static func inboxFolders() -> [URL] {
    let files = FileManager.default
    var folders: [URL] = []
    if let documents = files.urls(for: .documentDirectory, in: .userDomainMask).first {
      folders.append(documents.appendingPathComponent("Inbox", isDirectory: true))
    }
    if let bundle = Bundle.main.bundleIdentifier {
      folders.append(
        files.temporaryDirectory.appendingPathComponent("\(bundle)-Inbox", isDirectory: true))
    }
    return folders
  }

  /// La ruta real de una carpeta, para comparar (/var y /private/var son la
  /// misma).
  private static func realPath(_ folder: URL) -> String {
    return folder.standardizedFileURL.resolvingSymlinksInPath().path
  }

  /// Borra el fichero solo si esta directamente dentro de una de las
  /// carpetas Inbox de la app; nunca fuera del contenedor.
  private static func removeIfInInbox(_ url: URL) {
    guard url.isFileURL else { return }
    let parent = AppDelegate.realPath(url.deletingLastPathComponent())
    let inbox = AppDelegate.inboxFolders().map { AppDelegate.realPath($0) }
    guard inbox.contains(parent) else { return }
    try? FileManager.default.removeItem(at: url)
  }

  /// "Borrar todo": vacia las carpetas Inbox de la app y la copia temporal
  /// que exporta el selector del fichero de recuperación.
  private static func clearInbox() {
    let files = FileManager.default
    let export = files.temporaryDirectory.appendingPathComponent(
      "recovery-export", isDirectory: true)
    for folder in AppDelegate.inboxFolders() + [export] {
      guard
        let entries = try? files.contentsOfDirectory(
          at: folder, includingPropertiesForKeys: nil, options: [])
      else { continue }
      for entry in entries {
        try? files.removeItem(at: entry)
      }
    }
  }
}

/// Cola de las copias que abren la app, en orden de llegada. Solo se usa en el
/// hilo principal. Hasta que Flutter escucha guarda como mucho `capacity`; las
/// que no caben o no se pudieron leer se cuentan, para que la app avise.
final class IncomingFiles {
  static let capacity = 4

  private var waiting: [Data] = []
  private var rejected = 0
  private var receive: ((Data) -> Void)?
  private var receiveRejected: ((Int) -> Void)?

  /// `nil` es una copia que no se pudo leer o pesa demasiado.
  func offer(_ file: Data?) {
    if let file = file, waiting.count < IncomingFiles.capacity {
      waiting.append(file)
    } else {
      rejected += 1
    }
    flush()
  }

  func connect(onFile: @escaping (Data) -> Void, onRejected: @escaping (Int) -> Void) {
    receive = onFile
    receiveRejected = onRejected
    flush()
  }

  private func flush() {
    guard let receive = receive, let receiveRejected = receiveRejected else { return }
    if rejected > 0 {
      let count = rejected
      rejected = 0
      receiveRejected(count)
    }
    while !waiting.isEmpty {
      receive(waiting.removeFirst())
    }
  }
}

private final class SyncConnectivityEvents: NSObject, FlutterStreamHandler {
  private var monitor: NWPathMonitor?
  private let queue = DispatchQueue(label: "com.dferrandizmont.regalos.sync_connectivity")

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink)
    -> FlutterError?
  {
    monitor?.cancel()
    let next = NWPathMonitor()
    monitor = next
    next.pathUpdateHandler = { [weak self, weak next] path in
      DispatchQueue.main.async {
        guard let next = next, self?.monitor === next else { return }
        events(path.status == .satisfied)
      }
    }
    next.start(queue: queue)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    monitor?.cancel()
    monitor = nil
    return nil
  }
}
