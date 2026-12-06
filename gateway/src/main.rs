//! Smart-home gateway agent (chạy cạnh Zigbee2MQTT trên Raspberry Pi).
//!
//!   Zigbee2MQTT ⇄ MQTT (local) ⇄ [gateway] ⇄ WebSocket (outbound, TLS) ⇄ Cloud backend
//!
//! - Lên cloud: bridge/devices, trạng thái, availability.
//! - Xuống thiết bị: {"type":"set","friendly_name","payload"} → publish `<base>/<name>/set`.
//! - Giữ cache để phát lại toàn bộ trạng thái mỗi khi nối lại cloud.
//! - Thêm (tuỳ chọn): loa Google Cast (`cast`), Matter bridge (`matter`), máy lọc nước Bluetooth (`purifier`,
//!   bật bằng PURIFIER_ENABLED=1). Mọi thiết bị trong nhà đi qua một gateway, một token.
mod cast;
mod matter;
mod purifier;

use std::{
    collections::HashMap,
    sync::{Arc, Mutex},
    time::Duration,
};

use futures_util::{SinkExt, StreamExt};
use rumqttc::{AsyncClient, Event, MqttOptions, Packet, QoS};
use serde_json::{json, Value};
use tokio::sync::mpsc;
use tokio_tungstenite::{
    connect_async,
    tungstenite::{client::IntoClientRequest, Message},
};
use tracing::{info, warn};

#[derive(Default)]
struct Cache {
    devices: Option<Value>,
    states: HashMap<String, Value>,
    online: HashMap<String, bool>,
    permit_info: Option<Value>, // bản tin bridge/info mới nhất
    /// Thiết bị không qua Zigbee2MQTT (máy lọc nước Bluetooth), gộp vào danh sách gửi cloud.
    extra_devices: Option<Value>,
    /// Có Zigbee2MQTT (MQTT bật).
    mqtt: bool,
}

/// Bản tin `devices` gửi cloud: Zigbee2MQTT + máy lọc Bluetooth. Cloud coi mỗi bản tin là TOÀN BỘ thiết bị của gateway
/// (thiếu = xoá), nên không gửi khi:
/// - MQTT bật mà chưa nhận `bridge/devices` (gateway vừa khởi động);
/// - Z2M báo danh sách rỗng (vừa khởi động lại, mất dongle) mà có máy lọc: cloud bỏ qua danh sách rỗng, nhưng danh sách
///   chỉ có máy lọc sẽ làm cloud xoá hết thiết bị Zigbee. Máy lọc vẫn chạy vì cloud đã tạo bản ghi lúc thêm máy.
fn devices_msg(c: &Cache) -> Option<Value> {
    let extra = c.extra_devices.as_ref().and_then(Value::as_array).cloned().unwrap_or_default();
    let mut all = match &c.devices {
        Some(d) => d.as_array()?.clone(),
        None if c.mqtt => return None,
        None => Vec::new(),
    };
    let zigbee = all.iter().filter(|d| d.get("type").and_then(Value::as_str) != Some("Coordinator")).count();
    if (c.mqtt && zigbee == 0 && !extra.is_empty()) || (!c.mqtt && extra.is_empty()) {
        return None;
    }
    all.extend(extra);
    Some(json!({"type": "devices", "devices": all}))
}

fn env_or(k: &str, d: &str) -> String {
    std::env::var(k).unwrap_or_else(|_| d.to_string())
}

