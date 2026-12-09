import AppIntents
import Foundation

// Siri và ứng dụng Phím tắt (App Intents, iOS 16+): bật / tắt thiết bị, hỏi trạng thái thiết bị MSmart.
// Chạy trong tiến trình app (không cần mở giao diện), gọi thẳng API bằng phiên đăng nhập của app (MSmartAPI.swift).
// Siri chưa hỗ trợ tiếng Việt: câu lệnh giọng nói dùng tiếng Anh (vd "Turn on Đèn trần in MSmart"); trong ứng dụng
// Phím tắt, người dùng tạo phím tắt tiếng Việt và chọn thiết bị từ danh sách.

@available(iOS 16.0, *)
struct DeviceEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Thiết bị MSmart"
  static let defaultQuery = DeviceQuery()

  let id: String
  let info: GangInfo

  init(_ info: GangInfo) {
    self.id = info.id
    self.info = info
  }

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(info.name)", subtitle: "\(info.place)")
  }
}

@available(iOS 16.0, *)
struct DeviceQuery: EntityStringQuery {
  func entities(for identifiers: [DeviceEntity.ID]) async throws -> [DeviceEntity] {
    let all = try await MSmartAPI.shared.gangs()
    return identifiers.compactMap { id in all.first { $0.id == id }.map(DeviceEntity.init) }
  }

  /// Tìm theo tên, không phân biệt hoa thường và dấu ("den tran" khớp "Đèn trần"); khớp cả tên phòng / căn hộ.
  func entities(matching string: String) async throws -> [DeviceEntity] {
    let words = Self.fold(string).split(separator: " ").map(String.init)
    let all = try await MSmartAPI.shared.gangs()
    return all.filter { g in
      let hay = Self.fold("\(g.name) \(g.place)")
      return words.allSatisfy { hay.contains($0) }
    }.map(DeviceEntity.init)
  }

  func suggestedEntities() async throws -> [DeviceEntity] {
    try await MSmartAPI.shared.gangs().map(DeviceEntity.init)
  }

  static func fold(_ s: String) -> String {
    s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "vi_VN"))
      .replacingOccurrences(of: "đ", with: "d")
      .replacingOccurrences(of: "Đ", with: "d")
  }
}

/// Lỗi trả cho Siri / Phím tắt: đọc ra đúng câu tiếng Việt.
@available(iOS 16.0, *)
struct MSmartIntentError: Error, CustomLocalizedStringResourceConvertible {
  let message: String
  var localizedStringResource: LocalizedStringResource { "\(message)" }

  static func wrap(_ e: Error) -> MSmartIntentError {
    MSmartIntentError(message: (e as? MSmartError)?.message ?? "Không thực hiện được. Hãy thử lại.")
  }
}

@available(iOS 16.0, *)
struct TurnOnDeviceIntent: AppIntent {
  static let title: LocalizedStringResource = "Bật thiết bị"
  static let description = IntentDescription("Bật đèn, công tắc, ổ cắm MSmart hoặc mở rèm.")

  @Parameter(title: "Thiết bị", requestValueDialog: "Bật thiết bị nào?")
  var device: DeviceEntity

  init() {}
  init(device: DeviceEntity) { self.device = device }

  static var parameterSummary: some ParameterSummary { Summary("Bật \(\.$device)") }

  func perform() async throws -> some IntentResult & ProvidesDialog {
    do {
      let msg = try await MSmartAPI.shared.setPower(device.info, on: true)
      return .result(dialog: "\(msg)")
    } catch {
      throw MSmartIntentError.wrap(error)
    }
  }
}

@available(iOS 16.0, *)
struct TurnOffDeviceIntent: AppIntent {
  static let title: LocalizedStringResource = "Tắt thiết bị"
  static let description = IntentDescription("Tắt đèn, công tắc, ổ cắm MSmart hoặc đóng rèm.")

  @Parameter(title: "Thiết bị", requestValueDialog: "Tắt thiết bị nào?")
  var device: DeviceEntity

  init() {}
  init(device: DeviceEntity) { self.device = device }

  static var parameterSummary: some ParameterSummary { Summary("Tắt \(\.$device)") }

  func perform() async throws -> some IntentResult & ProvidesDialog {
    do {
      let msg = try await MSmartAPI.shared.setPower(device.info, on: false)
      return .result(dialog: "\(msg)")
    } catch {
      throw MSmartIntentError.wrap(error)
    }
  }
}

@available(iOS 16.0, *)
struct DeviceStatusIntent: AppIntent {
  static let title: LocalizedStringResource = "Trạng thái thiết bị"
  static let description = IntentDescription("Hỏi thiết bị MSmart đang bật hay tắt, cảm biến đang báo gì, máy lọc nước còn bao nhiêu % lõi.")

  @Parameter(title: "Thiết bị", requestValueDialog: "Thiết bị nào?")
  var device: DeviceEntity

  init() {}
  init(device: DeviceEntity) { self.device = device }

  static var parameterSummary: some ParameterSummary { Summary("Trạng thái của \(\.$device)") }

  func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
    do {
      let msg = try await MSmartAPI.shared.status(device.info)
      return .result(value: msg, dialog: "\(msg)")
    } catch {
      throw MSmartIntentError.wrap(error)
    }
  }
}

/// Câu lệnh Siri dùng được ngay sau khi cài app (không cần tạo phím tắt). Mỗi câu phải có tên app.
@available(iOS 16.0, *)
struct MSmartShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: TurnOnDeviceIntent(),
      phrases: [
        "Turn on \(\.$device) in \(.applicationName)",
        "\(.applicationName) turn on \(\.$device)",
        "Turn on a device in \(.applicationName)",
      ]
    )
    AppShortcut(
      intent: TurnOffDeviceIntent(),
      phrases: [
        "Turn off \(\.$device) in \(.applicationName)",
        "\(.applicationName) turn off \(\.$device)",
        "Turn off a device in \(.applicationName)",
      ]
    )
    AppShortcut(
      intent: DeviceStatusIntent(),
      phrases: [
        "Check \(\.$device) in \(.applicationName)",
        "Is \(\.$device) on in \(.applicationName)",
        "Check a device in \(.applicationName)",
      ]
    )
  }
}
