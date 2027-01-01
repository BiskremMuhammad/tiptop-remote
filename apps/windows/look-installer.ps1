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
function Setup($file, $more = '') {
    $setup = Start-Process $file "/VERYSILENT /SUPPRESSMSGBOXES /LOG $more" -PassThru
    if (-not $setup.WaitForExit(180000)) { Picture 'stuck'; $setup.Kill(); throw 'It took too long' }
    $setup.ExitCode
}
function Ours { @(Get-Process 'Tiptop Remote' -ErrorAction SilentlyContinue | Where-Object Path -eq $exe) }
function Said { @(Get-ItemProperty $apps -ErrorAction SilentlyContinue | Where-Object DisplayName -eq 'Tiptop Remote') }

function Look($name, $file, $options) {
    foreach ($look in 'light', 'dark') {
        Set-ItemProperty HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize AppsUseLightTheme ([int]($look -eq 'light'))
        if ($options) { Start-Process $file $options } else { Start-Process $file }
        Start-Sleep 6
        Picture "$name-$look"
        # An uninstaller goes on from a copy of itself under another name.
        Get-Process | Where-Object { $_.Name -like 'Tiptop-Setup*' -or $_.Name -like 'unins*' -or $_.Name -like '_un*' -or $_.Name -like '_iu*' } | Stop-Process -Force
        Start-Sleep 1
    }
}

foreach ($version in '1.0.0', '2.0.0', '3.0.0') { & "$PSScriptRoot\installer.ps1" -App $App -Out "$env:RUNNER_TEMP\setup-$version" -Try $version }

'== What a person sees'
Look 'installer' "$env:RUNNER_TEMP\setup-1.0.0\Tiptop-Setup.exe"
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
Look 'installer-update' "$env:RUNNER_TEMP\setup-2.0.0\Tiptop-Setup.exe"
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
Must (-not (Test-Path "$folder.before")) 'nothing of the old one is left beside it'

"== An older version, and one that can't get in"
Ours | Stop-Process -Force
Look 'installer-newer' "$env:RUNNER_TEMP\setup-1.0.0\Tiptop-Setup.exe"
Must ((Setup "$env:RUNNER_TEMP\setup-1.0.0\Tiptop-Setup.exe" '/AFTER=quietly') -ne 0) 'an older one stays out'
Start-Sleep 3
Must ((Said).DisplayVersion -eq '2.0.0') 'the newer one is still there'
Must (Ours) 'and runs again'
Ours | Stop-Process -Force
Start-Sleep 1
# Somebody works in its folder, so Windows moves nothing.
$holder = Start-Process cmd '/c ping -n 60 127.0.0.1 >nul' -WorkingDirectory $folder -WindowStyle Hidden -PassThru
$before = (Get-ChildItem $folder -Recurse -File | Get-FileHash).Hash -join ''
Must ((Setup "$env:RUNNER_TEMP\setup-3.0.0\Tiptop-Setup.exe" '/AFTER=quietly') -ne 0) 'it says that it did not work'
Start-Sleep 3
Must ((Said).DisplayVersion -eq '2.0.0' -and ((Get-ChildItem $folder -Recurse -File | Get-FileHash).Hash -join '') -eq $before) 'the old one is whole'
Must (Ours) 'and runs again'
Ours | Stop-Process -Force
Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -eq $holder.Id -or $_.ParentProcessId -eq $holder.Id } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
# It ends in the middle, when the old one is already aside.
$log = "$env:RUNNER_TEMP\middle.txt"
$setup = Start-Process "$env:RUNNER_TEMP\setup-3.0.0\Tiptop-Setup.exe" "/VERYSILENT /SUPPRESSMSGBOXES /LOG=`"$log`"" -PassThru
for ($i = 0; $i -lt 600 -and -not (Test-Path "$folder.before"); $i++) { Start-Sleep -Milliseconds 50 }
Must (Test-Path "$folder.before") 'the old one is put aside first'
Get-Process 'Tiptop-Setup*' | Stop-Process -Force
Start-Sleep 2
Must ((Setup "$env:RUNNER_TEMP\setup-3.0.0\Tiptop-Setup.exe" '/AFTER=closed') -eq 0) 'the next try gets in'
Must ((Said).DisplayVersion -eq '3.0.0' -and -not (Test-Path "$folder.before")) 'and leaves nothing behind'
Start-Sleep 3
Must (-not (Ours)) 'it stays closed when that was asked'

'== It brings a new version by itself'
$web = (New-Item -ItemType Directory -Force "$env:RUNNER_TEMP\web").FullName
& "$PSScriptRoot\installer.ps1" -App $App -Out "$web\windows\v4.0.0+4" -Try '4.0.0'
$new = Get-Item "$web\windows\v4.0.0+4\Tiptop-Setup.exe"
# A key that lives as long as this machine. The app takes another one than ours only in a build with pretend computers.
$openssl = "$env:ProgramFiles\Git\usr\bin\openssl.exe"
& $openssl genpkey -algorithm ed25519 -out "$env:RUNNER_TEMP\key.pem"
& $openssl pkey -in "$env:RUNNER_TEMP\key.pem" -pubout -outform DER -out "$env:RUNNER_TEMP\key.der"
$key = [Convert]::ToBase64String([IO.File]::ReadAllBytes("$env:RUNNER_TEMP\key.der")[-32..-1])
function Publish($sum) {
    $list = "tiptop windows update v1`nversion 4.0.0`nbuild 4`nsize $($new.Length)`nsha256 $sum`ndate 2027-01-05T10:00:00Z`n"
    [IO.File]::WriteAllText("$env:RUNNER_TEMP\list", $list)
    & $openssl pkeyutl -sign -rawin -inkey "$env:RUNNER_TEMP\key.pem" -in "$env:RUNNER_TEMP\list" -out "$env:RUNNER_TEMP\list.sig"
    [IO.File]::WriteAllText("$web\windows.txt", "$([Convert]::ToBase64String([IO.File]::ReadAllBytes("$env:RUNNER_TEMP\list.sig")))`n$list")
}
$site = Start-Process python "-m http.server 8123 --bind 127.0.0.1 --directory `"$web`"" -WindowStyle Hidden -PassThru
$place = (New-Item -ItemType Directory -Force "$env:RUNNER_TEMP\place").FullName
$options = "--demo --after --updates http://127.0.0.1:8123 --folder `"$place`" --own 3 --key $key"
Start-Sleep 2
# The list is signed, and the file is another one.
Publish ('0' * 64)
$old = Start-Process $exe $options -PassThru
Start-Sleep 25
Must (-not $old.HasExited -and (Said).DisplayVersion -eq '3.0.0') 'a file with another SHA-256 is never started'
Must (@(Get-ChildItem $place -Recurse -File -ErrorAction SilentlyContinue).Count -eq 0) 'and is thrown away'
$old | Stop-Process -Force
Publish (Get-FileHash $new).Hash.ToLower()
$old = Start-Process $exe $options -PassThru
for ($i = 0; $i -lt 120 -and (Said).DisplayVersion -ne '4.0.0'; $i++) { Start-Sleep 1 }
"It took $i seconds"
Start-Sleep 8
Must ((Said).DisplayVersion -eq '4.0.0') 'the new version is in'
Must $old.HasExited 'the old one ended'
Must (Ours) 'the new one runs'
Must (-not (Test-Path "$folder.before")) 'nothing of the old one is left'
$site | Stop-Process -Force

