# Anagram Arena visual design

Anagram Arena is a portrait, two-thumb word game. The top of the screen is for
reading; the bottom is for playing. Keep the score easy to glance at, the
letters easy to distinguish and the next tap available while the last one
animates. Submission feedback rises from the word row toward Submit.

[SPEC.md](SPEC.md) defines behavior. This guide describes its visual expression.
Start with the shared tokens and components in [ArenaStyle.swift](apps/ios/AnagramArena/ArenaStyle.swift)
and the screen-specific views linked below. Reuse them rather than copying
colors, drawing a second kind of key or adding a separate animation system.

## Screen references

| [Setup](docs/design/setup.png) | [Timed play](docs/design/play-timed.png) | [Results](docs/design/results.png) | [Answers](docs/design/answers.png) |
| :---: | :---: | :---: | :---: |
| <img src="docs/design/setup.png" width="172" alt="Seven letters, 60 seconds and Top 1,000 selected"> | <img src="docs/design/play-timed.png" width="172" alt="Seven bank tiles and disabled Submit"> | <img src="docs/design/results.png" width="172" alt="Final score, progress bars, scored word and replay actions"> | <img src="docs/design/answers.png" width="172" alt="Missed filter selected with solutions grouped by length"> |

- First launch: [Welcome](docs/design/welcome.png), [first word](docs/design/tutorial.png), [scoring jump](docs/design/tutorial-score.png), [returning a tile](docs/design/tutorial-edit.png) and [board pool and solo start](docs/design/tutorial-complete.png).
- Setup: [Top 50 with sound and haptics off](docs/design/home-maximum.png), [Custom time](docs/design/custom-time.png).
- Play: [Six-letter practice with three tiles selected](docs/design/play-practice.png), [successful submission during score count-up](docs/design/play-feedback.png), [automatic submission at zero](docs/design/play-time-up.png).
- Friend challenges: [setup](docs/design/challenge-setup.png), [invitation sent](docs/design/challenge-sent.png), [incoming invitation](docs/design/challenge-invitation.png), [active games](docs/design/challenge-home.png), [ready to play](docs/design/turn-preview.png) and [reserved on another device](docs/design/reserved-turn.png).
- Challenge results: [delivery pending](docs/design/challenge-pending.png), [result sent](docs/design/waiting-results.png), [both rounds saved](docs/design/challenge-completed.png) and [declined after play](docs/design/challenge-declined.png).
- Live play: [friend setup](docs/design/live-setup.png), [countdown](docs/design/live-countdown.png) and [compact live HUD](docs/design/live-play.png). Setup and play intentionally use a long nickname.
- Results: [No words scored](docs/design/results-empty.png). Answers remains available.
- The [timed round](docs/design/timed-round.png) and [final comparison](docs/design/timed-comparison.png) show the same board before and after STAR is submitted at expiry. Use these renders for the static site.
- Watch: [Finished solo replay](docs/design/replay.png), [two-player replay](docs/design/replay-dual.png), [one available recording](docs/design/replay-partial.png) and [comparison](docs/design/comparison.png).
- Career: [Overview](docs/design/career.png), [performance trends](docs/design/performance.png), [average round](docs/design/progression.png), [history](docs/design/history.png) and [rivalry](docs/design/rivalry.png).
- [Settings](docs/design/settings.png) keeps How to Play near the sound and haptics controls and shows private sync status beside the retry action.

These are full-resolution iOS 27.3 Simulator captures from different rounds.
Setup and play use an iPhone SE (3rd generation). Multiplayer and populated
Career examples include test-only fixtures, not production sessions.
Board contents, scores and clock readings are illustrative.

## Identity and color

The slanted, two-line [Wordmark](apps/ios/AnagramArena/Assets.xcassets/Wordmark.imageset/Wordmark.svg)
and the winged A on the [app icon](apps/ios/AnagramArena/Assets.xcassets/AppIcon.appiconset/Arena.png)
carry the racing motif. Use `Image(.wordmark)` at its original aspect ratio.
Keep ornament behind the wordmark and scores, away from the letters. Avoid
textures, decorative avatars, extra cards and borders around whole sections.

