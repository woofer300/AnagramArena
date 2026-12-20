# Anagram Arena: Apple services and two-device checks

The simulator suites exercise actual local play and persistence, plus injected
GameKit and CloudKit transports. They do not establish that Apple's services,
signing, invitations or notifications work on a device. Use development builds
and test accounts for the checks below. Do not deploy a production schema for
these checks.

## Simulator baseline

Run from the project root with two available simulator destinations. Use
`xcrun simctl list devices available` to find the names on this Mac.

```sh
python3 Scripts/generate_boards.py --check
xcodebuild test -project AnagramArena.xcodeproj -scheme AnagramArena \
  -destination 'platform=iOS Simulator,name=Anagram Arena SE,OS=27.3' \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max,OS=27.3' \
  -parallel-testing-enabled NO
```

Use signed-out simulators. The UI tests play real solo rounds and change
preferences in the simulator's app container. Inspect the attachments in
Xcode's test report against the [design references](../DESIGN.md). Swift
Testing runs the game, persistence and injected multiplayer suites; XCTest
drives the app through XCUITest. Neither simulates two physical thumbs.

For the friend protocol alone, add `-only-testing:AnagramArenaTests/ChallengeTests`
`-only-testing:AnagramArenaTests/IndependentTurnTests`
`-only-testing:AnagramArenaTests/TurnTests` and
`-only-testing:AnagramArenaTests/CloudTests` to the test command. These tests
inject conflicting reservations, disconnected players, stale reads, lost
replies after successful writes, interrupted rounds, failed completion and
cleanup, and private archive races. No Game Center invitations are sent.

To see first launch again without clearing a simulator's history, launch with
`-onboardingComplete NO`. Remove that argument before checking that a skip
or completion persists. Use Settings > How to Play for a fresh board lesson
without the welcome screen.

## Before testing

1. In Xcode, select the existing app target and team. Keep bundle ID
   `com.chrisvoon.AnagramArena` and use a compatible OS (the project currently
   targets iOS 27.3). Check the App ID, signing profile and app capabilities for
   **Game Center**, **iCloud / CloudKit** and **Push Notifications**. The
   friends usage string is `NSGKFriendListUsageDescription`. Check the signed
   device build, not just the simulator's generated entitlements.
2. In App Store Connect, enable Game Center for this app and version. Check
   multiplayer compatibility between the test builds. Use two different Game
   Center accounts, A and B, who are mutual friends. Allow multiplayer, friend
   list sharing and Game Center notifications. No ranking, leaderboards,
   custom matchmaking rules or server keys are required.
3. Associate `iCloud.com.chrisvoon.AnagramArena` with the App ID. Sign in to
   iCloud on both phones with **different** test accounts for the cross-user
   tests. Both need access to the development environment. Verify
   `com.apple.developer.icloud-container-identifiers`,
   `com.apple.developer.icloud-services` (CloudKit) and the resolved
   `com.apple.developer.icloud-container-environment` on the signed products.
   Both must target the same container and **Development** environment.
4. In CloudKit Console select that container and **Development**. Verify
   the following schema and roles, not just whether a record was created:

   | Database | Record type | Fields and access |
   | --- | --- | --- |
   | Private custom zones | `ArenaArchive` (unchanged) | `payload` (Bytes), `attachment` (Asset). Owner's history and settings only. |
   | Public default zone | `ArenaChallenge` (new) | `sealed` (Bytes). Authenticated users (`_icloud`): create and read. Creator (`_creator`): read and write, including delete. No general authenticated write or world access. |

   Do not grant public access to `ArenaArchive`. No custom query, sort or
   search index is needed: the app fetches individual records by ID. Do not
   enable CloudKit field encryption for `sealed`; the app encrypts it before
   upload. No CloudKit subscription, share link, web API key or push provider
   is needed. Game Center handles invitation notifications.
5. Development and production have separate records and schemas. Do not mix
   a development build with TestFlight (production CloudKit) for a challenge.
   Do not copy records across environments or fall back to another database
   on a missing record. A future distribution build requires a separate
   production schema deployment and verification of permissions, signing,
   push environment, multiplayer compatibility and the app's privacy and
   encryption declarations. The tests perform none of those operations.

## Independent challenges

Use two current builds. Pull down on Home or use Refresh result to bypass
the two-minute foreground retry interval. **Delivery pending** is a local
save, not a promise of background delivery. Wait for **Result sent** or a
comparison before taking the submitting phone offline, except when testing
the outbox. Record both builds, environment, relative timings, notifications
and the visible states. Do not log tickets, decrypted payloads or account IDs.

