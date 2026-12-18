# Anagram Arena — Engineering Rules

- Read SPEC.md before implementing features.
- Before UI work, review [DESIGN.md](DESIGN.md) and the
  [reference screenshots](docs/design/).
- Preserve the established visual identity unless explicitly asked to change it.
- Reuse existing components and design tokens wherever possible.
- Keep SPEC.md and DESIGN.md synchronized with intentional changes to application behavior and visual design. Do not modify documented requirements merely to match an incorrect implementation.
- Prefer simple, native Swift and SwiftUI solutions.
- Keep game logic independent of presentation.
- Avoid unnecessary abstractions and dependencies.
- Never change game rules without updating tests.
- Test game logic and edge cases.
- Build and verify changes using Xcode tools.
- Inspect rendered UI when making visual changes. Refresh affected
  screenshots after verifying an intentional design change.
- Read dictionary files programmatically, not into
  the model's context.
- Preserve the supplied dictionary and slur list.
- Commit verified implementation milestones locally.
- Do not push, publish, or modify signing credentials.
- Ask before making destructive or system-wide changes.
- Do not claim tests passed unless actually executed.