/// Gói MQTT lớn nhất nhận từ broker (4 MiB đủ cho hàng trăm thiết bị).
const MQTT_MAX_PACKET: usize = 4 * 1024 * 1024;

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    // Chọn rõ CryptoProvider cho rustls (wss:// lên cloud, TLS tới loa Cast, HTTPS tải TTS).
    let _ = tokio_rustls::rustls::crypto::ring::default_provider().install_default();
    tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "info".into()))
        .init();

    let base = env_or("Z2M_BASE", "zigbee2mqtt");
    let host = env_or("MQTT_HOST", "localhost");
    let port: u16 = env_or("MQTT_PORT", "1883").parse()?;
    let ws_url = env_or("CLOUD_WS_URL", "ws://localhost:8080/gw/ws");
    let token = std::env::var("GATEWAY_TOKEN").unwrap_or_default();
    anyhow::ensure!(!token.is_empty(), "GATEWAY_TOKEN is required (create one via POST /v1/homes/:id/gateways)");

    // client id cố định theo gateway; nếu hai gateway cùng dùng một broker (chỉ gặp khi thử nghiệm) phải khác nhau, nếu không broker đá nhau liên tục
    let client_id = env_or("MQTT_CLIENT_ID", "smart-gateway");
    let mut opts = MqttOptions::new(client_id, host, port);
    opts.set_keep_alive(Duration::from_secs(30));
    // Mặc định rumqttc chỉ nhận gói tới 10 KB; bản tin retained `bridge/devices` của Zigbee2MQTT lớn dần theo số thiết bị
    // (mỗi thiết bị kèm cả cây exposes), vượt ngưỡng đó là gateway bị ngắt và kết nối lại vô hạn.
    opts.set_max_packet_size(MQTT_MAX_PACKET, 64 * 1024);
    // Mosquitto yêu cầu đăng nhập (xem infra/mosquitto/acl.conf).
    if let (Ok(user), Ok(pass)) = (std::env::var("MQTT_USER"), std::env::var("MQTT_PASSWORD")) {
        if !user.is_empty() {
            opts.set_credentials(user, pass);
        }
    }
    let (mqtt, mut eventloop) = AsyncClient::new(opts, 128);

    // MQTT_DISABLED=1: gateway chỉ làm loa Cast / máy lọc (máy cùng LAN với loa, không có Zigbee2MQTT).
    let mqtt_enabled = std::env::var("MQTT_DISABLED").map(|v| v.is_empty() || v == "0").unwrap_or(true);
    let cache = Arc::new(Mutex::new(Cache { mqtt: mqtt_enabled, ..Default::default() }));
    let (up_tx, up_rx) = mpsc::channel::<String>(256);
    let reply_tx = up_tx.clone(); // trả lời yêu cầu từ cloud (matter_*)
    let matter_cfg = matter::Config::from_env();
    cast::start(); // mDNS tìm loa Cast + máy chủ HTTP phát TTS (tuỳ chọn: không có loa thì không tốn gì)
    info!("matter bridge integration: {}", if matter_cfg.enabled() { "enabled" } else { "disabled (MATTERBRIDGE_URL not set)" });
    let purifier = start_purifier(&cache, up_tx.clone())?;
    // MQTT → cache + hàng đợi lên cloud
    if mqtt_enabled {
        let (mqtt, cache, base) = (mqtt.clone(), cache.clone(), base.clone());
        tokio::spawn(async move {
            loop {
                match eventloop.poll().await {
                    Ok(Event::Incoming(Packet::ConnAck(_))) => {
                        info!("mqtt connected");
                        let topics = [
                            format!("{base}/bridge/devices"),
                            format!("{base}/bridge/info"),  // trạng thái cho phép ghép nối (permit join)
                            format!("{base}/bridge/event"), // thiết bị mới vào mạng / interview
                            format!("{base}/+"),
                            format!("{base}/+/availability"),
                        ];
                        for t in topics {
                            if let Err(e) = mqtt.subscribe(t, QoS::AtLeastOnce).await {
                                warn!("subscribe: {e}");
                            }
                        }
                    }
                    Ok(Event::Incoming(Packet::Publish(p))) => {
                        if let Some(msg) = to_cloud_msg(&base, &p.topic, &p.payload, &cache) {
                            let devices = msg["type"] == "devices";
                            let _ = up_tx.try_send(msg.to_string()); // đầy/offline → bỏ, cache sẽ phát lại
                            if devices {
                                // Thiết bị vừa ghép: availability (retained) của Z2M thường tới TRƯỚC bridge/devices, lúc cloud chưa
                                // có bản ghi thiết bị → bị bỏ qua, và Z2M không gửi lại khi trạng thái không đổi → app báo offline mãi.
                                // Gửi lại availability đã biết ngay sau danh sách (cloud xử lý tuần tự nên bản ghi đã được tạo).
                                for m in availability_msgs(&cache) {
                                    let _ = up_tx.try_send(m);
                                }
                            }
                        }
                    }
                    Ok(_) => {}
                    Err(e) => {
                        warn!("mqtt error: {e}; retry in 3s");
                        tokio::time::sleep(Duration::from_secs(3)).await;
                    }
                }
            }
        });
    }

    cloud_loop(ws_url, token, base, mqtt, cache, up_rx, reply_tx, matter_cfg, purifier).await;
    Ok(())
}

