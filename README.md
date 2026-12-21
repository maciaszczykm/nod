# Nod

[![CI](https://github.com/maciaszczykm/nod/actions/workflows/ci.yml/badge.svg)](https://github.com/maciaszczykm/nod/actions/workflows/ci.yml)

Review GitHub pushes in the macOS menu bar. A terminal or coding agent submits a snapshot.
Choose one or more requests, check the commits, then approve the selection with Touch ID.

<p align="center">
  <img src="assets/demo.png" width="600" alt="Nod reviewing three fictional requests and approving two of them">
</p>

## Try it locally

Use macOS 14 or later and Apple’s Command Line Tools with Swift 6, Git and Python 3.
The package has no third-party dependencies. Build from a trusted checkout.

```sh
./build.sh .build/app
open -n .build/app/Nod.app --args --demo
```

The demo uses fictional requests. It never opens the inbox, connects to GitHub or asks for a fingerprint.
Try deselecting a request, approving the rest and opening Activity. The plus button adds another sample.
Use the power button at the bottom of the sidebar to quit the demo before starting a live session.

## Use it

Live approvals require Touch ID, a previously trusted GitHub host key and the default Ed25519
SSH identity available through the SSH agent or macOS Keychain. Nod uses the system OpenSSH
client with custom host aliases disabled. Start Nod outside the sandbox submitting requests.

```sh
open .build/app/Nod.app
```

Run the following commands in the clean Git checkout you want to push. The command is
available as `bin/nod` in the source tree and as `Nod.app/Contents/Resources/nod` in a build.
Use its full path if it isn't on your PATH.

```sh
nod check
nod push
```

`check` prints the commit and effective destination locally. `push` sends the snapshot to
Nod on this Mac and waits for the result. The app contacts GitHub to verify the account and
read remote branches before presenting the request.

<p align="center">
  <img src="assets/menubar.png" width="240" alt="Nod idle and with three requests in light and dark menu bars">
</p>

The popover uses an [Ayu Dark](https://github.com/ayu-theme/ayu-colors) palette in both macOS appearances.
Inbox opens automatically by default when a request is ready and the popover is closed.
Review the repository, destination and outgoing commits. The footer shows the verified
GitHub account and selection totals. When requests span accounts, check the account on
each row and select one account per approval. Activity shows your decisions for this session.
When the inbox empties, it shows the latest batch until you clear Activity or quit.

If automatic opening is off, opening Nod manually after a new arrival takes you to Inbox.
Settings controls automatic opening, launch at login and whether the list shows short,
full or hidden commit IDs. Launch at login is opt-in. Demo settings last only for the
session and never change login items. Use the sidebar power button or ⌘Q to quit Nod.

Use ⌘1 for Inbox, ⌘2 for Activity and ⌘, for Settings. Escape returns to Inbox from either view.
Quitting with pending requests asks for confirmation because it denies them.

Each row previews up to five commits. Click the row for the full list and commit IDs. New arrivals stay outside a selection you're reviewing.
A batch needs one Touch ID confirmation and runs sequentially. A failure stops the batch.
Earlier successful pushes remain on GitHub. Activity lasts until you quit or clear it.

## Supported pushes

- One effective origin push URL of the form `git@github.com:owner/repository.git`. The suffix
  is optional. Git's `pushInsteadOf` may rewrite an HTTPS fetch URL to that form.
- A clean worktree on a named branch, with the same branch name at the destination.
  Only new branches and fast-forward updates are supported.
- A full SHA-1 history bundle of up to 128 MiB, up to 100 outgoing commits and eight pending
  reviews. A new branch may show older commits if other branch tips are missing locally.
- One local user on one Mac. The sandbox needs permission to run the client and read and
  write the Nod inbox. See [Security](SECURITY.md) for what the sandbox must protect.

## Command line

| Command | Effect |
| --- | --- |
| `nod check` | Check the local snapshot without asking for approval or using the network |
| `nod push [--timeout 600]` | Wait up to the specified number of seconds after submission, 300 by default |
| `nod mcp` | Run the optional local stdio MCP server for coding agents |
| `nod shell-init` | Print completion definitions for zsh after `compinit` |
| `nod --version` | Print the app version |

The client exits with 0 for success, 1 for failure, 2 for denial or 3 for an unknown result.
Interrupting it requests cancellation. A push in progress may still finish.
For an unknown result, check the remote branch and open pull requests before considering
a new request. Nod never retries a push.

## Optional local MCP server

Coding agents such as Codex, Claude Code and Antigravity can talk to Nod over a local,
credential-free stdio MCP server using `nod mcp`. It requires no third-party packages,
opens no network port and never approves or retries pushes. Snapshots are always derived
from Git in the target worktree, never from model-provided claims, and the Nod macOS app
still performs independent verification, one-time Touch ID approval and dispatch.

| Tool | Effect |
| --- | --- |
| `nod_check` | Validate a local Git worktree offline (`path` optional) without touching the Nod inbox |
| `nod_push` | Submit an immutable Git HEAD snapshot (`path` optional) and promptly return a `request_id` |
| `nod_status` | Poll pending or terminal outcomes (`request_id`, optional `wait_seconds` 0–60) without resubmitting or cancelling |

Because `nod_push` returns as soon as the snapshot is queued, an agent can continue other
work while you review the destination and outgoing commits in the menu bar. If `nod_status`
returns `unknown`, verify the remote branch and open pull requests before submitting a new
request.

Use `nod` if it is on your `PATH`, or the full path to `Nod.app/Contents/Resources/nod`
(or `bin/nod` from a local checkout). Keep Nod running outside the agent's sandbox, and
allow the agent's sandbox access to `/private/tmp/nod-<uid>`.

### Codex (`~/.codex/config.toml`)

```toml
[mcp_servers.nod]
command = "/Applications/Nod.app/Contents/Resources/nod"
args = ["mcp"]
```

### Claude Code (`.mcp.json` or `claude mcp add`)

```sh
claude mcp add --transport stdio nod -- /Applications/Nod.app/Contents/Resources/nod mcp
```

```json
{
  "mcpServers": {
    "nod": {
      "command": "/Applications/Nod.app/Contents/Resources/nod",
      "args": ["mcp"]
    }
  }
}
```

### Antigravity (`mcp_config.json`)

```json
{
  "mcpServers": {
    "nod": {
      "command": "/Applications/Nod.app/Contents/Resources/nod",
      "args": ["mcp"]
    }
  }
}
```

## Working on Nod

Run `just` for the full list. The recipes use a separate copy in `.build/app`.

| Recipe | Effect |
| --- | --- |
| `just build` / `just run` | Build or open the live app |
| `just preview` / `just smoke` | Run the demo or a self-closing check with a headless fallback |
| `just test` | Run Swift and Python tests against local fixtures |
| `just format` / `just lint` | Apply or check the Swift style |
| `just security` | Run local security checks and any installed scanners |
| `just snapshot panel.png --dark` | Render the sample queue, optionally with `--partial`, `--waiting` or `--settings` |
| `just assets` | Render the screenshot, animation, menu bar and social image with fictional data |
| `just notes` / `just check-notes` | Read or validate [release notes](CHANGELOG.md) |
| `just release 1.2.3` | Prepare a local universal zip and Homebrew cask after updating the version and notes |

A version tag triggers the release workflow. The cask is a separate release asset for review
before adding it to a tap. Builds are signed ad hoc and are not notarized. macOS may block a
downloaded build. Building locally is supported.

## License

[MIT](LICENSE). Nod is independent of GitHub.
