# Anagram Arena

Open [apps/ios/AnagramArena.xcodeproj](apps/ios/AnagramArena.xcodeproj) in Xcode.
The app, test targets, bundled vocabulary, board indexes and [offline generator](apps/ios/Scripts/README.md)
are self-contained. Building the app does not require Node.

The TypeScript workspace uses Node 24 and pnpm 10. Run `corepack pnpm install`
from the repository root. Use `corepack pnpm` in place of `pnpm` if the pnpm
shim isn't installed.

## Local API

```sh
pnpm db:migrate:local
pnpm dev:api
pnpm test
pnpm typecheck
```

`GET http://localhost:8787/v1/health` checks the Worker. Only the health
and Apple sign-in endpoints are public. The tests bundle the actual Worker,
apply the SQL migrations to isolated Miniflare D1 databases, and mock Apple's
outbound endpoints with ephemeral test keys. There is no development login
bypass. No Apple credentials or Cloudflare account are needed for these tests.

Edit `apps/api/src/db.ts`, generate **and review** a migration with
`pnpm db:generate`, then apply it locally. Commit the SQL and Drizzle metadata.
Wrangler is configured for local development only. No remote D1 IDs or
provisioning credentials are checked in.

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
never reads the friend link fragment; the installed app handles it.

See the [specification](SPEC.md), [design guide](DESIGN.md) and
[device checks](docs/DeviceTesting.md).
