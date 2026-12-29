# Local StoreKit development scenarios

This is the local Xcode step required by Foundation 12, before real sandbox or TestFlight evidence. `HouseholdLocalTesting.storekit` contains only `local.testing.household.annual`, an annual auto-renewing subscription with Family Sharing off. The USA catalog models USD 24.99 and HouseholdMexicoTesting.storekit models MXN 499.00 for the same local product. The offer test switches catalogs while preserving the requested language. These fixtures run independently of App Store Connect. Do not put this identifier into the production app's `HouseholdSubscriptionProductID`, service allowlists, or release configuration.

`StoreKitScenarioTests.swift` exercises the real `StoreKitMembershipStorefront`, `MembershipModel`, StoreKit 2 transactions and `SKTestSession`. The default service fixture rejects delivery. The named-seat scenario uses an in-memory service that checks the household, product and account token. On iOS 27 it also waits for the matching verified Xcode purchase in the unfinished queue before acknowledging delivery. This prevents an instant acknowledgment from racing StoreKit's first write. Neither fixture sends HTTP requests or changes a live membership.

## Parent-owned project and scheme integration

1. Add `ios/Tests/StoreKitScenarioTests.swift` to `RoomInTheCartTests`.
2. Add the two local storefront catalogs in `ios/Features/Membership` to the **test target's Copy Bundle Resources**. The suite resolves that resource from `Bundle(for: StoreKitScenarioTests.self)` and starts `SKTestSession(contentsOf:)`. Do not add the fixture to the release app bundle.
3. Add `ios/Tests/LocalStoreKit.xctestplan` to a dedicated Debug-only test scheme named `RoomInTheCart-LocalStoreKit`. The plan selects only `StoreKitScenarioTests`, sets `parallelizable` false, and has US English and US Spanish configurations. Do not attach it to the shipping app's Launch action or Release/Staging schemes.
4. Link StoreKitTest only in the unit-test target if Xcode does not autolink it. The installed SDK exposes it under `$(SDKROOT)/Developer/Library/Frameworks`; source compilation was checked with that framework search path.
5. Run one test host with parallel testing disabled. The opt-in `RITC_LOCAL_STOREKIT_TESTS=1` is supplied by the plan; ordinary native runs skip this suite before creating any StoreKit session. Do not run any other StoreKit session concurrently, including interactive transaction-manager tests. Each case resets configuration overrides and clears local test transactions before/after use.

Use a fresh iPhone 17 simulator per locale. The following example uses iOS 27 and an existing simulator ID in `SIMULATOR_ID`. For Spanish, use a second device and set `config` to `US Spanish app · Spanish (Mexico) offer · USA storefront`.

```bash
set -euo pipefail
config='US English — local StoreKit'
out=$(mktemp -d)
python3 scripts/boot_ios_simulator.py "$SIMULATOR_ID"
args=(-project ios/RoomInTheCart.xcodeproj -scheme RoomInTheCart-LocalStoreKit
      -destination "platform=iOS Simulator,id=$SIMULATOR_ID" -derivedDataPath "$out/build"
      -parallel-testing-enabled NO)
xcodebuild "${args[@]}" build-for-testing
run_local_storekit() {
  xcodebuild "${args[@]}" -only-test-configuration "$config" \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 120 \
    -maximum-test-execution-time-allowance 120 "$@" test-without-building
}
run_local_storekit -resultBundlePath "$out/Catalog.xcresult" \
  -only-testing:RoomInTheCartTests/StoreKitScenarioTests/testUnavailableProductKeepsFreeRoute
run_local_storekit -resultBundlePath "$out/StoreKit.xcresult" | tee "$out/StoreKit.log"
```

