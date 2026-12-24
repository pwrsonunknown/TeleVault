# Contributing to TeleVault

Thank you for helping improve TeleVault! Before submitting a pull request, please ensure your changes follow our privacy, polyglot boundary, and code-quality guidelines.

## Architecture Rules

1. **Respect Polyglot Boundaries:**
   - Networking (MTProto), encryption, SQLite persistence, sync diffing, and loopback HTTP/WebDAV belong in `core_rust/`.
   - UI state, Fluent theming, animations, and desktop UX belong in `ui_flutter/`.
   - Windows UAC administrative tasks belong exclusively in `win_helper_cs/`.
2. **Preserve Zero-Telemetry & AV-Safe Invariants:**
   - Do **not** add telemetry, analytics, auto-updaters, or external relay endpoints.
   - Do **not** add UPX/binary packers, hidden `cmd.exe`/`powershell.exe` child process spawns, or `%TEMP%` executable drops.
   - Never hardcode `api_id`, `api_hash`, tokens, or sample user data.

## Development Workflow

```powershell
# 1. Regenerate FFI bindings if core_rust/src/api/* changed
powershell -ExecutionPolicy Bypass -File scripts\gen_ffi.ps1

# 2. Run Rust tests
cd core_rust
cargo test

# 3. Analyze Flutter UI
cd ..\ui_flutter
flutter analyze

# 4. Build C# UAC helper
cd ..\win_helper_cs
dotnet build -c Release
```
