# TeleVault

**A privacy-first Windows desktop cloud drive backed directly by your personal Telegram account via official MTProto data centers.**

TeleVault turns your Telegram **Saved Messages** and private **Telegram Channels** into an organized, encrypted desktop cloud drive with zero third-party relays, zero telemetry, native Windows File Explorer mounting, client-side AES-256-GCM Vaults, and built-in media & Office document previews.

---

## Key Features

- **Direct MTProto Connectivity (Zero Relays / Zero Telemetry)**
  - Connects directly to Telegram's official data centers using your own `api_id` and `api_hash` from [my.telegram.org](https://my.telegram.org).
  - Supports **Phone + SMS/Telegram Code**, **QR Code Login**, and **2FA Cloud Password**, plus automatic local index isolation when switching Telegram accounts.
- **Google Drive–Inspired Cloud Explorer**
  - Sidebar navigation with **My Drive (Saved Messages)**, **Private Channel Drives**, **Recent**, **Starred**, and **Bin** (with restore & empty-bin flows).
  - **Recursive Nested Folder Uploads** (drag-and-drop or `+ New -> Folder upload`) mirroring local subfolder trees into Telegram, plus optional single-ZIP mode and bounded remote URL uploads.
  - **2 GB Auto-Chunking (`>2 GB` split)** for large files, durable background transfer queue with FloodWait exponential backoff, and atomic temporary-file downloads verified by exact byte count.
  - **Floating Live Transfer Tray** showing aggregate percentage, rolling throughput, approximate time left, and per-file progress rings.
  - Full right-click context menus (**Preview**, **Download...** with Windows folder picker, **Rename** `F2`, **Make a copy**, **Organise · Move to folder**, **Star**, **File details**, **Move to bin** `Del`, **Remove from index**, and **Delete permanently**).
- **Built-In Media & Document Previews**
  - **Video & Audio Streaming:** Instant HTTP `Range` streaming (`127.0.0.1`) via `media_kit` / `libmpv-2.dll`.
  - **PDF Viewer:** Built-in `pdfx` viewer with page navigation.
  - **Office & Text Previews:** Offline in-app extraction and rendering for `.pptx` slides + speaker notes, `.xlsx`/`.csv`/`.tsv` multi-sheet tables, `.docx` documents, `.txt`/`.md`/`.json`/code files, and zoomable image previews.
- **3-Way Sync Engine & Safety Guards**
  - Compares **Local**, **Remote**, and **Last Synced** baseline trees before mutating files.
  - Explicit conflict resolution dialog (**Keep Local**, **Keep Remote**, **Keep Both**) and a **>50% mass-deletion guard**.
- **Client-Side AES-256-GCM Vaults & Local Encryption**
  - Encrypts API credentials, session blobs, thumbnails, and metadata locally using **Windows DPAPI** + **AES-256-GCM**.
  - Optional **Argon2id + AES-256-GCM** per-folder/per-file encrypted Vaults with fail-closed lock state and recovery key export.
- **Loopback WebDAV Drive Mount (`127.0.0.1:8551`) & Isolated Windows UAC**
  - Mounts `http://127.0.0.1:8551/dav/<token>/TeleVault/` into Windows File Explorer with SHA-256 capability token authentication (read-only by default).
  - Main GUI (`TeleVault.exe`) runs **non-elevated** (`asInvoker`) so Windows UIPI permits File Explorer drag-and-drop; admin tasks (`WebClient` service, loopback firewall rule, Explorer context menu) are isolated to `ElevateWorker.exe` (`requireAdministrator`) via Win32 `ShellExecuteExW("runas")` and Named Pipe IPC.

---

## Architecture

```text
TeleVault/
├── core_rust/        # Rust core: grammers-client MTProto, Tokio transfer pools,
│                     # SQLite indexing, AES-256-GCM vault, 3-way sync, Axum 127.0.0.1 server
├── ui_flutter/       # Flutter Windows Desktop UI: Fluent/PC Manager styling,
│                     # Riverpod state, desktop_drop, media_kit, pdfx
├── win_helper_cs/    # .NET 8 C# UAC helper (ElevateWorker.exe) for native Win32 admin tasks
└── scripts/          # FFI codegen & release staging/signing helpers
```

---

## Security & Privacy Invariants

1. **Strict Network Boundary:** No analytics, crash reporters, auto-updaters, or external relay servers. Only official Telegram MTProto DCs (and explicit user-initiated remote URL uploads) are contacted externally; WebDAV, local REST API, and media streaming bind strictly to `127.0.0.1`.
2. **AV-Clean Windows Packaging:** Never uses UPX/binary packers, hidden `cmd.exe`/`powershell.exe` child processes, or runtime executable drops in `%TEMP%`.
3. **Never Hardcode Secrets:** API credentials live only in your local DPAPI-encrypted SQLite store (or optional git-ignored `.env.local`).

See [SECURITY.md](SECURITY.md) for full details.

---

## Download (Windows 10/11 x64)

Download `TeleVault-v0.1.0-win-x64.zip` from [GitHub Releases](https://github.com/pwrsonunknown/TeleVault/releases), extract the folder cleanly, and launch `TeleVault.exe`.

---

## Building from Source (Windows 10/11 x64)

### Prerequisites
- [Rust](https://rustup.rs/) (`stable-pc-windows-msvc`) + `cargo install flutter_rust_bridge_codegen --version 2.7.0`
- [Flutter SDK](https://docs.flutter.dev/get-started/install/windows) (`flutter config --enable-windows-desktop`)
- [.NET 8 SDK](https://dotnet.microsoft.com/download/dotnet/8.0)
- Visual Studio 2022 / Build Tools with **Desktop development with C++** (`MSVC v143` + Windows SDK) and **CMake**

### 1. Run Unit Tests & Static Analysis
```powershell
cd core_rust
cargo test

cd ..\ui_flutter
flutter pub get
flutter analyze
```

### 2. Optional Developer Environment Override
Copy `.env.example` to `.env.local` (already git-ignored) if you want `api_id` / `api_hash` pre-loaded during local development, or enter them directly in the app's encrypted setup screen:
```ini
TELEVAULT_API_ID=123456
TELEVAULT_API_HASH=your_api_hash_here
```

### 3. Build & Stage Release Bundle
```powershell
# Builds core_rust.dll, self-contained ElevateWorker.exe, Flutter Windows Release,
# stages binaries into dist\TeleVault\, and signs with a local dev certificate:
powershell -ExecutionPolicy Bypass -File scripts\build_and_sign.ps1
```

If you modify Rust FFI APIs under `core_rust/src/api/`, regenerate the Dart/C bridge first:
```powershell
powershell -ExecutionPolicy Bypass -File scripts\gen_ffi.ps1
```

---

## Disclaimer

TeleVault is an independent open-source client and is not affiliated with Telegram FZ-LLC. Please ensure your usage complies with Telegram's Terms of Service.

## License

Released under the [MIT License](LICENSE).
