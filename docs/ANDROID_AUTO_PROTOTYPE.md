# Matzav Android Auto prototype – development only

Based on Android Build 74, with debug build number 75 (not a Play release).
The car app is a prototype of the existing contact availability / direct-call
experience. It uses Google's Android for Cars App Library's projected templates
and the existing Firebase sign-in. It reads only the currently signed-in user's
saved friends and their known profile documents, does not write Firestore or
cache contact data separately, and hides unverified/offline statuses. It uses
a trusted-host allowlist even in debug. Calls require the existing CALL_PHONE
permission and an explicit row selection; the existing Android system dialer
handles the real telephone call. No call is made on launch or refresh. The
screen is localized in Hebrew, uses the host's list content limits, and avoids
ads, account setup, and other distracting controls.

## Scope and distribution

The car service, manifest metadata, and Car App Library dependency are debug-only.
Production and iOS are unchanged. Android Auto is not unrestricted screen
mirroring. [Calling apps](https://developer.android.com/training/cars/communication/calling)
are currently a Labs category, eligible only for Play Internal and Closed Testing
after meeting requirements. A real qualifying calling app must integrate Jetpack
Telecom for its call lifecycle (initiate, answer, decline, and end). Matzav
currently delegates calls to the system dialer, so this is a development experiment,
not certification or a production candidate. Don't promote it to production or
mislabel it as media/POI/IoT. No full VoIP implementation is claimed.

## Verify with Desktop Head Unit (DHU)

See https://developer.android.com/training/cars/testing/dhu.
Use a development Android phone or emulator with Android Auto/DHU; keep the
existing production phone app installed. The debug APK uses the same package
name as the Play app but is debug-signed, so it cannot update the Play-signed app.
Do not uninstall the working app to test it. Use a separate test phone/emulator.
Follow Google's documented developer testing setup, not a bypass of car restrictions.
Most templated apps cannot be sideloaded directly onto a real car; a genuine
eligible internal track build is a later stage.

1. On the test phone, install debug APK and sign in to the existing app.
   For Google sign-in use the project's actual google-services.json and register
   the debug signing certificate in Firebase if necessary. CI can generate a
   minimal debug config from the existing FlutterFire public options to compile;
   it does not invent OAuth client IDs. Email/password sign-in is an alternative
   if the tester already has an email/password test account.
2. Connect the DHU and open Matzav's Car App Library calling screen. Host category
   compatibility is not guaranteed until tested. The car list should show saved
   friends, activity and availability, including timers and abroad precedence.
3. With a test contact's permission, choose one row and verify the system phone
   takes over. Check missing phone permission, missing number, account sign-out,
   lost network, conflict with current call, and contact removal.
4. Verify normal Android handset still works. Do not execute test calls to real
   contacts without their agreement.

## Build & test

Use Codemagic workflow `android-auto-prototype` or on a configured local Flutter/Android JDK 17 machine:

```sh
python3 scripts/prepare_android_car_debug.py
flutter pub get
flutter test
python3 scripts/test_car_status_policy.py
flutter build apk --debug --build-number=75
```

Unit tests cover meeting/availability timer boundaries, abroad vs call/sleep
priority, unknown states, and safe dialing number parsing. Native/dynamic host
behavior still needs DHU/device testing. No code is merged or submitted to Google
Play until the experiment is validated and the qualifying category requirements
and signing/rollout plan are satisfied.