fn truthy(k: &str) -> bool {
    std::env::var(k).is_ok_and(|v| matches!(v.trim().to_lowercase().as_str(), "1" | "true" | "yes" | "on"))
}

/// Máy lọc nước Bluetooth (PURIFIER_ENABLED=1). Bản tin của module đi qua đây: `devices` được gộp với danh sách Zigbee
/// (xem `devices_msg`), còn lại chuyển thẳng lên cloud.
fn start_purifier(cache: &Arc<Mutex<Cache>>, up: mpsc::Sender<String>) -> anyhow::Result<Option<Arc<purifier::Purifiers>>> {
    if !truthy("PURIFIER_ENABLED") {
        info!("purifier (bluetooth): disabled (PURIFIER_ENABLED not set)");
        return Ok(None);
    }
    let data = std::path::PathBuf::from(env_or("DATA_DIR", "/data"));
    std::fs::create_dir_all(&data)?;
    let (tx, mut rx) = mpsc::channel::<String>(64);
    let p = Arc::new(purifier::Purifiers::load(data.join("purifiers.json"), tx));
    info!(purifiers = p.count(), "purifier (bluetooth): enabled");
    // Danh sách máy lọc phải có trong cache TRƯỚC lần gửi `devices` đầu tiên, nếu không cloud xoá chúng.
    let list = serde_json::from_str::<Value>(&p.devices_msg()).ok().map(|v| v["devices"].clone());
    cache.lock().unwrap().extra_devices = list;
    let cache = cache.clone();
    tokio::spawn(async move {
        while let Some(m) = rx.recv().await {
            let devices = serde_json::from_str::<Value>(&m).ok().filter(|v| v["type"] == "devices");
            let out = match devices {
                Some(v) => {
                    let mut c = cache.lock().unwrap();
                    c.extra_devices = Some(v["devices"].clone());
                    devices_msg(&c).map(|d| d.to_string())
                }
                None => Some(m),
            };
            if let Some(out) = out {
                let _ = up.try_send(out);
            }
        }
    });
    let run = p.clone();
    tokio::spawn(async move { run.run().await });
    Ok(Some(p))
}

/// Chuyển một MQTT message của Zigbee2MQTT thành message gửi lên cloud (và cập nhật cache).
fn to_cloud_msg(base: &str, topic: &str, payload: &[u8], cache: &Mutex<Cache>) -> Option<Value> {
    let rest = topic.strip_prefix(base)?.strip_prefix('/')?;
    let mut c = cache.lock().unwrap();
    if rest == "bridge/devices" {
        let devices: Value = serde_json::from_slice(payload).ok()?;
        devices.as_array()?;
        c.devices = Some(devices);
        return devices_msg(&c);
    }
    if rest == "bridge/info" {
        let info: Value = serde_json::from_slice(payload).ok()?;
        let msg = permit_msg(&info, now_ms());
        c.permit_info = Some(info);
        return Some(msg);
    }
    if rest == "bridge/event" {
        return pair_event_msg(&serde_json::from_slice(payload).ok()?);
    }
    if let Some(name) = rest.strip_suffix("/availability") {
        if name.contains('/') {
            return None;
        }
        let s = String::from_utf8_lossy(payload);
        let online = match serde_json::from_slice::<Value>(payload).ok().and_then(|v| v.get("state").and_then(Value::as_str).map(str::to_owned)) {
            Some(st) => st == "online",
            None => s.trim() == "online",
        };
        c.online.insert(name.to_owned(), online);
        return Some(json!({"type": "availability", "friendly_name": name, "online": online}));
    }
    if rest.contains('/') || rest == "bridge" {
        return None;
    }
    let state: Value = serde_json::from_slice(payload).ok().filter(Value::is_object)?;
    c.states.insert(rest.to_owned(), state.clone());
    Some(json!({"type": "state", "friendly_name": rest, "payload": state}))
}

