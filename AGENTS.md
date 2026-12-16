# AGENTS.md — FreeTube iOS (chocolatemale fork)

Read `CLAUDE.md` for architecture and the locked stack. This file records the mistakes already
made in this repository so they are not made twice. **When you hit a new one, add it here in the
same commit as the fix.** A fix without the note is half a fix.

Upstreams: `leshkodev/freetube` (origin of the codebase, dormant since 2026-07) →
`Gwal3n/freetube` (`main` + `feature/swiftui-player-container`) → this fork. Remotes `leshkodev`
and `gwal3n` are configured in the local clone.

## Security invariants (see SECURITY-AUDIT.md for the why)

- `SecurityHardening.configureAtLaunch()` must stay the first line of `AppEnvironment.init`.
- Never pass `--no-check-certificates` / `nocheckcertificate` to yt-dlp. TLS works because
  `SSL_CERT_FILE` points at `Resources/cacert.pem`. If HTTPS from Python fails, the bundle is
  missing or stale — refresh it from https://curl.se/ca/cacert.pem and check the `.sha256`.
- Never hand cookies to yt-dlp. It drops the PoT-exempt clients and puts the session on disk.
- `HTTPCookieStorage.shared` is locked to `.never`. Do not "fix" a login problem by re-enabling it;
  YouTubeKit's `URLSession.shared` would write rotated Google session cookies to disk again.
- Log URLs through `SecurityHardening.redactedForLog(_:)`, never `absoluteString`.
- `AppLog` redacts unannotated interpolations. Write `\(value, privacy: .public)` on purpose.
- Diagnostics belong in `Library/Application Support/Logs` (or `tmp/`), never `Documents`
  (`UIFileSharingEnabled` exposes it and it is backed up).
- New third-party hosts need a line in SECURITY-AUDIT.md "Third-party hosts contacted".

## Build / CI pitfalls

- **Xcode 27 license.** `xcodebuild` and even `git` (when `DEVELOPER_DIR` points at Xcode.app)
  refuse to run until `sudo xcodebuild -license accept`. Do not export `DEVELOPER_DIR` in a
  shell you also use for git. Syntax-only checks work without Xcode: `xcrun swiftc -parse file`.
- **Xcode 27 + LNPopupController 4.5.9 cannot build locally out of the box.** The package's
  `Package.swift` derives header search paths from `Context.packageDirectory`, which Xcode 27
  reports differently, so every path comes out as `…/troller/LNPopupController/Private/…` and the
  ObjC target fails with `'LNPopupBarAppearanceChainProxy.h' file not found`. CI (Xcode 26.6) is
  unaffected. Local workaround until upstream fixes it: `chmod u+w` the manifest in
  `DerivedData/…/SourcePackages/checkouts/LNPopupController/Package.swift` and make
  `targetRelativePath` anchor on the `/LNPopupController/LNPopupController/Private` marker
  instead of replacing `packageBase.path`. Re-apply after any package re-resolution.
- **Do not put DerivedData under `/tmp`.** The `/tmp` → `/private/tmp` symlink makes clang see
  two spellings of the same path and header lookups fail. Use the default DerivedData location.
- **Pure-Foundation code can be type-checked and run on macOS** with the CommandLineTools
  `swiftc` (`MusicResponseParser` was developed this way against captured JSON). Anything
  importing SwiftUI/UIKit/PythonKit cannot.
- **Unit tests do run in the simulator** — the Python-iOS xcframework has an
  `ios-arm64_x86_64-simulator` slice. The 2026-09-05 CI failure that led Gwal3n to disable the
  test step was an ordinary compile error, not a linking limitation. Keep `tests.yml` separate
  from the IPA workflow so a red test never blocks an IPA.
- **GitHub Actions YAML `run: |` blocks**: every line, including embedded scripts, must keep the
  block indentation. Write helper scripts to `$RUNNER_TEMP` with an indented heredoc instead of
  `python3 -c '...'` spanning lines. Validate locally with `ruby -ryaml -e 'YAML.load_file(...)'`.
