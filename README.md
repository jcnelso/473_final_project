# 473 Final Project

A SwiftUI iPhone app backed by a Flask and SQLite API.

## Requirements

- Python 3.12+
- macOS and Xcode to build and run the iPhone app

## Backend

Create a local Python environment and install the backend and its test
dependencies:

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -e "./backend[test]"
```

Start the API server from the repository root:

```sh
PYTHONPATH=backend .venv/bin/python -m flask --app app run --debug
```

Create the database tables before first use (safe to run again; it only adds
missing tables):

```sh
PYTHONPATH=backend .venv/bin/python -m flask --app app init-db
```


### Accounts API

Sign-up and login return a bearer token. Send it on later requests as
`Authorization: Bearer <token>`. Tokens last 30 days (`SESSION_LIFETIME_DAYS` in `backend/app/auth.py`).
Passwords are hashed with scrypt; the server stores only a hash of each token.

| Method | Path | Auth | Body | Success |
| --- | --- | --- | --- | --- |
| POST | `/api/accounts` | — | `email`, `password`, `display_name` | 201 session |
| POST | `/api/sessions` | — | `email`, `password` | 201 session |
| GET | `/api/accounts/me` | token | — | 200 `{user}` |
| PATCH | `/api/accounts/me` | token | `display_name?`, `email?`, `current_password` (needed to change email) | 200 `{user}` |
| PUT | `/api/accounts/me/password` | token | `current_password`, `new_password` | 204; signs out other devices |
| DELETE | `/api/accounts/me` | token | `password` | 204 |
| DELETE | `/api/sessions/current` | token | — | 204 (log out) |
| DELETE | `/api/sessions` | token | — | 204 (log out everywhere) |

A session response is
`{"user": {...}, "token": "...", "expires_at": "2026-12-23T16:00:00Z"}`, and a
user is `{"id", "email", "display_name", "created_at", "updated_at"}` with UTC
ISO 8601 timestamps. Passwords must be 8–256 characters; display names are
required, 1–100 characters. In a PATCH, a missing or `null` field is left as it is. Errors are
`{"error": "<code>", "message": "<text>"}`; codes include `invalid_email`,
`weak_password`, `email_taken` (409), `invalid_credentials` (401, wrong email
or password), `unauthorized` (401, missing or expired token), and
`incorrect_password` (403).

Run the backend tests:

```sh
.venv/bin/python -m pytest backend/tests
```

### Workouts API

All endpoints need a token. Run `init-db` again after updating to add the
workout tables to an existing database.

| Method | Path | Body | Success |
| --- | --- | --- | --- |
| POST | `/api/workouts` | see below | 201 `{workout}`; 200 with the stored one if `client_id` was already uploaded |
| GET | `/api/workouts` | — | 200 `{workouts: [summary]}`, newest first |
| GET | `/api/workouts/<id>` | — | 200 `{workout}` (summary + `route` + `analysis`) |
| DELETE | `/api/workouts/<id>` | — | 204 |

An upload is `client_id` (chosen by the phone, so retries don't duplicate),
`activity` (`"running"` or `"walking"`; defaults to running), `indoor`
(defaults to false), `imu_distance_m` (required when indoor), `started_at`, `ended_at` (ISO 8601 with a time zone), `moving_seconds`,
`route` (`[{segment, t, lat, lon}]`, a new segment after each pause), and
`steps` (one per foot-down: `foot`, `t`, `strike_angle_deg`, `impact_g`,
`swing_speed_dps`, `contact_ms`, `stride_length_cm`, `cadence_spm`; any but
`foot` and `t` may be null). The server computes distance from the route
(gaps between segments aren't counted), averages, and suggestions; see
`backend/app/analysis.py`. An indoor workout has an empty route, and its
distance is the `imu_distance_m` the phone added up from the shoes' stride
lengths. Summaries include `indoor`.

An upload may also carry `pressure_kpa`: `{"left": [...], "right": [...]}`,
each foot's 11 FSR averages in kPa (sensor 1 first, null for a sensor with no
readings, or null for the whole foot). The phone averages only packets where
the foot is on the ground (total insole force ≥ 20 N) and sends a foot only
after at least 50 such packets. The detail response returns it (null for
older workouts), and the app draws it as the average stance pressure map on
a 0–500 kPa scale (the live map's is 0–775 kPa, since live peaks run
higher). Other users' workouts return 404.

The summary follows these rules:

- Strike pattern is heel (angle > 8°), midfoot, or forefoot (< −1.6°),
  with positive angles meaning heel first and negative toes first (tested on
  the real shoes). No angles are sent to the app.
- Impact is sent only as a percentage change from the baseline: the mean
  impact of the user's previous 5 workouts of the same activity (runs and
  walks never share a baseline). A first run or walk has no baseline, so the
  rules that compare impact (R1, R7, W7) don't fire.
- Cadence is the runner's (both feet): twice the board's per-foot cadence
  (`CADENCE_IS_PER_FOOT`, mirrored by `SensorPacket.cadenceIsPerFoot`).
- R1 (overstriding) needs heel-first landings plus either a low cadence
  (< 165 spm with impact ≥ 15% above baseline) or long contacts (> 300 ms
  with impact above the ±10% band R7 calls normal); its text adds a
  cadence target when cadence was low. It replaces the old R3, whose id is
  retired. R4 runs only on runs of 15 minutes or more. R6 uses each foot's
  strike-angle standard deviation and stride coefficient of variation.
- Every walk gets one landing message from its strike pattern: W3
  (heel-first, the normal walking pattern), W4 (flat-footed) or W5 (toes
  first). Walks can also get W6 (hard landings: impact ≥ 15% above the
  walking baseline), R4 (fatigue), R6 (variability), W2 (cadence
  below 100 spm, the usual brisk-walking threshold) and W7 (100–130 spm with
  impact within ±10% of baseline). W2 and W7 fire only when there was no
  issue (W4, W5, W6, R4 or R6). R1, R2, R5 and R7 don't apply to walks.

## iPhone app

Open `ios/473FinalProject.xcodeproj` in Xcode, select an iPhone simulator or
device, and run the `473FinalProject` target. SwiftUI source is in
`ios/473FinalProject/`.

The app is a native iOS frontend; it no longer uses the Flask server to render
web pages. The Flask backend remains an API, which the app reaches at
`https://18-189-147-153.sslip.io` (see Login below).

