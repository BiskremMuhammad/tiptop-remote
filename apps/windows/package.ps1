# Puts the folder that build.ps1 made into a package for the Microsoft Store. The Store signs it.
#   apps\windows\package.ps1 -App "dist\windows\Tiptop Remote" -Out dist\tiptop.msix
#   -Try    under a name of its own, for `build.ps1 -Demo` and test machines only. It has to be installed with -AllowUnsigned.
# Nobody installs the real one by hand: the first start in it takes over the lists of a plain copy.
param([Parameter(Mandatory)][string]$App, [Parameter(Mandatory)][string]$Out, [switch]$Try, [string]$TryVersion = '1.0.0.0')
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$isDemo = [Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes("$App\tiptop_engine.dll")).Contains('demo_forget')
if ($isDemo -ne [bool]$Try) { throw 'Pretend computers go only into a package made with -Try, and nothing else does' }

$folder = "$([IO.Path]::GetFullPath($Out, $PWD.Path)).folder"
if (Test-Path $folder) { Remove-Item -Recurse $folder }
Copy-Item -Recurse $App $folder
# In a package Windows looks for the styles and logos under this name only.
Move-Item "$folder\Tiptop Remote.pri" "$folder\resources.pri"

[xml]$manifest = Get-Content "$PSScriptRoot\AppxManifest.xml" -Raw -Encoding utf8
$identity = $manifest.Package.Identity
if ($Try) {
    # The odd number marks a package without a certificate.
    $identity.SetAttribute('Name', 'TiptopTry')
    $identity.SetAttribute('Publisher', 'CN=Tiptop Try, OID.2.25.311729368913984317654407730594956997722=1')
    $version = $TryVersion
    $manifest.Package.Properties.DisplayName = 'Tiptop Try'
    $application = $manifest.Package.Applications.Application
    $application.VisualElements.SetAttribute('DisplayName', 'Tiptop Try')
    # So that a script can start it with options.
    $alias = $manifest.CreateDocumentFragment()
    $alias.InnerXml = '<uap3:Extension xmlns:uap3="http://schemas.microsoft.com/appx/manifest/uap/windows10/3" Category="windows.appExecutionAlias" Executable="Tiptop Remote.exe" EntryPoint="Windows.FullTrustApplication"><uap3:AppExecutionAlias><desktop:ExecutionAlias xmlns:desktop="http://schemas.microsoft.com/appx/manifest/desktop/windows10" Alias="tiptop-try.exe" /></uap3:AppExecutionAlias></uap3:Extension>'
    $application.Extensions.AppendChild($alias) | Out-Null
} else {
    # See VERSIONING.md. The Store takes no 0 in front and wants one at the end.
    if ((git -C $root rev-parse --is-shallow-repository) -ne 'false') { throw 'The number of commits needs the whole history: git fetch --unshallow' }
    $today = [regex]::Match((Get-Content "$root\apps\mac\project.yml" -Raw), 'MARKETING_VERSION: "\d+\.(\d+\.\d+)"').Groups[1].Value
    if (-not $today) { throw 'No version in apps\mac\project.yml' }
    $version = "$([version]$today).$(git -C $root rev-list --count HEAD).0"
}
$identity.SetAttribute('Version', $version)
$manifest.Save("$folder\AppxManifest.xml")

# It came along with the build, so nobody has to install Microsoft's kit.
$packages = if ($env:NUGET_PACKAGES) { $env:NUGET_PACKAGES } else { "$HOME\.nuget\packages" }
$tool = Get-ChildItem "$packages\microsoft.windows.sdk.buildtools\*\bin\10.*\x64\makeappx.exe" | Sort-Object { [version]$_.Directory.Parent.Name } | Select-Object -Last 1
if (-not $tool) { throw 'No makeappx.exe. build.ps1 brings it' }
& $tool pack /o /d $folder /p $Out | Select-Object -Last 3 | Out-Host
Remove-Item -Recurse $folder
Write-Host "Ready: $Out, version $version"
