# Anagram Arena — V2

Use “Anagram Arena” as the display name. The main success criterion is how it feels to enter several words back-to-back with two thumbs. The player should never have to wait for an animation, sound, or score update to finish.

Use Swift and SwiftUI. Keep game logic independent of rendering. Preserve the existing bundle ID, signing, and test targets. The four modes are Solo Practice, asynchronous friend challenges, asynchronous public automatching and live friend matches. Multiplayer is 1v1. No custom server, registration, ranking or live public pool.

## Data contract

- `MatchPlan` fixes the canonical letters, initial home permutation, mode, configuration, actual percentile, per-length solution counts and point table. `MatchRecord` holds identity, phase, dates, manual bookmark and round summaries. A round can only begin once. Only local submissions unlock answers; opponent details require both results. A double forfeit has no comparative outcome.
- Save a start receipt before playing. Save the final round immediately, not when Results appears. Recover an abandoned start as a forfeit, never a second chance. SwiftData stores indexed, account-scoped summaries separately from answer snapshots and optional replay data. One stable key per match and owner; no history limit. Local persistence must work without iCloud.
- The versioned event tape records monotonic millisecond deltas and opcodes for selecting/returning individual tile IDs, shuffling with home assignments, clearing, submission verdicts and termination. Accepted words retain raw spelling, time and points. Decode against archived answers and scores, not a future dictionary. Validate versions, plan, results and replay independently before use.

## Start a round

- Home provides Play Online, Challenge Friend, Solo Practice, active games and recent results. Hide empty sections; badge invitations and actionable turns. Friends lists searchable, authorized Game Center friends, with native management and challenge actions. Career contains the full chronological history. Settings and the setup shortcuts share persistent sound and haptic preferences. Remember solo settings, with a reset to the default in Settings. Keep tabs off the setup, gameplay and results screens.

- Default to 7 letters, 60 seconds and Exceptional+. Public matches always use these settings. Solo and friend setup offers 6, 7, or 8 letters, 30/60/90/120 seconds and custom positive whole seconds. Untimed practice is solo only.
- Minimum quality: Any / Standard+ / Rich+ / Exceptional+ / Elite select the top 100 / 50 / 15 / 3 / 1 percent of the chosen size. Assign each score the rank of its last tied entry divided by N minus one (zero-based). Classify actual scores at 0 / 50 / 85 / 97 / 99 percent as Sparse / Standard / Rich / Exceptional / Elite. Include all boundary ties, uniformly over unique eligible boards.
- Select a qualifying board before play. Show its actual maximum rounded to the nearest thousand, e.g. “≈51k max score”. Hide letters and solutions. Keep that board stable through view updates, timer changes and Start. Changing board constraints should prepare a fresh qualifying board. Never start the clock while loading.
- Start solo and asynchronous rounds immediately with the board visible and interactive. No pause. Use a monotonic deadline. Stop accepting input at expiry, even if the timer display hasn't refreshed. Provide a Finish action in untimed practice.
- At zero, automatically submit the letters already selected exactly once. One or two letters get the usual "Not in the vocabulary" feedback. An empty selection submits nothing. Leave the locked board visible briefly for final feedback and scoring, then animate into Results.
- Backgrounding during timed play or practice ends the round without submitting the pending letters. Preserve earned points and found words. On return, start the transition to Results immediately, without the timeout delay. Never resume play. Transient inactivity alone does not end a round.

## Game Center and asynchronous play

- Use GameKit's scoped game player ID, nickname and small photo. `GameCenter` owns authentication and event listeners. Prompt for interactive sign-in only on request. Never require it for local practice. Keep guest and player stores separate; close the previous player's views on account change.
- `GameKitTurns` adapts GameKit to `TurnTransport`. `Turns` owns the protocol and uses `MatchStore` for receipts and the outbox. Configure two seats; Quick Play has one unranked group. Confirm joining before calling find. Accept existing public data rather than replacing it with a newly generated board. No decline after public commitment.
- Game Center sends invitations on passing the turn. For friend challenges the sender immediately passes a setup-only turn and the recipient plays **first**. The recipient may decline without a competitive result, including after Game Center accepts but before claiming play. The sender must wait for the recipient's round. Use `GKTurnTimeoutNone`, not an application expiry. This is turn-based, not simultaneous out-of-turn play.
- On launch, foreground, manual refresh and GameKit events reconcile by match ID. Notification taps open details or results, never start the timer. Save a unique turn claim to Game Center and confirm it before exposing the board. Require network connectivity for that preflight. The actual round is local. Player turns have no countdown or pause.
- Persist a finished round before transport. Retry by reloading first, including after ambiguous failures; never replay an already consumed turn. Until both results are confirmed show only the local round and a waiting status. Compare scores unless exactly one player forfeits; in that case the other wins. The second player sets both GameKit outcomes and ends the match. Use a bounded LZFSE envelope, respecting `matchDataMaximumSize`, keeping scores and words ahead of optional tapes.
- Apple service configuration and two-account device behavior must be checked outside the simulator. See Apple's [turn-based lifecycle](https://developer.apple.com/documentation/gamekit/starting-turn-based-matches-and-passing-turns-between-players).

