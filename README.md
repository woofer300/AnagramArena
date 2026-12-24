# Anagram Arena

Open [apps/ios/AnagramArena.xcodeproj](apps/ios/AnagramArena.xcodeproj) in Xcode.
The app, test targets, bundled vocabulary, board indexes and [offline generator](apps/ios/Scripts/README.md)
are self-contained. Building the app does not require Node.

The TypeScript workspace uses Node 24 and pnpm 10. Run `corepack pnpm install`
from the repository root. Use `corepack pnpm` in place of `pnpm` if the pnpm
shim isn't installed.

See the [specification](SPEC.md), [design guide](DESIGN.md) and
[device checks](docs/DeviceTesting.md).
