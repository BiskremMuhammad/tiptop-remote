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

# Our window, by what a screen reader sees of it.
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing, System.Windows.Forms
$tree = [Windows.Automation.TreeScope]
function Ground { Get-Process 'Tiptop Window' -ErrorAction SilentlyContinue | Where-Object MainWindowHandle -ne 0 | Select-Object -First 1 }
function Shown {
    for ($i = 0; $i -lt 60; $i++) { if ($it = Ground) { return [Windows.Automation.AutomationElement]::FromHandle($it.MainWindowHandle) }; Start-Sleep -Milliseconds 500 }
    Picture 'no-window'; throw 'Our window did not come'
}
function Words { try { if ($it = Ground) { [Windows.Automation.AutomationElement]::FromHandle($it.MainWindowHandle).FindAll($tree::Descendants, [Windows.Automation.Condition]::TrueCondition) | ForEach-Object { $_.Current.Name } | Where-Object { $_ } } } catch { } }
function Until($words, $seconds = 60) {
    $end = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $end) { if ((Words) -contains $words) { return "ok: it says '$words'" }; Start-Sleep -Milliseconds 200 }
    Picture 'not-said'; throw "It never said '$words', but: $((Words) -join ' | ')"
}
function Press($name) {
    $button = (Shown).FindAll($tree::Descendants, [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $name)) | Where-Object { $_.Current.ControlType -eq [Windows.Automation.ControlType]::Button } | Select-Object -First 1
    if (-not $button) { Picture 'no-button'; throw "No button '$name'" }
    $button.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
}
function Gone { for ($i = 0; $i -lt 300 -and (Get-Process 'Tiptop Window', 'Tiptop-Setup*', '_unins*', 'unins*' -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 200 }; -not (Get-Process 'Tiptop Window', 'Tiptop-Setup*' -ErrorAction SilentlyContinue) }
function Dress($look, $text = 100) {
    Set-ItemProperty HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize AppsUseLightTheme ([int]($look -eq 'light'))
    New-Item HKCU:\Software\Microsoft\Accessibility -Force | Out-Null
    Set-ItemProperty HKCU:\Software\Microsoft\Accessibility TextScaleFactor $text
}
# What the installers unpack goes away again with them.
# Only Inno Setup's uninstaller can't delete itself. Its next run does that (`DeleteResidualTempUninstallDirs`).
function Folders { @(Get-ChildItem $env:TEMP -Filter 'is-*' -Directory | Where-Object { -not (Test-Path "$($_.FullName)\_unins-done.tmp") } | ForEach-Object Name) }
function Mess($when) {
    for ($i = 0; $i -lt 50 -and ($left = @(Folders | Where-Object { $_ -notin $script:known })); $i++) { Start-Sleep -Milliseconds 200 }
    $left | ForEach-Object { $_; Get-ChildItem "$env:TEMP\$_" -Recurse | ForEach-Object FullName }
    Must (-not $left) "no folder is left behind $when"
}

# Only the window and a little around it.
function Cut($name) {
    $at = (Shown).Current.BoundingRectangle
    $picture = [Drawing.Bitmap]::new([int]$at.Width + 48, [int]$at.Height + 48)
    [Drawing.Graphics]::FromImage($picture).CopyFromScreen([int]$at.X - 24, [int]$at.Y - 24, 0, 0, $picture.Size)
    $picture.Save("$Pictures\$name.png")
}

foreach ($version in '1.0.0', '2.0.0', '3.0.0') { & "$PSScriptRoot\installer.ps1" -App $App -Out "$env:RUNNER_TEMP\setup-$version" -Try $version }

$script:known = Folders
'== What a person sees'
$window = "$PSScriptRoot\obj\setup\Tiptop Window.exe"
foreach ($look in 'light', 'dark') {
    foreach ($page in 'Install', 'Installing', 'Update', 'Updating', 'OldWindows', 'Arm', 'Newer', 'Other', 'Failed', 'UpdateFailed', 'Remove', 'Removing', 'RemoveFailed', 'Removed') {
        foreach ($text in 100, 200) {
            if ($text -eq 200 -and $page -notin 'Install', 'Update', 'Arm', 'Other', 'Remove') { continue }
            Dress $look $text
            $shown = Start-Process $window "--look $page" -PassThru
            Shown | Out-Null
            Start-Sleep 1
            Cut "window-$page-$look$(if ($text -gt 100) { "-$text" })"
            $shown | Stop-Process -Force
            $shown.WaitForExit()
        }
    }
}
Dress light

'== Cancelled before and in the middle'
$one = "$env:RUNNER_TEMP\setup-1.0.0\Tiptop-Setup.exe"
# First what the installer does when our window calls.
$log = "$env:RUNNER_TEMP\cancelled.txt"
$setup = Start-Process $one "/VERYSILENT /SUPPRESSMSGBOXES /AFTER=window /WINDOW=1234567 /LOG=`"$log`"" -PassThru
for ($i = 0; $i -lt 600 -and @(Get-ChildItem $folder -ErrorAction SilentlyContinue).Count -lt 20; $i++) { Start-Sleep -Milliseconds 20 }
$began = Get-Date
$stop = [Threading.Mutex]::new($false, 'Tiptop-Setup-stop-1234567')
if (-not $setup.WaitForExit(60000)) { $setup.Kill() }
$stop.Dispose()
$took = (Get-Date) - $began
"It ended with $($setup.ExitCode), $([int]$took.TotalMilliseconds) ms after that"
if ($took.TotalSeconds -gt 3) { "Called at $($began.ToUniversalTime().ToString('HH:mm:ss.fff'))"; Get-Content $log | Select-Object -Last 60 }
if ($setup.ExitCode -eq 0 -or (Test-Path $folder)) { Select-String 'called* it off|called off|calls it off|cancel|Rolling|raised|rror' $log | ForEach-Object Line }
Must ($setup.ExitCode -ne 0 -and -not (Test-Path $folder)) 'it hears that, and leaves nothing'
$began = Get-Date
Start-Process $one
Until 'Install'
"Our window came after $([int]((Get-Date) - $began).TotalMilliseconds) ms"
Must (-not (Test-Path $folder)) 'nothing is installed before the press'
Press 'Close'
Must (Gone) 'closed, and nothing of it runs on'
# The app that is opened below shows its pretend computers, because this machine has no security chip.
$env:TIPTOP_DEMO = '1'
# A server has no movement, and every normal Windows does.
Add-Type -Namespace Win -Name Movement -MemberDefinition '[DllImport("user32.dll")] public static extern bool SystemParametersInfo(uint what, uint first, IntPtr value, uint how);'
Must ([Win.Movement]::SystemParametersInfo(0x1043, 0, [IntPtr]1, 3)) 'movement is on'
Start-Process $one
Until 'Install'
Press 'Install'
for ($i = 0; $i -lt 600 -and @(Get-ChildItem $folder -ErrorAction SilentlyContinue).Count -lt 20; $i++) { Start-Sleep -Milliseconds 20 }
$began = Get-Date
Press 'Cancel'
"Pressed after $([int]((Get-Date) - $began).TotalMilliseconds) ms"
Until 'Install'
Must (-not (Test-Path $folder) -and -not (Said)) 'cancelled half way, and nothing is left'

'== With our window'
$began = Get-Date
Press 'Install'
# The middle of the screen, until a second after our window went.
$screen = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$wide, $high = 1160, 800
$jpeg = [Drawing.Imaging.ImageFormat]::Jpeg
New-Item -ItemType Directory -Force "$Pictures\film" | Out-Null
$went = $null
for ($i = 0; $i -lt 1500 -and (-not $went -or ((Get-Date) - $went).TotalSeconds -lt 1); $i++) {
    $picture = [Drawing.Bitmap]::new($wide, $high)
    $drawn = [Drawing.Graphics]::FromImage($picture)
    $drawn.CopyFromScreen([int](($screen.Width - $wide) / 2), [int](($screen.Height - $high) / 2), 0, 0, $picture.Size)
    $picture.Save("$Pictures\film\$('{0:00000}' -f [int]((Get-Date) - $began).TotalMilliseconds).jpg", $jpeg)
    $drawn.Dispose(); $picture.Dispose()
    if (-not $went -and -not (Get-Process 'Tiptop Window' -ErrorAction SilentlyContinue)) { $went = Get-Date }
}
"From the press until our window went: $(($went - $began).TotalSeconds) seconds"
Must (Gone) 'our window goes'
Must (Ours) 'and Tiptop is open'
Picture 'installed'
Ours | Stop-Process -Force
Start-Process "$folder\unins000.exe" '/VERYSILENT /SUPPRESSMSGBOXES' -Wait
for ($i = 0; $i -lt 30 -and (Test-Path $folder); $i++) { Start-Sleep 1 }
Must (-not (Test-Path $folder)) 'away again'

Remove-Item Env:TIPTOP_DEMO

Mess 'after the first ones'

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
# Somebody works in its folder, so Windows moves nothing.
$holder = Start-Process cmd '/c ping -n 60 127.0.0.1 >nul' -WorkingDirectory $folder -WindowStyle Hidden -PassThru
Start-Process "$env:RUNNER_TEMP\setup-2.0.0\Tiptop-Setup.exe"
Until 'A new Tiptop'
Press 'Update'
Until 'Your old Tiptop is still here.'
Must ((Said).DisplayVersion -eq '1.0.0') 'and it is'
Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -eq $holder.Id -or $_.ParentProcessId -eq $holder.Id } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
Start-Sleep 1
Press 'Try again'
$began = Get-Date
for ($i = 0; $i -lt 600 -and (Get-Process 'Tiptop Window' -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 100 }
"Without the film: $(((Get-Date) - $began).TotalSeconds) seconds"
Must (Gone) 'then it goes in'
Must ((Said).DisplayVersion -eq '2.0.0' -and (Ours)) 'and is open'
Ours | Stop-Process -Force
# Back to the first one, for the quiet way.
Start-Process "$folder\unins000.exe" '/VERYSILENT /SUPPRESSMSGBOXES' -Wait
for ($i = 0; $i -lt 30 -and (Test-Path $folder); $i++) { Start-Sleep 1 }
Must ((Setup "$env:RUNNER_TEMP\setup-1.0.0\Tiptop-Setup.exe" '/AFTER=closed') -eq 0) 'the first one again'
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
Start-Process $one
Until 'You have a newer Tiptop'
Press 'Open Tiptop'
Must ((Gone) -and (Ours)) 'it opens the newer one'
Ours | Stop-Process -Force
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
# Whoever is ended like that can't clean up. All the others do.
$script:known = Folders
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
Must ((Get-ItemProperty $apps | Where-Object DisplayName -eq 'Tiptop Remote').UninstallString -like '*/VERYSILENT /ASK') 'Windows asks in our words'
Start-Process "$folder\unins000.exe" '/VERYSILENT /ASK'
Until 'Remove Tiptop?'
Must (Test-Path $exe) 'nothing is removed before the press'
Press 'Cancel'
Must ((Gone) -and (Test-Path $exe)) 'cancelled, and it stays'
# From its folder, without what Windows' Settings add.
Start-Process "$folder\unins000.exe"
Until 'Remove Tiptop?'
Press 'Close'
Must ((Gone) -and (Test-Path $exe)) 'the same for whoever opens it in its folder'
if (-not (Ours)) { Start-Process $exe '--demo'; Start-Sleep 5 }
Mess 'after the updates'
Set-ItemProperty $run 'Tiptop Remote' "`"$exe`" --in-background"
if (-not (Test-Path $approved)) { New-Item $approved -Force | Out-Null }
Set-ItemProperty $approved 'Tiptop Remote' ([byte[]](2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
# Another program with the same name, as the Store's would be.
$other = (New-Item -ItemType Directory -Force "$env:RUNNER_TEMP\other").FullName
Copy-Item "$env:SystemRoot\System32\ping.exe" "$other\Tiptop Remote.exe"
$stranger = Start-Process "$other\Tiptop Remote.exe" '-n 300 127.0.0.1' -WindowStyle Hidden -PassThru
Must (Ours) 'it is open'
Start-Process "$folder\unins000.exe" '/VERYSILENT /ASK'
Until 'Remove Tiptop?'
Press 'Remove'
Until 'Removed'
Press 'Close'
Must (Gone) 'our window goes'
Mess 'after removing'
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
Start-Process "$env:RUNNER_TEMP\setup-2.0.0\Tiptop-Setup.exe"
Until 'Remove the old Tiptop first'
Press 'Close'
Must (Gone) 'closed'
Must ((Setup "$env:RUNNER_TEMP\setup-2.0.0\Tiptop-Setup.exe") -ne 0) 'it says no'
Must (-not (Test-Path $folder)) 'and installs nothing'
Remove-Item -Recurse "$env:LOCALAPPDATA\Packages\biskremer.TiptopRemote_drsmqkmzvjyq0"
# Windows deletes that folder with the Store's copy. Then ours can come back.
Must ((Setup "$env:RUNNER_TEMP\setup-2.0.0\Tiptop-Setup.exe" '/AFTER=closed') -eq 0) 'once that one is gone, it installs again'
Start-Process "$folder\unins000.exe" '/VERYSILENT /SUPPRESSMSGBOXES' -Wait
for ($i = 0; $i -lt 30 -and (Test-Path $folder); $i++) { Start-Sleep 1 }
Must (-not (Test-Path $folder)) 'and can be removed again'
Remove-Item -Recurse $lists

'== Signed, with a certificate that lives as long as this machine'
$mine = New-SelfSignedCertificate -Type CodeSigningCert -Subject 'CN=Only a try' -CertStoreLocation Cert:\CurrentUser\My
$signtool = (Get-Item "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\signtool.exe" | Select-Object -Last 1).FullName
& "$PSScriptRoot\installer.ps1" -App $App -Out "$env:RUNNER_TEMP\setup-signed" -Try '5.0.0' -Sign "`$q$signtool`$q sign /q /fd sha256 /sha1 $($mine.Thumbprint) `$f"
Must ((Setup "$env:RUNNER_TEMP\setup-signed\Tiptop-Setup.exe" '/AFTER=closed') -eq 0) 'it installs'
foreach ($file in "$env:RUNNER_TEMP\setup-signed\Tiptop-Setup.exe", $exe, "$folder\Tiptop Remote.dll", "$folder\tiptop_engine.dll", "$folder\Tiptop Window.exe", "$folder\unins000.exe") {
    Must ((Get-AuthenticodeSignature $file).SignerCertificate.Thumbprint -eq $mine.Thumbprint) "signed: $(Split-Path $file -Leaf)"
}
Start-Process "$folder\unins000.exe" '/VERYSILENT /SUPPRESSMSGBOXES' -Wait
$mine | Remove-Item

'== What Defender says today'
$defender = "$env:ProgramFiles\Windows Defender\MpCmdRun.exe"
if (Test-Path $defender) {
    & $defender -SignatureUpdate | Select-Object -Last 2
    & $defender -Scan -ScanType 3 -File "$env:RUNNER_TEMP\setup-2.0.0\Tiptop-Setup.exe" -DisableRemediation
    "It ended with $LASTEXITCODE. 0: nothing found"
} else { 'There is none on this machine' }
$global:LASTEXITCODE = 0