- [ ] **Challenger first, before acceptance.** With B's app closed, A sends a
  six-letter, 30-second challenge. Check that A sees **Start round** and
  B gets an invitation without A having to play first. Do not accept on B.
  A plays, scores a word and waits for **Result sent**. Force-quit A and put
  that phone offline. Only now open the invitation on B, including from cold
  launch. Check the settings, rounded maximum and no letters, score, words,
  answers, replay or running clock. Accept if not already accepted by Game
  Center. B starts, plays and gets both results without A returning.
- [ ] **Recipient first.** Before A starts, B accepts, plays and waits for
  **Result sent**. Take B offline. A can still start from Home. Any result
  handoff message must contain no score. Compare after A finishes. Reconnect
  B and refresh both. Check the same board, starting tile positions, opposing
  outcomes, actual scores, word lists and time-aligned replays. Verify exactly
  one Career and head-to-head entry per player. Rematch keeps settings but
  changes the board.
- [ ] **Overlap and official completion.** Start on A, then on B several
  seconds later. Verify independent deadlines. Have B forfeit while A is
  still playing, wait for delivery and quit B. A's clock must not stop and
  no opponent details should appear. After A finishes, both rounds can be
  compared while the Game Center update is pending. Reopen B and refresh
  both. The notice clears without another score submission or extra win.
  Repeat with both finishing as close together as possible and with two
  forfeits (no comparative outcome). No extra reminder or exchange push.
- [ ] **Declines.** Decline an unplayed invitation, then another after A
  has submitted. Also accept and decline before B starts. Repeat while A
  is in play. After refresh, a player who did not play has no history row;
  A's actual round, answers, replay and bookmark survive as **Declined**.
  No win, loss or tie. A decline must not end A's running timer.
- [ ] **Recovery.** Disconnect after Start on each side in separate games,
  finish offline, inspect local results and relaunch. Check **Pending
  Submissions**. Reconnect, once with pull-to-refresh and once by leaving
  the app open. Verify delivery once, including if a response was lost.
  Background mid-round to check preservation of scored words on a forfeit;
  terminate mid-round to check start-receipt recovery, not a second attempt.
  Retry a failed invitation from its saved row, not by sending another.
- [ ] **Simultaneous starts for the same player.** Send two invitations first.
  With the same Game Center and iCloud identities on two devices, tap Start
  simultaneously for A's seat on one game. Repeat for B's accepted seat on
  the other. At most one board opens for each seat. On refresh the other
  device shows **On Another Device**, no badge, Start or Decline. Finish on
  the winner and check that both devices recover one personal result. Race
  B's Start against B's post-acceptance Decline: only one may succeed.
- [ ] **Isolation and service access.** With no iCloud account, confirm that
  sending or starting a new challenge gives actionable guidance, an unaccepted
  invitation can still be declined, and solo play still works. Switch just
  iCloud after reserving or submitting; then switch just Game Center. Neither
  the original result nor a new attempt should be available in the wrong
  account. Restore both original identities and verify delivery resumes.
- [ ] **Record audit.** In the development public database, look up the
  opaque `c-...` IDs by record name (if needed inspect `name` at a breakpoint
  in `CloudKitChallenges.save`). A's record should exist before the setup
  pass, change in place on reservation and submission, and remain readable
  by B after A goes offline. B owns a separate reservation or decline, not
  a second public result. Verify creator metadata and change tags, a single
  opaque Bytes field, and no plaintext game or profile data. Once GameKit has
  ended or declined and **each owner** has reconnected, both temporary records
  should be gone. A private archive restore must still recover saved games.

## Two phones

- [ ] **First launch.** Learn on one device and skip on the other. Background
  the lesson with a tile selected, return and finish it. Check that Settings >
  How to Play starts fresh, relaunch goes to Home and neither history nor
  Career changes on either device. Verify that Game Center sign-in leaves
  the lesson in place but opening a turn or accepting a live invitation
  takes you to the preview or lobby.
- [ ] **Two-thumb play.** On both sizes, select and return repeated letters,
  shuffle mid-word and submit consecutive words before the tiles settle.
  Check the next tap is accepted immediately. Try Sound and Haptics separately,
  silent mode, and a pending word when the clock reaches zero.
- [ ] **Access and privacy.** Start signed out. Play Solo Practice offline,
  bookmark it, relaunch and open Answers and Watch replay. Sign in and check
  that guest games stay separate. Deny friend access once, verify the recovery
  guidance, then grant it. Check nicknames, avatars, search and friend profiles.
