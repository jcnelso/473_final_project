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

The JSON health endpoint is available at <http://127.0.0.1:5000/api/health>.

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

Check the sensor packet decoder without an iPhone. This needs only a Swift
toolchain, so it also runs on Linux:

```sh
swiftc -swift-version 5 ios/473FinalProject/SensorPacket.swift \
    ios/Tests/SensorPacketChecks/main.swift -o /tmp/sensor-packet-checks
/tmp/sensor-packet-checks
```

The backend package and tests are in `backend/app/` and `backend/tests/`.
SQLite connections are managed by `backend/app/model.py`.
