# Diesel Control (Local)

Local BLE app and CLI for diesel heaters using the Vevor/BYD protocol, without the vendor app.

## Features (v1)

- BLE scan and direct connection
- Read status (temperature, voltage, mode, errors)
- Start/stop and set mode/level/temperature

## QuickStart

```bash
cd mobile_app
flutter pub get
flutter run
```
OR
just Download the .apk from the latest release:
https://github.com/michaelrederer/DieselControl/releases/

## Android Install (Release APK)

### Prerequisites

- Flutter SDK (stable)
- Android SDK (Android Studio) + accepted licenses
- USB debugging on the phone (for ADB install)

### Build APK

```bash
cd mobile_app
flutter pub get
flutter build apk --release
```

APK output:

```
mobile_app/build/app/outputs/flutter-apk/app-release.apk
```

### Install APK

Option A: via ADB (USB)

```bash
adb install -r mobile_app/build/app/outputs/flutter-apk/app-release.apk
```

Option B: manual

1. Copy the APK to the phone
2. Tap to install
3. If needed: allow "Unknown apps"

## Protocol notes

Based on public reverse-engineering work:

- Service UUID: 0000ffe0-0000-1000-8000-00805f9b34fb
- Characteristic UUID: 0000ffe1-0000-1000-8000-00805f9b34fb (read/write/notify)
- Protocol: AA66 (20 bytes) or AA55 (20 bytes), encrypted variants are 48 bytes
- Default passkey: 1234

## CLI Install

```bash
python -m venv .venv
. .venv/bin/activate
pip install -e .
```

## CLI Usage

Scan nearby devices:

```bash
vevor-ble scan
```

Read status:

```bash
vevor-ble status --address AA:BB:CC:DD:EE:FF
```

Start/stop:

```bash
vevor-ble start --address AA:BB:CC:DD:EE:FF
vevor-ble stop --address AA:BB:CC:DD:EE:FF
```

Set mode and target:

```bash
vevor-ble mode --address AA:BB:CC:DD:EE:FF --mode temperature
vevor-ble temperature --address AA:BB:CC:DD:EE:FF --value 22
vevor-ble level --address AA:BB:CC:DD:EE:FF --value 5
```

## Safety

Diesel heaters are safety-critical devices. Use at your own risk and verify the
values reported by the heater before relying on them.

## References

These projects helped with reverse-engineering:

- https://github.com/MSDATDE/homeassistant-vevor-heater
- https://github.com/bderleta/vevor-ble-bridge

## Trademark

"Vevor" is a trademark of its respective owners. This project is not official
and is not affiliated with the manufacturer.
