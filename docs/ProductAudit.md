# Anagram Arena audit - December 20, 2026

> Historical audit of the prerelease Game Center and CloudKit implementation.
> For the current Hono/D1 design and release checks, see the
> [specification](../SPEC.md) and [device checklist](DeviceTesting.md).

**Decision:** keep the game small. Protect immediate input and reliable friend
results before adding more ways to play. The most useful next addition is a
way to compare like rounds, not another total. Use a small, supervised
two-phone test before inviting a wider group.

## Evidence and fixes

Inspected the spec, design guide and reference images, device plan, engine,
views, persistence, sync, transports and tests. Xcode 27.3, iOS 27.3, SE
(3rd generation) and 18 Pro Max: the original scheme passed 111 tests
(244 parameterized/device runs). XCUITest exercised onboarding, returning
from background, settings, signed-out access, setup, expiry, scoring, Answers,
same-board practice, new boards, replay controls, filters and bookmarks.
Reviewed captured screens on both sizes. Multiplayer, populated and failure
states also used hosted SwiftUI fixtures, not real matches. Checked the
generated indexes (17,058 / 27,555 keys; maxima 112,800 / 290,700).
After the fixes, reran all app tests and the filtered-history and timed-round
UI tests on both phones: 104 tests, 230 runs, no failures or skips. Inspected
the pending public result, filtered history and finished replay from that run.
The other ten UI tests ran on the baseline only. No production schema,
distribution archive, real peer or external TestFlight session was tested.