- [ ] **Notification routing.** Open one of two similar challenges from a
  notification. Compare opponent, time and settings with the intended game.
  Try another notification during play and verify it waits until Home. Switch
  Game Center accounts before opening an old notification: the other account's
  preview, answers and results must not appear.
- [ ] **Public.** Cancel before joining. Then join with A, play and leave the
  match waiting. Join with B later. Check 7 letters, 60 seconds, Rich+ (top 3%),
  no decline after commitment and no letters before Start. Game Center may
  pair a different tester; do not assume that these two requests will match.
- [ ] **Upgrade.** Queue a public match and a friend setup on a build using
  the earlier turn protocol. Update one device. Finish with the original
  board, labels, turn order and GameKit-only claim. A build that understands
  only seat format 1 must reject new format 2 rather than overwrite it.
  Public group 4 stays separate from group 1. Check slider haptics when
  crossing stops, moving within one stop and with haptics disabled.
- [ ] **Live.** Invite only B. Check that neither the notification nor one
  ready confirmation starts play. Confirm both ready on phones with different
  clock settings. Compare the three-second countdown, first frame, deadline,
  score and word counts. No remote words or tile taps should appear in play.
  Try cancelling before the start, a tie, and a background forfeit.
- [ ] **Loss and recovery.** Briefly interrupt the live link, then restore it
  within eight seconds. The clock must not pause. Also try a longer outage
  through the finish. Verify each phone keeps its own round and never fabricates
  an opponent or a win. A lost delivery receipt is distinct from a missing
  opponent result. Resume a suspended exchange more than twelve seconds after
  the shared round ends. Queued packets must not revise a timed-out result
  or remove a delivery warning.
- [ ] **Private restore.** For this check use the same iCloud **and** Game
  Center accounts on both phones. Sync in Settings. Compare a saved game,
  bookmark, replay, Career totals and preferences. Change different settings
  and the same bookmark offline; reconnect in reverse order and sync both
  again. Confirm convergence without duplication. Switch each account
  independently, verify isolation, then switch back to recover the original.
- [ ] **One attempt across devices.** With both phones signed in as A, start
  a public turn on the first. Refresh Home on the second before the round ends.
  The match should appear under **On Another Device** with no turn badge,
  start or decline action. Finish on the first, refresh on the second and
  check that both show the same personal result and a single Career entry.

## Expected limits

- Game Center controls actual push timing, wording, system acceptance UI,
  permissions and availability. Its [first pass sends the invitation](https://developer.apple.com/documentation/gamekit/starting-turn-based-matches-and-passing-turns-between-players).
  The app sets [no turn timeout](https://developer.apple.com/documentation/gamekit/gkturntimeoutnone)
  and no invitation expiry. The API documents a 90-day maximum for explicit
  timed intervals. Do not infer an infinite notification or service guarantee.
- Only the current participant can save match data or end the match. An
  out-of-turn [exchange](https://developer.apple.com/documentation/gamekit/exchanging-data-between-players-in-turn-based-games)
  can alert the recipient. Limits come from `exchangeDataMaximumSize` and
  `exchangeMaxInitiatedExchangesPerPlayer`, not the match-data budget.
  Explicit exchange timeouts are capped at 90 days. Even
  [GKExchangeTimeoutNone](https://developer.apple.com/documentation/gamekit/gkexchangetimeoutnone)
  does not promise delivery to an unaccepted invitee. The current player must
  merge completed exchanges before advancing the match. No exchange is used
  here. A CloudKit-only submission does not generate a second Game Center
  notification. Reopening or refreshing may be necessary.
- The current participant may have to return for official completion, not for
  the other player to finish or compare. A reservation interrupted before
  play can be retried on the reserving device; it is not leased to a second
  device if the first is lost. GameKit-only public and earlier friend games
  still use their original non-atomic claim. Open challenges have no TTL.
  Cleanup needs the record creator to return; abandoned encrypted records
  can consume the app's public quota. No server performs automatic cleanup.
- CloudKit permissions and authenticated encryption protect submissions from
  unrelated users, not a malicious participant. System metadata and ciphertext
  length are visible to authorized readers. A modified client with the match
  ticket can inspect data early or invent a plausible performance. Validation
  and normal UI gating are not a trusted anti-cheat service.
- Normal backgrounding saves the actual round. If the OS kills the process
  before the final save, only a start receipt may survive. Recovery forfeits
  that attempt rather than inventing events. A live peer that never receives
  a final cannot recover it from Game Center later.
- An oversized or unverifiable recording may be unavailable on one side.
  Verify that valid results and the other recording remain usable. Archives
  sync while the app is active, not as a guaranteed background service.
