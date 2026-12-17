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

## Layout

- `robots/`: one robot per screen, with the taps and checks for that screen
- `support/`: helpers to read the app database and wait on the screen