The app connects to two sensor boards at once, one per shoe, found by their
advertised names `STMGoBlue_Left` and `STMGoBlue_Right`. Both boards offer the
same service and characteristic UUIDs. The app subscribes to each board's
notifications and shows one shoe at a time; the Left/Right control at the top
switches pages without affecting either connection.
Bluetooth does not work in the simulator, so this needs a physical iPhone.

The app has three tabs:

- **Record Workout** starts, pauses, and finishes a run, with a live map,
  time, distance, pace, and cadence. GPS and both shoes keep recording with
  the screen locked (location and bluetooth-central background modes). If a
  shoe's link drops, the app reconnects to that board directly, which works
  in the background. Paused time, and steps taken while paused, aren't
  counted. An Outdoor / Indoor toggle sits under Run / Walk: indoors
  (treadmill, indoor track) there's no GPS or map, and distance and pace
  come from each shoe's total distance (its IMU stride lengths), averaged
  over the two feet when both are streaming.
- **History** lists past runs. A run shows its route, totals, form averages,
  left vs right, and suggestions. A finished run is saved on the phone first
  and uploaded when the server is reachable, so a run recorded without a
  connection uploads later (pull to refresh).
- **Live View** shows both shoes side by side: battery and connection,
  pressure maps, stride and foot motion, and gait.

#### Packet

Each notification is 46 bytes, big-endian:

| Bytes | Field | Type | Unit | Updates |
| --- | --- | --- | --- | --- |
| 0–21 | FSR 0 … FSR 10 force | uint16 ×11 | 0.1 N (0xFFFF = ADC failed) | Every packet |
| 22–23 | Stride length | uint16 | cm | Each accepted stride |
| 24–25 | Total distance | uint16 | 0.1 m (wraps at 6553.5 m) | Each accepted stride |
| 26–27 | IMU mounting tilt | int16 | 0.1° | While standing still |
| 28–29 | Impact peak | uint16 | 0.01 g | 150 ms after each foot-down |
| 30–31 | Swing speed | uint16 | °/s | Each foot-down |
| 32–33 | Strike angle | int16 | 0.1° | Each foot-down |
| 34–37 | Step count (this foot) | uint32 | steps | Each foot-down |
| 38–41 | Last contact time | uint32 | ms | Each foot-up |
| 42 | Battery level | uint8 | 1–4 = 25/50/75/100 % (0 = not read yet) | Every packet |
| 43 | Foot progression angle | int8 | 1° (positive = toe-out, negative = toe-in) | Each accepted stride |
| 44–45 | Cadence | uint16 | steps/min | Each foot-down; 0 after 3 s without a step |

`StepTracker` in `SensorPacket.swift` turns packets into one step per
foot-down. Impact and contact time are read at the following foot-down,
since they update after the foot lands.
Select a signing team under Signing & Capabilities before running on a device.

### Login

The app opens on a sign-in screen that talks to the accounts API. A signed-in
token is saved in the Keychain, so the app skips the screen on later launches
until you sign out (toolbar button on History and Live View; disabled
while recording).

The app always uses the backend on AWS Lightsail, at
`https://18-189-147-153.sslip.io`. There is no setting for it in the app; the
address is `AppConfig.apiBaseURL` in `ios/473FinalProject/APIClient.swift`.
sslip.io turns the server's static IP (18.189.147.153) into a host name, so
the server can have an HTTPS certificate. iOS refuses plain HTTP to internet
addresses.

To check that the server is up, open
`https://18-189-147-153.sslip.io/api/health`; it should show
`{"status": "ok"}`.

To develop against a backend on your Mac instead, change
`AppConfig.apiBaseURL` to `http://localhost:5000` (simulator) or
`http://<mac-ip>:5000` (iPhone on the same Wi-Fi, with Flask started with
`--host 0.0.0.0`). Plain HTTP is allowed only for local addresses. Change it
back before committing.

Check the sensor packet decoder and step tracker without an iPhone. This needs only a Swift
toolchain, so it also runs on Linux:

```sh
swiftc -swift-version 5 ios/473FinalProject/SensorPacket.swift \
    ios/Tests/SensorPacketChecks/main.swift -o /tmp/sensor-packet-checks
/tmp/sensor-packet-checks
```

The backend package and tests are in `backend/app/` and `backend/tests/`.
SQLite connections are managed by `backend/app/model.py`.
