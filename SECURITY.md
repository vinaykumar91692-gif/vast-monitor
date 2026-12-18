# Security policy

## Reporting a vulnerability

Please **do not** open a public issue for security vulnerabilities. Instead use GitHub's private vulnerability reporting (the **Report a vulnerability** button on the repository's Security tab) or open a draft security advisory with the details:

- a description of the issue and its impact,
- steps to reproduce (proof of concept if possible),
- affected versions/commit,
- any suggested fix.

You can expect an acknowledgement within a few days. Please give us a reasonable amount of time to ship a fix before disclosing the issue publicly.

## Supported versions

Only the latest release receives security fixes.

| Version | Supported |
| --- | --- |
| 0.2.x | ✅ |
| older | ❌ |

## Security model

- **Local only.** The desktop apps talk to `console.vast.ai` (API key as Bearer token), to the host addresses you configure, and to a loopback-only local server (Windows/Linux) bound to `127.0.0.1` with a per-launch cookie. No data is sent to the project's own servers — there are none.
- **Credential storage.**
  - macOS: user-only file (`0600`) at `~/Library/Application Support/Vast Monitor/connections.json`. Builds ≤ 0.2.1 used the Keychain; those items are read once (with the system prompt) and copied into the container file.
  - Windows: DPAPI-encrypted files under `%LOCALAPPDATA%\Vast Monitor\Connections`.
  - Linux: owner-only (`0600`) files under `$XDG_DATA_HOME/Vast Monitor/Connections`.
  - The API key is removed by **Disconnect**; host credentials by **Forget this host**.
- **Vast.ai key scope.** Use a key with the smallest scope that fits your use: read access for monitoring; add `billing_read` for payout history and `machine_write` only if you want to make host changes from the app.
- **Agent.** The Linux agent serves HTTPS with a self-signed certificate created at install time. The Host ID shown on both sides is derived from the certificate fingerprint. The agent is meant to be reachable only on private networks (10/8, 172.16/12, 192.168/16, loopback) — do not expose its port to the public internet.
- **Beszel.** Beszel's API is plain HTTP; use it only on trusted networks (the app shows a warning).
- **Signed builds.** Release binaries are built by GitHub Actions from tagged source. The macOS build is ad-hoc signed; the Windows installer is unsigned. Verify release checksums (`SHA256-*.txt` assets) before running.

## Out of scope

- Issues that require a compromised local account or physical access to an unlocked machine.
- Missing hardening on the unsigned local builds that cannot be fixed without paid OS code-signing certificates.