[ContentView](apps/ios/AnagramArena/ContentView.swift) sets dark appearance, ivory
foreground and lime tint. Use `Ink` in code. Hex values are rounded sRGB
references before gradients, opacity or compositing.

| Token | sRGB | Role |
| --- | --- | --- |
| `Ink.deep` | `#08191E` | `ArenaNight` asset, launch background, dark text on light keys, inset fields and Answers |
| `Ink.surface` | `#153539` | Upper backdrop, dark keys, setup sheets and bank outlines |
| `Ink.edge` | `#38595C` | Word slots, slider track, progress tracks and row dividers |
| `Ink.ivory` | `#FFFAEB` | Primary text, bank tiles, selected setup options and filters |
| `Ink.secondary` | `#B0C9C7` | Word count, preview, inactive icons and Missed labels |
| `Ink.lime` | `#CAFA62` | `AccentColor` asset, primary actions, selected letters, points and successful submissions |
| `Ink.mint` | `#6BE8C7` | Secondary actions, Practice, word progress, Found labels and duplicates |
| `Ink.coral` | `#FF9475` | Invalid submissions and the last five seconds |

`ArenaBackdrop` fills the safe areas with a vertical gradient from surface
through deep to `#051317`. A 13% mint glow sits at 50% across and 24% down,
fading over 42% of the height. `TrackLines` draws five faint, 1 pt elliptical
lanes, 11 pt apart, rotated -14 degrees. Both layers ignore touches.

## Typography

Sizes and spacing are in points. Paired values below are **regular / compact**.
Compact means the available `GeometryReader` height is **under 680 pt**, not a
particular device, width or size class.

| SwiftUI style | Use |
| --- | --- |
| `.arena(size)` | Fixed-size Avenir Next Demi Bold. Field units 16, empty-state help 15, answer status 14. |
| `.arenaBold(size)` | Fixed-size Avenir Next Bold. Sheet titles 26 (Custom time 23), list title 22, word count 20, feedback 19, words 18 with 0.8 tracking, setup labels 17, filters 15. |
| `.numerals(size, weight:)` | Rounded system face with monospaced digits, bold by default. Clock 32, time choices 18, pool value 19, row points 17, percentages 16. Use heavy for letter count choices (24) and scores. |
| `ArenaCaption` | Lime uppercase 14 bold, tracking 2. Mirrored pairs of 24 and 16 pt strokes flank Score and Final score. |

Keep scores on one line in fixed-height frames. The live score's type size is
26% of the play width, capped at 110 / 83, with -2 tracking in a 129 / 102 pt
frame. Final score uses 85 / 67 in a 100 / 80 pt frame. Both may shrink to 55%.
The word count also uses monospaced digits. Use SF Symbols for controls,
not emoji or a second display font.

## Components and states

- **KeyFace** layers a vertical gradient over a darker bottom edge. Use continuous rounded corners, a white inner stroke (12% on dark and disabled, 42% on light faces) and a 22% black shadow with radius 2 and y-offset 2.
- **KeyTone** pairs `.dark` with ivory text, `.ivory` and `.lime` with deep text, and `.disabled` with a gray face and gray text. An ivory setup choice means selected; in play, ivory means available and lime means selected.
- **KeyStyle** defaults to a 64 pt high lime key, radius 19, depth 5, bold 23 label. A press moves the label and face down by 65% of the depth without moving adjacent controls. Setup choices use radius 14 and depth 3. Submit and tiles use `KeyFace` with stationary `TapTarget`s instead of a release-driven button press.
- **IconKey** places an 18 pt semibold symbol in a 40 pt translucent deep circle with a fine white rim and a 44 pt square hit area. Off states change both symbol and color. Keep accessible names, On/Off values and selected traits on choices.
- **Board selection** shows the selected pool in lime opposite the heading. Center All, 5,000, 1,000, 250 and 50 below their stops and highlight the selection. Reserve two centered lines under the scale for a dynamic explanation of random selection. Top 1,000 is the default.

## Layout and spacing