| Fixed | Evidence before change | Verification |
| --- | --- | --- |
| Acknowledged result could be sent again | Injecting a pre-pass snapshot after recovery produced four writes instead of three for both old and current quality encodings. This affects the GameKit-only merge, not the independent protocol. | `TurnTests` now requires exactly one result pass and a waiting result after a stale read. |
| Duplicate game at a History page boundary | With 41 completed games, load 40, archive a newer unplayed decline, load the next page: 42 rows, 41 unique. The decline counted toward the offset but not the revision. | `TabStateTests` checks uniqueness after refreshing the prefix. A decline can now invalidate a report cache; it still never counts as a game. |
| Impossible replay accepted | A short submission before expiry or a timed end with unsubmitted tiles passed validation. | `ReplayTests` rejects both, keeps a real short auto-submit and preserves the underlying result. |
| Public outbox mislabeled | Home grouped a locally saved public round under Waiting for Opponent before GameKit acknowledged it. | Hosted [pending public result](design/public-pending.png) shows Pending Submissions. No transport or badge change. |
| Missing privacy manifest | Direct `UserDefaults` use with no app manifest. | Linted the manifest and inspected the Release simulator bundle for `CA92.1`. See [Apple's required reasons](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api). |

## UX priorities

1. **P1, S / low: distinguish saving from sending.** In the compact offline
   challenge render, the generic retry line appears above Ready to Play and
   the pending row is partly below the fold. Name the affected match and
   explain the next step at the point of failure. Do not add blocking alerts.
   The reserved preview and the separate Accept/Start actions are worth keeping.
2. **P1, S / low: explain the sample.** In the SE capture, 124 qualifying
   games were plotted across a few days. Scores within a session collapse
   into nearly vertical lines; connecting across idle days suggests a trend
   with no samples. Show the last 20 games by game index as an option, retain
   date filtering and show actual date on selection. Explain the quarter-time
   rule, selected versus actual quality and why a pending result counts.
3. **P1, M / medium: accessible play.** Touch areas include gutters; the
   engine rechecks occupancy on touch-down, and Submit responds to logical
   state rather than flight completion. VoiceOver gets labelled live slots
   and the actual score. In replay the artwork is accessibility-hidden and
   there are no slot targets, so provide a read-only word/bank summary on
   pause or seek. Test a single masked verdict announcement, not per-frame
   announcements. Fixed fonts, some sub-44pt actions and full tile movement
   under Reduce Motion merit an accessibility pass. Scale explanatory text
   first, not the board geometry. No VoiceOver or physical latency claim.
4. **P2, S / low: reduce first-session friction.** Welcome, hints and the
   five quality rows fit the SE; the lesson lets the player experiment.
   Signed-out Play Online leads to a sign-in screen, not play. Settings'
   Game Center sign-in switches to Friends before showing the actual
   sign-in button. Label that destination honestly or invoke the existing
   sign-in action directly. Use "Play separately" and "Play live" help
   before choosing a friend mode; surface the iCloud prerequisite there.
5. **P2, S / low: improve review navigation.** The SE scored capture shows
   part of the initial letter row under the fixed actions. Results uses
   nested vertical lists and hides the outer scroll indicator. Add a scroll
   cue or show the indicator before rearranging the screen. On large phones
   the clock, fixed controls and two rows have ample separation. Preserve
   the short input path, score hierarchy and no running list. During expiry
   the two-letter invalid message was visible below the locked key. Check
   dense back-to-back messages with thumbs; automated taps are too slow.
6. **P2, S / low: clarify replay.** The partial render identifies the missing
   side and retains both curves. The full dual view fits, but the shared
   slider has no event markers, and time left is scheduled game time even
   when the tape ends in an early forfeit. Label this distinction. Sound
   follows the first available track, not both; explain rather than mixing
   conflicting cues. Avoid a second timeline.

## What to verify before distribution

P0 means a gate for the relevant build, not a claim that Apple rejected it.
Effort is relative: S is a local change/check, M crosses screens or devices,
L needs protocol, migration or sustained testing. Risk is the cost of getting
the change wrong.

| Priority | Evidence and consequence | Next action | Effort / risk |
| --- | --- | --- | --- |
| P0 | Simulators cannot prove that a player can leave after sending and their friend can still finish. Private restore and public delivery are different services. | Run the device matrix below, then repeat a cross-account challenge in an internal TestFlight build. | M / high |
| P0 | `project.xcproj` targets iOS 27.3 and device families 1 and 2. iPad includes landscape; the game is designed around portrait phone height. Phone captures say nothing about short multitasking windows. | Check friends' OS versions. Decide whether to support iPad before first release. If yes, test setup, two boards, keyboard, rotation and resizing; otherwise explicitly choose phone-only. Do not lower deployment without availability checks. | M / medium |
| P0 | A Release simulator build is not a signed device archive. Development entitlements and `ITSAppUsesNonExemptEncryption = NO` are not evidence of distribution configuration or export eligibility. | Validate the distribution archive, capabilities, version/build, production schema and Game Center compatibility. Review export answers for the actual CryptoKit use; do not flip the flag by guesswork. | M / high |
| P0 | App-only defaults now have a required-reason entry. That does not answer App Store privacy questions. | Review Xcode privacy report, gameplay/history, identifiers, private sync, transient public records and retention. Provide an accessible privacy policy in-app and in store metadata, support contact, accurate disclosures and age rating; confirm distribution rights for supplied vocabulary and artwork. | M / high |
| P0 | External testers need a processed build and beta review where required. | Supply beta notes, feedback contact, review instructions for solo and two accounts, prerequisites and known limits. For release also supply matching device screenshots, description and reviewer access. | S / low |

## Reliability and engineering

- **Independent friend games (code and injected transports).** `Turns` serializes
  actions per ID. `IndependentTurns` persists a token before reservation, reads
  again before opening the board, and separates saving a pair from ending the
  Game Center match. The host publishes through CloudKit; the guest saves or
  passes through GameKit. Keep this distinction. Receiving a comparison does
  not prove the official result or creator-owned cleanup completed. A lost
  reserving phone can strand a game; absent owners can leave public records.
  Prefer explaining this limit over a timeout that grants a second attempt.
- **P1, M / high: service races.** A guest can read an open host slot just
  before the host reserves it. A pass instead of an in-place save could
  produce an extra system alert. This is a timing risk, not an observed duplicate
  notification. Test delayed guest submission against host Start. Check both
  attempts, one comparison, no premature details and the actual push text.
  Public and legacy claims still lack atomic cross-device reservation.
- **P1, M / medium: stale or blocked sync.** `CloudKitHistory.fetch` decodes
  an entire page before returning it. A persistently invalid required record
  throws before cursor advancement and uploads. This is safer than silently
  skipping data, but one bad record can stall unrelated saves. Inject a bad
  required summary between two good ones and a dirty local bookmark. Verify
  local play continues, no cursor skip, then repair the fixture and verify
  convergence. Distinguish incompatible data from transient connectivity;
  avoid exposing raw account or record details in Settings.
- **P1, S / low: recovery feedback.** Home picks the first dictionary value
  from `matchNotes` and retries all games. Results has a refresh icon but
  does not surface the associated failure reason. With two challenges this
  can leave the player guessing which failed. Put the hint and busy/retry
  state next to the affected row/result; reserve a global note for a service
  outage. Explain that pending delivery needs the app open. Keep solo usable.
- **P2, M / low: measure before refactoring.** `Arena.play` saves the start
  receipt before creating a solo clock, correctly. `ContentView` observes
  every store revision and reloads Home rows even during play. `Online.sync`
  visits listed IDs serially; updates can trigger more reads. Bookmarking
  invalidates Career, and `CareerView` can compute Performance on Overview.
  `Playback.init` validates and reconstructs tapes synchronously before
  playback. These are code paths, not measured stalls. Profile cold start,
  first key, replay open, and bookmark with 1,000+ summaries, long untimed
  tapes and several active games. Defer invisible reads or coalesce updates
  only where traces justify it. Keep immediate durable saves and per-ID locks.
- Keep the engine, transport seams, summary/detail split and shared board.
  Prefer tests of legal state transitions over introducing another persistence
  layer or service. Use one table of phase, row section, status, available
  actions and badge expectations to catch UI drift across protocols.

## What the statistics mean

`CareerData` deduplicates match IDs, not letter sets. Lifetime includes actual
rounds and elapsed time, including forfeits; unique spellings are counted once.
Performance uses local finish dates and per-round completion ratios. An
accepted personal round can count before the opponent arrives. History pages
read archived rows; an active personal result can therefore affect Career
while still being on Home rather than in History. Explain the difference
before changing the data model.

| Situation | Current behavior and interpretation |
| --- | --- |
| Six vs seven | Per-length averages use eligible board sizes. Letter-length completion pools available spellings; points share uses all earned points. A seven-letter word is worth 3,000; raw cross-size scores are not equivalent. |
| Time | Default setup is a shortcut, not a permanent restriction. All settings combines 30 seconds, custom times and untimed work. Speed pools actual elapsed time. Normalized progression uses scheduled time for timed rounds, actual for untimed. A short forfeit can flatten the curve. |
| Quality | Selected Rich+ is not actual Rich. An Elite draw from Rich+ belongs in the default setup. Legacy presets retain their names but can have different cutoffs. Quality ranks possible points, not difficulty; score percentage alone does not correct for time or familiarity. |
| Forfeit | At 60s, 14,999ms is out and 15,000ms is in for performance; abandoned untimed play is out. A single forfeit still decides W/L but not margins or shares. Double forfeits have no outcome. The competitive forfeit count is for resolved outcomes, not every abandoned game. |
| Comparison | Ties reset streaks and count in the win-rate denominator. Shares average individual nonzero games. Rival word averages qualify each player separately; they can use different samples. Show denominators before interpreting them as head-to-head differences. |
| Repeats | Practice after reading Answers creates a real new game. It can set a best and move a trend. Watching replay cannot. This is consistent with the rules but a poor measure of unseen-board skill. |

## Recommended product experiments, in order

1. **First encounter vs repeat (high value, M / medium).** Offer All / First /
   Repeat in Performance, with sample counts and the existing setup shortcut.
   Determine earliest personal encounter per canonical multiset within the
   profile *before* date, mode and qualification filters. Use start time
   with a stable tie break, not opponent completion. A forfeited exposure
   still matters. Exclude tutorial, previews, invitations and replay; label
   inferred repeats as repeats, not deliberate practice. An older synced
   record can change classification. Preserve lifetime and competitive results.
2. **Small solo repeat window (high value for Elite, S-M / medium).**
   Including ties, current 6/7 pools are 516/827 at Rich+ and just 18/28 at
   Elite. Over ten draws excluding only the immediate previous board, the
   probability of any repeat is about 93%/78% at Elite vs 7%/4% at Rich+
   (`1 - product((N-i)/(N-1), i=1...9)`). Try excluding the last three
   played keys for generated solo boards, uniformly among remaining eligible
   entries. Relax oldest first; never lower quality. Do not penalize rerolls,
   interfere with intentional practice or change multiplayer fairness. This
   changes the sampling contract and needs approval, spec and tests.
3. **Replay as a coaching tool (high value, M / low).** Let a scored word or
   chart step seek just before its submission. Offer next/previous hit and
   a small round recap: longest gap, repeats/invalids, first full-board hit,
   and which opponent-only words accounted for a lead change. Distinguish
   actual score events from potential missed points; never claim a missed
   word would have won a game. Use stored hits even without a tape, and
   preserve masking, local unlock and partial-replay rules.
4. **Compare practice attempts (medium, S-M / low).** After a repeat, show
   newly found and previously found-but-missed words and time to first hit
   versus the last attempt with the same duration and rules. Do not show
   hints during competition. This can reuse existing records and Answers.
5. **Vocabulary collection (medium, M / medium).** Start with a searchable,
   length-filtered list behind Unique discoveries: accepted spellings, first
   found date, count and return to that result. Optionally save a missed
   word from unlocked Answers in a separate list. Preserve masking in rows,
   search and accessibility. Do not expose the whole dictionary, add a
   definition service, daily streaks or a second sync model. Test whether
   friends actually revisit words before building more.

## Physical verification

Use [DeviceTesting.md](DeviceTesting.md) for setup, permissions, protocol
upgrades and detailed cases. Record build, device, environment, timings and
visible states, never private identifiers or tickets.

1. **Touch and access:** small 60 Hz and large high-refresh phones, Release,
   sound/haptics independently, silent switch, Low Power Mode and external
   audio. Alternate thumbs across repeated letters, remove a middle tile,
   shuffle mid-flight, submit and immediately reuse the same tile. Compare
   a screen recording with replay and score, including an expiry submission.
   Check VoiceOver focus after a move, spoken verdicts, larger text, Reduce
   Motion, interruptions, background and return. Profile hitches with
   Instruments, not simulator wall time.
2. **Different Game Center and iCloud accounts:** mutual friends, both play
   orders, simultaneous finish, cold notification and notification during
   play. Take the first phone offline after Result sent. The second must
   compare independently. Repeat offline before delivery; reconnect and
   refresh. Verify one row/outcome, both recordings where available, no
   early reveal, and official completion/cleanup after both return.
3. **Same identities on two phones:** race Start/Start and Start/Decline on
   separate invitations. Only one board should open. Toggle bookmarks and
   different settings offline, reconnect in reverse order, then switch one
   account at a time. Check isolation and convergence, including old history.
4. **Live and public:** test live with clock skew and outages shorter and
   longer than eight seconds; resume past deadline +12s. No clock extension,
   late win or invented score. Test public cancellation, asynchronous join,
   delivery retry and rematch with the actual Game Center participants.
