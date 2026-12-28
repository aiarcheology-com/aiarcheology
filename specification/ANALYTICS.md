# Product Analytics (TelemetryDeck)

> **Status: IMPLEMENTED IN THE CLIENT — policy, dashboard configuration, and release review
> remain required before shipping.** The app has a provider-neutral analytics API with a
> TelemetryDeck adapter pinned to SwiftSDK 2.14.1. TelemetryDeck is never initialized until the
> ConfigCat feature is available and the user actively enables analytics.

Remote feature flags shipped separately — see [`FEATUREFLAGS.md`](./FEATUREFLAGS.md).

## Why TelemetryDeck

We have no product analytics: DAU/MAU, retention, and feature usage are unknown, and we
can't tell which surfaces are worth investing in. TelemetryDeck was chosen over PostHog and
Firebase for the smallest data footprint and an Apple-native SDK. **Not** PostHog (overlaps
Sentry's error tracking), **not** Firebase (heaviest privacy footprint).

**What analytics is not:**
- **Sentry** = crashes and diagnostics (*things broke*). Kept; no overlap.
- **Battery/performance attribution.** TelemetryDeck is an event counter, **not a profiler**
  — it can say *that* detection ran, never which function drained the battery. That job
  belongs to Sentry profiling, MetricKit, and Xcode Organizer, in a separate ticket.

## The one rule that matters

**`TelemetryDeck.initialize` is not inert.** It emits `TelemetryDeck.Session.started` and
installs `willEnterForeground` observers the moment it is called
(`TelemetryClient.swift:406-411`, `:81`). An analytics-choice check inside a `send()` wrapper
**cannot** intercept that — it would leak a session signal before the user saw anything.

Therefore: **do not call `initialize` until ConfigCat's `isAnalyticsEnabled` is on, the user
has seen the notice, and the user has enabled analytics.** That is the only gate that actually
works.

```text
first launch → ConfigCat availability ON
    → Welcome (once)
    → onboarding tour
    → notice (default OFF: "Enable analytics" / "Not now")
    → active choice to enable → TelemetryDeck.initialize(...)   ← first time the SDK exists
    → ContentView → Settings > About the app > Privacy > "Share usage data"
```

**The withdrawal control lives on About the app, under Privacy** (AIA-0626), beside the Privacy
Policy, with the footer stating the collection limits. It is no longer in Settings' own sections.

The choice follows Welcome and the first tour. `AnalyticsChoiceGate` waits while the tour is
armed or running, including a relaunch after interruption. Device-wide consent can be
answered while authentication is unresolved. With account-scoped identity enabled, the
choice waits until the app knows which account or anonymous scope applies. Sign-out can
defer an unanswered anonymous choice.

`AnalyticsState` holds at most 16 pre-consent events in memory. Payload-free events collapse
to one occurrence each. Overflow removes the newest volume event. A decline discards pending
events, and an opt-in can release events only within the same consent scope.

### Consent is scoped, and there are exactly two scopes

`AnalyticsConsentScope` is `anonymous | account`. **Anonymous and the pre-AIA-0437 device-wide model
are the same bucket, not two** — device-wide mode never installs an identity, and anonymous mode
installs `nil`, which per `AnalyticsTracking` means the transport's own anonymous installation
identity. Identical bytes, identical question. Storing them apart would only create two ways to
answer one question, and a way for each to overwrite the other.

|bucket|keys|
|-|-|
|anonymous / device-wide|`analyticsChoiceMade`, `analyticsEnabled`|
|account|`analyticsConsentAccountHash`, `analyticsAccountEnabled`|

Each branch writes only its own keys. That separation is what makes a rollback of
`isCrossDeviceAnalyticsIdentityEnabled` harmless rather than a leak.

The pre-consent buffer and the detection counter are **scope-owned**: both are discarded when the
selected scope genuinely changes, so one scope's activity can never be delivered under another's.
Two rules there are easy to get backwards and are pinned by tests — the *first* scope selection of a
session is never a boundary (events recorded before any scope existed cannot belong to another
scope), and the detection count is *spent* under the outgoing scope rather than discarded, which
makes the summary one-per-scope-stint rather than one-per-session.

## Current events

All custom event names have the `com.aiarcheology.` prefix. The SDK uses its own names for lifecycle signals.

| Signal | Meaning |
|-|-|
| `account.signed_in` | A validated sign-in, deduplicated by the stored account hash when account identity is enabled |
| `onboarding.tour_completed` and `onboarding.tour_skipped` | First-run outcomes only. An interrupted tour emits neither. Replay is excluded. |
| `model.imported` | Acquisition source only |
| `detection.session_summary` | Bucketed run count |
| `cloud_sync.enabled` | First successful sync for an account |
| `cloud_sync.quota_blocked` | Upload blocked by quota |

First-run totals describe consenting users. Older event names may remain in historical
reports. Current clients send no purchase or access-window events.

## Privacy: what is actually sent

Our own payloads carry only bucketed integers and categorical enums. **Never** sent: URLs,
page titles or content, filenames, model names, or image data of any kind. The AGENTS.md
§10 on-device invariant holds — analytics observes *that* detection ran, never *what* it saw.

But **the signal is not anonymous**, and the privacy policy must say so plainly. Every
signal carries (verified in `SignalManager.swift:178`, `:396`):

- `clientUser` — a **persistent pseudonymous ID**. See below: what gets hashed depends on whether a
  Clerk account identity is installed.
- `sessionID`
- device model, OS version, app version/build, locale/region

### The `clientUser` identity (AIA-0437)

`clientUser` is `CryptoHashing.sha256(string:salt:)` over one of two values
(`SignalManager.swift:178`):

|Signed-in and consented|Hashed value|Effect|
|-|-|-|
|no|`identifierForVendor`|per-device. The same person on iPhone and iPad counts as two users|
|yes|the Clerk account id|per-account. One person is one user across all their devices|

The Clerk id is the raw value handed to the SDK, which hashes it **before transmission** — the raw
identifier never leaves the device, never appears in a signal parameter, and must never be logged
(`LoggingPolicy.info`/`warning`/`error` are Sentry breadcrumbs, so a log line would also breach the
ticket's "no linking analytics to Sentry" scope line). A Harmonize rule enforces the allowlist of
files permitted to touch it.

**Correction to a previous version of this document:** it stated the hash was
`sha256(identifierForVendor, salt)`. The app passes **no salt** — `TelemetryDeck.Config(appID:)`
leaves `salt` at `""`, so the hash is unsalted. Adding one is deliberately *not* done here: the
salt must be identical on every device or the same account would hash differently per build and
break the cross-device matching this feature exists to create. Tracked as its own ticket, together
with the one-time dashboard identity discontinuity that changing it would cause.

Identity is applied only while **both** the ConfigCat `isAnalyticsEnabled` switch and the user's own
choice are on, and consent is scoped **per Clerk account** — a different account signing in on the
same device is asked for itself and fails closed until it answers. On sign-out the identity is
cleared back to `identifierForVendor`, and the session is rotated on an account change so two
accounts are never joinable through a shared `sessionID`.

Pseudonymisation is **not** anonymisation. A stable pseudonymous ID is personal data under
GDPR.

**Product posture:** analytics is an explicit, default-off user choice. It must never be
labelled as an opt-in in code, copy, or policy. **A lawyer should confirm the final policy and
legal basis before shipping.**

## Build-time behaviour

| Build | `testMode` | Where signals land |
|-|-|-|
| Debug / simulator | `true` (SDK default under `#if DEBUG`) | visible only with the dashboard's **Test Mode** toggle on |
| Release / TestFlight / App Store | `false` | live dashboard |
| SwiftUI previews | — | **nothing sent** (SDK detects `XCODE_RUNNING_FOR_PREVIEWS`) |
| UI tests | — | SDK never initialized |

Analytics therefore works in debug — signals are just quarantined — which is what lets us
verify the integration from a simulator without shipping.

## Configuration

- Dashboard: org `AI Archeology`, app `ML Browser` (already created).
- ConfigCat: create `isAnalyticsEnabled`, set it ON to make the user choice available. It is a
  live master switch and its compiled fallback is ON. Turning it OFF hides the prompt and
  the switch on About the app and deactivates the provider, while retaining a user's prior choice.
- App ID `TELEMETRYDECK_APP_ID` in 1Password (`TelemetryDeck Keys`) → xcconfig →
  `MLBrowser-Info.plist`. It is a public identifier, not a secret; stored alongside the
  ConfigCat keys for consistency.
- Free tier ingests in **batches**, not real-time — an empty dashboard right after
  integration is *not* evidence of failure.

## Definition of done for phase 2

- [x] `TelemetryDeck/SwiftSDK` 2.14.1 (product `TelemetryDeck`, not legacy `TelemetryClient`)
- [x] Provider-neutral app API; TelemetryDeck is a replaceable adapter
- [x] `isAnalyticsEnabled` ConfigCat master switch (live, default ON)
- [x] Analytics choice after onboarding, with SDK initialization only after active enablement
- [x] The "Share usage data" switch mirrors it (withdrawable while the feature is available)
- [ ] **Network-level test: toggle off ⇒ zero egress, including lifecycle signals.** Pair it
      with the on-case — a zero-egress assertion passes trivially if signals never send.
- [ ] Verify the [bundled policy](../ios/MLBrowser/iOS/Documents/privacypolicy.html) and
      the published policy describe the same optional analytics and consent scope.
- [ ] Verify TelemetryDeck's data-processing location for the §6 transfers section
      (a German GmbH does not by itself prove EU-only hosting)
- [ ] Separate by-hand ticket: WordPress privacy page 165 + App Store privacy label

## Related

- [`FEATUREFLAGS.md`](./FEATUREFLAGS.md) — remote feature flags (ConfigCat, shipped)
- [`ios/AGENTS.md`](../ios/AGENTS.md) §10 — security, privacy, secrets