Keep content centered within the safe area. `W` is the available width capped
per screen, `H` is the available height. The backdrop extends beyond both.

| Screen | Width cap | Side inset | Top | Bottom |
| --- | ---: | --- | --- | --- |
| Setup | 480 | 6.4% of W | 10 | 24 / 18 |
| Play | 520 | 20 for the top bar, 10 for the board | 16 / 8 | `max(24, 0.067 * H)` |
| Results | 500 | 5.5% of W | 26 / 14 | 22 / 14 |

### [First launch and tutorial](apps/ios/AnagramArena/Play/TutorialView.swift)

- Welcome pairs the wordmark and track lines with four real tile faces. Show CAST, CATS and ACTS once, fading only the changing letters. Keep them still with Reduce Motion. Use one lime Learn to play key and a mint Skip tutorial action.
- Reuse Play's stationary controls and both tile rows. Pair the infinity symbol and Tutorial with Skip in the top bar. Four short strokes mark progress above a mint prompt. Leave `min(90, 0.065 * H)` between the prompt and Submit and let the tutorial score shrink on short screens. A mint outline follows the next suggested tile or control, with a small pointer below bank tiles. These are nonblocking hints, not hit targets.
- Once the player has practiced all four skills, change Skip to Finish and leave the board playable. The completion screen pairs a short tutorial total with flat board pool rows. Emphasize Top 1,000 and its Default label in the middle row, preview the next board without revealing its letters and keep Start solo game and Home together.
- Settings > [How to Play](docs/design/how-to-play.png) reopens the interactive lesson directly.

### [Home](apps/ios/AnagramArena/HomeView.swift), [setup](apps/ios/AnagramArena/SetupView.swift) and sheets

- [Home](docs/design/home.png) places Settings at top right and the signed-in player's profile at top left. Below the wordmark, stack lime online, ivory friend and dark solo keys in that order. Use the native Home / Friends / Career tab bar outside setup, play and results. Reuse flat match rows and monospaced scores, separated by fine dividers. Use neutral SF Symbols for player portraits. Settings shares the sheet treatments.
- Separate **Ready to Play**, **Invitations**, **Pending Submissions**, **Waiting for Opponent** and **On Another Device** on Home. Hide empty sections. Only playable rounds and incoming invitations contribute to the badge. Reserve **Your Turn** for public play. Include seconds on active rows and previews to distinguish similar challenges. Keep the row status at the trailing edge, with no placeholder for a missing score.
- Keep unsent [public results](docs/design/public-pending.png) under **Pending Submissions** alongside friend results. Move a submitted round to **Waiting for Opponent** only after delivery is acknowledged.
- On asynchronous friend setup, explain that both players can play together or at different times above Send invitation. Keep the slider, nickname, timer and board layout shared with the other setup screens. Do not add this requirement to live, public or solo play.
- Keep Back fixed above a centered preview that scrolls if necessary. Show the opponent, size, time, rounded maximum, pool and date, never the letters. A sender sees **Start round** immediately after sending. The recipient sees **Accept challenge** first; accepting replaces that key with Start, not a running timer. Offer Decline until the recipient commits to play. Explain independent timing without showing turn ownership or guessing whether the other player has played.
- Keep the one-attempt and running-clock reminder fully visible in secondary type. A round reserved elsewhere offers **Refresh match**, not Start or Decline. Match-specific connection guidance belongs with the affected challenge, not over gameplay.
- Keep history sync status secondary in Settings: neutral status copy, one compact refresh key, a progress indicator only while syncing. Offline practice needs no dismissal or sign-in.
- In setup, Back sits at top left; sound and haptics sit at top right. Center the wordmark at 60% / 48% of W with the mode just below. For friend matches give the nickname its own mint line below the mode.
- Stack Letters, Time limit and Board selection with 20 / 12 pt gaps. Options are 55 / 49 high with a 9 pt gap between the equal-width 6 and 7 keys and 7 pt gaps for times. The solo infinity choice changes the title to Untimed practice. Custom changes from mint to lime and shows the selected seconds when active.
- Give the slider a full-width 64 pt hit area. Inset the 6 pt track by 16 pt and mark each stop with an 11 pt ring. Fill through the selected stop in lime. Use a 32 pt ivory `KeyFace` thumb with three grip lines, so position is legible without color. Taps and drags snap at the midpoint between ticks. Animate only the track and thumb for 180 ms unless Reduce Motion is on. Announce the selected pool as one adjustable control.
- Disable Start immediately during preparation, but only dim the 68 / 60 pt key and overlay a spinner on the play icon after 200 ms. Keep the label stationary. Omit the trophy and score estimate from slider screens. A load error replaces Start with Try again.
- Custom time uses a surface sheet with a 268 pt detent, drag handle, 24 pt side insets and 18 pt gaps. Focus the number pad in a deep, radius-14 field. Set time stays disabled until the entry is a positive whole number. The setup behind it stays still.

