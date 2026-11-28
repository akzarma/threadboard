# Threadboard

**One calm board for your Codex and Claude Code chats.**

A free, open-source macOS app that keeps AI coding sessions in view: what is
running, what is ready for review, and what you have finished. Native SwiftUI,
local-first discovery, no Threadboard account, no subscription.

[Website and interactive demo](https://threadboard-mac.vercel.app) ·
[Get started](#get-started) · [Remote sessions](docs/remote-sessions.md) ·
[Privacy](#privacy-and-safety) · [MIT license](LICENSE)

![Threadboard board illustration with fictional chats](website/public/board-demo.svg)

*Illustration with invented chats and example usage figures. No real
conversations, accounts or machine information are shown. Try the interactive
version on the website.*

## Why Threadboard?

- **A live review queue.** Running turns appear in In Progress; completed turns
  move to In Review. Keep To Do, Done, Canceled and Backlog alongside them.
- **Both providers, one place.** Discover local Codex desktop/CLI and Claude Code
  desktop/CLI sessions. Opt in to metadata from trusted remote Codex hosts.
- **Pick up the exact chat.** Open existing chats in their provider. Remote Codex
  links preserve their host. Unmapped Claude chats use a safe manual handoff,
  never a transcript import that could create a duplicate conversation.
- **Find the work.** Search local titles, folders and conversation text. Combine
  provider, date, app/terminal and local/SSH/remote filters. Search is debounced;
  your selections survive reopening.
- **Fast board controls.** Whole-card dragging, context menus, hover shortcuts,
  Clear All for finished/canceled cards, and five-step persistent Undo.
- **Account and disk context.** Weekly allowance use, reset details where
  available, approximate chat/worktree storage, and separately confirmed cleanup.
- **A native Mac surface.** Compact controls, Liquid Glass on macOS 26+, readable
  fallbacks on older systems, light/dark appearance and reduced-motion support.

## Get started

Requires **macOS 14 or later**, Git, and **Xcode 15 or later / its Command Line
Tools**. Xcode 26+ enables the native Liquid Glass appearance when building for
macOS 26+. Install Codex and/or Claude Code separately and sign in there.

```sh
git clone https://github.com/akzarma/threadboard.git
cd threadboard
./scripts/install-macos.sh
```

The installer builds for your Mac, signs locally, installs to
`~/Applications/Threadboard.app`, and opens it. No administrator password or
Threadboard login is needed. Quit a running copy before updating.

To build without installing:

```sh
./scripts/build-macos.sh
```

The output is `dist/Threadboard.app`. There is currently no promised signed,
notarized binary download: building from source is the supported installation
route. No payment, license key or subscription is required for Threadboard;
Codex and Claude Code have their own accounts and limits.

## Everyday use

Start a chat in a provider, or use **New Chat**. Threadboard reads saved session
activity every few seconds. Recent chats sort first within each column.

| Action | Shortcut |
| --- | --- |
| Search / refresh | ⌘F / ⌘R |
| New Codex / Claude Code chat | ⌘N / ⇧⌘N |
| Undo the last board action | ⌘Z, up to five actions |
| Open the hovered/focused card | O or Return |
| Mark Done / Backlog / Canceled | C / B / X |
| Follow provider status | A |
| Move to To Do / In Progress / In Review | T / P / R |
| Find a Claude Code chat | F |

Card shortcuts are inactive while typing or using a sheet/menu. Menus also show
the shortcuts. Canceling a card **does not stop a running provider turn**.

**Clear All** hides only the cards currently shown in Done or Canceled; it does
not delete provider history or free disk space. A new turn in a cleared chat
brings it back to In Progress, then In Review. If the turn finishes between
refreshes, it can appear directly in Review. Your saved filters still apply.
Board Undo survives reopening, but cannot reverse provider deletion or cleanup.

## Usage and storage

The slim header shows weekly account usage. Click a provider pill for the next
weekly reset, available-reset count when exposed, and freshness details. Queries
refresh about every five minutes through existing local CLI sign-ins. Missing
values say **Unavailable**, not zero; expired percentages are hidden.

Claude's usage adapter depends on an experimental CLI interface, so it may be
unavailable on some versions or accounts. Available reset inventory is not
exposed by that adapter. These values concern account allowances, not a chat's
context window. Threadboard never redeems resets or buys credits.

Click **Local disk** for provider, worktree and chat-data totals. Small file
estimates refresh about every ten minutes; directory scans can be cached for an
hour. Shared paths are deduplicated in the total, and partial scans are marked.
APFS clones/snapshots, unreadable data and unmanaged folders can affect accuracy.

Worktree cleanup is optional and separately confirmed. It refuses primary,
dirty, shared, locked and active checkouts; it never uses forced removal. Local
Codex archive/delete uses provider APIs with confirmation. Claude and remote
provider actions are manual handoffs, not private-database edits.

## Coverage and limitations

- Same account does **not** mean all remote sessions are stored on this Mac.
  Configure [remote discovery](docs/remote-sessions.md) for another Codex host.
- Remote cards support title/folder search, not remote message-content search or
  disk scanning. Connection errors are shown; retained cards may be stale.
- Provider file formats, usage queries and deep links can change. Interrupted or
  uncertain sessions are marked for review rather than reported as successful.
- Claude desktop mappings are checked before opening. Terminal-only or archived
  chats may need the original CLI or the provider's search/archive view.
- The native UI is macOS-only. The website is an independent demo, not a hosted
  viewer of your real chats.

## Privacy and safety

Local discovery/search do not upload conversations to a Threadboard service.
There is no Threadboard analytics backend. Provider CLIs may contact their own
services for account usage or explicitly requested provider actions. Optional
SSH readers send metadata only to your Mac over your configured connection.

Board state lives in `~/Library/Application Support/Threadboard/board.json`;
view preferences use macOS defaults. Treat both, session transcripts, screenshots
and `remote-sources.json` as private. None are part of this repository. Custom
`CODEX_HOME` / `CLAUDE_CONFIG_DIR` locations are supported when present in the
app's environment.

For a title/content-free **local** reader diagnostic:

```sh
~/Applications/Threadboard.app/Contents/MacOS/Threadboard --check-sources
```

This prints aggregate local counts, not a remote connection check. See
[SECURITY.md](SECURITY.md) before reporting issues. Threadboard is pre-1.0
software: keep backups, especially before destructive provider/worktree actions.

## Contribute

Built with SwiftUI, AppKit and system SQLite; no third-party Swift package
dependencies. The [static product site](website/README.md) has no npm runtime
dependencies. See [CONTRIBUTING.md](CONTRIBUTING.md) for scope and privacy rules.

Free to use, modify and share under the [MIT license](LICENSE). Independent
project; not affiliated with or endorsed by OpenAI or Anthropic.
