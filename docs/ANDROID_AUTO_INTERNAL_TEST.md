# Matzav Android Auto — internal app test only

This is a signed candidate to test from Google Play on an actual device.
It is not production-ready and must not be promoted to production or Open Testing.
Google explicitly supports testing car apps with an internal track; this prototype
delegates ordinary cellular calls to the system dialer, and still needs real-device
validation and Jetpack Telecom calling-lifecycle integration before any broader
eligibility claim.

## Codemagic setup (one time)
- Personal settings > Code signing identities > Android keystores: upload the
  existing Matzav Play **upload** keystore (not a newly generated replacement).
  Use reference `matzav_android_upload` and enter its credentials directly there.
- App environment variables: create group `matzav_android_internal`, containing
  `MATZAV_GOOGLE_SERVICES_JSON` (Base64 of the real current
  `android/app/google-services.json`, marked secret).
- Confirm version code 76 has not been used in Play and is above the installed code;
  if not, update the workflow build number before building.
- Run **Matzav Android Auto INTERNAL TEST AAB (no publishing)**. The workflow
  tests, builds, verifies the manifest and checks the JAR signature. It does not
  publish automatically.

Use the same package and Play signing identity so the existing Play app can be
updated without clearing data. In Play Console use Testing > Internal testing,
add only intended testers, upload the signed bundle, and share the opt-in link.
Do not promote the experimental artifact to other tracks. The version name has
an -auto-test marker. Test while parked. Existing user data should persist; do
not uninstall or change the production release. A future production build must
be built from main without the internal-test flag.

This branch remains isolated; enabling `MATZAV_CAR_INTERNAL_TEST=1` explicitly
adds the exact tested car source and manifest to a release build. Normal mobile
release builds don't include them.
