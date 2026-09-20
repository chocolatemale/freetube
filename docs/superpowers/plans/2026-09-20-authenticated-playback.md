# Authenticated playback repair

**Goal:** Repair cookie-authenticated stream resolution, preserve sessions, commit the reviewed changes and distribute a verified Internal TestFlight build.

**Architecture:** An ephemeral, cookie-jar-free HTTP transport fetches the Safari watch page using a snapshot of Keychain cookies. Parse its current WEB context and player script; carry the current STS and account routing into a WEB player request. Accept only matching, playable responses and safe HLS/muxed URLs. Playback and explicit downloads share NativeStreamService.

**Constraints:** No new dependency; no cookies to Python or disk; no session clearing; no persisted signed URLs; preserve existing in-progress changes. Work on a repair branch in the existing checkout to retain the pending implementation and patched DerivedData.

- [x] Reproduce parser failures with regression tests: blocked response with URLs, mismatched video, unsupported/silent progressive formats.
- [x] Add watch-context parsing and request tests: escaped JSON, current STS, WEB cookie auth, visitor/account routing, script host validation, no stale configuration fallback.
- [x] Implement the ephemeral authenticated resolver, deterministic network-level tests, cancellation and fresh context on each resolution; keep anonymous extraction fallback.
- [x] Run simulator tests and an anonymous live-network smoke test; review the final diff and document pitfalls in AGENTS.md/CLAUDE.md.
- [x] Commit reviewed source and tests; archive/upload with scripts/testflight.sh, verify group association and IN_BETA_TESTING.

## Verification

- Parser red phase: 2 failures (blocked response accepted; video-only format accepted).
- Account routing red phase: brand DATASYNC_ID/header binding failed, then corrected.
- Cookie capture red phase: 7 failed assertions across domain, empty and expired-cookie cases, then corrected.
- Simulator final run: 110 tests, 0 failures; one earlier simulator preflight Busy was recovered by booting and waiting for readiness.
- Offline TestFlight association workflow: 2 tests pass (409 absent membership retries; existing membership remains idempotent).
- Live probe uses production Swift context/request/parser: current WEB 2.20260918.00.00 and STS 20711, player HTTP 200. Anonymous playback is bot-gated on this network. No access to the user's iPhone Keychain session; authenticated media playback is not claimed as device-verified.
- Independent review found and closed login domain/cancellation and TestFlight 409 defects, plus authenticated-first routing and Music audio selection.

## Release

- TestFlight 1.1 (202609200227), build ID `0f86b933-53fc-4a31-9b5f-5b27572d91c6`.
- Archive/export/upload succeeded. Independent App Store Connect GET verified `VALID`, membership in Internal group `6a370cb9-8987-4e1f-920b-688f334e17f2`, and `IN_BETA_TESTING`.
- Prior pending player-layout/caption/version work was preserved in a separate commit; temporary icon previews remain untouched and untracked.