fn now_ms() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

/// Trạng thái permit join từ `bridge/info`. Đổi sang "số giây còn lại" ngay trên gateway để điện thoại
/// không phụ thuộc đồng hồ của Pi. Z2M 2.x báo `permit_join_end` (epoch ms), 1.x báo `permit_join_timeout` (giây).
fn permit_msg(info: &Value, now: u64) -> Value {
    let open = info.get("permit_join").and_then(Value::as_bool).unwrap_or(false);
    let seconds = if !open {
        0
    } else if let Some(end) = info.get("permit_join_end").and_then(Value::as_u64) {
        end.saturating_sub(now).div_ceil(1000)
    } else {
        info.get("permit_join_timeout").and_then(Value::as_u64).unwrap_or(0)
    };
    json!({"type": "permit", "open": open, "seconds": seconds.min(MAX_PERMIT_SECONDS)})
}

/// Sự kiện ghép nối từ `bridge/event`: chỉ chuyển các trường cần cho app, bỏ phần còn lại (definition, exposes…).
fn pair_event_msg(ev: &Value) -> Option<Value> {
    let kind = ev.get("type").and_then(Value::as_str)?;
    if !matches!(kind, "device_joined" | "device_interview" | "device_leave") {
        return None;
    }
    let data = ev.get("data")?;
    let short = |k: &str| data.get(k).and_then(Value::as_str).map(|s| s.chars().take(64).collect::<String>());
    Some(json!({
        "type": "pair_event",
        "event": kind,
        "ieee": short("ieee_address")?,
        "friendly_name": short("friendly_name"),
        "status": short("status"), // device_interview: started | successful | failed
    }))
}

/// Kết nối/gửi lên cloud và phát hiện kết nối chết (xem run_session).
const CONNECT_TIMEOUT: Duration = Duration::from_secs(20);
const SEND_TIMEOUT: Duration = Duration::from_secs(15);
const PING_EVERY: Duration = Duration::from_secs(20);
const IDLE_TIMEOUT: Duration = Duration::from_secs(50);

/// Z2M chấp nhận tối đa 254 giây cho một lần mở ghép nối.
const MAX_PERMIT_SECONDS: u64 = 254;

fn replay(cache: &Mutex<Cache>) -> Vec<String> {
    let c = cache.lock().unwrap();
    let mut out = Vec::new();
    if let Some(d) = devices_msg(&c) {
        out.push(d.to_string());
    }
    if let Some(info) = &c.permit_info {
        out.push(permit_msg(info, now_ms()).to_string()); // tính lại số giây còn lại theo giờ hiện tại
    }
    for (n, s) in &c.states {
        out.push(json!({"type": "state", "friendly_name": n, "payload": s}).to_string());
    }
    drop(c);
    out.extend(availability_msgs(cache));
    out
}

fn availability_msgs(cache: &Mutex<Cache>) -> Vec<String> {
    let c = cache.lock().unwrap();
    c.online.iter().map(|(n, o)| json!({"type": "availability", "friendly_name": n, "online": o}).to_string()).collect()
}

/// Tên thiết bị không được chứa ký tự wildcard/ngăn cấp MQTT (chống topic injection từ cloud).
fn safe_name(n: &str) -> bool {
    !n.is_empty() && !n.contains(['/', '#', '+', '\0']) && n != "bridge"
}