- Xcode's `PBXFileSystemSynchronizedRootGroup` means new files under `FreeTube/FreeTube` and
  `FreeTube/FreeTubeTests` are picked up automatically — including `Resources/*.pem` and
  `Fixtures/*.json`. Do not hand-edit `project.pbxproj` to add files.
- **`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` is on for both targets.** Every class without
  `nonisolated` is implicitly `@MainActor` and gets an *isolated deinit*. On the iOS 26.2 simulator
  under Xcode 27 the back-deploy shim for that deinit
  (`swift_task_deinitOnExecutorMainActorBackDeploy`) double-frees → SIGABRT
  ("pointer being freed was not allocated") the first time such an object is deallocated. The app
  never deallocates its singletons, so only unit tests saw it: `QueueManagerTests` crashed for
  months and Gwal3n disabled the whole test step instead. Model / data classes that tests create
  and drop must be `nonisolated` (as `QueueManager` now is). Diagnose this class of failure from
  the `.ips` frames the tests workflow prints, not by guessing at the test code.
- `HTTPCookieStorage.cookieAcceptPolicy` only governs cookies arriving through URL loading
  (`setCookies(_:for:mainDocumentURL:)`). `setCookie(_:)` bypasses it; a test that used it to
  prove the lockdown was wrong, not the lockdown.

## YouTube / InnerTube pitfalls

- Never auto-wipe Keychain cookies. Home, Music, player, 401, 403,
  `UNAUTHENTICATED`, and `LOGIN_REQUIRED` / "Sign in to confirm you’re not a
  bot" all used to call `handleExpiredSession` and signed the user out while
  official YouTube still worked. Only the Sign out / Reset session buttons may
  clear cookies. `InnerTubeHTTP.sessionError` must stay a no-op.
- Login is complete when SAPISID (or `__Secure-3PAPISID`) plus a SID family
  cookie exist. Do not wait for `LOGIN_INFO`. Google's "new sign-in" email fires
  when the Google password is accepted, which can happen before the YouTube
  bounce mints cookies — poll the ephemeral store; don't read
  `WKWebsiteDataStore.default()`.
- `WEB_REMIX` (YouTube Music) needs an **origin-bound** `SAPISIDHASH` for
  `https://music.youtube.com`; YouTubeKit's `www.youtube.com` hash is rejected. See
  `MusicService.sapisidHash`.
- Anonymous `FEmusic_home` continuation tokens return an empty tab; signed-in ones page. Do not
  treat an empty continuation as an error.
- Search without `params` returns a `musicCardShelfRenderer` plus a run of single-item
  `itemSectionRenderer`s (fold them into one shelf). With a filter it returns one
  `musicShelfRenderer`. Card sub-rows carry `"Song • 5:38"` and imply the card's artist.
- Album track rows have no thumbnail of their own; use the header art. Album tracks come back as
  `MUSIC_VIDEO_TYPE_OMV` (videos), search songs as `MUSIC_VIDEO_TYPE_ATV`.
- `/next` for the radio queue must **not** carry `params: "wAEB8gECKAE%3D"`; with it YouTube
  returns a `musicQueueRenderer` without any `playlistPanelRenderer` (0 items). Send only
  `videoId`, `playlistId: RDAMVM<id>`, `isAudioOnly`.
- `googlevideo` progressive URLs are throttled to ~25 KB/s on one long connection. Download in
  10 MiB `Range` chunks like yt-dlp does (`NativeHLSDownloadService.downloadProgressive`): the
  same 5 MB file went from >40 s (unfinished) to 3.6 s. Never feed a progressive URL to the HLS
  parser — it reads the whole file as text and fails.
