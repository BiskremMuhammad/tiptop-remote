# Puts the folder that build.ps1 made into one Tiptop-Setup.exe. Nothing signs it yet.
#   apps\windows\installer.ps1 -App "dist\windows\Tiptop Remote" -Out dist\installer
#   -Sign <command>    signs our own programs inside, the uninstaller and the installer. $f is the file and $q a quotation mark, as Inno Setup wants it
#   -Try 2.0.0    a build with pretend computers, under that version, for test machines only
param([Parameter(Mandatory)][string]$App, [Parameter(Mandatory)][string]$Out, [string]$Try, [string]$Sign)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$App = (Resolve-Path $App).Path
$isDemo = [Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes("$App\tiptop_engine.dll")).Contains('demo_forget')
if ($isDemo -ne [bool]$Try) { throw 'Pretend computers go only into an installer made with -Try, and nothing else does' }
$version = if ($Try) { $Try } else { (Get-Item "$App\Tiptop Remote.dll").VersionInfo.ProductVersion }
# Nobody goes back to a lower one. 0: nobody released it.
$build = if ($Try) { [int]$Try.Split('.')[0] } else { (Get-Item "$App\Tiptop Remote.dll").VersionInfo.FilePrivatePart }
if ($version -notmatch '^\d+\.\d+\.\d+$') { throw "An odd version: $version" }

# Inno Setup, exactly this one. Its licence: https://jrsoftware.org/files/is/license.txt
$sum = '8A5A6711C3766A6E5FB74F280BA0E3551E719CE94538D901FDBD1F8F9920B3F0'
$tools = (New-Item -ItemType Directory -Force "$PSScriptRoot\..\..\target\tools\inno-7.1.1").FullName
$setup = "$tools\setup.exe"
if (-not (Test-Path $setup)) { Invoke-WebRequest https://github.com/jrsoftware/issrc/releases/download/is-7_1_1/innosetup-7.1.1-x64.exe -OutFile $setup }
if ((Get-FileHash $setup -Algorithm SHA256).Hash -ne $sum) { Remove-Item $setup; throw 'Inno Setup has another SHA-256 than the one we know' }
if (-not (Test-Path "$tools\app\ISCC.exe")) {
    $run = Start-Process $setup "/VERYSILENT /SUPPRESSMSGBOXES /CURRENTUSER /PORTABLE=1 /DIR=`"$tools\app`"" -Wait -PassThru
    if ($run.ExitCode -ne 0) { throw "Inno Setup ended with $($run.ExitCode)" }
}

# Its window, which Windows can show before anything is installed.
$window = "$PSScriptRoot\obj\setup"
dotnet build "$PSScriptRoot\setup\Setup.csproj" --configuration Release --output $window "-p:Version=$version" "-p:FileVersion=$version.$build" --artifacts-path "$PSScriptRoot\..\..\target\setup"

$Out = (New-Item -ItemType Directory -Force $Out).FullName
$signs = if ($Sign) { "/Sours=$Sign", '/DSign' } else { @() }
& "$tools\app\ISCC.exe" /Qp @signs "/DVersion=$version" "/DBuild=$build" "/DApp=$App" "/DOurs=$window" "/O$Out" "$PSScriptRoot\installer.iss"
$made = Get-Item "$Out\Tiptop-Setup.exe"
"$((Get-FileHash $made -Algorithm SHA256).Hash.ToLower())  Tiptop-Setup.exe" | Tee-Object "$Out\Tiptop-Setup.exe.sha256"
Write-Host "Ready: $made, version $version, build $build, $([int]($made.Length / 1MB)) MB"
