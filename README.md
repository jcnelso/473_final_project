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

## iPhone app

Open `ios/473FinalProject.xcodeproj` in Xcode, select an iPhone simulator or
device, and run the `473FinalProject` target. SwiftUI source is in
`ios/473FinalProject/`.

The app is a native iOS frontend; it no longer uses the Flask server to render
web pages. The Flask backend remains an API, and the iOS app can connect to it
once a backend URL is configured. For an iPhone simulator, `localhost` refers
to the Mac running the simulator; a physical iPhone needs the Mac's reachable
network address.

The app connects to two sensor boards at once, one per shoe, found by their
advertised names `STMGoBlue_Left` and `STMGoBlue_Right`. Both boards offer the
same service and characteristic UUIDs. The app subscribes to each board's
notifications and shows one shoe at a time; the Left/Right control at the top
switches pages without affecting either connection.
Bluetooth does not work in the simulator, so this needs a physical iPhone.
Select a signing team under Signing & Capabilities before running on a device.

### Login

The app opens on a sign-in screen that talks to the accounts API. A signed-in
token is saved in the Keychain, so the app skips the screen on later launches
until you sign out (toolbar button on the shoe screen).

For development (Debug builds only):

- The **Server URL** field on the sign-in screen sets the backend address
  (default `http://localhost:5000`). Checking the scheme's `-APIBaseURL`
  argument overrides it.

To sign in for real, start the backend (see above). The simulator can use
`http://localhost:5000`.

A physical iPhone can't reach `localhost` on the Mac. To use one:

1. Start Flask so it listens on the network, not just on the Mac:

   ```sh
   PYTHONPATH=backend .venv/bin/python -m flask --app app run --debug --host 0.0.0.0 --port 5000
   ```

   If the macOS firewall asks whether Python may accept incoming
   connections, allow it.

2. Find the Mac's IP address on the line Flask prints at startup, for example
   `Running on http://192.168.1.23:5000` (the line that isn't `127.0.0.1`).
3. In the app's **Server URL** field, enter that address, for example
   `http://192.168.1.23:5000`.
4. Connect the phone to the same Wi-Fi network as the Mac. The first time,
   the app asks for Local Network permission; allow it.

To check that the phone can reach the server, open
`http://<mac-ip>:5000/api/health` in Safari on the phone; it should show
`{"status": "ok"}`.

Use the IP address rather than the Mac's `.local` hostname. On some
networks Bonjour doesn't resolve `.local` names, so requests fail even
though the server is reachable by IP. The IP can change when the Mac
reconnects to Wi-Fi, so if sign-in stops working, check the address Flask
prints and update the Server URL. Networks that block traffic between devices,
such as some campus Wi-Fi, won't work at all; use a phone hotspot instead.

Plain HTTP is allowed only for local addresses.

Check the sensor packet decoder without an iPhone. This needs only a Swift
toolchain, so it also runs on Linux:

```sh
swiftc -swift-version 5 ios/473FinalProject/SensorPacket.swift \
    ios/Tests/SensorPacketChecks/main.swift -o /tmp/sensor-packet-checks
/tmp/sensor-packet-checks
```

The backend package and tests are in `backend/app/` and `backend/tests/`.
SQLite connections are managed by `backend/app/model.py`.
