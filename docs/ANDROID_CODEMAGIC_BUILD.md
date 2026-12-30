# Android signed mobile build in Codemagic

Use the existing Play **upload key**, not a newly generated key. The mobile workflow does not contain the Android Auto prototype; the separate `feature/android-auto-internal` workflow is for private testing only.

One-time setup in the owner's Codemagic account:
1. Settings → Code signing identities → Android keystores. Upload the existing .jks from the local project; use reference `matzav_android_upload`. Local `android/key.properties` identifies the key file, alias, and passwords. Enter passwords directly into Codemagic; never paste them into chat or commit them.
2. Add encrypted variable `MATZAV_GOOGLE_SERVICES_JSON` to group `matzav_android_internal`: base64 of the existing `android/app/google-services.json` (must contain the correct Matzav Android package and OAuth web client). On Windows PowerShell in the repo:

```powershell
[Convert]::ToBase64String([IO.File]::ReadAllBytes((Resolve-Path 'android\app\google-services.json').Path)) | Set-Clipboard
```

Paste from clipboard into Codemagic secret value, then clear clipboard.
3. Run `android-mobile-release` on `main`. The current build code comes from pubspec.yaml. Check Google Play App Bundle Explorer for any newer or already-used version code before upload.
4. The workflow runs Flutter and Java regressions and verifies a signed AAB without car metadata. Download the generated AAB from Codemagic. It never publishes automatically. Upload to the agreed testing or production track only after checking the intended release is approved.

Existing local Windows build path is unchanged.
