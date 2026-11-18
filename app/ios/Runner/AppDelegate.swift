import CoreLocation
import Flutter
import GoogleMaps
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let alwaysLocation = AlwaysLocationRequester()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Key comes from ios/Flutter/Maps.xcconfig (git-ignored); without it no map view is ever created.
    if let key = Bundle.main.object(forInfoDictionaryKey: "GMSApiKey") as? String, !key.isEmpty {
      GMSServices.provideAPIKey(key)
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SahyatriLocation") {
      let requester = alwaysLocation
      FlutterMethodChannel(name: "sahyatri/location", binaryMessenger: registrar.messenger())
        .setMethodCallHandler { call, result in requester.handle(call, result: result) }
    }
  }
}

/// Owner trip tracking: upgrade While Using to Always. geolocator only asks while the status is
/// notDetermined, so the "Change to Always Allow" prompt is requested here. iOS shows it at most
/// once; answers the current status ("always", "whileInUse", "denied", "deniedForever") when the
/// user has answered, or right away when no prompt appears.
final class AlwaysLocationRequester: NSObject, CLLocationManagerDelegate {
  private let manager = CLLocationManager()
  private var pending: FlutterResult?
  private var resigned = false
  private var observers: [NSObjectProtocol] = []

  override init() {
    super.init()
    manager.delegate = self
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "requestAlways" else {
      result(FlutterMethodNotImplemented)
      return
    }
    let status = manager.authorizationStatus
    guard pending == nil, status == .authorizedWhenInUse else {
      result(Self.name(status))
      return
    }
    pending = result
    resigned = false
    let center = NotificationCenter.default
    observers = [
      // The system prompt makes the app inactive; it is answered when the app is active again.
      center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
        self?.resigned = true
      },
      center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
        self?.finish()
      },
    ]
    manager.requestAlwaysAuthorization()
    // Prompt already used up: nothing changes and nothing else would answer.
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
      if self?.resigned == false { self?.finish() }
    }
  }

  func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
    if pending != nil, m.authorizationStatus != .authorizedWhenInUse { finish() }
  }

  private func finish() {
    guard let result = pending else { return }
    pending = nil
    for o in observers { NotificationCenter.default.removeObserver(o) }
    observers = []
    result(Self.name(manager.authorizationStatus))
  }

  private static func name(_ s: CLAuthorizationStatus) -> String {
    switch s {
    case .authorizedAlways: return "always"
    case .authorizedWhenInUse: return "whileInUse"
    case .denied, .restricted: return "deniedForever" // only Settings can change it (as geolocator maps it)
    default: return "denied"
    }
  }
}
