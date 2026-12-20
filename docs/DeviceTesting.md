# Anagram Arena: Apple services and two-device checks

The simulator suites exercise actual local play and persistence, plus injected
turn, live and cloud transports. They do not establish that Apple's services,
signing, invitations or notifications work on a device. Use development builds
and test accounts for the checks below.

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
3. Associate `iCloud.com.chrisvoon.AnagramArena` with the App ID. In CloudKit
   Console, check the development schema: the private database uses custom
   zones and `ArenaArchive` records with `payload` (Bytes) and `attachment`
   (Asset). The app reads zone changes and saves by record ID; it does not
   query a public leaderboard or require a custom push provider.
4. Before a distribution test, separately verify the intended provisioning
   profile, CloudKit environment, push environment and production schema.
   TestFlight uses production CloudKit. Deploy the schema only as an
   intentional release step. No account setup or schema deployment is performed
   by the repository's tests.

## Two phones

- [ ] **First launch.** Learn on one device and skip on the other. Background
  the lesson with a tile selected, return and finish it. Check that Settings >
  How to Play starts fresh, relaunch goes to Home and neither history nor
  Career changes on either device. Verify that Game Center sign-in leaves
  the lesson in place but opening a turn or accepting a live invitation
  takes you to the preview or lobby.
- [ ] **Two-thumb play.** On both sizes, select and return repeated letters,
  clear, shuffle mid-word and submit consecutive words before the tiles settle.
  Check the next tap is accepted immediately. Try Sound and Haptics separately,
  silent mode, and a pending word when the clock reaches zero.
- [ ] **Access and privacy.** Start signed out. Play Solo Practice offline,
  bookmark it, relaunch and open Answers and Watch replay. Sign in and check
  that guest games stay separate. Deny friend access once, verify the recovery
  guidance, then grant it. Check nicknames, avatars, search and friend profiles.
- [ ] **Early invitation.** A sends B a customized asynchronous challenge.
  Before A plays, open the invitation on B, including from a cold launch.
  Confirm the size, duration and rounded maximum, but no tiles or running clock.
  Decline it. Refresh both phones: no competitive result or attempt.
- [ ] **Two outstanding games.** Send two more to B. Accept one, then decline
  before starting. On the other, B plays first. Confirm immediate local results,
  answers and replay without A's score. A opens the turn notification, waits
  on the preview, then starts. Compare the initial tile positions in replay,
  outcomes, scores, word lists, time-aligned charts and head-to-head history.
  Rematch: same settings, different board.
- [ ] **Ambiguous submission.** Disconnect after a turn has started, finish
  offline and relaunch. Restore connectivity, return to Home and pull to refresh.
  Verify one result and one turn pass. Repeat with an intentional forfeit, and
  with the app interrupted mid-round. There should be no second attempt. Also
  leave the app idle in the foreground after reconnecting: the queued result
  should retry without a manual refresh.
- [ ] **Notification routing.** Open one of two similar challenges from a
  notification. Compare opponent, time and settings with the intended game.
  Try another notification during play and verify it waits until Home. Switch
  Game Center accounts before opening an old notification: the other account's
  preview, answers and results must not appear.
- [ ] **Public.** Cancel before joining. Then join with A, play and leave the
  match waiting. Join with B later. Check 7 letters, 60 seconds, Rich+ (top 3%),
  no decline after commitment and no letters before Start. Game Center may
  pair a different tester; do not assume that these two requests will match.
- [ ] **Quality upgrade.** Start public and friend turns on the previous build,
  then update one device. Finish both without changing the original labels or
  boards. Check that new public searches do not pair with the previous build.
  For new friend invitations update both clients. Check slider haptics when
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

- Game Center controls notification timing, account permissions, automatching
  and availability of old matches for public rematches. A friend invitation
  passes a setup turn; the challenger waits for the recipient. Starting
  requires an online claim. A claim interrupted before play can be retried
  on the claiming device. GameKit does not offer an atomic cross-device lock;
  also test simultaneous starts on two devices signed in as the same player.
- Normal backgrounding saves the actual round. If the OS kills the process
  before the final save, only a start receipt may survive. Recovery forfeits
  that attempt rather than inventing events. A live peer that never receives
  a final cannot recover it from Game Center later.
- An oversized or unverifiable recording may be unavailable on one side.
  Verify that valid results and the other recording remain usable. Archives
  sync while the app is active, not as a guaranteed background service.
