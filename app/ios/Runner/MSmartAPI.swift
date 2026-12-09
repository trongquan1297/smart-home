import Foundation
import Security

/// Gọi API MSmart từ phía iOS (Siri, Phím tắt — xem MSmartIntents.swift) bằng chính phiên đăng nhập của app Flutter.
///
/// Token do `flutter_secure_storage` lưu trong Keychain: kSecClassGenericPassword, service "flutter_secure_storage_service",
/// account = tên khoá ("token", "refresh_token", "api_url"). Refresh token XOAY VÒNG và chỉ dùng được một lần (dùng lại =
/// máy chủ thu hồi cả phiên), nên: (1) luôn đọc lại Keychain ngay trước khi làm mới, (2) gộp các lần làm mới đồng thời,
/// (3) ghi cặp token mới về Keychain để app Flutter dùng tiếp (app cũng đọc lại Keychain trước khi tự làm mới, xem api.dart).
enum TokenStore {
  static let service = "flutter_secure_storage_service"

  static func read(_ key: String) throws -> String? {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: key,
      kSecReturnData: true,
      kSecMatchLimit: kSecMatchLimitOne,
    ]
    var out: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &out)
    switch status {
    case errSecSuccess:
      guard let data = out as? Data else { return nil }
      return String(data: data, encoding: .utf8)
    case errSecItemNotFound:
      return nil
    case errSecInteractionNotAllowed:
      throw MSmartError.locked  // chỉ còn xảy ra khi iPhone vừa khởi động lại và chưa mở khoá lần nào (hoặc token chưa được app chuyển mức)
    default:
      throw MSmartError.keychain(status)
    }
  }

  static func write(_ key: String, _ value: String) throws {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: key,
    ]
    let data = Data(value.utf8)
    // Cùng mức với app (lib/secure_storage.dart): đọc được khi màn hình khoá, sau lần mở khoá đầu tiên kể từ khi khởi động máy.
    let attrs: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock]
    var status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
    if status == errSecItemNotFound {
      var add = query
      add.merge(attrs) { _, new in new }
      status = SecItemAdd(add as CFDictionary, nil)
    }
    if status == errSecInteractionNotAllowed { throw MSmartError.locked }
    if status != errSecSuccess { throw MSmartError.keychain(status) }
  }
}

enum MSmartError: Error {
  case notLoggedIn
  case locked
  case keychain(OSStatus)
  case network
  case offline
  case forbidden
  case notFound
  case unsupported(String)
  case server(Int, String)

  /// Câu Siri đọc / Phím tắt hiển thị khi lỗi.
  var message: String {
    switch self {
    case .notLoggedIn: return "Bạn chưa đăng nhập MSmart, hoặc phiên đăng nhập đã hết hạn. Hãy mở app MSmart để đăng nhập."
    case .locked: return "Hãy mở khoá iPhone một lần (hoặc mở app MSmart) rồi thử lại."
    case .keychain: return "Không đọc được phiên đăng nhập MSmart. Hãy mở app MSmart rồi thử lại."
    case .network: return "Không kết nối được máy chủ MSmart. Kiểm tra mạng rồi thử lại."
    case .offline: return "Bộ điều khiển trung tâm của căn hộ đang offline."
    case .forbidden: return "Bạn không có quyền điều khiển thiết bị này."
    case .notFound: return "Không tìm thấy thiết bị này nữa. Có thể thiết bị đã bị xoá hoặc bạn không còn quyền với căn hộ."
    case .unsupported(let name): return "\(name) không bật tắt được."
    case .server(_, let msg): return "Máy chủ MSmart báo lỗi: \(msg)"
    }
  }
}

/// Một thứ Siri điều khiển hoặc hỏi được: một gang công tắc/đèn/ổ cắm, một rèm, hoặc một cảm biến / máy lọc nước.
struct GangInfo: Sendable, Hashable {
  /// "<device id>|<key>" — ổn định giữa các lần chạy (Siri và Phím tắt lưu id này).
  let id: String
  let homeId: String
  let deviceId: String
  /// `state`, `state_1`… với gang; rỗng với cảm biến / máy lọc (chỉ hỏi trạng thái).
  let key: String
  let kind: String
  let name: String
  /// "Căn hộ · Phòng"
  let place: String

