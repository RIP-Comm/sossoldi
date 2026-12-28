# Patrol end-to-end tests

Journeys through the real app on an Android emulator, written with [Patrol](https://patrol.leancode.co).

## Setup

```shell
dart pub global activate patrol_cli
```

## Running

Start an Android emulator or plug in a device, then:

```shell
# one test
PATROL_FLUTTER_COMMAND="fvm flutter" patrol test --target patrol_test/create_account_test.dart

# all tests
PATROL_FLUTTER_COMMAND="fvm flutter" patrol test
```

## CI

`.github/workflows/e2e.yml` runs every test in this folder on an Android 14 (API 34) Pixel 6 emulator, on each push
and pull request. When a run fails, the Android test reports are attached to it as `patrol-reports.tar.gz` in the
`patrol-reports` artifact.

The workflow pins `patrol_cli` in `PATROL_CLI_VERSION`: when you upgrade `patrol` in `pubspec.yaml`, check the
[compatibility table](https://patrol.leancode.co/documentation/compatibility-table) and bump it with it.

## Layout

- `robots/`: one robot per screen, with the taps and checks for that screen
- `support/`: helpers to read the app database and wait on the screen