## Live friend play

- Invite one specific friend using `GKMatchmaker`; never fill an empty seat with a stranger. `LiveRoom` owns `GKMatch` and the delegate. Confirm peer ID, session ID, rules, homes and locally solved board. Each person must explicitly signal ready; a notification alone cannot start play.
- Use five monotonic ping/echo samples and the minimum round-trip estimate to map a future timestamp into both local clock domains. Prepare, acknowledge and commit a shared start. Show three seconds of countdown. Late or incompatible negotiation fails rather than using unsynchronized wall clocks. The deadline is based on that target even if the first frame runs late.
- Keep local input independent. The only live progress data is a sequenced cumulative score and word count, with redundant updates. Validate and ignore stale packets. Exchange reliable compressed results and receipts, retrying until confirmed or timed out. Keep peers' final data private until local completion. Use 1,000 bytes for unreliable messages and at most 64,000 for reliable messages (below the 87 KB [GameKit guideline](https://developer.apple.com/library/archive/documentation/NetworkingInternet/Conceptual/GameKit_Guide/Matchmaking/Matchmaking.html)). Drop oversized optional replay data before sacrificing a result.
- An explicit exit or backgrounding in play forfeits the round. A disconnection alone does not award a win: allow eight seconds to reconnect without extending play. Save the actual local round when peer data is missing, with unconfirmed status and no competitive outcome. A failed live session cannot be recovered from Game Center's turn-based service.

## Dictionary and board generation

- Bundle Resources/anagram_arena_words.txt and Resources/slurs.txt. Both are uppercase, one entry per line. Inspect them programmatically without dumping their contents into context. The supplied dictionary is authoritative. No additional spelling rules, network lookups or manual boards.
- Each eligible board is a unique multiset of letters with at least one full-length dictionary solution. Allow repeats. A word can use each tile at most once per submission. All unique constructible dictionary words of length 3 through board size count, including censored words.
- Award 100 / 400 / 1200 / 2000 / 3000 / 4200 points for lengths 3 / 4 / 5 / 6 / 7 / 8 respectively. The board maximum is the sum for every unique solution. This is the sole quality metric.

### Offline index and runtime selection

1. Write and run a reproducible Python 3 standard-library script under Scripts/. Group unique dictionary words by sorted letters, retaining repetitions. Each distinct 6–8 letter key is a board. MASTER, STREAM and TAMERS all give the single board AEMRST.
2. For each board enumerate distinct sorted letter subsets of lengths 3 through N, respecting multiplicity. Sum each subset’s dictionary bucket size times its word score. Count each spelling once even if identical tiles can form it several ways.
3. Generate and bundle Resources/boards_6.csv, boards_7.csv and boards_8.csv. Each row is score,letters with no header, e.g. 55700,ELLNOPS. Sort numerically by score ascending, then alphabetically by key. Include the generated files so normal Xcode builds need no Python. Document how to regenerate when scoring or vocabulary changes.
4. Load each index once as needed. Binary-search for the first score ≥ the threshold, then sample an index uniformly from that position through the end. Include every tie, even at the maximum. Shuffle the chosen letters for display. Never retry random boards until one qualifies.
5. Build a sorted-letter dictionary lookup once off the main thread. Derive answers for the selected board on demand using the same distinct-subset logic. Keep validation in memory and avoid per-tap I/O.

## Gameplay layout and visual direction

Design an original, polished portrait iPhone game. Aim for a modern competitive feel with crisp dimensional tiles, excellent contrast, a restrained palette and clear type hierarchy. Choose a coherent visual style. Avoid faux wood, paper textures, busy backgrounds, decorative avatars and unnecessary panels. Use these spatial relationships as functional requirements.

- Top safe area: shuffle at upper left, a steady, readable MM:SS timer at upper right. Make untimed mode clear.
- Upper middle: a prominent score with a smaller count of unique words found. Use stable-width numerals. Reserve space for floating feedback without shifting the controls or obscuring the letters. No running word list.
- Lower half: a wide, centered Submit button immediately above two closely spaced, aligned horizontal rows. The upper row is the word being built, with one visible slot per board letter. The lower row is the bank. Both rows span nearly the full width, with matching column centers. Keep them comfortably above the home indicator and within thumb reach.
- Fit all 6–8 tiles in one row on compact and large iPhones. Prioritize generous hit areas, tight spacing and legibility. Keep controls stationary throughout play. No scrolling or keyboard in gameplay.

