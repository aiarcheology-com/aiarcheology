# Release Check

What is still owed before a version can be submitted, per release.

**Scope:** the things a build alone cannot settle — App Store Connect metadata, human-eye checks, and
decisions. Engineering work lives in issues; this file is the gate in front of the submit button.

Work through the checks in order. Record the date, build and observed result before marking
a check complete. Leave manual or external checks open until verified on the relevant surface.

---

## Every release: HeadlessKit footprint

A standing item, and the one scripted check in this file: it inspects the archive itself, which no
earlier build or CI run has seen. Added with AIA-1006 (kit 0.2.0); it applies from the first
release that carries HeadlessKit. Wiring it into `deliver.sh` and `ci_post_xcodebuild.sh` is
deferred (AIA-1006's PR).

- [ ] **Both HeadlessKit pins name the same stable release.** Before shipping, replace any
      development revision or prerelease with a stable tag that includes the required automation
      APIs. Use `exact:` in `Tools/Package.swift` and `exactVersion` in Xcode. Resolve all three
      lockfiles and run [the pin checks](HEADLESS.md#where-ml-browser-pins-it).

- [ ] **The archive carries nothing of HeadlessKit.** Since kit 0.2.0 the kit compiles to nothing
      outside Debug; this proves it for the build that ships. To check before anything reaches
      TestFlight, archive without uploading (`./scripts/deliver.sh deliver --export-only`, which
      leaves `build/delivery/MLBrowser.xcarchive`); `deliver` itself re-archives the same ref. For an
      Xcode Cloud build, download its archive; that build has already been uploaded, so there the
      check gates App Store submission only.

      The control is a development-backend Debug build: `./scripts/unittest.sh` leaves one at the
      path below (or under `$DERIVED_DATA_PATH` if you set it). If `Tools` is in
      `swift package edit` mode, `unedit` first, so the script is the pinned kit's.

      ```sh
      swift package --package-path Tools resolve   # checks out the pinned kit, with its script
      Tools/.build/checkouts/HeadlessKit/scripts/check-footprint.sh build/delivery/MLBrowser.xcarchive \
        --control "${DERIVED_DATA_PATH:-.deriveddata}/Build/Products/Debug-iphonesimulator/ML Browser.app" \
        --allow-no-dsym Sentry
      ```

      It must end with `PASS`: 0 kit symbols (read from the archive's dSYMs, since the app is
      stripped), 0 kit module-name strings and 0 endpoint paths (the script counts the kit's own path, since kit 0.3.0) across every Mach-O, with every count
      above 0 in the control. `--allow-no-dsym Sentry` is needed because Sentry ships as a prebuilt,
      stripped binary whose dSYM the archive does not carry; its strings and imports are still
      counted. Never allow the app or our own extensions: `STRIPPED, no dSYM` for them means the
      archive lost a dSYM. The check also prints imported `NWListener` symbols without judging them:
      the app imports 20 through swift-nio-transport-services (AsyncHTTPClient's transport), a
      superset of what the kit would bring, so that count is expected and cannot show the kit.
      Verified on an unsigned local archive of AIA-1006's branch. Record the build number and the
      result here.

---

## Cloud findings — gates for the first release that ships it

Added 2026-08-26 with AIA-741. These are not 1.0.7 items; they gate whichever release first carries
account-backed sync (#713).

`FindingsCloudEndpoint.baseURL(for: .production)` now returns a real URL. Until the Worker behind it
is deployed, that address answers nothing — and the app will *show* the back-up button and fail,
where before it hid the button and stayed quiet. **A release cut before the deploy ships a visibly
broken feature.** That is the trade this file exists to catch.

- [x] `wrangler deploy --env production` has run, and `wrangler deployments list --name
      aia-findings-production` shows it. **Done 2026-08-26** (AIA-741).
- [x] `wrangler d1 migrations apply … --remote` has run for **`0003_revisions.sql`** on **both**
      environments. Re-opened 2026-08-31 after the 2026-08-26 run (which applied `0001` and `0002`
      and closed it honestly); a *third* migration introducing revision-scoped storage is what
      re-opened it. **Done 2026-08-31** — staging first as a rehearsal, then production; both
      ledgers now report `✅ No migrations to apply!`.

      | | before | after |
      |-|-|-|
      | staging | 1 finding, 1 object, **7 fences** | 0, 0, **7 fences**, `global_bytes` 0 |
      | production | 1 finding, 2 objects, **4 fences**, 1 081 707 bytes | 0, 0, **4 fences**, `global_bytes` 0 |

      Deployed after the migration, never before: production Worker version
      `91a55178-ed42-4ef2-b4e2-5c2113209ec5`. Post-deploy probes: `/health` 200, and an
      unauthenticated and a malformed-token request each answer **401, not 500** — which is what
      says the code and the schema agree.

      What this gate is now for, because the first attempt at the change got it wrong: the schema
      arrived as an in-place rewrite of `0001_init.sql`, and wrangler tracks migrations by
      **filename** with no content hash, so a rewritten file is skipped wherever it has already run
      and the deploy fails silently. **Ticking this means a run is confirmed in the ledger, not
      that a file was edited.** Applying `0003` cleared the pre-revision `finding` and
      `object_bytes` rows and preserved `user_state` — see
      `cloudflare/findings-worker/PROVISIONING.md`, which also records that this one-time reset must
      not be repeated once real findings exist.

- [x] `wrangler d1 migrations apply … --remote` has run for **`0004_purge_progress.sql`** on
      **both** environments, **before** the Worker that reads `user_state.purged` is deployed
      (AIA-0842). **Done 2026-09-06.** Staging on 2026-09-05 via `deploy:staging` (version
      `1bdffbc0`, then `6b7ea15c` with #864); its 03:00 UTC sweep confirmed four of the seven
      backfilled fences at 03:01Z and left three pending for the next run, exactly the documented
      budget. Production on 2026-09-06: `0004` applied (ledger `✅ No migrations to apply!`, all
      five fences pending and unstamped), then Worker version `c37ebbe0-b3e7-4707-ac6e-2e6a78adce9d`
      deployed; post-deploy probes: `/health` 200, and three requests without a valid token (a
      bare GET, a malformed bearer token, and a DELETE on `/v1/me/data`) each **401, not 500**. Expected next: production's daily sweep
      confirms four fences on 2026-09-07 and the last one on 2026-09-08, so
      `{"sweep":"incomplete","remaining":N}` falling to 0 over two runs is the success signal.

- [x] **Cloud storage survives the `0003` reset, end to end. Done 2026-09-01.**

      The gate as first written named one finding (`user_3IcffP4r…`, backed up 2026-08-31 04:10
      UTC) and asked whether the client would re-send it after `0003` cleared the row. **That
      subject no longer exists.** The account was deleted on production while testing
      account deletion; `purgeCloudData()` calls `removeEverything()` on that account's ledger
      before the Clerk user goes, and `user_state` now carries its fence (`deleting: 1`). The
      account was re-created and is `user_3IjKB…` — a new id, hence a new
      empty ledger.

      What was verified instead is the property the gate was really for, on production, with a
      production-classified build. Read-only `SELECT`s against `aia-findings-production`:

      | table | 2026-09-01 |
      |-|-|
      | `finding` | 3 rows, all `user_3IjKB…`, newest `modified_at` 2026-08-30T20:57:45Z |
      | `object_bytes` | 6 rows, 293 241 bytes — meta + image for each finding |
      | `counter` | `global_bytes` and `user:user_3IjKB…` both 293 241, consistent |
      | `finding_revision` | 0 rows — correct: it records only clamped future-dated revisions |

      Then a **second device**, signed into the same account, pulled all three back (Vladar, Dfdfd,
      Ferdinand) **with their images rendering**. That is the first read through
      `findings/<user>/<finding>/<revision>/<kind>` since the migration, and the only check row
      counts cannot fake — `object_bytes` records what the Worker was *told* it stored.

      **Not a gate, but not covered either: a client whose ledger says `uploaded` against a server
      that has lost the row.** `FindingsSyncLedger.needsUpload` (`FindingsSyncLedger.swift:94-100`)
      returns false when `localModifiedAt <= confirmed`, and `pull` is cursor-based, so neither half
      notices. It is untestable on that device now — the ledger was purged. Reproduce on
      **staging** (back up a finding, delete its `finding` row, Synchronize) and file what it shows.
      Post-release: it takes an operator deleting server rows, which `0003` says must not happen
      again now that real findings exist.
- [x] `CLERK_WEBHOOK_SECRET` is set for `--env production`. **Done 2026-08-26**, a fresh secret
      distinct from the development one.
- [x] The production Clerk instance has a `user.deleted` webhook pointing at the production Worker,
      and a signed delivery has been seen to return 2xx. **Done 2026-08-26** — the fence row for
      the test subject is in production D1.
- [x] **A development-instance token presented to the production Worker returns 401.**
      **Done 2026-08-26**: 401 on all four probes, and the two instances were shown to publish
      different signing keys (different `kid`, different modulus), so the issuer is genuinely
      enforced rather than incidentally passing.
- [x] The App Store privacy labels match the policy. **Done 2026-08-26** (#731).
- [x] A signed-in user can turn back-up off. **Done 2026-08-26** (#744).
- [x] **The hosted privacy policy at <https://aiarcheology.com/privacy-policy/> matches the in-app
      copy. Done 2026-08-27.** The four passages AIA-0752 changed were applied to the live page and
      verified by fetching the public URL — not the editor — and asserting both that each new
      passage is present and that each stale one is gone. Note what this gate is for: nothing
      publishes this page automatically, and `--check` only proves the two generated copies match
      the app's. It says nothing about what is live.
- [x] **Production verified with more than one account (#747). Done 2026-08-28.** Everything else
      above was proved against staging or with a single subject; this gate closed that gap by
      showing that two real accounts on production cannot see each other's findings.
- [x] **Manual acceptance on real devices (#732). Done 2026-09-01.** Every box in that pass is
      ticked, on real devices against production. Two findings were accepted rather than fixed and
      are recorded on the issue, not here, because neither gates a release: the storage band reads
      "97% full" while already refusing every upload, and an offline edit conflict resolves
      last-write-wins with the losing edit disappearing silently.

      One caveat worth carrying: **#816 changed this flow after the pass ran.** The purge → verify →
      delete ordering is untouched, but a failed deletion now shows one of three stage-specific
      messages that the pass never saw. What was accepted here is the behaviour, not that copy.

## 1.0.9 and later — free app follow-up

- [ ] **Follow up on the free-app transition in [#957](https://github.com/aiarcheology-com/aiarcheology/issues/957).**
      The owner reported the switch on 2026-10-08. Keep older builds free using the
      [existing remote settings](FEATUREFLAGS.md#compatibility-with-older-installs).
      Verify fresh install, relaunch after sync, and upgrade from a previous access window
      on shipped devices. Record build numbers and observed onboarding, Settings, support
      categories and account deletion copy. In App Store Connect, check Subscriptions →
      `com.aiarcheology.premium.monthly` → Availability. Keep that legacy subscription
      removed from sale and the free app available.
- [ ] Check the actual store description, screenshots and review notes for all locales.
      Remove instructions for buying or managing a subscription. Preserve working reviewer
      access to account-backed features. Track publication and manual evidence separately.
- [ ] Compare the [hosted policy](https://aiarcheology.com/privacy-policy/) with the bundled
      policy after publication. Run `python3 scripts/privacy_policy_hosted.py --check` for
      source consistency. This command cannot verify the live site.

- [x] **Disable the old Sentry client key — owner-confirmed 2026-10-24.** The DSN that reached
      public commit `2d0d3638` (removed in `8738cc7e`) was rotated during AIA-0898. The owner
      confirmed that the historical client key was disabled; see #906, C1. This records that
      confirmation, not an independent Sentry API or live-ingest recheck. Older builds using
      that key can no longer report through it.

      A replacement key was issued during rotation. Before relying on crash reporting for a
      shipping build, verify its resolved replacement DSN without publishing the value. This
      retirement record does not independently verify 1Password, Xcode Cloud, or shipped-binary
      key delivery. See [.github/SECURITY.md](../.github/SECURITY.md).

## Earlier submissions

The 1.0.7 and 1.0.8 submission records are in Git history. Their purchase setup and review
instructions are retired. For new submissions verify optional sign-in, review account access,
data deletion, privacy links, and the current screenshots on all supported device families.
