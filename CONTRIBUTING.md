# Contributing

Small, focused improvements are welcome. Open an issue to discuss larger
changes before starting a pull request.

- Build the Mac app with `./scripts/build-macos.sh`.
- Keep macOS 14 support; gate newer APIs and provide a readable fallback.
- Use native controls, respect Reduce Motion and Reduce Transparency, and avoid
  per-card blur or continuously running decorative animations.
- Keep provider discovery read-only. Never edit private provider databases to
  implement an action; use a supported API or an explicit manual handoff.
- Never include real chats, saved boards, account responses, machine-specific
  paths, SSH settings or credentials in commits, issues or screenshots.
- Use invented examples. The website demo must stay independent of local chats.
- Keep external dependencies to a minimum. The native app uses SwiftUI, AppKit
  and the system SQLite library.

The product site lives in `website/`. It is static HTML, CSS and JavaScript;
`node website/build.mjs` produces `website/dist/` without installing packages.
See `website/README.md` for deployment and metadata configuration.

Contributions are provided under the repository's MIT license.
