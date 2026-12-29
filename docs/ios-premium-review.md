# iOS Premium release verification

The earlier stream-based guard could treat an event during Buy as a new
purchase without proving it came from that specific Buy call. The iOS Buy button now uses the direct verified StoreKit result and
presents the sheet from an active view controller on iPadOS/iOS 18.2 and newer.
Build 21 returned an error when the reviewer received an older, verified
non-consumable transaction. The follow-up checks StoreKit 2 current verified
entitlement before showing Buy, independently of app installation or a local
marker. Existing valid ownership shows Premium active, without initiating a new
payment. If a Buy request returns an older verified transaction, current
entitlement is checked again before restoring access. No unverified, revoked,
pending, or cancelled transaction grants access. Restore checks verified current ownership first. When missing, explicit Restore
requests AppStore.sync(), then verifies current entitlement. If sync throws,
recheck independently verified entitlement; never activate from the error.
An unowned user sees a readable retry message on StoreKit failure. Android is unchanged.

Before resubmitting, confirm the Paid Apps Agreement is active and
`matzav_premium` is configured as the non-consumable for the same app
and attached to the version if this is its first review. Then on an iPad Air
in Apple's sandbox (not with a real charge):

1. Use a clean sandbox tester with no history for this product. Launch the app,
   open Settings → Premium, and confirm Free is shown with the localized price.
2. Tap Buy. Confirm the Apple purchase sheet appears and Premium stays off
   until confirmation. Cancel and check that Premium remains off and Buy works
   again. Then complete a new sandbox purchase and confirm Premium becomes active.
3. Relaunch with the same tester and then reinstall on the same account.
   StoreKit must verify current ownership and display Premium active before
   offering a new purchase. There must be no duplicate charge, no Buy error,
   and no reliance on locally saved ownership. Restore should succeed too.
4. With a clean tester, Restore must leave the app Free. Also check missing
   product/disabled purchases and pending approval: neither activates Premium.
5. After validation, use the newly tested binary. Preserve the configured
   regional availability. Record the device, build, and outcomes in review notes
   if replying. Do not claim a sandbox test based on unit tests alone.

Codemagic runs the Flutter tests and the iPad simulator RunnerTests before
building and uploading. The new RunnerTests use a test-only StoreKit local
configuration to create a fresh test transaction through SKTestSession (without
a headless confirmation sheet), require verified current entitlement, exercise
previous-transaction recovery, and refund/revocation. Flutter
widget tests cover clean and previously entitled paywalls, cancellation, restore
and no-entitlement outcomes. These tests do not verify the live App Store
sandbox or account configuration.

## TestFlight follow-up after Build 20

This build is for sandbox testing, not App Store review. Build 20's review
reported a perpetual loader without a purchase prompt. This build goes
directly from Buy to the cached StoreKit product and stops displaying progress
after 30 seconds if Apple doesn't respond. This does not cancel StoreKit or
allow a second purchase while the first is unresolved.

On a physical iPad with a fresh sandbox purchase history:
1. Tap Buy and verify that Apple's purchase sheet opens. Cancel and verify
   Premium stays off and Buy becomes available again.
2. Tap Buy, complete the sandbox transaction and verify Premium activates.
3. Relaunch and reinstall with that same account; verify that Premium is
   active without another purchase and Restore succeeds. Switch to a clean
   sandbox account to test Buy again.
4. If no sheet appears, report the build/device/OS, time to the message, and
   exact text shown. Do not submit to App Review until the sheet is confirmed.