## Input, motion and feedback

- Tap only. Each tile has a stable identity and a distinct randomly assigned bank home, including identical letters. Tap a bank tile to append it to the first open word slot. Its home stays empty. Tap any selected tile to return it home and close the gap by shifting later selected tiles left.
- Clear returns the selection to its existing homes. Shuffle clears the word and reassigns all homes in one simultaneous movement, including selected tiles. Neither changes the underlying letters, timer, or found words.
- Submit is disabled and greyed out for 0–2 letters. At 3+ letters enable it regardless of validity. Only explicit submission or timer expiry evaluates a word. Every submission immediately clears selection and returns tiles home. Only a new valid word scores and increments the count. Duplicates and invalid words have no penalty. Use these exact feedback formats:
  - POLLS (+1200)
  - HOG (Already used)
  - UHOE (Not in the vocabulary)
- Use only slurs.txt for case-insensitive whole-word display masking. Preserve the first letter and replace each remaining letter with an asterisk in floating feedback, results and Answers. Keep the raw word for validation, deduplication and scoring. Never mask individual tiles.
- Update logical state, hit testing, button availability and word count immediately. Tile movement takes 220 ms in either direction, straight-line exponential ease-out. Each frame advance by `1 - pow(0.6, dt * 60)` of the remaining distance, with dt in seconds. Snap at completion. No bounce, rotation or scaling. Move affected tiles together on submit and shuffle. Interrupt in-flight motion from the current visual position. Rapid taps must never drop input, duplicate tiles or let stale completions overwrite state.
- Animate the displayed score using `1 - pow(0.9, dt * 60)` of the remaining difference per frame. Settle exactly on the target. Keep the actual score separate. Float feedback upward and fade over 1 second. Allow overlapping messages and stagger their positions for readability. All animation timing must be frame-rate independent.
- Use short, original or licensed, preloaded sounds. Give selection and return complementary soft clicks, shuffle a quick flutter, valid submissions a satisfying tonal accent that rises with word length, duplicates a muted double tap, and invalid entries a soft low tone. Add a subtle final-seconds cue and a distinct finish sound. Avoid queued audio, harsh buzzers and continuous ticking. Use light haptics and independent sound/haptic toggles. Respect silent mode.

## Results, history and playback

- Show the final score, exact maximum, unique words found, total possible words and percentages of points and words captured. Include the original letters, selected settings, actual quality, date and cumulative score chart. Lists sort by descending word value, then alphabetically. Answers groups the archived full solution list by length, with local Found / Missed filters and, for comparisons, You / Opponent / Both / Missed annotations.
- Show both identities, scores and counts, differential, outcome including forfeits, completion rates and two independently scrollable lists only for resolved matches. Show the actual local results, answers and replay immediately while waiting or if live delivery fails. Never replace missing results with zeros. Rematch with a new board using the same configuration. For public rematches request the same participants through GameKit if the original match is still available.
- New board excludes the previous key. Solo also offers fresh practice on that board under the current rules. Watch replay is strictly read-only. It reconstructs stable tile IDs, homes, selection, submissions, feedback, scoring, timer and end events. Use a common elapsed-time axis even for asynchronous opponents. Stack the two boards vertically.
- Reuse `TileBoard`, `PlayMotion` and the masked feedback layer. `ReplayTrack` checkpoints logical state and in-flight curves every 32 events. Seek by binary search without emitting sound. Support scrubbing, play/pause, five-second jumps, 0.5/1/2/4x playback, mute and a synchronized chart. Make an absent or incompatible recording explicit without hiding the result.
- Keep chronological history, newest first. Page summaries in batches, not replay data. Filter by personal bookmark, mode, opponent, size, duration, actual quality and outcome. Toggle bookmarks directly from rows or results; never automatically bookmark. Reopening a round must not add a game.

## Verification

For 6 / 7 / 8 letters respectively, check 17,058 / 27,555 / 36,549 distinct boards and maximum scores of 112,800 / 290,700 / 729,800. Check sorted order, percentile endpoints, ties and agreement between Python scores and Swift solutions on sampled boards.

Use Swift Testing for the engine. Check repeated tiles, removing a middle tile, shuffling mid-word, rapid resubmission, duplicates, invalid words, masking, timer boundaries, forfeits, and threshold extremes at every size. With the supplied dictionary, POLLENS must yield 93 unique words worth 55,700 points, preview ≈56k, and accept POLLS for 1,200 exactly once. TRIANGLE must yield 435 words worth 446,900 points. Use these as tests, never hardcode results in the app.

Build and run the app. Exercise a short round through results, Answers and replay. Inspect a compact iPhone at 8 letters and a larger iPhone at 7. Verify resources load from the app bundle and controls fit. Report what you actually ran, failures, and anything requiring physical-device playtesting.
