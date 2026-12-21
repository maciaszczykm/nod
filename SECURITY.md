# Security

## Reporting a problem

Use the repository's [Security tab](https://github.com/maciaszczykm/nod/security)
to report vulnerabilities privately where available. Redact account details, paths,
credentials and private repository names. Never attach a real Git bundle.

## What an approval covers

Nod is a local reviewer for one Mac user. The trusted app verifies the GitHub account,
repository, branch, remote tip, commit and outgoing history. Touch ID applies once to
the selected snapshots. New arrivals stay separate. Editing the original checkout
after submission does not change the snapshot.

The app imports each full HEAD bundle into a temporary bare repository, checks connectivity
and disables hooks, replacement objects and user Git configuration. Before pushing it
rebuilds the review and checks for changes. The destination branch must be absent or
an ancestor of the submitted commit. An explicit lease requires the expected remote
tip at dispatch. Each update is separate and a failure stops subsequent updates.

Only the app runs SSH. It connects to GitHub with strict host key checking, without
agent forwarding or interactive login. OpenSSH can use the existing SSH agent or
Keychain. Neither the CLI nor the optional `nod mcp` stdio server has an SSH transport
or access to credentials. GitHub receives read requests before approval.
Nod has no telemetry, listening network port or background service.

The optional `nod mcp` server stays strictly on the untrusted client side of the inbox
boundary. It exposes only `nod_check`, `nod_push` and `nod_status`, rejects unknown
arguments and never provides an approval, denial or retry tool. Snapshot metadata
(`repository`, `branch`, `head`) and the full HEAD bundle are always computed from Git
in the requested worktree directory rather than trusted from model inputs. `nod_push`
only queues a snapshot and returns a request ID; `nod_status` reads verified outcomes
without resubmitting or cancelling when a bounded `wait_seconds` poll elapses.

## What to protect

- Run a trusted build outside the submitting sandbox. Prevent untrusted writers from
  modifying the app, its build inputs, the SSH configuration or the identity it uses.
  Nod cannot prevent a program with independent credentials from pushing directly.
- A submitted bundle contains the committed history including file contents. The inbox
  under `/private/tmp/nod-<uid>` is private to the Unix user. Other processes with that
  user's access can read requests, interfere with files or forge client results. Treat
  the app as the authority for decisions. Check the remote if the outcome is uncertain.
- Activity is held in memory. Temporary files can survive interruptions. Stale requests
  are rejected on startup and unexpected content may be quarantined in the inbox.
  No authorization survives a restart. Closing the CLI or MCP server cannot recall a
  dispatched push. `nod_status` leaves small status-only `.result` files in place so
  repeated polls remain idempotent across MCP server restarts; if Nod exits unexpectedly
  after claiming a request or no record is found, `nod_status` fails closed to `unknown`.
- Check every destination and commit. Expand a row to inspect full commit IDs even when
  inline hashes are hidden. Nod does not evaluate whether a patch is safe or contains sensitive data.
- The release build uses an ad hoc signature and the hardened runtime. It is not
  notarized. The release workflow produces a zip and a separate cask with its SHA-256.
  Review the build and provenance before trusting a download.

## Checks

`just security` checks source restrictions and scans files and Git history for common
secret formats. It also runs gitleaks, actionlint and zizmor when installed. The Security
workflow requires all three. `just test` exercises the CLI, stdio MCP server and broker
against local test repositories without a real GitHub account or biometric prompt.