#[allow(clippy::too_many_arguments)]
async fn cloud_loop(
    url: String,
    token: String,
    base: String,
    mqtt: AsyncClient,
    cache: Arc<Mutex<Cache>>,
    mut up_rx: mpsc::Receiver<String>,
    reply_tx: mpsc::Sender<String>,
    matter_cfg: matter::Config,
    purifier: Option<Arc<purifier::Purifiers>>,
) {
    let mut backoff = 1u64;
    loop {
        let started = std::time::Instant::now();
        match run_session(&url, &token, &base, &mqtt, &cache, &mut up_rx, &reply_tx, &matter_cfg, purifier.as_ref()).await {
            Ok(()) => info!("cloud connection closed"),
            Err(e) => warn!("cloud connection failed: {e:#}"),
        }
        // phiên sống >30s coi như ổn định → reset backoff; ngược lại tăng dần tới 30s
        backoff = if started.elapsed() > Duration::from_secs(30) { 1 } else { (backoff * 2).min(30) };
        tokio::time::sleep(Duration::from_secs(backoff)).await;
    }
}

#[allow(clippy::too_many_arguments)]
async fn run_session(
    url: &str,
    token: &str,
    base: &str,
    mqtt: &AsyncClient,
    cache: &Mutex<Cache>,
    up_rx: &mut mpsc::Receiver<String>,
    reply_tx: &mpsc::Sender<String>,
    matter_cfg: &matter::Config,
    purifier: Option<&Arc<purifier::Purifiers>>,
) -> anyhow::Result<()> {
    let mut req = url.into_client_request()?;
    req.headers_mut().insert("Authorization", format!("Bearer {token}").parse()?);
    let (ws, _) = tokio::time::timeout(CONNECT_TIMEOUT, connect_async(req)).await.map_err(|_| anyhow::anyhow!("connect timeout"))??;
    info!("cloud connected");
    let (mut sink, mut stream) = ws.split();

    // bỏ hàng đợi cũ rồi phát lại toàn bộ trạng thái hiện hành
    while up_rx.try_recv().is_ok() {}
    // Khai báo khả năng để backend chọn đúng gateway (Zigbee/Matter hay chỉ loa Cast).
    let mut caps = Vec::new();
    if std::env::var("MQTT_DISABLED").map(|v| v.is_empty() || v == "0").unwrap_or(true) {
        caps.push("z2m");
    }
    if cast::get().is_some_and(|c| c.mdns_ok()) {
        caps.push("cast");
    }
    if purifier.is_some() {
        caps.push("purifier");
    }
    // Mọi lần gửi đều có hạn: bộ đệm TCP đầy (mạng chết) không được treo vòng lặp.
    macro_rules! send {
        ($m:expr) => {
            tokio::time::timeout(SEND_TIMEOUT, sink.send($m)).await.map_err(|_| anyhow::anyhow!("send timeout"))??
        };
    }
    send!(Message::Text(json!({"type": "hello", "caps": caps}).to_string()));
    for m in replay(cache) {
        send!(Message::Text(m));
    }
    if let Some(p) = purifier {
        p.resend_all(); // online/offline + số liệu cuối của từng máy lọc (đi qua hàng đợi lên cloud)
    }

    // Phát hiện kết nối "nửa sống" (vd Pi đổi Wi‑Fi → dây, mạng rớt): gửi vẫn "thành công" vào bộ đệm TCP nên không có lỗi,
    // TCP có thể mất >15 phút mới bỏ. Gửi WebSocket Ping (backend tự trả Pong) và đóng phiên nếu quá IDLE_TIMEOUT không nhận gì.
    let mut ping = tokio::time::interval(PING_EVERY);
    let mut last_rx = std::time::Instant::now();
    loop {
        tokio::select! {
            Some(m) = up_rx.recv() => send!(Message::Text(m)),
            _ = ping.tick() => {
                if last_rx.elapsed() > IDLE_TIMEOUT {
                    anyhow::bail!("no data from cloud for {}s, reconnecting", last_rx.elapsed().as_secs());
                }
                send!(Message::Text(json!({"type": "ping"}).to_string()));
                send!(Message::Ping(Vec::new()));
            }
            inbound = stream.next() => {
                let Some(inbound) = inbound else { return Ok(()) };
                let inbound = inbound?;
                last_rx = std::time::Instant::now();
                match inbound {
                    Message::Text(t) => handle_cmd(&t, base, mqtt, reply_tx, matter_cfg, purifier).await,
                    Message::Close(_) => return Ok(()),
                    _ => {}
                }
            }
        }
    }
}