'== Removed while it is open'
Must ((Get-ItemProperty $apps | Where-Object DisplayName -eq 'Tiptop Remote').UninstallString -like '*/SILENT /ASK') 'Windows asks in our words'
Look 'installer-remove' "$folder\unins000.exe" '/SILENT /ASK'
Must (Test-Path $exe) 'nothing is removed before the press'
if (-not (Ours)) { Start-Process $exe '--demo'; Start-Sleep 5 }
Must (-not (Get-Process | Where-Object { $_.MainWindowTitle -eq 'Tiptop Remote' -and $_.Name -ne 'Tiptop Remote' })) 'no window of an installer is left open'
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
Look 'installer-store' "$env:RUNNER_TEMP\setup-2.0.0\Tiptop-Setup.exe"
Must ((Setup "$env:RUNNER_TEMP\setup-2.0.0\Tiptop-Setup.exe") -ne 0) 'it says no'
Must (-not (Test-Path $folder)) 'and installs nothing'
Remove-Item -Recurse "$env:LOCALAPPDATA\Packages\biskremer.TiptopRemote_drsmqkmzvjyq0"
# Windows deletes that folder with the Store's copy. Then ours can come back.
Must ((Setup "$env:RUNNER_TEMP\setup-2.0.0\Tiptop-Setup.exe" '/AFTER=closed') -eq 0) 'once that one is gone, it installs again'
Start-Process "$folder\unins000.exe" '/VERYSILENT /SUPPRESSMSGBOXES' -Wait
for ($i = 0; $i -lt 30 -and (Test-Path $folder); $i++) { Start-Sleep 1 }
Must (-not (Test-Path $folder)) 'and can be removed again'
Remove-Item -Recurse $lists

'== What Defender says today'
$defender = "$env:ProgramFiles\Windows Defender\MpCmdRun.exe"
if (Test-Path $defender) {
    & $defender -SignatureUpdate | Select-Object -Last 2
    & $defender -Scan -ScanType 3 -File "$env:RUNNER_TEMP\setup-2.0.0\Tiptop-Setup.exe" -DisableRemediation
    "It ended with $LASTEXITCODE. 0: nothing found"
} else { 'There is none on this machine' }
$global:LASTEXITCODE = 0
