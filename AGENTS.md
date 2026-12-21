# Nod

Nod reviews GitHub pushes in the macOS menu bar. Read README.md and SECURITY.md before
changing the approval path.

## Layout

- Sources/NodApp contains the AppKit launcher, SwiftUI popover, approval model and sample rendering.
- Sources/NodCore contains the inbox, immutable review queue, Git importer and transport.
- bin/nod is the standalone Python client. Keep it usable from a sandbox without GitHub credentials.
- Tests contains Swift Testing suites and the Python client tests. Use only disposable local fixtures.
- Info.plist supplies the bundle identity and version. build.sh assembles the signed app and CLI.
- assets contains the full app icon, menu bar template and sample artwork. scripts contains the
  drawing, release and validation tools.

## Development

Use `just build` for the local copy under .build/app and `just preview` to try the sample queue.
Run `just format`, `just lint`, `just test`, `just security` and `just check-notes` before committing.
Run `just smoke` to check the packaged app. Use `just assets` after visual changes and inspect the
output. All public pictures must use fictional data. Keep personal information, credentials,
real requests and local build paths out of fixtures and documentation.

Preserve the boundary between the client and the trusted app. Do not expose a credential to
a client, reuse an authorization, extend an approved batch or retry an uncertain push.
Document any change to these boundaries in SECURITY.md. Keep README.md and the Unreleased
section of CHANGELOG.md current.

## Releases

A release needs a matching version in Info.plist and a dated section in CHANGELOG.md.
`just release <version>` verifies and packages locally. The Release workflow publishes on a
version tag. Review the generated cask separately before updating the tap. Tagging, publishing
and updating the tap each need explicit authorization.