- **Captions need the `IOS` client.** `timedtext` URLs from the WEB player response (what
  YouTubeKit's watch-page scrape returns) answer with an empty HTTP 200 unless a PO token is
  attached; the `IOS` client's URLs serve full `fmt=json3` transcripts. `CaptionService` calls
  `/youtubei/v1/player` as IOS directly, without cookies.
- yt-dlp's EJS request must be sent with `"output_preprocessed": false` on iOS 27, otherwise
  JavaScriptCore → Swift → PythonKit hands back an empty string (`PythonJSBridge`).
- PythonKit's single-argument `PythonFunction` receives the argument itself, not a tuple;
  `args[0]` indexes the string and sends one character to the solver.

## Driving the UI without a screen

Debug builds honour launch arguments (`DebugLaunchOptions`), e.g.
`xcrun simctl launch <udid> xyz.freetube.app -FTInitialTab music -FTMusicSurface library`,
`-FTMusicBrowse MPREb_…`, `-FTMusicQuery "daft punk"`, `-FTMusicPlay <videoId>`,
`-FTMusicDownload <videoId>`. Pair with `xcrun simctl io <udid> screenshot` and
`xcrun simctl spawn <udid> log stream --level debug --predicate 'subsystem == "com.leshko.freetube"'`.
Xcode 27 ships no Simulator.app; the GUI is `Xcode.app/Contents/Applications/DeviceHub.app`.

## Product decisions worth knowing

- Bundle ID is `xyz.freetube.app` (this fork's own App Store Connect record; `com.leshko.freetube`
  belongs to upstream and cannot be uploaded from another team). The `os.Logger` subsystem,
  Keychain service and notification names deliberately stay `com.leshko.freetube` — they are
  namespaces, not identities, and changing them would orphan existing installs' Keychain items.
- **TestFlight** uses the paid Individual team `8A52V3MFHD` (same as 一一 / Stanza), API key
  `X3HPUJ2HZ6`, issuer `ea3f9eb6-9efb-4a16-aadb-3d659f3d7553`. App *records* cannot be created
  via the App Store Connect API on this account (403: apps does not allow CREATE) — first-time
  setup is Apps › + › New App in the web UI, bundle ID `xyz.freetube.app`
  (identifier `XDD9Z87KZ2`, App Store Connect app "FreeTuber" / `6812986341`).
  `scripts/testflight.sh` injects signing at archive time; do not commit `DEVELOPMENT_TEAM` into
  `project.pbxproj`. Reuse the LNPopup-patched DerivedData or the archive fails on Xcode 27.
  Do **not** pass the ASC API key to `xcodebuild archive` / `-exportArchive` — that key has no
  cloud Distribution-cert permission and export fails with "Cloud signing permission error".
  Sign with the Xcode-logged-in Apple ID (`-allowProvisioningUpdates` only); use the API key
  solely for `altool --upload-app`. Internal Testing only — external review will not pass a
  YouTube client with downloads.
- **`NSCameraUsageDescription` is required for TestFlight even though FreeTube never
  opens the camera.** Apple's static scan (`ITMS-90683`) sees WebKit / AVFoundation
  camera symbols from the login `WKWebView`. Removing the key (the 2026-09 audit)
  makes the uploaded build unusable. Keep an honest sign-in-page explanation; do not
  restore the upstream "profile picture" lie.

- Home = YouTube's `FEwhat_to_watch` when signed in (`HomeFeedService`, raw InnerTube WEB browse
  with cookies + `www.youtube.com` SAPISIDHASH), local subscription feed when signed out. Anonymous
  `FEwhat_to_watch` returns only a `feedNudgeRenderer`, so there is no anonymous recommendation
  mode — that is YouTube's behaviour, not a bug. The tab's preference key is still
  `showSubscriptionFeedTab` for backward compatibility.

- Settings is a sheet (gear in Library, ⌘,), not a tab: iPhone folds a sixth tab into "More".
- Music playback reuses `PlayerStateManager` with `isAudioOnlySession`; the flag must be passed
  through every internal `load(...)` (next/previous/queue tap) or a song silently becomes video.
- Music downloads are ordinary downloads tagged `DownloadMetadata.audioOnlyFormatID`; they show
  in both Downloads and Music › Library.

## Home / player regression pitfalls (2026-09-17)