### [Play](apps/ios/AnagramArena/Play/PlayView.swift) and [tile board](apps/ios/AnagramArena/Play/TileBoard.swift)

The 48 pt top bar centers the `MM:SS` clock between equal 58 pt targets: Shuffle on the left and a secondary X on the right.
Practice replaces the clock with a mint infinity label. X finishes practice directly.
Center the score and count between flexible spacers with `min(120, 0.13 * H)`
extra space above Submit. No keyboard, scrolling, running word list or shifting controls.
Timed play uses a native alert with Keep Playing and either End Round (solo) or Forfeit (multiplayer). In live
play reserve 44 pt below the local total for the opponent's name, score and
word count in mint. Use one line when they fit, otherwise center the name
above the two numbers. Keep the tiles and feedback area fixed. The live lobby
uses a centered portrait, settings line and the same track motif for countdown.

Submit is 93% of the board width, 63 / 56 high, with a bold 24 label and
41 / 37 pt stack spacing above the rows. The word row sits directly above the
bank. Every letter has a column in both rows, even when its home is empty.

| Board dimension | Rule |
| --- | --- |
| Column pitch `P` | `(W - 20) / letterCount`; both rows use the same centers |
| Tile width | `P - 4` below 52 pt pitch, otherwise `P - 5` |
| Tile height | `0.68 * P + 34`, capped at 79 / 61 |
| Row pitch | Tile height plus 13 / 10 |
| Face and letter | Radius `min(13, 0.23 * P)`, depth 5; bold uppercase at `min(0.76 * tileWidth, 0.58 * tileHeight)` |

Empty word slots use 31% black, a 1.4 pt edge outline and a short 3 pt
baseline. Empty bank homes use 18% black and a surface outline, no baseline.
Hit areas include the gutters. Only occupied slots expose letter buttons;
moving artwork is hidden from hit testing and accessibility.

### [Results and Answers](apps/ios/AnagramArena/ResultsView.swift)

