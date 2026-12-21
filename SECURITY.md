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
Keychain. The CLI has no SSH transport. GitHub receives read requests before approval.
Nod has no telemetry, listening network port or background service.

## What to protect

- Run a trusted build outside the submitting sandbox. Prevent untrusted writers from
  modifying the app, its build inputs, the SSH configuration or the identity it uses.
  Nod cannot prevent a program with independent credentials from pushing directly.
- A submitted bundle contains the committed history including file contents. The inbox
  under `/private/tmp/nod-<uid>` is private to the Unix user. Other processes with that
  user's access can read requests, interfere with files or forge client results. Treat
  the app as the authority for decisions. Check the remote if the outcome is uncertain.
- History is held in memory. Temporary files can survive interruptions. Stale requests
  are rejected on startup and unexpected content may be quarantined in the inbox.
  No authorization survives a restart. Closing the CLI cannot recall a dispatched push.
- Check every destination and commit. The user interface shows subjects and hashes.
  It does not evaluate whether a patch is safe or contains sensitive data.
- The release build uses an ad hoc signature and the hardened runtime. It is not
  notarized. The release workflow produces a zip and a separate cask with its SHA-256.
  Review the build and provenance before trusting a download.

## Checks

`just security` checks source restrictions and scans files and Git history for common
secret formats. It also runs gitleaks, actionlint and zizmor when installed. The Security
workflow requires all three. `just test` exercises the CLI and broker against local test
repositories without a real GitHub account or biometric prompt.