- WEB Home now mixes `lockupViewModel` ordinary videos with old `videoRenderer` nodes.
  Supporting only the latter makes a real signed-in Home look like nothing but Shorts.
  Chips may use `continuationCommand` instead of browse params; carry and request that token,
  and never assign every no-params chip the same `all` SwiftUI ID. Filter Shorts on Home.
  Empty filtered pages can still have a valid continuation; keep paging until it ends or repeats.
- Never render playlist or Up Next rows by capturing indices and then subscripting
  `player.queue.items` inside a lazy `ForEach` closure. Music radio → ordinary video shrinks
  that array before SwiftUI finishes the old rows and traps with "Index out of range". Render
  a snapshot of `Video` values.
- Home is the permanent iPhone/iPad root and owns the Search toolbar action; Search is no longer
  a bottom tab. Fullscreen is a fixed 44-point bottom-right player control, not a top-row option.
- A tap that calls `play()` must keep `pendingAutoplay` until the user pauses. KVO `.paused`
  while the item is still buffering, or `AVPlayerViewController` re-binding on popup expand,
  used to flip `isPlaying` false and leave the video sitting on its thumbnail. Call
  `resumePendingAutoplay()` from the player surface, not another tap on the play button.
  Do **not** re-issue `play()` for a pause at natural end or during an in-flight seek:
  that cancels `AVPlayerItemDidPlayToEndTime` auto-advance and makes timeline seeks finish
  with `finished == false`, so neither next-track nor drag-to-resume play. Clear
  `pendingAutoplay` in the end observer, then let `playNext()` / seek-completion start the
  next request. Music queues skip video `/next`; if they run out, refill from radio.
- After every user-facing fix, archive and upload TestFlight Internal (`scripts/testflight.sh`)
  and attach the processed build to group `6a370cb9-8987-4e1f-920b-688f334e17f2`. Do not wait
  to be asked. Current train is `MARKETING_VERSION` `1.1`; `CURRENT_PROJECT_VERSION` is
  the UTC timestamp. Never lower the short version: TestFlight groups by it, and
  `1.0` is older than the already-installed `1.0.20260917`, so pull-to-refresh hides
  the new build. Attach as soon as App Store Connect lists the build, not after
  `VALID`: auto-notify fires once at readiness, and if the Internal group is not on
  the build yet testers get no TestFlight push. The `buildBetaNotifications` API is
  external-only and returns 409 for Internal.
- Home pull-to-refresh must call `home(chipParams:)` again. Replaying a chip
  `continuationCommand` is how chip taps load a filter; doing that on refresh returns the
  same page, so the feed looks unchanged.
- While `pendingAutoplay` is set and load state is still resolving/buffering/downloading, the
  center and mini-player transport control must show a spinner, not Play. The unchanged
  triangle reads as "tap again to start" even though playback was already requested. Keep
  `DownloadProgressOverlay`'s startup spinner only when that chrome is hidden, so the two
  never stack.
- Music (`isAudioOnlySession`) never seeks a stored watch position. People play songs from
  the start; a leftover video resume for the same ID must not jump mid-track.
- Signed-in Library hides the "On this device" rows behind `showLocalLibrarySection`
  (default off). Signed-out Library always shows them — that is the only local history the
  user has.
- The mini-player close X is a leading popup button. Keep the glyph and hit target larger
  than a caption and biased toward the leading edge; a tiny `caption2` mark against the
  thumbnail looks untappable.
- YouTube itag 140 AAC DASH `m4a` often has an empty `stts` atom. AVPlayer then reports
  about twice the song length and plays silence after the real audio. Do not feed that
  progressive file to Music: take the HLS master's default audio media playlist, and if
  a leftover 140 item still arrives, clamp the displayed duration and synthesize natural
  end at the metadata length so auto-next fires at the real last note. Changing cache
  key `native-audioOnly` → `native-audioOnly-v2` is what drops the old doubled URLs.
