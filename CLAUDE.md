# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Multi-tenant smart home system ("MSmart"): Flutter app → Rust/Postgres cloud backend ← one in-home Rust gateway → Zigbee2MQTT / Matter / Cast speakers / Bluetooth purifiers. (Camera support was removed in 2026-12; the `cameras` table remains in the database only.)

`README.md` (features, behavior rules, API table, deployment) and `docs/ARCHITECTURE.md` (design rationale, security, known limits per feature) are detailed and written in Vietnamese. Code comments, UI strings and docs are Vietnamese; keep new ones consistent. When changing a feature's behavior, update its section in both.

## Commands

### Dev stack (Docker, no Zigbee dongle needed)

```bash
export COMPOSE_PROFILES=sim          # PowerShell: $env:COMPOSE_PROFILES = "sim"
docker compose up -d --build postgres backend mosquitto zigbee-sim
./scripts/bootstrap-dev.sh           # bash + python3; seeds owner@example.com / change-me-123, writes GATEWAY_TOKEN to .env
docker compose up -d --build gateway
```

Backend is on `:8080`, the fake Zigbee2MQTT web UI on `:8081`. Other profiles: `matter`, `cast-sim` (needs `CAST_GATEWAY_TOKEN`), `hardware`, `tunnel`. `edge/` holds the real in-home compose files and `edge/deploy-pi.sh`.

Production: the backend runs from Docker Hub image `newmoon22/msmart-gateway:latest` (despite the name it is the **backend**, `linux/amd64`) on the server; the edge device is aarch64 and never builds images itself — build `linux/arm64` here, then `docker save | ssh … docker load` and `docker compose up -d --no-build`. See README "Production".

### Rust (`backend/`, `gateway/`)

Two independent crates with no workspace; run cargo inside each directory.

```bash
cargo build
cargo test
cargo test renter_sits_between      # single test by name substring
cargo clippy
```

All tests are in-file unit tests and need no database. Queries use runtime `sqlx::query*` functions, so building needs no `DATABASE_URL`. Without a local toolchain, use a container (`gateway` also needs `libdbus-1-dev pkg-config` for `btleplug`, see its Dockerfile):

```powershell
docker run --rm -v "${PWD}/backend:/app" -w /app rust:1-bookworm cargo test
```

### Flutter (`app/`)

```bash
flutter pub get
flutter analyze
flutter run --dart-define=API_URL=http://10.0.2.2:8080     # Android emulator (iOS simulator: http://localhost:8080)
flutter test --dart-define=API_URL=http://127.0.0.1:18080  # all tests
flutter test test/renter_models_test.dart --plain-name "fmtRemaining"
```

`test/api_refresh_test.dart` starts its own fake server on port 18080, so it needs that `API_URL` define and the port free.

Compile-time defines: `API_URL`, `GOOGLE_IOS_CLIENT_ID`, `GOOGLE_SERVER_CLIENT_ID` (required for Google sign-in on Android), `MATTER_ENABLED`. iOS release builds run on Xcode Cloud through `app/ios/ci_scripts/ci_post_clone.sh`, which defaults `API_URL` to production and takes the version from `pubspec.yaml`. There is no other CI.

## Architecture

### Gateway protocol

The in-home `gateway/` sits behind NAT, so it dials **out** to the backend over one WebSocket (`/gw/ws`), authenticated with a per-gateway token, and speaks a JSON `type`-tagged protocol:

- On connect it sends `hello {caps}` (`z2m`, `cast`, `purifier`). `backend/src/hub.rs` routes commands by capability; a gateway with no declared caps is treated as a legacy Zigbee gateway.
- Upstream `devices` / `state` / `availability` and downstream `set` are the generic device path. Bluetooth purifiers (`gateway/src/purifier`, `PURIFIER_ENABLED=1`) go through it too, so backend, app and Google Home handle them as ordinary devices; `set` for a `karofi-*` name goes to the Bluetooth module instead of MQTT.
- The backend treats every `devices` message as the gateway's **complete** device list and deletes rows missing from it. The gateway therefore merges Zigbee2MQTT and purifier devices into one message (`devices_msg` in `gateway/src/main.rs`) and withholds it while the Z2M list is unknown or empty.
- Request/response messages (`matter_*`, `cast_scan`, `pur_*`) are correlated by `id` through the hub's pending map.

A protocol change touches both sides: `backend/src/gateway_ws.rs` plus `gateway/`. Deployed gateways and app builds can be older than the backend, so keep messages and API fields backward compatible.

### Backend

- `routes.rs` is the router and most REST handlers; `main.rs` defines `AppState` and spawns the background loops (`automation::scheduler`, `rules::runner`, cleanup).
- `access.rs` is the **only** place that decides permissions. Every home-scoped handler goes through `access::require`. Role order: guest < renter < member < admin < owner; tenant managers are implicitly admin; outsiders and renters outside their time window get 404.
- The `State` message handler in `gateway_ws.rs` is the event spine: it merges JSON into `devices.state`, publishes to app WebSockets, and feeds old/new state to alerts, device rules (`rules.rs`), purifier logic and scene triggers (`triggers.rs`). Automations react to *transitions*, not to repeated reports.
- Scenes can be started manually (`routes.rs`), by schedule (`automation.rs`), or by presence/sensor events (`presence.rs` → `triggers.rs`). All paths share `automation::run_scene_actions`. Scheduled and triggered runs claim their turn with a conditional `UPDATE` so they do not double-fire.
- Device commands are whitelisted by payload key (this blocks Zigbee2MQTT admin topics) and logged to `command_log`. State is never updated optimistically; it changes when the device reports back.
- The hub, rate limiter and dedup maps in `AppState` are in process memory: the backend assumes a single instance.
- Also served here: the OAuth 2.0 server and Google Home fulfillment (`oauth.rs`, `google.rs`, `homegraph.rs`), Google/Apple sign-in (`sso.rs`), FCM push (`push.rs`).
- Migrations in `backend/migrations/` are numbered SQL files embedded with `sqlx::migrate!` and applied at startup. Add a new file; do not edit applied ones.
- Optional integrations are configured by env vars and disabled when empty; a new one must also be passed through in `docker-compose.yml` and `.env.example`.

### App

`provider` with a single `ChangeNotifier`, `app_model.dart`, holding session, current home and the realtime WebSocket. `api.dart` handles HTTP and token refresh; `models.dart` holds all data models. Device controls are built from the Zigbee2MQTT `exposes` tree rather than per-model code.

- Refresh tokens rotate and reuse revokes the session, so concurrent refreshes must stay coalesced. `geofence_service.dart` runs in a background isolate and reads the stored tokens itself.
- The server is the source of truth for access windows and permissions; hiding a button is not enforcement.

## Constraints

- No vendor-specific logic for Zigbee devices: classification (`kind_of`) and UI derive from `exposes`.
- Member coordinates never leave the phone (only inside/outside). Matter pairing codes are not stored or logged.
- The simulators in `infra/` are the only verification for most hardware paths; do not describe behavior as verified on real devices on the strength of simulator runs.
- `edge/` compose files deliberately disable logging and minimize SD card writes.
