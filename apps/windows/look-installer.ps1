# Installs, updates and removes on GitHub's machine what installer.ps1 made, and looks at what is there afterwards.
#   apps\windows\look-installer.ps1 -App <folder built with -Demo> -Pictures <folder>
param([Parameter(Mandatory)][string]$App, [Parameter(Mandatory)][string]$Pictures)
$ErrorActionPreference = 'Stop'
if (-not $env:GITHUB_ACTIONS) { throw 'Only for machines that are thrown away afterwards' }
$Pictures = (New-Item -ItemType Directory -Force $Pictures).FullName
$folder = "$env:LOCALAPPDATA\Programs\Tiptop Remote"
$exe = "$folder\Tiptop Remote.exe"
$lists = "$env:LOCALAPPDATA\Tiptop Remote"
$store = "$env:LOCALAPPDATA\Packages\biskremer.TiptopRemote_drsmqkmzvjyq0\LocalState\Tiptop"
$entry = "$([Environment]::GetFolderPath('Programs'))\Tiptop Remote.lnk"
$run = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'
$apps = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'

function Must($is, $what) { if (-not $is) { throw "Not so: $what" }; "ok: $what" }
function Picture($name) {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $size = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $picture = [Drawing.Bitmap]::new($size.Width, $size.Height)
    [Drawing.Graphics]::FromImage($picture).CopyFromScreen(0, 0, 0, 0, $picture.Size)
    $picture.Save("$Pictures\$name.png")
}
function Setup($file) {
    $setup = Start-Process $file '/VERYSILENT /SUPPRESSMSGBOXES /LOG' -PassThru
    if (-not $setup.WaitForExit(180000)) { Picture 'stuck'; $setup.Kill(); throw 'It took too long' }
    $setup.ExitCode
}
function Ours { @(Get-Process 'Tiptop Remote' -ErrorAction SilentlyContinue | Where-Object Path -eq $exe) }
function Said { @(Get-ItemProperty $apps -ErrorAction SilentlyContinue | Where-Object DisplayName -eq 'Tiptop Remote') }

foreach ($version in '1.0.0', '2.0.0') { & "$PSScriptRoot\installer.ps1" -App $App -Out "$env:RUNNER_TEMP\setup-$version" -Try $version }

'== What a person sees'
foreach ($look in 'light', 'dark') {
    Set-ItemProperty HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize AppsUseLightTheme ([int]($look -eq 'light'))
    $window = Start-Process "$env:RUNNER_TEMP\setup-1.0.0\Tiptop-Setup.exe" -PassThru
    Start-Sleep 6
    Picture "installer-$look"
    Get-Process 'Tiptop-Setup*' | Stop-Process -Force
    Start-Sleep 1
}
Must (-not (Test-Path $folder)) 'nothing is installed before the press'

'== The first time'
New-Item -ItemType Directory -Force $lists | Out-Null
Set-Content "$lists\kept.sealed" 'mine'
Must ((Setup "$env:RUNNER_TEMP\setup-1.0.0\Tiptop-Setup.exe") -eq 0) 'it installs'
Start-Sleep 5
Must (Ours) 'Tiptop opens by itself'
Must (Test-Path $entry) 'it is in the Start menu'
Must ((Said).Count -eq 1 -and (Said).DisplayVersion -eq '1.0.0') 'Windows lists it once'
Must (-not (Get-ItemProperty HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\* | Where-Object DisplayName -eq 'Tiptop Remote')) 'nothing is written for the whole PC'
Ours | Stop-Process -Force

'== A new version over one that is open'
Set-Content "$folder\old.dll" 'from an older version'
Start-Process $exe '--demo'
Start-Sleep 8
$old = (Ours).Id
Must $old 'the old one is open'
$began = Get-Date
Must ((Setup "$env:RUNNER_TEMP\setup-2.0.0\Tiptop-Setup.exe") -eq 0) 'the new one goes over it'
"It took $([int]((Get-Date) - $began).TotalSeconds) seconds"
Start-Sleep 5
Must (-not (Get-Process -Id $old -ErrorAction SilentlyContinue)) 'the old one was closed'
Must (Ours) 'the new one is open'
Must (-not (Test-Path "$folder\old.dll")) 'no library of an older version stays'
Must ((Said).Count -eq 1 -and (Said).DisplayVersion -eq '2.0.0') 'Windows lists only the new one'

'== Removed while it is open'
Set-ItemProperty $run 'Tiptop Remote' "`"$exe`" --in-background"
if (-not (Test-Path $approved)) { New-Item $approved -Force | Out-Null }
Set-ItemProperty $approved 'Tiptop Remote' ([byte[]](2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
# Another program with the same name, as the Store's would be.
$other = (New-Item -ItemType Directory -Force "$env:RUNNER_TEMP\other").FullName
Copy-Item "$env:SystemRoot\System32\ping.exe" "$other\Tiptop Remote.exe"
$stranger = Start-Process "$other\Tiptop Remote.exe" '-n 300 127.0.0.1' -WindowStyle Hidden -PassThru
Must (Ours) 'it is open'
Start-Process "$folder\unins000.exe" '/VERYSILENT /SUPPRESSMSGBOXES' -Wait
for ($i = 0; $i -lt 30 -and (Test-Path $folder); $i++) { Start-Sleep 1 }
if (Test-Path $folder) { Get-ChildItem $folder -Recurse | ForEach-Object FullName }
Must (-not (Test-Path $folder)) 'its folder is gone'
Must (-not (Ours)) 'it is closed'
Must (-not $stranger.HasExited) 'a program elsewhere with the same name goes on'
Must (-not (Test-Path $entry)) 'it is out of the Start menu'
Must (-not (Said)) 'Windows lists it no more'
foreach ($key in $run, $approved) { Must ($null -eq (Get-ItemProperty $key).'Tiptop Remote') "no start with Windows is left in $(Split-Path $key -Leaf)" }
Must ((Get-Content "$lists\kept.sealed") -eq 'mine') 'the lists stay'
$stranger | Stop-Process -Force
'Left for notifications:'
Get-ChildItem HKCU:\Software\Classes\AppUserModelId -ErrorAction SilentlyContinue | Where-Object { "$($_.GetValue('DisplayName'))" -like '*Tiptop*' } | ForEach-Object Name

"== Beside the Store's copy"
New-Item -ItemType Directory -Force $store | Out-Null
Set-Content "$store\moved.sealed" 'x'
Must ((Setup "$env:RUNNER_TEMP\setup-2.0.0\Tiptop-Setup.exe") -ne 0) 'it says no'
Must (-not (Test-Path $folder)) 'and installs nothing'
Remove-Item -Recurse "$env:LOCALAPPDATA\Packages\biskremer.TiptopRemote_drsmqkmzvjyq0"

'== What Defender says today'
$defender = "$env:ProgramFiles\Windows Defender\MpCmdRun.exe"
if (Test-Path $defender) {
    & $defender -SignatureUpdate | Select-Object -Last 2
    & $defender -Scan -ScanType 3 -File "$env:RUNNER_TEMP\setup-2.0.0\Tiptop-Setup.exe" -DisableRemediation
    "It ended with $LASTEXITCODE. 0: nothing found"
} else { 'There is none on this machine' }
$global:LASTEXITCODE = 0
