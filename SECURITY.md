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

- **Network access.** Desktop apps contact Vast.ai and configured host addresses; some features also contact external services such as GitHub for updates and an exchange-rate provider. The Linux desktop client uses a loopback server with a per-launch cookie.
- **Credential storage.**
  - Saved credentials are local to the desktop account. Protect the account, its files and backups; storage details can differ by platform and version.
  - The API key is removed by **Disconnect**; host credentials by **Forget this host**.
- **Vast.ai key scope.** Use a key with the smallest scope that fits your use: read access for monitoring; add `billing_read` for payout history and `machine_write` only if you want to make host changes from the app.
- **Agent.** The Linux agent serves HTTPS with a self-signed certificate created at install time. Compare the Host ID shown in the app against the installer output obtained through a trusted channel before accepting a connection; it is derived from the certificate fingerprint. Restrict agent access with a firewall to trusted clients, even on private networks. Do not expose its port to the public internet.
- **Agent controls.** GPU power and fan changes use a root-owned copy of the agent binary at `/usr/local/libexec/vast-monitor-agent-helper`, executable only by the agent account through a named-user ACL; no sudoers rule is installed. The installer verifies the staged helper against `VAST_AGENT_TRUSTED_SHA256` from an independently trusted source before replacing it atomically. Updates keep a working restricted helper until its replacement is verified; legacy world-accessible helpers are revoked without re-enabling controls. Manual checkout enable/refresh requires setting the variable to a digest obtained from the signed manifest or another trusted channel.
- **Release builds.** The macOS build is ad-hoc signed; the Windows installer is unsigned. Release checksums (`SHA256-*.txt` and `.sha256` assets) are convenience checks and are not independent authenticity proof. Linux agent releases are authenticated by `Vast-Monitor-release-manifest.sig`, an ECDSA P-256 SHA-256 signature over `Vast-Monitor-release-manifest.json`, which lists the exact size and SHA-256 of every published asset. `install-agent.sh` verifies the signature with the embedded release public key, verifies the exact agent tarball size and digest, and fails closed for unsupported architectures or missing, invalid or unsigned manifests with no source fallback. The bootstrap script itself is fetched over HTTPS from the repository's `main` branch; release assets are authenticated by the pinned key. A valid older signed release can still be replayed; this is not rollback protection. An updater or helper installed before signed-manifest verification is a one-time trust boundary and cannot be retroactively authenticated.
- **Release signing key.** The release signing private key exists only as the GitHub Actions secret `VAST_RELEASE_SIGNING_KEY` and must be backed up offline in encrypted storage, never committed or shared. To rotate it, create a new P-256 key, publish a transitional release signed with the old key that embeds the new public key in `install-agent.sh`, verify that release, then sign subsequent releases with the new key. Existing installers embed a single public key, so each host needs that signed transitional update before it can verify releases under the new key.

## Reporting context

Please include relevant local access or signing assumptions when reporting an issue; they do not automatically exclude a report.