- Use 18 / 12 pt section gaps. Follow Final score with two 5 pt progress tracks, 15 pt apart. Pair exact totals with right-aligned percentages: lime for points, mint for words.
- Fix the Home / Back, result caption and personal bookmark above scrolling results. Place mint Answers beside **Your words** or **Words found**. Sort by points descending, then alphabetically. With no scored words, center the dashed tile and guidance in the same space.
- Keep New board or Rematch beside Watch replay in a fixed bottom action row. Practice this board is the secondary solo action, not playback. A new board shows a spinner and disables actions while loading.
- A finished friend round first uses the single-player score and progress tracks. Pair the friend's portrait and name with **Delivery pending** for a device-only save or **Result sent** once confirmed. Keep the refresh icon on the right, with Answers, bookmark and Watch replay available. A decline keeps the personal result and replaces the waiting line with **Challenge declined**. Omit refresh and Rematch in that state.
- Replace the personal view with the normal comparison as soon as both results are verified. No extra completion screen, badge or blocking alert.
- For competition, split the standing and word lists evenly. Use lime for the local player's score and solid line, mint for the opponent and dashed line. The score chart and original tile order follow the words. History rows share Home's alignment with an independent bookmark control.
- On [forfeit charts](docs/design/forfeit-charts.png), keep the full timed axis and mark each shortened line with a coral dot and a dashed vertical coral rule. The rule replaces the ivory playhead when they coincide. Use `ReplayTests.timedForfeitsKeepTheChartScaleWithoutExtendingPlayback()` for this reference.
- The [replay countdown](docs/design/replay-forfeit.png) shows time left on the slider, not the chart. At the last recorded result it reads `-00:00` even after an early forfeit.
- [Replay](apps/ios/AnagramArena/Play/ReplayView.swift) puts a single timeline below the score chart. Stack two read-only boards vertically in multiplayer. Give each its own identity, score, word count and feedback lane. Use normal tile faces and the original flight and score curves at playback time, never implicit animations on seek.
- Start replays at 1x with the speaker matching Sound Effects and the center key showing Pause. Show Play when paused or finished. Tap or drag anywhere on the replay chart to move its vertical line and the slider together.
- If only one player has a valid recording, show one board, identify the missing side and preserve the local lime / opponent mint colors. Both scores still belong on the chart. Keep the clock at zero during final timed feedback.
- Answers is a deep sheet with 20 pt side insets and 16 pt stack spacing. All, Missed and Found show counts on 45 pt keys. Default to All. Pin 38 pt length headers, longest first, and return to the top on filter changes.
- Reuse `WordRow`: 48 high with a 1 pt divider and a 61 pt trailing points column. Points are lime in results and ivory in Answers. A mint filled check and **Found**, or a muted open circle and **Missed**, distinguish status without relying on color. Use the masked display word in rows, accessibility labels and feedback, never on tiles.

### Career and friends

- [Signed out](docs/design/friends-signed-out.png), present a native white Sign in with Apple button with short, centered guidance and no requirement to sign in for solo play. Use the standard inset field for choosing a username.
- [Friends](docs/design/friends.png) has one search field, a mint link action and flat groups for incoming requests, friends and sent requests. Keep the primary action visible beside each name. Put removal, blocking and link revocation in overflow menus. A shared link offers Add friend, not an automatic request. Show incoming request count on the Friends tab.
- The profile at the top of Home opens Settings. Provide signed-in notification controls, sign-out and a distinct destructive account deletion confirmation. Signed-out Settings describes local storage without requiring connectivity.

Use the native segmented picker under the Career title. Return to the top
when switching sections. Show cached content or a known empty state immediately,
without flashing a spinner. Reserve Career progress indicators for waits over 250 ms.
Keep Home rows, friend rows and search results in place during refresh. Show
Finding friends only before the first result, never in place of Find your first
opponent, No matches or a populated list.

The [History](docs/design/history-filters.png) and [Performance](docs/design/performance-filters.png)
filter sheets keep the heading and Done key fixed. Use 44 pt minimum rows
with 8 pt gaps. Put the 22 pt side insets inside the full-width scroll view
so the edges of native switches remain visible.

Distinguish the selected board pool from actual board rank in filters and Results. Show rank in solo rows and the selected pool in challenge previews.

Group related measurements with flat rows, thin tracks and disclosure groups,
not a card per value. The lifetime points figure uses the score motif. W/L/T indicators
read from oldest to newest and use text as well as lime, coral and mint.
Score trends are mint with a heavier lime rolling average. In head-to-head
comparisons keep the local player on the left as in Results. Anchor the first
and last chart labels inward so the full date or percentage range stays visible.

## Input and motion

[PlayMotion](apps/ios/AnagramArena/Play/PlayMotion.swift) samples elapsed time with
`ContinuousClock`. `MotionFrames` redraws only the moving layers. Never wait
for a visual or audio completion before accepting the next action.

