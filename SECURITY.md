# Security and privacy

Threadboard reads potentially sensitive conversation history on your own Mac.
Treat screenshots, board files, transcripts and remote-source configuration as
private. Never attach real conversations, credentials, host IDs, IP addresses,
SSH keys or account responses to a public issue.

## Reporting a vulnerability

Use this repository's **Security → Report a vulnerability** when available.
Otherwise, open a minimal issue asking for a private reporting channel without
including exploit details or personal data. Use invented data for examples.

## Boundaries

- Discovery and search do not edit provider transcripts or databases.
- Board actions are local. Clear All does not delete conversations.
- Explicit provider deletion and worktree cleanup are destructive, separately
  confirmed operations. Board Undo cannot reverse them.
- Usage queries run through existing provider CLIs. Their network requests are
  governed by the providers; Threadboard does not add a telemetry backend.
- Optional remote discovery uses configured SSH aliases with batch mode and
  strict host-key checking. Never disable host verification to make it connect.
- This is pre-1.0 software, not a security-reviewed backup or retention system.
  Keep independent backups of work you care about.

The repository deliberately excludes runtime data, internal QA notes, local
patches, build output, account configuration and signing material. Demo images
and the website contain fictional data only.
