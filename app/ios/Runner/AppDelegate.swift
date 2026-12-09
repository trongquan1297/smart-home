import Flutter
import UIKit
import UserNotifications
import native_geofence

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // native_geofence: sự kiện geofence có thể đánh thức app ở nền khi chưa có giao diện (không chuyển sang didInitializeImplicitFlutterEngine).
    NativeGeofencePlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
    }
    // flutter_local_notifications: cho phép hiện thông báo (banner/âm thanh) cả khi app đang ở foreground.
    UNUserNotificationCenter.current().delegate = self as? UNUserNotificationCenterDelegate
    // Siri / Phím tắt (MSmartIntents.swift): cập nhật danh sách thiết bị dùng trong câu lệnh "Turn on <thiết bị> in MSmart".
    if #available(iOS 16.0, *) {
      MSmartShortcuts.updateAppShortcutParameters()
      NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
        MSmartShortcuts.updateAppShortcutParameters()
      }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}
