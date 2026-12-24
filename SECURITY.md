# Security & Privacy Policy

## Architectural Privacy Invariants

TeleVault is designed from clean source code to uphold the following guarantees:

1. **Zero Telemetry & Zero Third-Party Relays:** Network traffic goes exclusively to official Telegram MTProto data centers (and explicit user-triggered remote URL uploads).
2. **Loopback Isolation (`127.0.0.1`):** WebDAV (`/dav/<token>/TeleVault/`), media range streaming (`/stream/<token>/<entry_id>`), and local REST endpoints bind strictly to `127.0.0.1` and authenticate via SHA-256 verified capability tokens.
3. **At-Rest Local Encryption:**
   - Telegram `api_id`, `api_hash`, MTProto session data, and thumbnails are encrypted locally via **Windows DPAPI** (`CryptProtectData` scoped to current user + entropy) and **AES-256-GCM**.
   - Client-side Vault folders/files use **Argon2id + AES-256-GCM** (`TVENC1`) and fail closed when locked.
4. **Least-Privilege Process Boundary:** `TeleVault.exe` runs un-elevated (`asInvoker`). Windows service, firewall, and Explorer registry actions are isolated in `ElevateWorker.exe` (`requireAdministrator`) over a single-use Named Pipe.

## Reporting a Vulnerability

If you discover a security or cryptography issue:
- **Do not** open a public GitHub issue with exploit details.
- Report the issue privately via GitHub **Private Vulnerability Reporting** (Security Advisories) with reproduction steps, affected component (`core_rust`, `ui_flutter`, or `win_helper_cs`), and impact summary.
