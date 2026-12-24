$ErrorActionPreference = "Stop"

$Root = Split-Path -Parent $PSScriptRoot
Push-Location $Root
try {
    flutter_rust_bridge_codegen generate --config-file "$Root\flutter_rust_bridge.yaml"
} finally {
    Pop-Location
}
