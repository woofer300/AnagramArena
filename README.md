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

See the [specification](SPEC.md), [design guide](DESIGN.md) and
[device checks](docs/DeviceTesting.md).
