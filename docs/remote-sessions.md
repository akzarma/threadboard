# Remote Codex sessions

Codex sessions on another computer do not automatically appear in the Mac's
local history, even when both computers use the same account. Threadboard can
optionally read metadata from a host you control over a trusted SSH connection.

## Requirements

- Python 3 on the remote host; no extra packages or model calls are required.
- An existing SSH alias that works with **batch mode** and **strict host-key
  checking**. Verify the server's key through your normal trusted process.
- The exact Codex `hostId` from an existing remote chat URL.

Do not put SSH keys, passwords, real host configuration or provider data in this
repository. Keep your runtime configuration private.

## Install the read-only helper

Replace `codex-remote` below with your own already configured SSH alias:

```sh
ssh -o BatchMode=yes -o StrictHostKeyChecking=yes codex-remote \
  'mkdir -p ~/.local/share/threadboard && chmod 700 ~/.local/share/threadboard'
scp -o BatchMode=yes -o StrictHostKeyChecking=yes \
  scripts/codex-remote-reader.py \
  codex-remote:.local/share/threadboard/codex-remote-reader.py
ssh -o BatchMode=yes -o StrictHostKeyChecking=yes codex-remote \
  'chmod 600 ~/.local/share/threadboard/codex-remote-reader.py'
```

The helper defaults to the remote `CODEX_HOME`, or `~/.codex`. It reads SQLite
in read-only mode and tracks incremental transcript cursors. It emits titles,
directories, identities and turn/status metadata—not message bodies, tool output
or credentials. It does not alter conversations or start model turns.

## Configure the Mac

Create `~/Library/Application Support/Threadboard/remote-sources.json` using
[the placeholder example](remote-sources.example.json). Replace every placeholder
with your own values; `readerPath` must be the helper's **absolute remote path**.
Set file permissions to 0600 and reopen Threadboard after editing.

| Field | Meaning |
| --- | --- |
| `hostId` | Exact native host ID from the Codex chat link |
| `sshAlias` | Existing trusted SSH alias; no inline keys/passwords |
| `readerPath` | Absolute path to the deployed Python helper |
| `label` | Display label for connection notices |
| `surface` | `app`, `terminal` or `unknown`, according to this feed's use |
| `location` | `remote` or `ssh` |
| `hostName` | Optional destination override, e.g. a tailnet address |
| `hostKeyAlias` | Optional name of the same machine's already trusted SSH key |

If a public IP is unreachable, a trusted tailnet route can be used without
changing firewall rules. Preserve host verification against the same server's
known key; do not disable verification or accept a changed key automatically.

## What appears

One persistent SSH process per configured host streams metadata roughly every
four seconds. Card IDs are host-scoped, and opening preserves the native host
ID. Normal date/provider/interface/location/search filters still apply.

The footer indicates connected remote coverage. Failures trigger bounded
retries and visible notices; previously discovered cards remain available but
may be stale. A disconnected source is not a reliable live status signal.

Remote message-content search, disk measurement, cleanup and automated remote
archive/delete are intentionally not implemented. Configuring one host does not
discover other hosts or provide an account-wide cloud inbox.
