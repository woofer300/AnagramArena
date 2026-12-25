# Anagram Arena: simulator and two-device checks

## Local baseline

Run from the repository root. Replace the destinations with two available
iPhones from `xcrun simctl list devices available` if needed.

```sh
corepack pnpm install --frozen-lockfile
corepack pnpm db:migrate:local
corepack pnpm typecheck
corepack pnpm test
corepack pnpm build:web
python3 apps/ios/Scripts/generate_boards.py --check
xcodebuild test -project apps/ios/AnagramArena.xcodeproj -scheme AnagramArena \
  -destination 'platform=iOS Simulator,name=Anagram Arena SE,OS=27.3' \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max,OS=27.3' \
  -parallel-testing-enabled NO
```

Use signed-out simulators. UI tests play real rounds and change simulator
preferences. Compare Xcode test attachments to the [design guide](../DESIGN.md).
`-onboardingComplete NO` shows the welcome screen without erasing history.
`ServiceTests`, `IndependentTurnTests`, `TurnTests`, `CloudTests` and `LiveTests`
use injected services. Vitest uses local Workers, ephemeral D1 and mock Apple
endpoints. This includes exercising the scheduled retry after an APNs error,
with an unchanged device, a reassigned token and an intervening block.
Neither suite establishes physical service delivery.

To exercise Swift and the Worker together, set `ARENA_IOS_SIMULATOR` to one
available simulator ID. The opt-in Vitest case runs Xcode with `ARENA_INTEGRATION`
and passes the ephemeral Worker's loopback URL and two mock authorizations to
the test process only. It uses the real Swift HTTP and WebSocket transports,
the bundled board index, two in-memory SwiftData profiles, D1 and a live room.
It resolves a friend link without sending a request, then exercises an
explicit request, acceptance, independent rounds, history and live play.

```sh
ARENA_IOS_SIMULATOR="simulator-uuid" corepack pnpm --filter @arena/api test tests/ios.test.ts
```

Run `corepack pnpm preview:web` after building the site. In another terminal:

```sh
curl -i http://127.0.0.1:4321/.well-known/apple-app-site-association
curl -I http://127.0.0.1:4321/invite/
```

Expect a direct 200 with `application/json` for the association file and
HTML for the fallback. Inspect the built site on desktop and mobile. Verify
that opening `/invite/#example` does not send the fragment to the server,
display a player name or contact the API. This tests the fallback only;
an actual Universal Link requires the associated HTTPS site and signed app.

## Separate, manual release prerequisites

The repository does not provision infrastructure, edit the developer account or
supply credentials. Before testing production-like online play:

1. Choose a domain you control and an isolated HTTPS API origin. Configure a
   D1 `DB` binding in Wrangler instead of `local-only`, apply the reviewed
   migrations in order and bind `ROOMS` to the `LiveRoom` Durable Object. Keep
   development and production data separate. Confirm the `SOCIAL_LIMIT` rate
   limiter and the once-per-minute notification retry cron are active.
2. The API's `APPLE_CLIENT_ID` must match `com.chrisvoon.AnagramArena`. Configure
   `APPLE_TEAM_ID`, `APPLE_KEY_ID` and `APPLE_PRIVATE_KEY` (Sign in with Apple
   revocation), `APNS_KEY_ID` and `APNS_PRIVATE_KEY` (push provider). Use Worker
   secrets or a gitignored `.dev.vars`, not the app bundle or Git. Keys are PKCS#8
   PEM. Set `APNS_ENVIRONMENT` to `sandbox` for development and `production`
   for distribution, including TestFlight. Never mix device tokens across them.
3. Keep the bundle ID and signing team. The project declares Sign in with Apple,
   Associated Domains (`applinks:<site-host>`) and Push Notifications. Separately
   enable them on the App ID and verify the provisioning profile and signed app.
   Neither Game Center nor iCloud is required. Don't remove legacy containers
   or any user data as part of enabling the new capabilities.
