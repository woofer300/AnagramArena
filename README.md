# Anagram Arena

An iPhone word game with offline solo practice, asynchronous friend and
public matches, and live two-player friend rooms.

- **`apps/ios`**: SwiftUI, SwiftData and the bundled game engine. Guest play
  stays on the phone. Sign in with Apple connects a separate player profile.
- **`apps/api`**: Hono on Cloudflare Workers. D1 stores accounts, friendships,
  match state, replay bytes, private archive revisions and the APNs outbox.
  Live games use a Durable Object and two authenticated WebSockets.
- **`apps/web`**: static Astro pages for the game, invitations and support.
  No browser game, sign-in, or runtime API dependency.

## iPhone app

Open [apps/ios/AnagramArena.xcodeproj](apps/ios/AnagramArena.xcodeproj) in Xcode.
The app, test targets, bundled vocabulary, board indexes and [offline generator](apps/ios/Scripts/README.md)
are self-contained. Building the app does not require Node.

The Debug client defaults to `http://127.0.0.1:8787/v1` on Simulator.
Release builds need `ARENA_API_URL` (HTTPS, including `/v1`) for online play
and `ARENA_WEB_HOST` for friend links. The checked-in defaults are not
production endpoints. See [device setup](docs/DeviceTesting.md) for Apple
capabilities, credentials, domains and verification on two phones.

## TypeScript workspace

Use Node 24 and pnpm 10. Run `corepack pnpm install --frozen-lockfile` from
the repository root. Use `corepack pnpm` in place of `pnpm` if the pnpm shim
isn't installed.

## Local API

```sh
pnpm db:migrate:local
pnpm typecheck
pnpm test
pnpm dev:api        # leave running while using the Simulator
```

`GET http://localhost:8787/v1/health` checks the Worker. Only the health
and Apple sign-in endpoints are public. The tests bundle the actual Worker,
apply the SQL migrations to isolated Miniflare D1 databases, and mock Apple's
outbound endpoints with ephemeral test keys. There is no development login
bypass. No Apple credentials or Cloudflare account are needed for these tests.
On a Mac, set `ARENA_IOS_SIMULATOR` to an available iPhone simulator UUID
before `pnpm test` to include the [Swift-to-Worker test](apps/ios/AnagramArenaTests/WorkerTests.swift).
It uses its own ephemeral Worker, not the running dev server.

Edit `apps/api/src/db.ts`, generate **and review** a migration with
`pnpm db:generate`, then apply it locally. Commit the SQL and Drizzle metadata.
Wrangler is configured for local development only. No remote D1 IDs or
provisioning credentials are checked in.

### Data boundaries

The phone selects a board from the bundled indexes. The service fixes a
single plan and two seats, including when a public join adopts a host's board.
The app reserves an attempt before play and saves its own result locally
before delivery. D1 accepts one result per seat and reveals the comparison
only when both results are durable. The Worker checks shape and score
consistency; clients verify the board, dictionary, results and optional
recordings. This is not server-authoritative scoring.

Private history sync merges revisioned snapshots, separately from match
delivery. Guest and signed-in profiles never merge automatically. Replays
are compact binary event tapes stored as D1 BLOBs, not media files. A tape
over 128 KiB stays local; a live final can omit its tape sooner to fit the
64,000-byte packet limit. No object storage is required.

## Static site

```sh
pnpm dev:web        # Astro at localhost:4321
pnpm build:web      # generate apps/web/dist
pnpm preview:web    # serve that build locally with Wrangler, including _headers
```

Stop the dev server before running the preview. `pnpm dev` starts both the API
and Astro. The browser never calls the Worker API. Astro takes the wordmark and
icon from the iOS asset catalog and optimizes the native game images in
`docs/design/` at build time. Use a full checkout, not just `apps/web`.
No Xcode installation is needed to generate the site.

The default build advertises the upcoming iPhone app. Set
`PUBLIC_APP_STORE_URL` (the actual `https://apps.apple.com/.../id...` listing)
and `PUBLIC_SUPPORT_EMAIL` at build time when available. Neither is secret.
Review the support, privacy and terms pages before release. The web Wrangler
configuration serves static assets only, independently of the API. Preserve
the extensionless JSON association file and its content type. `/invite/`
never reads the friend link fragment. The signed-in iPhone app sends the
code in the body of `POST /v1/friend-link/resolve`, not in a request URL.

See the [specification](SPEC.md), [design guide](DESIGN.md) and
[device checks](docs/DeviceTesting.md).