- Landscape must height-cap the 16:9 player to the viewport (`PlayerSurfaceLayout`).
  Full-width 16:9 on a modern iPhone is taller than the screen; keeping that frame
  and only lifting the timeline crops the bottom of the picture, which is where
  burned-in captions live. Soft `CaptionOverlay` still uses `CaptionOverlayPlacement`
  with the same timeline inset. Do not hide the CC button just because the fetch
  returned no tracks — burned-in subs are not tracks, and a missing button looks
  like the control was removed.
- Icon Composer blanks a thin evenodd outline: the 2026-09-17 YouTube ring compiled to a
  white 120×120 with two dark pixels. Keep one filled path, with `width`/`height` like the
  original mark, and no `fill-rule="evenodd"`. The SVG's `width`/`height` are points on a
  ~1024 canvas, so `1600px` at `scale` `0.62` fills the icon (~2.5% inset). Official YouTube
  padding is ~15% per side / ~70% mark width; keep `scale` `0.45` for this asset.
- Opening a video must not sign the user out. Native StreamKit is anonymous; a
  `LOGIN_REQUIRED` player response is a bot wall. Cookie `/player` (IOS then
  TVHTML5) is the signed-in fallback. Do not resurrect the simply-embedded TV
  client, and do not call `handleExpiredSession` from playback or feed errors.

## Authenticated playback regression (2026-09-20)

- Browser cookies do not authenticate `IOS` `/player` (HTTP 400). Signed-in playback
  must use Safari `WEB` with the current authenticated watch page's context, visitor,
  session index / delegated account and STS, not hardcoded IOS/TV versions. Extract STS
  from that page (or its allowlisted player JS); never guess/pin it. Use `DATASYNC_ID`
  to bind the modern SID authorization hash and route brand accounts when present.
- Public playback loads the watch URL in an off-screen ephemeral WKWebView and
  keeps that page's HLS URL plus `pot`. Do not inject Keychain cookies into it: a
  Google logout leaves a dead session that bot-walls a video the logged-out page
  would play. Stamp `pot` with string surgery, never `URLComponents`. Keep the
  webview opaque and real-sized but off-screen; `alpha≈0` / 1×1 never starts
  `/player`. Do not let that page play: `mediaTypesRequiringUserActionForPlayback = .all`,
  stub `HTMLMediaElement.play` / fullscreen / `window.open`, and call
  `pauseAllMediaPlayback` plus `closeAllMediaPresentations`. Otherwise YouTube's
  preroll and watch player present a system video window on top of FreeTube.
  Remove the webview when the extract finishes. Do not use `WKWebsiteDataStore.default()` or copy cookies onto
  `HTTPCookieStorage.shared`. Cache only after `HLSMediaValidator` loads a media
  playlist. Bump `native-*-v4` when dropping pot-less 403 tickets. Cookie WEB
  stays the fallback. For Music, take the default audio rendition before caching.
- A playable response must be `OK`, match the requested video ID, and supply an HTTPS
  googlevideo URL. Progressive candidates must contain both supported video and audio,
  respect the quality cap, and cannot be cipher-only/adaptive video-only entries.
- Google-only cookies can already contain SAPISID + SID while YouTube is still bouncing.
  `CookieStore.makeHeader` accepts only nonempty, unexpired cookies applicable to
  www.youtube.com at path `/`; never complete login from Google/mobile-only/lookalike
  domains or combine half a YouTube pair with half a Google pair. Cancel login capture on
  dismiss/reset and recheck cancellation after the async cookie snapshot.
- TestFlight group POST 409 is not proof of membership: read the relationship and retry
  until it really exists before claiming distribution. Read membership from
  `/betaGroups/{id}/relationships/builds`; this account rejects the inverse build-side
  endpoint with 403. Verify `IN_BETA_TESTING` separately.
- Getting an HLS master is not playback. `rqh=1` media playlists 403 unless every
  playlist and segment URL carries the `pot` from the official player. Route HLS
  through `PlaybackMediaLoader` / `HLSResourceLoaderDelegate`, keep that delegate
  retained, and give downloads the same headers and the same `pot`. Do not send
  cookies to googlevideo.
