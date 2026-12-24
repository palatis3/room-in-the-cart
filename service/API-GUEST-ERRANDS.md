# One-time grocery errands

**The service defaults to off.** The approved native builds use their configured HTTPS service on a fixed allowlist. The existing plain-text handoff remains available without a service. This feature is independent of Household memberships, paid seats and recurring coordination. A link grants no access to a workspace.

## Data and authority

The owner selects 1–12 outstanding items and reviews the exact public names and amounts before creating a link. The app and service both enforce a fixed bilingual grocery vocabulary. Count, unit and exact numerator/denominator are structured. Custom text, notes, prices, addresses, source literals, device identifiers, pantry data, list IDs and line IDs are outside the protocol. The app rejects rows with unresolved measures, restrictions, partial picks or a pending pantry review. No item is silently dropped.

Both roles are anonymous. Anyone with the guest link, including a forwarded recipient, can read the selection and send the one reply. The server stores only credential hashes. The guest capability is carried in a fragment, removed from browser history on open, then sent in a JSON body. The guest page uses a restrictive content security policy and no analytics, storage, cookies or external assets. The owner key, revision and ordered row IDs are saved in the unlocked device-only Keychain under the local adult’s identity digest, workspace, list and origin before sharing. On foreground activation, a metadata-only Keychain sweep retires expired credentials even for deleted or unopened lists. The share URL is available only in the creation view. Returning to that list on the same device allows checking or withdrawing the link.

The one-hour deadline starts on creation and never extends. PostgreSQL checks expiry after taking the row lock. A successful reply removes the guest credential and item data immediately. Owner withdrawal or acceptance clears all content and leaves only an owner hash and deadline through expiry. An open page checks its access every 30 seconds. Switching tabs hides groceries immediately. Returning requires a fresh access check, even if the browser suspended its timers. Withdrawal cannot erase screenshots, forwarded copies or previously rendered data. Lost or deleted devices and lists may lose management access. Expiry still applies. Rows past expiry are inaccessible and the existing maintenance worker removes expired entries and quota buckets in bounded batches. Final database restore erases outstanding links.

## Wire contract

An offline event, timeout or failed status check hides the selection immediately. A guest can explicitly retry the read. The browser keeps their selections in memory and only shows them again after the server confirms access. It never resends a reply automatically. A definitive 410, a known expiry or leaving the page clears the draft and capability.

The existing API rewrite serves the standalone browser page at `GET /v1/errand`. Commands use `POST /v1/errand/{action}` with a maximum of 4096 JSON bytes and no session cookies or authorization header. Both credentials are 32 independent random bytes encoded in lowercase hexadecimal. Dates are Unix seconds.

| Action | Required fields | Result |
| --- | --- | --- |
| create | owner, reviewed=true, items with name and optional amount {n,d,unit} | guest and expires |
| open | guest | items and expires |
| reply | guest, answers | closed=true, guest access ends |
| review | owner | expires and answers or null |
| accept | owner, exact answers just reviewed | closed=true, owner review ends |
| revoke | owner | closed=true, both roles end |

An answer vector contains exactly one of `found`, `short`, `skipped` for each item, in order. No quantities are inferred from partial finds. Only the owner’s explicitly selected Found rows may become checked. The client verifies the adult and their edit rights, workspace, list revision, expiry, outstanding rows and pantry exclusions before and after fetching the current reply. A pending pantry projection or frozen list blocks creation and application while preserving review and withdrawal. The client keeps the immutable reply until the ledger confirms a successful save. If closing the reply fails after saving, the changed list revision prevents a second application. The owner can still withdraw the link. No automatic replays. Ended, unknown and mismatched grants fail closed with 410. Invalid schemas get 422.

## Before any rollout

1. Get privacy and abuse review for anonymous creation, link forwarding and previews by messaging services, IP-derived quota buckets, backup retention, lost-device handling, privacy notices and deletion semantics. Verify the intended origin has no interfering service worker, third-party scripts or redirects. Disable request and response body logging throughout the delivery path. Review both notice languages before enabling the service.
2. Apply migration 098 after 097 using the migration role. Verify the separate maintenance worker actually purges expired data, and size the cadence for load. The runtime role must have no direct table access. Exercise `tests/guest-errand.integration.mjs` with the existing isolated disposable database test harness. Verify expiry, cancellation, concurrent replies and English/Spanish mobile browser rendering.
3. Preserve the browser sign-in origin in `WEB_ORIGIN`. If the native link host differs, set `GUEST_ERRANDS_ORIGIN` to that exact HTTPS origin for the anonymous routes only. After approval, set a dedicated random 32-byte hex `GUEST_ERRANDS_LIMIT_KEY`, `GUEST_ERRANDS_PRIVACY_APPROVAL=approved-v1` and `GUEST_ERRANDS_ENABLED=true`. The API uses HMAC-based connection quotas across instances, 30 commands per minute per IP, four creations per hour per IP and 200 creations per hour globally. Confirm trusted ingress addressing and edge rate limits, including IPv6. Monitor capacity without recording grocery names or tokens.
4. Only after a tested deployment, set the iOS build’s Boolean `GuestErrandsPrivacyApproved` to true with its matching HTTPS `HouseholdServiceURL`. Run `GuestErrandTests` and verify management after relaunch, workspace lock and simulated network failures. Removing the server flag cuts off both guest and owner routes. Keep it disabled for at least one hour before re-enabling after an emergency shutdown, or erase outstanding links first.