  var canSwitch: Bool { !key.isEmpty }
}

actor MSmartAPI {
  static let shared = MSmartAPI()

  private static let defaultBase = "https://msmart-api.newmoon.cloud"
  private var refreshing: Task<String, Error>?
  private var cache: (at: Date, items: [GangInfo])?

  // MARK: - Thiết bị

  /// Mọi gang / thiết bị của mọi căn hộ người dùng đang có quyền. Lưu đệm 30 giây (Siri hỏi nhiều lần khi chọn thiết bị).
  func gangs(fresh: Bool = false) async throws -> [GangInfo] {
    if !fresh, let c = cache, Date().timeIntervalSince(c.at) < 30 { return c.items }
    var out: [GangInfo] = []
    let homes = (try await request("GET", "/v1/homes") as? [[String: Any]]) ?? []
    for h in homes {
      guard let hid = h["id"] as? String else { continue }
      if let s = h["access_status"] as? String, s != "active" { continue }  // khách thuê chưa tới giờ check-in
      let homeName = (h["name"] as? String) ?? "Căn hộ"
      let rooms = (try? await request("GET", "/v1/homes/\(hid)/rooms") as? [[String: Any]]) ?? []
      var roomNames: [String: String] = [:]
      for r in rooms {
        if let id = r["id"] as? String, let n = r["name"] as? String { roomNames[id] = n }
      }
      let devices = (try await request("GET", "/v1/homes/\(hid)/devices") as? [[String: Any]]) ?? []
      for d in devices {
        out.append(contentsOf: Self.gangs(of: d, homeId: hid, homeName: homeName, roomNames: roomNames))
      }
    }
    cache = (Date(), out)
    return out
  }

  static func gangs(of d: [String: Any], homeId: String, homeName: String, roomNames: [String: String]) -> [GangInfo] {
    guard let did = d["id"] as? String else { return [] }
    let name = (d["name"] as? String) ?? "Thiết bị"
    let kind = (d["kind"] as? String) ?? "other"
    let room = (d["room_id"] as? String).flatMap { roomNames[$0] }
    let place = [homeName, room].compactMap { $0 }.joined(separator: " · ")
    let keys = switchKeys(d["exposes"])
    if kind == "cover" {
      return [GangInfo(id: "\(did)|state", homeId: homeId, deviceId: did, key: "state", kind: kind, name: name, place: place)]
    }
    if keys.isEmpty {
      return [GangInfo(id: "\(did)|", homeId: homeId, deviceId: did, key: "", kind: kind, name: name, place: place)]
    }
    let channels = d["channels"] as? [String: Any] ?? [:]
    return keys.enumerated().map { i, k in
      let custom = ((channels[k] as? [String: Any])?["name"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
      let title: String
      if keys.count == 1 {
        title = custom.isEmpty ? name : "\(name) \(custom)"
      } else {
        title = "\(name) \(custom.isEmpty ? gangLabel(k, index: i) : custom)"
      }
      return GangInfo(id: "\(did)|\(k)", homeId: homeId, deviceId: did, key: k, kind: kind, name: title, place: place)
    }
  }

  /// Các thuộc tính bật/tắt (`state`, `state_1`, `state_left`…) trong cây `exposes` của Zigbee2MQTT, giữ thứ tự.
  static func switchKeys(_ exposes: Any?) -> [String] {
    var keys: [String] = []
    func walk(_ v: Any?) {
      if let arr = v as? [Any] {
        arr.forEach(walk)
      } else if let obj = v as? [String: Any] {
        if let p = obj["property"] as? String, p == "state" || p.hasPrefix("state_"),
           (obj["type"] as? String) == "binary", (obj["value_on"] as? String) == "ON", !keys.contains(p) {
          keys.append(p)
        }
        walk(obj["features"])
      }
    }
    walk(exposes)
    return keys
  }

  static func gangLabel(_ key: String, index: Int) -> String {
    switch key {
    case "state_left", "state_l1": return "trái"
    case "state_right", "state_l2": return "phải"
    case "state_center": return "giữa"
    default:
      if let n = Int(key.replacingOccurrences(of: "state_", with: "").replacingOccurrences(of: "l", with: "")) { return "gang \(n)" }
      return "gang \(index + 1)"
    }
  }

  // MARK: - Lệnh và trạng thái

  /// Bật / tắt một gang (rèm: mở / đóng). Trả về câu xác nhận.
  func setPower(_ g: GangInfo, on: Bool) async throws -> String {
    guard g.canSwitch else { throw MSmartError.unsupported(g.name) }
    let value = g.kind == "cover" ? (on ? "OPEN" : "CLOSE") : (on ? "ON" : "OFF")
    _ = try await request("POST", "/v1/devices/\(g.deviceId)/command", body: ["payload": [g.key: value]])
    cache = nil
    if g.kind == "cover" { return on ? "Đang mở \(g.name)." : "Đang đóng \(g.name)." }
    return on ? "Đã bật \(g.name)." : "Đã tắt \(g.name)."
  }

  /// Câu mô tả trạng thái hiện tại (đọc mới từ máy chủ, không dùng bộ đệm).
  func status(_ g: GangInfo) async throws -> String {
    let devices = (try await request("GET", "/v1/homes/\(g.homeId)/devices") as? [[String: Any]]) ?? []
    guard let d = devices.first(where: { ($0["id"] as? String) == g.deviceId }) else { throw MSmartError.notFound }
    return Self.describe(g, device: d)
  }

  static func describe(_ g: GangInfo, device d: [String: Any]) -> String {
    let state = d["state"] as? [String: Any] ?? [:]
    if d["online"] as? Bool == false { return "\(g.name) đang offline." }
    if g.kind == "cover" {
      if let p = (state["position"] as? NSNumber)?.intValue {
        return p <= 0 ? "\(g.name) đang đóng." : (p >= 100 ? "\(g.name) đang mở." : "\(g.name) đang mở \(p)%.")
      }
      return "Chưa biết trạng thái của \(g.name)."
    }
    if g.canSwitch {
      switch state[g.key] as? String {
      case "ON": return "\(g.name) đang bật."
      case "OFF": return "\(g.name) đang tắt."
      default: return "Chưa biết trạng thái của \(g.name)."
      }
    }
    var parts: [String] = []
    func num(_ k: String) -> Double? { (state[k] as? NSNumber)?.doubleValue }
    func fmt(_ v: Double) -> String { v.rounded() == v ? String(Int(v)) : String(format: "%.1f", v).replacingOccurrences(of: ".", with: ",") }
    if let t = num("temperature") { parts.append("nhiệt độ \(fmt(t)) độ") }
    if let h = num("humidity") { parts.append("độ ẩm \(fmt(h))%") }
    if let c = state["contact"] as? Bool { parts.append(c ? "cửa đang đóng" : "cửa đang mở") }
    if let o = state["occupancy"] as? Bool { parts.append(o ? "đang có người" : "không có người") }
    if let w = state["water_leak"] as? Bool, w { parts.append("đang báo rò nước") }
    if let s = state["smoke"] as? Bool, s { parts.append("đang báo khói") }
    if let tds = num("tds") { parts.append("chỉ số TDS \(fmt(tds)) ppm") }
    if let f = num("filter_min") { parts.append("lõi lọc thấp nhất còn \(fmt(f))%") }
    if let p = num("power") { parts.append("công suất \(fmt(p)) oát") }
    if let b = num("battery"), b <= 20 { parts.append("pin yếu \(fmt(b))%") }
    if parts.isEmpty { return "Chưa có số liệu của \(g.name)." }
    return "\(g.name): \(parts.joined(separator: ", "))."
  }

  // MARK: - HTTP + token

  private func base() -> String {
    if let s = try? TokenStore.read("api_url"), !s.isEmpty { return s }
    return Self.defaultBase
  }

  func request(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> Any? {
    var token = try await accessToken()
    var (status, data) = try await send(method, path, body: body, bearer: token)
    if status == 401 {
      token = try await refresh(rejected: token)
      (status, data) = try await send(method, path, body: body, bearer: token)
    }
    switch status {
    case 200..<300:
      return data.isEmpty ? nil : try? JSONSerialization.jsonObject(with: data)
    case 401: throw MSmartError.notLoggedIn
    case 403: throw MSmartError.forbidden
    case 404: throw MSmartError.notFound
    case 503: throw MSmartError.offline
    default:
      let msg = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String ?? "lỗi \(status)"
      throw MSmartError.server(status, msg)
    }
  }

  private func send(_ method: String, _ path: String, body: [String: Any]?, bearer: String?) async throws -> (Int, Data) {
    guard let url = URL(string: base() + path) else { throw MSmartError.network }
    var req = URLRequest(url: url, timeoutInterval: 15)
    req.httpMethod = method
    req.setValue("application/json", forHTTPHeaderField: "content-type")
    if let bearer { req.setValue("Bearer \(bearer)", forHTTPHeaderField: "authorization") }
    if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
    do {
      let (data, resp) = try await URLSession.shared.data(for: req)
      return ((resp as? HTTPURLResponse)?.statusCode ?? 0, data)
    } catch {
      throw MSmartError.network
    }
  }

  /// Access token còn hạn > 60 giây thì dùng luôn; không thì làm mới.
  private func accessToken() async throws -> String {
    guard try TokenStore.read("refresh_token") != nil else { throw MSmartError.notLoggedIn }
    if let t = try TokenStore.read("token"), Self.secondsLeft(t) > 60 { return t }
    return try await refresh(rejected: nil)
  }

  /// Gộp các lần làm mới đồng thời thành một (refresh token chỉ dùng được một lần).
  private func refresh(rejected: String?) async throws -> String {
    if let r = refreshing { return try await r.value }
    let task = Task { try await self.doRefresh(rejected: rejected) }
    refreshing = task
    defer { refreshing = nil }
    return try await task.value
  }

  private func doRefresh(rejected: String?) async throws -> String {
    // App Flutter có thể vừa làm mới: Keychain đã có access token khác token vừa bị từ chối và còn hạn → dùng luôn.
    if let t = try TokenStore.read("token"), t != rejected, Self.secondsLeft(t) > 60 { return t }
    guard let rt = try TokenStore.read("refresh_token") else { throw MSmartError.notLoggedIn }
    let (status, data) = try await send("POST", "/v1/auth/refresh", body: ["refresh_token": rt], bearer: nil)
    if status == 401 { throw MSmartError.notLoggedIn }  // app sẽ tự đưa về màn đăng nhập ở lần mở tới
    guard (200..<300).contains(status),
          let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let access = j["token"] as? String, let newRefresh = j["refresh_token"] as? String
    else { throw MSmartError.server(status, "không làm mới được phiên đăng nhập") }
    // Ghi refresh token trước: nếu ghi access lỗi, app vẫn có refresh token đúng để tự làm mới.
    try TokenStore.write("refresh_token", newRefresh)
    try TokenStore.write("token", access)
    return access
  }

  /// Số giây còn lại của JWT (đọc `exp`, không kiểm chữ ký). Không đọc được → 0 (coi như hết hạn).
  static func secondsLeft(_ jwt: String) -> Double {
    let parts = jwt.split(separator: ".")
    guard parts.count == 3 else { return 0 }
    var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while b64.count % 4 != 0 { b64 += "=" }
    guard let data = Data(base64Encoded: b64),
          let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let exp = (j["exp"] as? NSNumber)?.doubleValue
    else { return 0 }
    return exp - Date().timeIntervalSince1970
  }
}
