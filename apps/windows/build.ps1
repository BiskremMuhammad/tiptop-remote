# Builds the Windows app into dist\windows. Needs Rust, the .NET 10 SDK and the C++ build tools of Visual Studio.
#   apps\windows\build.ps1          the app
#   apps\windows\build.ps1 -Demo    with pretend computers: start it with --demo
param([switch]$Demo, [switch]$EngineOnly)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$target = 'x86_64-pc-windows-msvc'
Set-Location $root

# The engine, and C# that calls it. The generated file is never committed.
$features = if ($Demo) { 'uniffi,demo' } else { 'uniffi' }
cargo build --locked --release --package tiptop-engine --lib --target $target --features $features
$built = "$(if ($env:CARGO_TARGET_DIR) { $env:CARGO_TARGET_DIR } else { 'target' })\$target\release"
$tools = "$root\target\tools"
# This one goes with the uniffi version in packages\engine\Cargo.toml.
$generator = 'v0.12.1+v0.32.2'
if (-not (Test-Path "$tools\$generator\bin\uniffi-bindgen-cs.exe")) {
    cargo install uniffi-bindgen-cs --locked --git https://github.com/NordSecurity/uniffi-bindgen-cs --tag $generator --root "$tools\$generator"
}
$made = "$PSScriptRoot\obj\engine"
New-Item -ItemType Directory -Force $made | Out-Null
& "$tools\$generator\bin\uniffi-bindgen-cs.exe" --library "$built\tiptop_engine.dll" --config packages\engine\uniffi.toml --no-format --out-dir $made
Copy-Item "$built\tiptop_engine.dll" $made
if ($EngineOnly) { return }

$out = "$root\dist\windows\Tiptop Remote"
if (Test-Path $out) { Remove-Item -Recurse $out }
dotnet publish "$PSScriptRoot\Tiptop.csproj" --configuration Release --output $out "-p:Demo=$Demo"
Write-Host "Ready: $out"
