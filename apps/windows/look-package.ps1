# Installs the demo in a package on GitHub's machine and looks at what a package does in its own way.
#   apps\windows\look-package.ps1 -App <folder built with -Demo> -Pictures <folder>
param([Parameter(Mandatory)][string]$App, [Parameter(Mandatory)][string]$Pictures)
$ErrorActionPreference = 'Stop'
if (-not $env:GITHUB_ACTIONS) { throw 'Only for machines that are thrown away afterwards' }
$file = "$env:RUNNER_TEMP\try.msix"
& "$PSScriptRoot\package.ps1" -App $App -Out $file -Try
"$([int]((Get-Item $file).Length / 1MB)) MB"
$next = "$env:RUNNER_TEMP\try-2.msix"
& "$PSScriptRoot\package.ps1" -App $App -Out $next -Try -TryVersion 2.0.0.0
$run = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$plain = 'HKCU:\Software\Classes\AppUserModelId'
$before = @(Get-ChildItem $plain -ErrorAction SilentlyContinue).Count

Add-AppxPackage $file -AllowUnsigned
$installed = Get-AppxPackage TiptopTry
if ("$($installed.Status)" -ne 'Ok') { throw "Windows says about the package: $($installed.Status)" }
$rules = @(Get-NetFirewallRule | Where-Object DisplayName -like '*Tiptop Try*')
if (-not $rules) { $rules = @(Get-NetFirewallApplicationFilter | Where-Object Program -like '*TiptopTry*' | Get-NetFirewallRule) }
$rules | ForEach-Object { $port = $_ | Get-NetFirewallPortFilter; "Firewall: $($_.DisplayName), $($_.Direction), $($_.Profile), $($port.Protocol) $($port.LocalPort)" }
if ($rules.Count -ne 1 -or $rules[0].Profile -ne 'Private' -or $rules[0].Direction -ne 'Inbound') { throw 'There should be one firewall rule, inbound and for private networks only' }

& "$PSScriptRoot\look.ps1" -App "$env:LOCALAPPDATA\Microsoft\WindowsApps\tiptop-try.exe" -Pictures $Pictures -Packaged -Next $next

if ((Get-ItemProperty $run -ErrorAction SilentlyContinue).'Tiptop Remote') { throw 'The package wrote the entry of a plain copy' }
if (@(Get-ChildItem $plain -ErrorAction SilentlyContinue).Count -ne $before) { throw 'The package wrote the notifications of a plain copy' }
Remove-AppxPackage (Get-AppxPackage TiptopTry).PackageFullName
if (Get-AppxPackage TiptopTry) { throw 'It is still there' }
