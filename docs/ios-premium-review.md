# iOS Premium release verification

The earlier stream-based guard could treat an event during Buy as a new
purchase without proving it came from that specific Buy call. The iOS Buy button now uses the direct verified StoreKit result and
presents the sheet from an active view controller on iPadOS/iOS 18.2 and newer.
An existing purchase is routed to explicit Restore and never counted as Buy
success. Android continues to use the existing Flutter purchase stream.

Before resubmitting, confirm the Paid Apps Agreement is active and
`matzav_premium` is configured as the non-consumable for the same app
and attached to the version if this is its first review. Then on an iPad Air
in Apple's sandbox (not with a real charge):

1. Use a clean sandbox tester with no history for this product. Launch the app,
   open Settings → Premium, and confirm Free is shown with the localized price.
2. Tap Buy. Confirm the Apple purchase sheet appears and Premium stays off
   until confirmation. Cancel and check that Premium remains off and Buy works
   again. Then complete a new sandbox purchase and confirm Premium becomes active.
3. Relaunch with the same tester. Locally remembered ownership must still be
   revalidated by StoreKit. Separately, use a clean install with the now-owned
   product. Buy must not silently unlock it; Restore should unlock it.
4. With a clean tester, Restore must leave the app Free. Also check missing
   product/disabled purchases and pending approval: neither activates Premium.
5. After validation, use the newly tested binary. Preserve the configured
   regional availability. Record the device, build, and outcomes in review notes
   if replying. Do not claim a sandbox test based on unit tests alone.

Codemagic runs the Flutter tests and the iPad simulator RunnerTests before
building and uploading. Those tests do not verify the live App Store sandbox or
account configuration.