On a fresh iOS 27 simulator the first payment can prompt for an Apple account. The separate catalog launch first exercises product loading and recovery without making a payment. Stop if that launch fails or authentication appears. Record the catalog result separately. The full suite still requires **16 scenarios per locale (32 runs)** and zero skips. Keep sessions serial because [SKTestSession](https://developer.apple.com/documentation/storekittest/sktestsession) shares one environment.

On iOS 26.2 and iOS 27, each reset requires two seconds of empty session history, StoreKit transaction history and unfinished purchases within ten seconds. If a late receipt appears while the test session is empty, setup syncs once and restarts the quiet interval. If a previous test leaves a late transaction after two seconds, setup can repeat the simulated customer reset once. It still requires a full quiet interval before the scenario starts.

The renewal test sets a 30-second clock before the initial sync. Issuance and entitlement delivery share a 72-second deadline from purchase, within the hosted 120-second test allowance. The test waits for StoreKitTest to issue a new term automatically. It then checks that the app sees the verified renewal for the same account and original purchase, that the previous term has disappeared, and that the app still requires service verification. The test turns off subsequent renewals and checks expiry before clearing the fixture.

## Scope of the scenarios

- Annual StoreKit product, localized display name and price, one-year term, Family Sharing disabled.
- Actual purchase has the expected account token. Unavailable service delivery leaves Free access and the same unfinished transaction after a repeat Subscribe action.
- A verified purchase with durable delivery finishes, unlocks the purchaser and supports a second named adult on restore.
- Actual transaction updates reach the app's observer but do not grant paid access.
- New adapter/model and explicit AppStore.sync replay unfinished delivery without restoring a local paid snapshot.
- Ask to Buy pending, approval, and decline for a fresh customer.
- Restore a completed local purchase, verify the original transaction and expiry, and exercise cancellation and decline on the same annual SKU and account. The fixture completes the expired transaction update before testing new purchases. The separate interrupted-delivery case verifies that the app leaves its undelivered transaction unfinished.
- Simulated cancellation, invalid signature and unavailable product leave Free routes usable.
- Renewal retains original purchase identity; expiration removes current entitlement; refund records revocation.
- Billing retry without grace and configured grace produce their respective StoreKit states, while shared paid access still requires the service.

These are local StoreKit scenarios, not Apple server-notification or second-device evidence. The unavailable-service test exercises interrupted delivery. Interactive purchase-sheet interruptions, subscription management UI, reinstall on another physical device, real storefront prices, server reconciliation, grace configuration in App Store Connect, and release review remain subsequent evidence.

## Declined requests on iOS 27

In the local Xcode environment, a forced restore can return a signed, unexpired transaction for an Ask to Buy request that the parent declined. The test session marks the request failed and the subscription group reports renewal state `0` for that same transaction. This is an observed simulator inconsistency. A raw state of `0` is not a documented parental decision.

The membership adapter excludes that record only when an iOS 27 or newer Xcode auto-renewable has a verified, matching subscription transaction with state `0`. The check runs before caching, delivery or finish. App Store and sandbox transactions never use this exception.

Both decline scenarios still force a sync and record the raw StoreKit result. When the replay occurs, the tests independently check the group status, exact failed request, product and account. They also check that the app exposes no current or unfinished declined purchase, never attempts delivery on refresh and keeps Free available. A valid subscription state for the declined request fails the suite.

## US and Mexico storefront prices

Both plan configurations start on the USA storefront with app region `US`. The English app requests `en_US` product metadata. The US Spanish app requests `es_MX` metadata so the same US dollar offer appears in Spanish. The offer test then switches the StoreKit session to the `MEX` storefront with `es_MX` metadata. It checks the storefront reported by StoreKit, the Spanish product name, MXN currency and the app’s use of the exact display price returned by StoreKit.

The local catalog supplies a single fixture price. The production USD and MXN amounts require verification against the real subscription in each App Store sandbox storefront.

The first actual SDK 27 simulator run verified that setting `SKTestSession.locale` to `es_US` normalizes it to `es_MX`. The original exact-es_US assertion therefore failed and is recorded below. Apple's official locale table lists Spanish (Mexico) as an additional supported language for the United States storefront; its metadata shortcode list documents `es-MX` and `es-ES`, not `es-US`. The fixture now uses supported metadata, while the tests separately assert the app's Spanish language/US region, retained metadata locale, StoreKit USA storefront, USD currency and expected Spanish offer. US Spanish app copy/accessibility acceptance still requires the parent's UI/human review. [Apple United States storefront languages](https://developer.apple.com/help/app-store-connect/reference/app-information/app-store-localizations/), [Apple metadata locales](https://developer.apple.com/documentation/appstoreconnectapi/managing-metadata-in-your-app-by-using-locale-shortcodes)

## Evidence and remaining gates

The full plan ran serially on three local simulator runtimes. Both configurations ran every method with zero skips.

| Runtime | US English | US Spanish |
| --- | --- | --- |
| iOS 17.0 | 15 passed | 15 passed |
| iOS 27.0 | 13 passed, 2 failed | 13 passed, 2 failed |
| iOS 27.1 | 12 passed, 3 failed | 13 passed, 2 failed |

Both iOS 27 runtimes failed the fresh-customer decline and the same-SKU sequence. StoreKitTest marked the declined request as failed with its pending flag cleared. StoreKit 2 exposed the same request ID as a verified, unexpired, unrevoked Xcode entitlement on the same synthetic account. The app's service-authority and Free continuity assertions passed. The English iOS 27.1 run also timed out waiting for the observed transaction to appear in the unfinished queue. That observer case passed in both languages when run alone. The local StoreKit gate remains open. [Run summaries, structural diagnostics and source hashes](../../../docs/evidence/native/local-storekit-full-matrix.json)

The initial 14-method run also captured the Spanish metadata-locale mismatch. The next full run reproduced the Ask to Buy failure in both languages, and the isolated decline passed in both. [Initial run](../../../docs/evidence/native/local-storekit-initial-summary.json) · [Second full run](../../../docs/evidence/native/local-storekit-second-summary.json) · [Isolated decline](../../../docs/evidence/native/dot-storekit-decline-summary.json)

Apple sandbox purchases, signed-device checks, durable server verification and TestFlight remain separate acceptance gates.

The purchase recovery change passed all 15 iOS 17 scenarios in each locale. On iOS 27, the focused offer, unavailable-delivery purchase and restore checks passed in Spanish. The English offer and restore checks passed, and the English purchase check passed when rerun alone after reaching the initial one-minute timeout. [Purchase recovery evidence](../../../docs/evidence/native/membership-delivery-20261104/validation.json)