async fn handle_cmd(text: &str, base: &str, mqtt: &AsyncClient, reply_tx: &mpsc::Sender<String>, matter_cfg: &matter::Config, purifier: Option<&Arc<purifier::Purifiers>>) {
    let Ok(v) = serde_json::from_str::<Value>(text) else { return };
    match v.get("type").and_then(Value::as_str) {
        Some("set") => {
            let (Some(name), Some(payload)) = (v.get("friendly_name").and_then(Value::as_str), v.get("payload").filter(|p| p.is_object())) else { return };
            // Lệnh cho máy lọc Bluetooth (đặt lại lõi lọc): không đi qua MQTT. Chạy nền vì kết nối Bluetooth mất vài giây.
            if let Some(p) = purifier.filter(|p| p.owns(name)) {
                let p = p.clone();
                tokio::spawn(async move { p.handle(&v).await });
                return;
            }
            if !safe_name(name) {
                warn!("rejected command for unsafe name {name:?}");
                return;
            }
            let topic = format!("{base}/{name}/set");
            info!("cmd -> {topic} {payload}");
            if let Err(e) = mqtt.publish(topic, QoS::AtLeastOnce, false, payload.to_string()).await {
                warn!("publish failed: {e}");
            }
        }
        Some("permit_join") => {
            // Cho phép thiết bị Zigbee mới vào mạng trong `time` giây (0 = đóng). Z2M trả trạng thái mới qua bridge/info.
            let time = v.get("time").and_then(Value::as_u64).unwrap_or(0).min(MAX_PERMIT_SECONDS);
            let topic = format!("{base}/bridge/request/permit_join");
            info!("cmd -> {topic} time={time}");
            // Payload tương thích cả Z2M 1.x (cần `value` bool) lẫn 2.x (dùng `time` giây). time=0 -> đóng.
            if let Err(e) = mqtt.publish(topic, QoS::AtLeastOnce, false, json!({ "value": time > 0, "time": time }).to_string()).await {
                warn!("publish failed: {e}");
            }
        }
        Some("matter_get") | Some("matter_pairing") | Some("matter_remove_fabric") => {
            // Chạy nền: gọi Matterbridge có thể mất vài giây, không chặn vòng lặp nhận lệnh điều khiển.
            let (cfg, tx) = (matter_cfg.clone(), reply_tx.clone());
            tokio::spawn(async move {
                let reply = matter::handle(&cfg, &v).await;
                let _ = tx.send(reply.to_string()).await;
            });
        }
        Some("cast_scan") => {
            let Some(cast) = cast::get() else { return };
            let (id, tx) = (v.get("id").cloned().unwrap_or(Value::Null), reply_tx.clone());
            tokio::spawn(async move {
                let mut r = cast.scan().await;
                r["type"] = json!("cast_reply");
                r["id"] = id;
                let _ = tx.send(r.to_string()).await;
            });
        }
        Some("speak") => {
            let Some(cast) = cast::get() else { return };
            tokio::spawn(async move { cast.speak(&v).await });
        }
        Some("pur_scan") | Some("pur_add") | Some("pur_remove") => {
            let Some(p) = purifier.cloned() else { return };
            tokio::spawn(async move { p.handle(&v).await });
        }
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::{devices_msg, pair_event_msg, permit_msg, safe_name, Cache};
    use serde_json::json;

    #[test]
    fn device_list_merges_zigbee_and_purifiers_safely() {
        let coord = json!({"ieee_address": "0x00", "type": "Coordinator"});
        let sw = json!({"ieee_address": "0x01", "type": "Router"});
        let pur = json!({"ieee_address": "AA:BB:CC:11:22:33", "type": "EndDevice"});
        let ieees = |c: &Cache| -> Option<Vec<String>> {
            devices_msg(c).map(|m| m["devices"].as_array().unwrap().iter().map(|d| d["ieee_address"].as_str().unwrap().to_owned()).collect())
        };

        // Chưa có bridge/devices: không gửi (nếu gửi chỉ máy lọc, cloud xoá hết thiết bị Zigbee).
        let mut c = Cache { mqtt: true, extra_devices: Some(json!([pur])), ..Default::default() };
        assert_eq!(ieees(&c), None);
        // Z2M báo danh sách chỉ có coordinator (vừa khởi động lại): vẫn không gửi.
        c.devices = Some(json!([coord]));
        assert_eq!(ieees(&c), None);
        // Bình thường: gộp cả hai.
        c.devices = Some(json!([coord, sw]));
        assert_eq!(ieees(&c).unwrap(), ["0x00", "0x01", "AA:BB:CC:11:22:33"]);
        // Không có máy lọc: y như trước (kể cả danh sách rỗng — cloud tự bỏ qua).
        c.extra_devices = Some(json!([]));
        assert_eq!(ieees(&c).unwrap(), ["0x00", "0x01"]);
        c.devices = Some(json!([]));
        assert_eq!(ieees(&c).unwrap(), Vec::<String>::new());

        // Không có Zigbee2MQTT (MQTT_DISABLED): chỉ máy lọc; không có máy nào thì không gửi.
        let mut c = Cache { mqtt: false, extra_devices: Some(json!([pur])), ..Default::default() };
        assert_eq!(ieees(&c).unwrap(), ["AA:BB:CC:11:22:33"]);
        c.extra_devices = None;
        assert_eq!(ieees(&c), None);
    }

    #[test]
    fn permit_seconds_from_z2m_v1_and_v2() {
        let v2 = permit_msg(&json!({"permit_join": true, "permit_join_end": 1_000_000 + 59_500}), 1_000_000);
        assert_eq!(v2, json!({"type": "permit", "open": true, "seconds": 60}));
        let v1 = permit_msg(&json!({"permit_join": true, "permit_join_timeout": 30}), 0);
        assert_eq!(v1["seconds"], 30);
        let closed = permit_msg(&json!({"permit_join": false, "permit_join_end": null}), 5);
        assert_eq!(closed, json!({"type": "permit", "open": false, "seconds": 0}));
        // hết hạn nhưng Z2M chưa kịp báo đóng: không âm
        assert_eq!(permit_msg(&json!({"permit_join": true, "permit_join_end": 10}), 99)["seconds"], 0);
    }

    #[test]
    fn pair_events_are_trimmed() {
        let ev = json!({"type": "device_interview", "data": {"ieee_address": "0x01", "friendly_name": "0x01", "status": "successful", "definition": {"x": 1}}});
        assert_eq!(pair_event_msg(&ev), Some(json!({"type": "pair_event", "event": "device_interview", "ieee": "0x01", "friendly_name": "0x01", "status": "successful"})));
        assert_eq!(pair_event_msg(&json!({"type": "device_announce", "data": {"ieee_address": "0x01"}})), None);
        assert_eq!(pair_event_msg(&json!({"type": "device_joined", "data": {}})), None);
    }

    #[test]
    fn unicode_and_spaces_allowed_but_mqtt_separators_rejected() {
        assert!(safe_name("Đèn phòng khách"));
        assert!(safe_name("Công tắc (tầng 2)"));
        for bad in ["", "a/b", "a#", "a+b", "bridge", "x\0y"] {
            assert!(!safe_name(bad), "{bad:?}");
        }
    }
}