4. Set the Xcode build settings `ARENA_API_URL` (HTTPS base including `/v1`)
   and `ARENA_WEB_HOST` (host name only) per environment. These populate the
   app-specific Info.plist keys `ArenaAPIURL` and `ArenaWebHost`; the latter
   setting also populates the Associated Domains entitlement. The release
   build disables unconfigured endpoints. In Debug, scheme environment
   variables of the same names override the client URLs, not the entitlement.
   The development defaults are simulator loopback and an example host. A
   phone cannot reach a Mac via loopback. Use a trusted HTTPS endpoint for
   testing on physical devices. Do not use real credentials with local mocks.
5. Build the static site with `PUBLIC_SUPPORT_EMAIL` and, when available,
   `PUBLIC_APP_STORE_URL`. Serve `apps/web/dist` on `ARENA_WEB_HOST`. Preserve
   the [association file](../apps/web/public/.well-known/apple-app-site-association)
   and [headers](../apps/web/public/_headers). Repeat the checks over HTTPS;
   match the signed application identifier including the App ID prefix.
   Verify a real `/invite/` link opens the app and renders a fallback page
   without it. The static host never receives the fragment; only the signed-in
   client resolves the link with the API.
6. Review the privacy policy, data retention, App Store privacy declarations,
   backup/restore and account deletion with the operator before publishing.
   The manifest's Contacts category describes the in-app social graph, not
   address book access. Device ID covers the optional APNs registration.
   Do not infer ownership of a previous prerelease account from a nickname.
   Old records stay in their original on-device namespace; no legacy Apple
   matchmaking, iCloud transfer or automatic guest-to-account merge is provided.

## Two phones, two Apple Accounts

- Start offline. Play solo, background with tiles selected, relaunch, finish,
  open Answers and replay. The timer must not reset. Reconnect; guest play
  remains private to that local guest, not the next player to sign in.
- Sign in with Apple. Check canceled authorization, first username, mixed-case
  collisions and returning sign-in. Switch accounts and check Home, active
  matches, settings, history, bookmarks and queued work stay isolated.
- Find a player by prefix and by link, including a link opened before sign-in.
  Test request, cancel, decline, accept, remove, block and unblock. Revoke a
  link; it must no longer resolve. Check friend notifications, duplicate taps,
  wrong-account taps, offline taps with cached rows and the Friends badge
  with alerts allowed and denied. Open a notification during solo play and
  confirm the round is not interrupted.
- A challenges B more than once. Let A play before acceptance, then reverse
  order, then overlap. Verify matching letters and homes. Neither acceptance
  nor an alert starts a clock. A second device on the same account must not
  start an already reserved round. Decline before/after acceptance, including
  during A's play: retain A's result but no competitive outcome.
- Disconnect after reserving, before submitting, and after server commit. Check
  Pending Submissions, same-attempt retries, private results until both finish,
  one career entry, both replays, ties, forfeits and rematches. Pair two public
  searches and verify 7 letters, 60 seconds, Top 1,000 and the same board.
- Check live invite, join, cancel, explicit readiness, both countdowns and the
  monotonic deadline. Verify no word data arrives during play. Exercise brief
  and >8-second network losses, an early forfeit, process death, and missing
  final data. A disconnect alone must never award a win. Cancel a lobby
  offline and reconnect. Block a player while a lobby is open; the invitation
  must close without disturbing other opponents' games. Check APNs delivery
  on-device (including APNs HTTP/2 support at the Worker origin), background
  and foreground behavior, and no duplicate or stale account navigation.
- On a second installation of the same account, restore history and preferences,
  edit a bookmark concurrently, and test offline reads. Confirm that a lost
  upload reply doesn't erase a tape. Check sign-out and Apple revocation. Only
  use an explicitly designated disposable test account for deletion tests and
  obtain approval before exercising irreversible operations.