- **Touch-down:** Each finger acts once on its logical slot. No drag selection. A bank tile moves to the first open word slot, leaving its home empty. Tapping a selected letter returns it and shifts later letters left. Submit is gray for 0-2 letters and lime at 3+, regardless of validity. Submission clears the selection immediately. Shuffle clears it and reassigns all homes together.
- **Tiles:** Move all affected tiles simultaneously in straight lines for 220 ms. Advance by `1 - pow(0.6, dt * 60)` of the remaining distance per frame (`dt` in seconds), then snap to destination. Retarget from the current visual position. No bounce, rotation or scaling.
- **Score:** Update the actual score, accessible value and word count immediately. Animate the displayed number by `1 - pow(0.9, dt * 60)` of the remaining difference. Retarget from the displayed curve and settle exactly when within half a point.
- **Messages:** Start at the center of the word row, above the empty slots but behind moving and selected tiles. Rise with a quadratic ease-out for one second, fading with `1 - progress * progress`, even as the next word is built. Keep the line center at least 21 pt below Submit or Time's up. Use the same full travel distance for every message. Draw newer messages above older ones without repositioning either. Replays use the same motion below each player's totals. Use lime for `POLLS (+1200)`, mint for `HOG (Already used)` and coral for `UHOE (Not in the vocabulary)`.
- **Timing and feel:** Start directly in play. The clock turns coral at five seconds; subtle audio cues occur at three, two and one. [GameAudio](apps/ios/AnagramArena/Play/GameAudio.swift) supplies short preloaded sounds. Pair taps with light impacts and emphasize start, shuffle, scoring and finish. Sound and haptics are independent; sound respects silent mode.

### Ending a round

At `00:00`, lock input and replace Submit with **Time's up** on the same gray
key. Any pending letters return together with the usual submission feedback,
including coral feedback for a one- or two-letter entry. Hold for at least
750 ms and until 150 ms after any message and score animation finish.

Crossfade to Results over 320 ms with ease-in-out timing, keeping the backdrop
fixed. Results rises 16 pt into place; use only the fade with Reduce Motion.
Explicit exits skip the hold. Backgrounding preserves the board and running clock.
On return show the remaining time or normal timeout feedback. If the player
left during the hold, transition to Results immediately.

## Static site

The [Astro landing page](apps/web/src/pages/index.astro) uses the iOS
wordmark, icon, palette, lanes and letter keys. Set headlines in italic
Barlow Condensed ExtraBold and body text in Manrope. The phone images come
from the timed round and comparison attachments, not a second game UI.
Show the round beside the headline on desktop and below it on narrow screens.
The floating letters and scoring examples are illustrations, not controls.
The friend link fallback must not display, look up or send a player identity.

## Updating the references

For an intentional change, compare the rendered screen with the relevant
[captures](docs/design/) before replacing them. Check six letters on a compact
phone and seven on a large one. Compare alignment, contrast, reach and states,
not randomized letters or a particular frame of a score animation.

Use the PNG attachments from [AnagramArenaUITests](apps/ios/AnagramArenaUITests/AnagramArenaUITests.swift):
`testTutorialToStandardSolo()` for first launch through the board pool preview,
`testSettingsAndOfflineAccess()` for Settings,
`testSkipAndReplayTutorialFromSettings()` for Home and How to Play,
`testPreferencesAndBoardConstraints()` for setup settings, `testCustomTimedRound()`
for custom time, timed play and expiry, and `testPracticeAnswersAndReplay()` for selection,
feedback, Answers and scored results. Capture default setup once Start is
enabled. For an empty result, finish a round without scoring. Keep the full
portrait frame, use the existing filenames and keep documentation images out
of the app bundle.

Use `PlayTests.overlappingSubmissionsKeepTheirSoloTrajectory()` for the
[overlapping feedback](docs/design/feedback-overlap.png) board at a fixed replay time.
`PlayTests.finalSelectionCountsOnceInAnIndependentRound()` produces the
390 x 770 point Arena timed round and Arena comparison attachments.
Use `testCustomTimedRound()` for the finished replay and `testCareerNavigation()` for
the filter sheets and average round chart. `IndependentTurnTests.challengeScreens(large:)`
walks through both players' previews, reservation, delivery, comparison, decline
and history at 375 x 647 and 440 x 860 points. Use its `Challenge` attachments
for the friend references. `TurnTests`, `LiveTests`, `ReplayTests` and `StatisticsTests`
also attach simulator-hosted SwiftUI renders for states that need other players
or a populated archive. They omit system chrome and do not verify delivery
through Apple services.
