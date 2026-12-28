# Authentication and onboarding

ML Browser is free. Anyone can browse, load models, run detection and manage local findings.
Access is independent of the network, account, remote configuration and any earlier purchases.
Sign-in is offered from the drawer, Settings and once after saving a finding. It enables
account-backed features such as backup and interactive message replies.

## First launch and upgrades

`AppState.initialize()` arms `TourState` before the browser mounts. `OnboardingView` and
headless mode both call `beginOnboarding()`. A new user sees Welcome, then the tour.
Continue starts the armed tour. Finishing or skipping it allows the optional analytics
choice to appear. The choice also depends on the active consent scope and feature availability.
See [analytics](ANALYTICS.md) and [tour architecture](../ios/MLBrowser/iOS/UI/Tour/ARCHITECTURE.md).

Welcome is recorded at presentation. The tour has a separate completion receipt, so quitting
during Welcome or the tour resumes onboarding without repeating Welcome. An existing receipt
or a legacy slideshow opt-out prevents re-onboarding.

Versions 1.0.7 and 1.0.8 recorded Welcome only as `day0Shown` in the old `freeAccessAnchor`
defaults record and its Keychain mirror. `LegacyWelcomeReceipt` reads only this Boolean when
the introduction is still owed. Either copy can supply it. A missing or unreadable record
cannot lock the user out. Retire this reader when direct upgrades from those builds are no
longer supported. No countdown, transaction or cached payment flag is used to decide access.

## Account boundaries

`AppRuntime` starts authentication when ready and refreshes it on foreground. The UI also
observes Clerk session changes. A validated account enables its own backup. A suspended
session cannot authorize a different account. During an account switch the outgoing identity
is withdrawn before the next validation completes. A cold offline launch remains usable.

A sign-in never transfers ownership of another account's findings. Keep local removal, ZIP
export and the purge of cloud data before deleting a Clerk account distinct. See
[findings ownership and deletion](USER_DATA_PERSISTENCE.md). Optional analytics uses a
separate consent decision for each active scope. Signing in does not grant consent.

## Which backend a build talks to

The Clerk instance and the findings Worker are **one choice**, not two. Each Worker pins exactly
one Clerk issuer (`cloudflare/findings-worker/wrangler.jsonc`), so a build that signs in against
one instance and uploads to the other is refused with a 401 on every request.

That choice is `AIA_BACKEND_ENVIRONMENT`, a build setting on the MLBrowser target. It reaches the
app twice from the same source: as a Swift compilation condition (`BackendEnvironment.configured`,
non-optional, an invalid value is a compile error) and as an `Info.plist` string that build
artifacts can be asserted about from shell. `ClerkAuthProvider.publishableKey` and
`FindingsCloudEndpoint.baseURL` read it and nothing else.

| Build path | Value |
|-|-|
| Xcode, Debug | `development` — staging Worker, `pk_test_` Clerk |
| Xcode / Xcode Cloud, Release | `production`, asserted on the archive in `ci_post_xcodebuild.sh` |
| `scripts/deliver.sh` | `production` unless `--execution-environment development`; uploading a non-production build additionally needs `--allow-staging-upload` |
| Debug build, at runtime | either, via the `#if DEBUG` picker in `SignInSheet` — and the app wears a red `PRODUCTION` banner for the whole session while it is |

The compilation condition alone is not a sufficient guard. `SWIFT_ACTIVE_COMPILATION_CONDITIONS`
is a whitespace-separated **list**, so `AIA_BACKEND_ENVIRONMENT="development production"` still
defines `AIA_BACKEND_ENV_development` and compiles clean. The "Validate build parameters" run
script phase does the exact-string comparison that catches that; both guards are needed.

Two settings, one string: the target-level `SWIFT_ACTIVE_COMPILATION_CONDITIONS` **must** keep its
`$(inherited)`. The project-level Debug value is `DEBUG` with no `$(inherited)` of its own, so
dropping it removes `DEBUG` from the app module — taking `MockAuthProvider`, every `UI_TESTING`
run, `DataController`'s mapping-model choice  with it, while
compiling clean. `BackendEnvironmentTests.test_debugFlagSurvivesTheCompilationConditionChange` is
the tripwire.

There is no runtime fallback, deliberately: falling back to `development` is how cloud sync was
dead for every App-Store-classified build in 1.0.8 build 1005, and falling back to `production`
would put test findings in real users' bucket.

**TestFlight runs against production.** A TestFlight build is a release candidate, and under the
previous policy the archive promoted to the App Store had never had its production path exercised
by anyone. `--execution-environment development` is the release valve for heavy test cycles.

Distribution-channel inference (`AppEnvironment.distributionChannel`) does **not** decide this and
must not be reintroduced into it. It cannot be trusted for the purpose: an iOS-app-on-Mac install
has no receipt at that path, and an iPhone restored from backup has none until
`SKReceiptRefreshRequest` completes. It still decides other things — Settings' debug section,
Sentry sampling, and (pre-existing, load-bearing, out of scope here)
`DataController`'s mapping-model inference and its destructive store-recovery gate.

## Signing in without the UI (Debug only, AIA-0974)

Headless mode (`specification/HEADLESS.md`) has no Clerk `AuthView` to present, so it signs in
through Clerk's own API instead. That surface is compiled only into Debug builds; a Release build's
`AuthProviding` is exactly what it was.

- `AuthProviding.signIn(emailAddress:code:)` is a `#if DEBUG` requirement with **no default
  implementation**, so a conformer whose signature drifts fails to compile instead of silently
  inheriting a stub.
- `ClerkAuthProvider` signs in with the email code (`Clerk.shared.auth.signInWithEmailCode`, then
  `verifyCode`). For an address Clerk does not know (`form_identifier_not_found`) it signs up first,
  the two paths `AuthView` takes. The development instance requires first name, last name and a
  password at sign-up. The password is random, never stored or logged, and never used again: every
  later sign-in uses the email code. The method returns only once Clerk reports a signed-in user.
- Only **Clerk test addresses** at the reserved domain are accepted, `<name>+clerk_test@example.com`
  (`ClerkTestAddress`), and only while the build points at the **development** backend. Both checks
  run before any request, so automation cannot sign in to a real account or touch production. In
  test mode Clerk sends no email to these addresses and accepts the fixed code `424242`
  ([Clerk docs](https://clerk.com/docs/guides/development/testing/test-emails-and-phones)). The
  domain is pinned because the subaddress alone protects only while test mode stays on: with it
  off, `jane+clerk_test@gmail.com` would get a real code in jane@gmail.com's inbox.
- `MockAuthProvider.signIn` throws rather than pretending. A Debug build without Clerk keys falls
  back to the mock, and a mock that "signed in" would let a headless run pass a sign-in scenario
  without ever reaching Clerk.
- `AuthState.signIn` calls the provider, then `refresh()` — what `SignInSheet` runs when Clerk's
  sheet closes — so the gate, the account identity and the consent scope move exactly as they do
  after a sign-in in the app. Sign-out is the existing `AuthState.signOut()`.
- `AuthState.isProviderSignedIn` (Debug) reports whether Clerk itself still holds a user. It can
  differ from the gate after a sign-out whose server call failed, because `signOut()` publishes
  `.signedOut` regardless; headless scenarios read it to prove the session really ended.

Headless mode does not mount `ClerkSessionWatcher`, which is a view. A session revoked on the
server while a headless run is signed in is therefore noticed at the next foreground re-validation
(`AppRuntime`), not immediately.
