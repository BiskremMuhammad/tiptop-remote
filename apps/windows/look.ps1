# Goes through every screen of the demo as a person would, and saves what is on the real screen.
#   apps\windows\look.ps1 -App <Tiptop Remote.exe built with -Demo> -Pictures <folder>
#   -Packaged   only what a package does in its own way. -Next: a package with a higher version. look-package.ps1 uses both.
#   -Part 2/4   only every fourth scene, from the second one on, so that four machines share them. look-together.py puts them together.
param([Parameter(Mandatory)][string]$App, [Parameter(Mandatory)][string]$Pictures, [switch]$Packaged, [string]$Next, [ValidatePattern('^[1-9]/[1-9]$')][string]$Part = '1/1')
$ErrorActionPreference = 'Stop'
$App = (Resolve-Path $App).Path
$Pictures = (New-Item -ItemType Directory -Force $Pictures).FullName
$log = "$Pictures\log.txt"
# GitHub's machines have a small screen.
if (Get-Command Set-DisplayResolution -ErrorAction SilentlyContinue) { try { Set-DisplayResolution -Width 1920 -Height 1080 -Force } catch { Write-Host $_ } }

$failed = @()
$scenes = @()
$mine, $parts = [int[]]($Part -split '/')
# Counts every scene, also those of the other parts.
function IsMine($name) { $script:scenes += $name; ($scenes.Count - $mine) % $parts -eq 0 }
function See($name, $options, $steps) {
    if (-not (IsMine $name)) { return }
    Add-Content $log "== $name"
    $start = @('--demo', '--shots', "`"$Pictures`"", '--steps', "`"$steps`"") + $options
    $began = Get-Date
    $run = Start-Process $App $start -PassThru
    if (-not $run.WaitForExit(90000)) { $run.Kill(); Add-Content $log 'FAILED took too long' }
    if ($run.ExitCode -ne 0) {
        $script:failed += $name
        Add-Content $log "FAILED with $($run.ExitCode) at: $(Get-Content "$Pictures\step.txt" -Encoding utf8)"
        # What Windows wrote down about it.
        Start-Sleep 3
        Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $began; ProviderName = 'Application Error', 'Windows Error Reporting', '.NET Runtime' } -ErrorAction SilentlyContinue | ForEach-Object { Add-Content $log $_.Message }
    }
}

# The same as an ordinary person. GitHub's machines start everything as an administrator, and such an app gets no notifications from Windows.
function SeeAsPerson($name, $options, $steps) {
    if (-not $env:GITHUB_ACTIONS) { See $name $options $steps; return }
    if (-not (IsMine $name)) { return }
    Add-Content $log "== $name"
    $code = [AsPerson]::Run("`"$App`" --demo --shots `"$Pictures`" --steps `"$steps`" $options", 90000)
    if ($code -ne 0) { $script:failed += $name; Add-Content $log "FAILED with $code" }
}
if ($env:GITHUB_ACTIONS) {
    Add-Type @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
public static class AsPerson
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct Start { public int Size; public string A, Desktop, Title; public int X, Y, W, H, CX, CY, Fill, Flags; public short Show, B; public IntPtr C, In, Out, Error; }
    [StructLayout(LayoutKind.Sequential)] struct Made { public IntPtr Process, Thread; public int Id, ThreadId; }
    [StructLayout(LayoutKind.Sequential)] struct Label { public IntPtr Sid; public int Attributes; }
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool DuplicateTokenEx(IntPtr token, uint access, IntPtr security, int level, int type, out IntPtr copy);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool ConvertStringSidToSidW(string text, out IntPtr sid);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool SetTokenInformation(IntPtr token, int what, ref Label label, int size);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool CreateProcessWithTokenW(IntPtr token, int logon, string app, string line, int flags, IntPtr environment, string folder, ref Start start, out Made made);
    [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr what, uint time);
    [DllImport("kernel32.dll")] static extern bool GetExitCodeProcess(IntPtr process, out int code);
    [DllImport("kernel32.dll")] static extern bool TerminateProcess(IntPtr process, int code);
    static void Must(bool isDone) { if (!isDone) throw new Win32Exception(); }

    public static int Run(string line, uint time)
    {
        IntPtr token, copy, sid;
        Must(OpenProcessToken(GetCurrentProcess(), 0xF01FF, out token));
        Must(DuplicateTokenEx(token, 0xF01FF, IntPtr.Zero, 2, 1, out copy));
        // Medium, as every app that a person starts by a click.
        Must(ConvertStringSidToSidW("S-1-16-8192", out sid));
        var label = new Label { Sid = sid, Attributes = 0x20 };
        Must(SetTokenInformation(copy, 25, ref label, Marshal.SizeOf(typeof(Label)) + 12));
        var start = new Start { Size = Marshal.SizeOf(typeof(Start)) };
        Made made;
        Must(CreateProcessWithTokenW(copy, 0, null, line, 0, IntPtr.Zero, null, ref start, out made));
        if (WaitForSingleObject(made.Process, time) != 0) { TerminateProcess(made.Process, 2); WaitForSingleObject(made.Process, 5000); }
        int code;
        GetExitCodeProcess(made.Process, out code);
        return code;
    }
}
'@
}

function Finish {
    Set-Content "$Pictures\scenes.txt" $scenes -Encoding utf8NoBOM
    Get-Content $log -Encoding utf8
    if ($failed) { throw "These didn't work: $($failed -join ', ')" }
}

if ($Packaged) {
    $family = (Get-AppxPackage TiptopTry).PackageFamilyName
    $start = "HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\SystemAppData\$family\Start"
    $row = 'Open_Tiptop_when_I_sign_in_to_this_PC'
    See 'packed-home' @('--look', 'light') 'shot:packed-home'
    SeeAsPerson 'packed-start' @('--look', 'light') "starts:Disabled press:Settings wait:900 press:Let_my_devices_open_this_PC wait:900 press:$row wait:500 starts:Enabled shot:packed-start press:$row wait:500 starts:Disabled press:$row wait:500 starts:Enabled"
    # 1: as after "Disabled" in the Task Manager.
    Set-ItemProperty $start State 1
    foreach ($look in 'light', 'dark') {
        SeeAsPerson "packed-start-off-$look" @('--look', $look) "starts:DisabledByUser press:Settings wait:900 press:Let_my_devices_open_this_PC wait:900 says:Turned_off_in_Windows_Settings shot:packed-start-off-$look"
    }
    SeeAsPerson 'packed-notify' @('--look', 'light', '--account', 'devices') 'notify:packed-notify press:Settings wait:900 press:Security press:Change… windowspage'
    # A new version while a computer is open: it waits. Then the app ends by itself and comes back as the new one, which does the steps after `--after`.
    Add-Content $log '== packed-update'
    $line = "`"$App`" --demo --shots `"$Pictures`" --look light --after `"updated:2.0.0.0 wait:1500 shot:packed-updated`" --steps `"press:Open open waiting close press:Leave wait:60000 never`""
    $old = Start-ThreadJob { param($line) [AsPerson]::Run($line, 240000) } -ArgumentList $line
    Start-Sleep 15
    Add-AppxPackage $Next -AllowUnsigned -DeferRegistrationWhenPackagesAreInUse
    # So one can see on any PC that a version waits.
    Get-AppxPackage -AllUsers TiptopTry | ForEach-Object { Add-Content $log "Windows has $($_.Version): $(($_.PackageUserInformation | ForEach-Object { $_.InstallState }) -join ', ')" }
    $code = $old | Wait-Job | Receive-Job
    $end = "$(Get-Content $log -Raw)".Length
    for ($i = 0; $i -lt 60 -and "$(Get-Content $log -Raw)".Substring($end) -notmatch '(?m)^(done|FAILED)'; $i++) { Start-Sleep 1 }
    if ($code -ne 0 -or "$(Get-Content $log -Raw)".Substring($end) -notmatch '(?m)^done') { $failed += 'packed-update'; Add-Content $log "FAILED: the old one ended with $code, or the new one didn't come" }
    Finish
    return
}

foreach ($look in 'light', 'dark') {
    See "home-$look" @('--look', $look) "shot:home-$look press:Change_look wait:900 shot:look-$look press:Graphite wait:700 press:Tablet wait:900 shot:look-changed-$look press:Done press:Settings wait:900 shot:settings-$look press:Security wait:700 shot:security-$look press:Experience wait:700 shot:experience-$look"
    See "open-$look" @('--look', $look) "press:Open wait:1300 shot:hello-$look open shot:session-$look late:300 shot:session-slow-$look press:Leave wait:1800 shot:left-$look"
    # Esc goes back one page at a time, and Done too.
    foreach ($scene in ([ordered]@{ none = 'Up_to_date'; offline = 'No_internet'; found = '1.27.0130_is_here'; loading = 'Downloading_1.27.0130,_40%'; ready = '1.27.0130_is_ready'; unsafe = "The_update_wasn’t_safe,_so_Tiptop_left_it_out" }).GetEnumerator()) {
        $more = switch ($scene.Key) {
            'found' { "press:Done wait:900 shot:update-dot-$look" }
            'loading' { 'press:Cancel says:1.27.0130_is_here' }
            'ready' { "press:Restart_Tiptop says:Waits_until_nobody_is_connected shot:update-waits-$look" }
        }
        See "update-$($scene.Key)-$look" @('--look', $look, '--newer', $scene.Key) "press:Help wait:900 press:Check_for_updates says:$($scene.Value) shot:update-$($scene.Key)-$look $more"
    }
    See "help-$look" @('--look', $look) "press:Help wait:900 shot:help-$look helps focus:Privacy shot:help-focus-$look press:Licences wait:900 shot:licences-$look scroll:9000 wait:700 shot:licences-far-$look escape says:Contact_support marked:Licences shot:help-back-$look press:Licences wait:700 press:Done wait:700 says:Contact_support escape silent:Contact_support press:Settings wait:700 press:Experience wait:700 silent:Licences press:Done wait:700 narrow:bar-narrow-$look"
}
# The keyboard's ring around a computer, one step to the right and in another shape.
foreach ($look in 'light', 'dark') { See "ring-$look" @('--look', $look) "focus:Studio_Mac shot:ring-$look press:Studio_Mac wait:900 focus:MacBook_Air shot:ring-laptop-$look" }
# For the page in the Store: Office PC, Studio and Travel, with Studio in the middle.
See 'store' @('--look', 'light') 'press:Rename_MacBook_Air wait:700 write:Travel wait:700 press:Studio_Mac wait:900 press:Rename_Studio_Mac wait:700 write:Studio wait:700 press:Travel wait:900 press:Tower_PC wait:900 press:Pair wait:1500 press:Yes,_pair open press:Leave wait:2500 press:Rename_Tower_PC wait:700 write:Office_PC wait:700 press:Studio wait:1500 store:store-home'
See 'full' @('--look', 'light') 'press:Open open full wait:1500 shot:full full wait:1000 shot:full-left press:Leave wait:1500'
# The highest and the lowest shadow, at rest and facing you. The first computer is a laptop already.
See 'shadow-high' @('--look', 'light') 'press:Change_look wait:900 press:Tent wait:900 shot:shadow-high-look press:Done wait:900 shot:shadow-high press:Open wait:1300 shot:shadow-high-turned open press:Leave wait:1500'
See 'shadow-low' @('--look', 'light') 'press:Change_look wait:900 press:Screen wait:900 press:Desk wait:900 shot:shadow-low-look press:Done wait:900 shot:shadow-low press:Open wait:1300 shot:shadow-low-turned open press:Leave wait:1500'
See 'turned-stack' @('--look', 'light') 'press:Change_look wait:900 press:Screen wait:900 press:Stack wait:900 press:Done wait:900 press:Open wait:1300 shot:turned-stack open press:Leave wait:1500'
See 'turned-pin' @('--look', 'light', '--pin') 'press:Change_look wait:900 press:Screen wait:900 press:Desk wait:900 press:Done wait:900 press:Open wait:3000 shot:turned-pin'
See 'into-tent' @('--look', 'light') 'press:Change_look wait:900 press:Tent wait:900 press:Done wait:900 press:Open open zoom:into-tent press:Leave wait:1500 shot:out-of-tent'
# The desk stands lowest, and the page for the PIN wants room below it.
foreach ($look in 'light', 'dark') {
    foreach ($size in '', '-small') {
        $first = if ($size) { 'small wait:700' } else { 'wait:100' }
        See "pin-desk$size-$look" @('--look', $look, '--pin') "press:Change_look wait:900 press:Screen wait:900 press:Desk wait:900 press:Done wait:900 $first press:Open wait:3500 shot:pin-desk$size-$look apart type:123456 wait:3000 shot:pin-desk-wrong$size-$look apart"
    }
}
# The computers as a list. The mouse goes out of the way again, or it would be in the next pictures.
foreach ($look in 'light', 'dark') {
    See "list-$look" @('--look', $look) "over press:Show_as_list wait:1500 shot:list-$look over:Studio_Mac shot:list-over-$look over:More_for_Studio_Mac over press:MacBook_Air open press:Leave wait:2500 shot:list-left-$look press:More_for_MacBook_Air wait:700 shot:list-menu-$look press:Change_look wait:1200 shot:list-look-$look press:Done wait:1500 away:Studio_Mac wait:700 shot:list-away-$look press:Show_as_carousel wait:1200 shot:list-carousel-$look"
    See "list-many-$look" @('--look', $look) "over press:Show_as_list wait:700 around:12 wait:1500 shot:list-many-$look scroll:250 wait:700 shot:list-scrolled-$look scroll:9000 wait:700 shot:list-end-$look"
    See "list-small-$look" @('--look', $look) "over small wait:700 around:5 wait:700 press:Show_as_list wait:1500 shot:list-small-$look press:More_for_Studio_Mac wait:700 press:Rename wait:700 shot:list-rename-$look write:Studio wait:700 press:More_for_Studio"
}
See 'list-message' @('--look', 'light') 'over press:Show_as_list wait:1500 forget press:MacBook_Air wait:4000 shot:list-message'
# Nobody answers at the pretend computers. For the first second it says nothing. The message stays with its computer, and floats when that one is gone.
$quiet = 'The_quiet_Windows_PC_on_the_desk_in_the_big_hall'
# PowerShell takes ’ for the end of a text in single quotes.
$notRunning = "Tiptop_isn’t_running_there._Open_it."
foreach ($look in 'light', 'dark') {
    See "opening-$look" @('--look', $look) "slow:4000 around:1 wait:700 press:Studio_Mac wait:900 press:$quiet wait:900 press:Pair wait:500 silent:Connecting… says:Connecting… shot:connecting-$look says:$notRunning shot:failed-$look press:Try_again wait:500 silent:$notRunning says:$notRunning away:$quiet wait:700 shot:failed-gone-$look wait:10500 silent:$notRunning"
    See "opening-list-$look" @('--look', $look) "over around:1 wait:700 press:Show_as_list wait:1500 press:$quiet says:$notRunning wait:1500 shot:list-failed-$look away:$quiet wait:700 says:$notRunning shot:list-failed-gone-$look"
}
See 'list-asks' @('--look', 'light', '--pin') 'over listed'
# The first start, on a PC that knows no other computer yet. The last one knows some.
foreach ($look in 'light', 'dark') {
    See "first-welcome-$look" @('--look', $look, '--first', '--alone', '--account', 'signin') "says:Your_desktops_at_your_fingertips shot:first-welcome-$look press:Not_now says:No_computers_yet shot:first-skipped-$look press:Settings wait:900"
    See "first-working-$look" @('--look', $look, '--first', '--alone', '--account', 'working') "says:Your_desktops_at_your_fingertips shot:first-working-$look browser:Google says:Finish_in_your_browser shot:first-browser-$look"
    See "first-failed-$look" @('--look', $look, '--first', '--alone', '--account', 'failed') "says:Your_desktops_at_your_fingertips shot:first-failed-$look"
    See "first-question-$look" @('--look', $look, '--first', '--alone', '--account', 'devices') "says:Open_this_PC_from_your_devices? shot:first-question-$look turnon:$look shot:first-ready-$look press:Settings wait:900"
    See "first-later-$look" @('--look', $look, '--first', '--account', 'devices') "small says:Open_this_PC_from_your_devices? shot:first-question-small-$look press:Not_now wait:900 silent:Open_this_PC_from_your_devices? shot:first-later-$look return:Open open press:Leave wait:1500"
}
# The key is gone, and the account with it. No device of the account can open this PC until somebody signs in.
foreach ($look in 'light', 'dark') { See "held-$look" @('--look', $look, '--account', 'held') "press:Settings wait:700 press:This_PC wait:700 shot:held-$look held shot:held-over-$look" }
# The same when only the key is new. The account's devices are gone from the list then, and signing in brings them back.
foreach ($look in 'light', 'dark') { See "left-out-$look" @('--look', $look, '--account', 'leftout') "press:Settings wait:700 press:This_PC wait:700 shot:left-out-$look held" }
See 'front' @('--look', 'light') 'front'
See 'keys' @('--look', 'light') 'press:Open open keys press:Leave wait:1500'
# Controls: its panel, what it says about files in each state, and in a small window and a full screen.
See 'controls-keys' @('--look', 'light') 'press:Open open controls wait:1500 press:Open open leaves:Space wait:1500'
foreach ($look in 'light', 'dark') {
    See "controls-$look" @('--look', $look) "over press:Open open press:Controls wait:700 shot:controls-$look press:Get_files_from_MacBook_Air wait:700 silent:Get_files shot:controls-hint-$look report:3 shot:controls-offer-$look wait:8500 shot:controls-dot-$look press:Controls,_files_to_save wait:700 shot:controls-files-$look press:Get_3_files,_Report.pdf_and_2_more wait:2500 shot:controls-saved-$look press:Controls wait:700 shot:controls-again-$look press:Full_screen wait:1500 shot:controls-full-$look press:Exit_full_screen wait:1000 press:Leave wait:2500 press:Open open shortcut shot:controls-keyboard-$look press:Leave wait:1500"
}
# Zoom, with the real mouse, and the tips about it. With a touchpad they have a line more.
foreach ($look in 'light', 'dark') {
    See "zoom-$look" @('--look', $look) "press:Open open closer:$look press:Leave wait:1500"
    See "tips-$look" @('--look', $look, '--tips', '--touchpad') "over press:Open open shot:tips-$look tips wait:1500 press:Open open silent:Click_anywhere_to_start press:Leave wait:1500"
    # The hint about files with a name from right to left.
    See "hint-arabic-$look" @('--look', $look) "press:Rename_MacBook_Air wait:700 write:حاسوب_غرفة_المكتب over wait:700 press:Open open press:Controls wait:700 press:Get_files_from_حاسوب_غرفة_المكتب wait:700 shot:hint-arabic-$look press:Leave wait:1500"
}
# Fingers, with real touches: the picture itself, a pointer to move, their tips and the wider panel.
foreach ($look in 'light', 'dark') { See "fingers-$look" @('--look', $look, '--tips', '--touch') "over press:Open open fingers:$look press:Leave wait:1500" }
# The key for shortcuts and the list of them.
foreach ($look in 'light', 'dark') { See "shortcuts-$look" @('--look', $look) "press:Open open shortcuts:$look" }
See 'shortcuts-touch' @('--look', 'light', '--touch', '--fingers') 'press:Open open holds shot:shortcuts-touch letgo press:Leave wait:1500'
# With displays: in all the room there is, the next one chosen, and the second one by its number. In the smallest window, and what is off while files are moving.
foreach ($look in 'light', 'dark') {
    See "shortcuts-displays-$look" @('--look', $look) "desk:1,2 press:Open open press:Full_screen wait:1500 holds wait:1500 shot:shortcuts-displays-$look lights:D wait:1500 shot:shortcuts-lit-$look letgo pushes press:Leave wait:1500"
    See "shortcuts-small-$look" @('--look', $look) "over desk:1,2 small wait:700 press:Open open holds wait:1500 shot:shortcuts-small-$look lights:2 wait:1500 shot:shortcuts-small-lit-$look letgo press:Leave wait:1500"
    See "shortcuts-one-small-$look" @('--look', $look) "over small wait:700 press:Open open holds shot:shortcuts-one-small-$look lights:G shot:shortcuts-one-lit-$look letgo press:Leave wait:1500"
}
See 'shortcuts-three-small' @('--look', 'dark', '--touch') 'over desk:1,2,3 small wait:700 press:Open open holds wait:1500 shot:shortcuts-three-small letgo press:Leave wait:1500'
# More than there are digits.
See 'shortcuts-many' @('--look', 'light') 'desk:1,2,3,4,5,6,7,8,9,10,11,12 press:Open open holds wait:1500 shot:shortcuts-many picks:12 letgo press:Leave wait:1500'
See 'shortcuts-off' @('--look', 'light') 'press:Open open moving:long holds dimmed:S,_Send_files shot:shortcuts-off letgo press:Leave wait:9000'
# The small controls: chosen in Settings, one round button instead of the bar.
foreach ($look in 'light', 'dark') { See "round-$look" @('--look', $look, '--touch') "press:Settings wait:900 press:Experience wait:700 press:Small_controls wait:500 shot:small-setting-$look press:Done wait:900 press:Open open round:$look" }
# Several displays: choosing one, what it says meanwhile, and the pill of the small controls.
foreach ($look in 'light', 'dark') { See "displays-$look" @('--look', $look) "desk:1,2,3 press:Open open displays:$look press:Leave wait:1500" }
foreach ($look in 'light', 'dark') { See "pill-$look" @('--look', $look) "desk:1,2 press:Settings wait:900 press:Experience wait:700 press:Small_controls press:Done wait:900 press:Open open pill:$look" }
See 'displays-touch' @('--look', 'light', '--touch', '--fingers') 'over desk:1,2,3 small wait:700 press:Open open shot:displays-bar-small press:Controls wait:1500 shot:displays-touch press:Leave wait:1500'
See 'round-hint' @('--look', 'light') 'press:Settings wait:900 press:Experience wait:700 press:Small_controls press:Done wait:900 press:Open open press:Controls wait:700 press:Get_files_from_MacBook_Air wait:900 shot:small-hint press:Controls wait:700 press:Leave wait:1500'
See 'round-slow' @('--look', 'dark') 'press:Settings wait:900 press:Experience wait:700 press:Small_controls press:Done wait:900 press:Open open late:300 shot:small-slow wait:4500 silent:Slow_connection press:Controls wait:700 press:Leave wait:1500'
See 'fingers-small' @('--look', 'light', '--touch', '--fingers') 'over small wait:700 press:Open open press:Controls wait:700 shot:controls-touch-small press:Mouse press:Tips wait:700 shot:tips-mouse-small press:Leave wait:1500'
See 'tips-no-touchpad' @('--look', 'light', '--tips') 'over press:Open open shot:tips-no-touchpad press:Leave wait:1500'
# All five lines in the smallest window, below the round button: nothing scrolls.
See 'tips-small' @('--look', 'light', '--touchpad') 'press:Settings wait:900 press:Experience wait:700 press:Small_controls press:Done wait:900 small wait:700 press:Open open press:Controls wait:700 press:Tips wait:700 shot:tips-small press:Controls wait:700 press:Leave wait:1500'
See 'controls-small' @('--look', 'light') 'over small wait:700 press:Open open report:1 press:Controls,_files_to_save wait:700 shot:controls-small press:Leave wait:1500'
# Whoever leaves while something about files is on the screen or under way: all of it goes away later, on a page that is gone.
See 'leaving' @('--look', 'light') 'press:Open open moving:there press:Leave wait:9000 press:Open open moving:here shot:files-saving press:Leave wait:9000'
See 'leaving-words' @('--look', 'light') 'press:Open open say press:Leave wait:9000 press:Open open copy press:Controls,_files_to_save wait:300 press:Leave wait:9000'
# At the end what was said about the file goes away, after they left.
See 'files' @('--look', 'light') 'press:Open open send shot:files-sent copy wait:700 shot:files-copied press:Save_“Notes_from_there.txt” saved shot:files-saved full wait:1500 shot:files-full full wait:1000 press:Leave wait:8000'
See 'pin' @('--look', 'light', '--pin') 'press:Open wait:3000 type:123 shot:pin type:456 wait:3000 shot:pin-wrong type:246810 open press:Leave wait:1500'
# The longest name there can be, and one from right to left. Each on its own, because three wrong PINs are the last.
foreach ($look in 'light', 'dark') {
    See "pin-wrong-$look" @('--look', $look, '--pin') "press:Open wait:3000 type:123456 wait:3000 shot:pin-wrong-$look"
    See "pin-long-$look" @('--look', $look, '--pin') "press:Rename_MacBook_Air wait:700 write:The_quiet_MacBook_Air_on_the_desk_in_the_library wait:700 press:Open wait:3000 shot:pin-long-$look type:123456 wait:3000 shot:pin-long-wrong-$look"
    See "pin-arabic-$look" @('--look', $look, '--pin') "press:Rename_MacBook_Air wait:700 write:حاسوب_غرفة_المكتب_الكبيرة wait:700 press:Open wait:3000 type:123456 wait:3000 shot:pin-arabic-wrong-$look"
}
# The weekly report: the question and both answers, the rows in Settings, and the last one that went out. Then the question by itself after the third opening, and never over the open computer.
foreach ($look in 'light', 'dark') {
    See "report-$look" @('--look', $look, '--report', 'ask') "says:Help_make_Tiptop_better wait:900 shot:report-question-$look press:See_what_we_collect_and_why answered:page escape silent:Help_make_Tiptop_better answered:no press:Settings wait:900 press:Security wait:700 shot:report-off-$look press:Share_how_Tiptop_works_for_you wait:700 says:Nothing_sent_yet. answered:yes shot:report-on-$look press:Share_how_Tiptop_works_for_you wait:700 silent:See_the_last_report answered:no"
    See "report-last-$look" @('--look', $look, '--report', 'sent') "press:Settings wait:900 press:Security wait:700 says:Sent_on_11_January shot:report-sent-$look press:See_the_last_report wait:900 says:Sent_on_11_January._This_is_all_of_it. shot:report-last-$look escape marked:See_the_last_report press:Done wait:900 shot:report-home-$look"
}
See 'report-third' @('--look', 'light', '--report', 'third') 'comes press:Open open silent:Help_make_Tiptop_better press:Leave says:Help_make_Tiptop_better wait:900 shot:report-third press:Share wait:700 silent:Help_make_Tiptop_better answered:yes'
# A new PIN: two that differ, then the same twice. Whoever cancels, leaves the page or takes too long starts again.
foreach ($look in 'light', 'dark') {
    See "pin-new-$look" @('--look', $look) "press:Settings wait:900 press:Security wait:700 press:Change says:New_PIN,_6_numbers shot:pin-new-$look type:135790 says:Type_it_again shot:pin-again-$look type:135791 says:Those_didn’t_match._Try_again. shot:pin-differs-$look type:135790 says:Type_it_again type:135790 says:Saved._Each_computer_gets_it_the_next_time_you_open_it_with_Windows_Hello. silent:Type_it_again shot:pin-saved-$look"
}
$old = "says:One_PIN_for_all_your_devices,_if_Windows_Hello_can’t_be_used silent:New_PIN,_6_numbers silent:Type_it_again"
See 'pin-left' @('--look', 'light') "press:Settings wait:900 press:Security wait:700 busy:no press:Change says:New_PIN,_6_numbers busy:yes press:Cancel $old busy:no press:Change says:New_PIN,_6_numbers type:135790 says:Type_it_again busy:yes press:Experience wait:700 busy:no press:Security $old press:Change wait:300 press:Experience wait:3000 press:Security $old press:Change says:New_PIN,_6_numbers press:Done wait:700 press:Settings wait:700 press:Security $old"
See 'pin-late' @('--look', 'light', '--time-to-type', '6') "press:Settings wait:900 press:Security wait:700 press:Change says:New_PIN,_6_numbers type:135790 says:Type_it_again wait:5000 $old shot:pin-late"
See 'pin-refused' @('--look', 'light', '--pin') "press:Settings wait:900 press:Security wait:700 press:Change wait:3000 $old"
See 'pin-no-hello' @('--look', 'light', '--no-hello') 'press:Settings wait:900 press:Security wait:700 press:Change says:First_set_up_Windows_Hello_in_Windows_Settings. silent:New_PIN,_6_numbers shot:pin-no-hello'
See 'pressed' @('--look', 'light', '--pin') 'pressed'
See 'pressed-removed' @('--look', 'light', '--pin') 'pressed:removed'
# Devices paired by hand: a click on the name changes it, and nothing moves.
foreach ($look in 'light', 'dark') {
    See "paired-$look" @('--look', $look, '--paired') "press:Settings wait:700 press:Let_my_devices_open_this_PC wait:900 shot:paired-$look press:Rename_iPhone wait:700 shot:paired-typing-$look write:Kitchen_phone wait:700 says:Kitchen_phone silent:iPhone press:Rename_Kitchen_phone wait:700 write:_ wait:700 says:Kitchen_phone press:Remove wait:700 says:Remove_Kitchen_phone? shot:paired-remove-$look"
}
See 'hosting' @('--look', 'light') 'check press:Settings wait:700 press:Let_my_devices_open_this_PC wait:900 press:Add_a_device wait:700 shot:hosting press:Experience wait:700 press:Dark wait:700 shot:settings-switched press:Done wait:700 press:Switch_to_light_theme wait:700 shot:home-switched'
See 'wallpapers' @('--look', 'light') 'press:Change_look wait:900 press:Real_wallpaper wait:700 shot:wallpaper-off press:Done wait:700 press:Settings wait:900 press:Experience wait:700 press:Real_wallpapers wait:700 shot:wallpapers-off press:Done wait:900 press:Change_look wait:900 shot:wallpapers-off-look'
See 'wallpapers-dark' @('--look', 'dark') 'press:Settings wait:900 press:Experience wait:700 press:Real_wallpapers wait:700 press:Done wait:900 press:Change_look wait:900 shot:wallpapers-off-look-dark'
See 'rename' @('--look', 'light') 'press:Rename_MacBook_Air wait:700 shot:rename write:Travel_Mac wait:700 press:Rename_Travel_Mac wait:700 write:MacBook_Air wait:700 shot:renamed'
See 'pairing' @('--look', 'light') 'press:Studio_Mac wait:900 press:Tower_PC wait:900 shot:new press:Pair wait:1500 shot:pairing press:Yes,_pair open press:Leave wait:1500'
# A PC whose taskbar is dark, in both themes.
foreach ($look in 'light', 'dark') {
    See "dark-bar-$look" @('--look', $look) "press:Studio_Mac wait:900 press:Tower_PC wait:900 press:Pair wait:1500 press:Yes,_pair open press:Leave wait:2500 darkbar wait:1500 shot:dark-bar-$look"
}
See 'names' @('--look', 'light') 'names'
# Equal names, two that differ, the longest there can be, and one from right to left.
foreach ($look in 'light', 'dark') {
    foreach ($size in '', '-small') {
        $first = if ($size) { 'small wait:700' } else { 'wait:100' }
        $steps = "$first press:Studio_Mac wait:900 press:Tower_PC wait:900 press:Pair wait:1500 shot:code-same$size-$look press:No wait:900"
        $names = @{ differs = 'Office_PC', 'Tower_PC'; arabic = 'حاسوب_المكتب', 'حاسوب_غرفة_المكتب_الكبيرة'
            long = 'The_quiet_Windows_PC_on_the_desk_in_the_big_hall', 'The_other_Windows_PC_on_the_desk_in_the_big_hall' }
        foreach ($kind in 'differs', 'long', 'arabic') {
            $steps += " picked:$($names[$kind][0]) called:$($names[$kind][1]) wait:700 press:Pair wait:1500 shot:code-$kind$size-$look press:No wait:900"
        }
        See "code$size-$look" @('--look', $look) $steps
    }
}
See 'cancelled' @('--look', 'light', '--pin') 'cancelled'
# With the text of Windows at 200 %. Only on GitHub's machines, because it is a setting of the whole PC. Elsewhere the demo sets the size itself.
$access = 'HKCU:\Software\Microsoft\Accessibility'
if ($env:GITHUB_ACTIONS) {
    if (-not (Test-Path $access)) { New-Item $access | Out-Null }
    $before = (Get-ItemProperty $access).TextScaleFactor
    Set-ItemProperty $access TextScaleFactor 200 -Type DWord
}
try {
    foreach ($look in 'light', 'dark') {
        See "code-large-$look" @('--look', $look) "small wait:700 press:Studio_Mac wait:900 press:Tower_PC wait:900 picked:The_quiet_Windows_PC_on_the_desk_in_the_big_hall called:The_other_Windows_PC_on_the_desk_in_the_big_hall wait:700 press:Pair wait:1500 large:code-large-$look"
        See "controls-large-$look" @('--look', $look) "over small wait:700 press:Open open report:3 press:Controls,_files_to_save wait:700 shot:controls-large-$look press:Leave wait:1500"
        See "hint-large-$look" @('--look', $look) "over small wait:700 press:Open open press:Controls wait:700 press:Get_files_from_MacBook_Air wait:700 shot:hint-large-$look press:Leave wait:1500"
        See "displays-large-$look" @('--look', $look) "over desk:1,2,3 small wait:700 press:Open open press:Controls wait:1500 shot:displays-large-$look press:Leave wait:1500"
        See "tips-large-$look" @('--look', $look, '--tips', '--touchpad') "over small wait:700 press:Open open shot:tips-large-$look press:Leave wait:1500"
        See "fingers-large-$look" @('--look', $look, '--touch', '--fingers') "over small wait:700 press:Open open press:Controls wait:700 shot:controls-touch-large-$look press:Tips wait:700 shot:tips-touch-large-$look pan press:Tap_anywhere_to_start wait:700 press:Controls wait:700 press:Mouse press:Tips wait:700 shot:tips-mouse-large-$look press:Leave wait:1500"
        See "round-large-$look" @('--look', $look) "press:Settings wait:900 press:Experience wait:700 press:Small_controls press:Done wait:900 small wait:700 press:Open open shot:small-large-$look press:Controls wait:700 shot:small-controls-large-$look press:Tips wait:700 shot:small-tips-large-$look press:Controls wait:700 press:Leave wait:1500"
        See "displays-shortcuts-large-$look" @('--look', $look) "over desk:1,2,3 small wait:700 press:Open open holds wait:1500 shot:displays-shortcuts-large-$look letgo press:Leave wait:1500"
        See "shortcuts-large-$look" @('--look', $look) "over small wait:700 press:Open open holds shot:shortcuts-large-$look letgo press:Leave wait:1500"
        See "update-large-$look" @('--look', $look, '--newer', 'unsafe') "small wait:700 press:Help wait:900 press:Check_for_updates wait:900 shot:update-large-$look"
        See "report-large-$look" @('--look', $look, '--report', 'ask') "small wait:900 shot:report-question-large-$look press:Don’t_share wait:700 answered:no"
        See "report-last-large-$look" @('--look', $look, '--report', 'sent') "small press:Settings wait:900 press:Security wait:900 shot:report-sent-large-$look press:See_the_last_report wait:900 shot:report-last-large-$look"
        See "help-large-$look" @('--look', $look) "small wait:700 shot:home-large-$look press:Help wait:900 shot:help-large-$look scroll:9000 wait:700 shot:help-large-end-$look"
    }
}
finally {
    if ($env:GITHUB_ACTIONS) {
        if ($before) { Set-ItemProperty $access TextScaleFactor $before -Type DWord } else { Remove-ItemProperty $access TextScaleFactor }
    }
}
See 'pairing-again' @('--look', 'light') 'forget press:Open wait:3000 shot:forgotten press:Pair wait:1500 press:Yes,_pair open press:Leave wait:1500'
See 'new-signed-out' @('--look', 'light', '--account', 'signin') 'press:Studio_Mac wait:900 press:Tower_PC wait:900 shot:new-signed-out'
foreach ($scene in 'signin', 'recovery', 'unsaved') {
    $first = if ($scene -eq 'signin') { 'shot:account-outside press:Settings wait:600 press:Sign_in wait:900' } else { 'wait:300' }
    See "account-$scene" @('--look', 'light', '--account', $scene) "$first shot:account-$scene"
}
# Adding a device, one step after the other. What the engine says about each is pretended.
foreach ($look in 'light', 'dark') {
    See "adding-new-$look" @('--look', $look, '--account', 'waiting') "says:Open_Tiptop_on_your_other_device shot:adding-waiting-$look scene:code says:Same_code_there? shot:adding-code-$look press:Yes,_same_code says:Now_say_yes_there shot:adding-agreed-$look press:No says:Not_added shot:adding-ended-$look press:Ask_again says:Open_Tiptop_on_your_other_device scene:unsure silent:Not_added says:Not_finished_yet shot:adding-unsure-$look"
    See "adding-recover-$look" @('--look', $look, '--account', 'ended') "press:I_don’t_have_my_other_devices wait:900 enter:K7Q2M-9XTRA shot:adding-recover-$look scene:wrongcode says:That_recovery_code_isn’t_right._Check_it_and_try_again. kept:K7Q2M-9XTRA shot:adding-wrong-code-$look press:Back wait:900"
    See "adding-only-$look" @('--look', $look, '--account', 'only') "says:Use_your_recovery_code says:This_PC_becomes_your_only_device._The_others_are_removed,_and_you_get_a_new_code. silent:Not_added silent:Ask_again silent:Back enter:K7Q2M-9XTRA wait:500 shot:adding-only-$look"
    See "adding-yes-$look" @('--look', $look, '--account', 'request') "says:Is_this_new_Android_device_yours? shot:adding-request-$look scene:approve wait:500 shot:adding-approve-$look scene:adding shot:adding-sending-$look"
}
See 'adding-covered' @('--look', 'light', '--account', 'approve') 'wait:900 covered'
See 'card-covered' @('--look', 'light', '--account', 'devices') 'coveredcard'
See 'adding-open' @('--look', 'light', '--account', 'devices') 'press:Open open overopen press:Leave wait:1500'
See 'adding-once' @('--look', 'light', '--account', 'code') 'wait:900 pressonce:Yes,_same_code says:Now_say_yes_there'
See 'adding-small' @('--look', 'light', '--account', 'approve') 'small wait:900 shot:adding-approve-small scene:code wait:500 shot:adding-code-small'
See 'account-offline' @('--look', 'light', '--account', 'offline') 'press:Settings wait:900 shot:account-offline'
See 'account-devices' @('--look', 'dark', '--account', 'devices') 'press:Settings wait:900 shot:account-devices press:Security wait:700 shot:account-security press:Account wait:700 press:Sign_out wait:900 shot:account-signout'
See 'account-edit' @('--look', 'light', '--account', 'devices') 'press:Settings wait:900 shot:account-devices-light photo wait:700 shot:account-photo press:Your_photo wait:700 shot:account-photo-menu press:Remove_photo wait:700 press:Change_your_name wait:700 shot:account-name write:Sam_Lee wait:700 press:More_for_iPhone wait:700 press:Rename wait:700 write:Old_iPhone wait:700 shot:account-renamed press:More_for_Old_iPhone wait:700 shot:account-menu press:Remove… wait:900 shot:account-remove'
# When a new device asks: Windows' own notification, the row in Settings, and what a click shows when nothing waits.
SeeAsPerson 'notify' @('--look', 'light', '--account', 'devices') 'notify:notify press:Settings wait:900 press:Security press:Change… windowspage'
foreach ($look in 'light', 'dark') {
    SeeAsPerson "notify-settings-$look" @('--look', $look, '--account', 'devices') "press:Settings wait:900 press:Security says:New_device_requests shot:notify-settings-$look"
    See "notify-click-$look" @('--look', $look, '--account', 'offline') "clicked says:One_moment shot:notify-moment-$look wait:7000 says:You’re_offline shot:notify-offline-$look press:OK wait:700 silent:You’re_offline scene:devices clicked says:Nothing_needs_you_now shot:notify-nothing-$look press:OK wait:700 silent:Nothing_needs_you_now"
}
See 'account-lost' @('--look', 'light', '--account', 'lost') 'press:Settings wait:900 shot:account-lost press:Sign_in wait:900 shot:account-lost-signin'
See 'account-signin-dark' @('--look', 'dark', '--account', 'signin') 'press:Settings wait:600 press:Sign_in wait:900 shot:account-signin-dark'

# An own account instead of the one it waits at, and how that ends. The sign-in in the browser and the server's answer are pretended.
foreach ($look in 'light', 'dark') {
    See "own-$look" @('--look', $look, '--account', 'waiting', '--own', 'well') "says:Open_Tiptop_on_your_other_device shot:own-waiting-$look press:Not_your_account?_Start_your_own says:Start_your_own shot:own-page-$look scene:code silent:Same_code_there? says:Start_your_own press:Continue_with_Google says:Finish_in_your_browser shot:own-browser-$look says:Start_your_own off:Back wait:700 shot:own-working-$look silent:Same_code_there? says:Save_your_recovery_code shot:own-saved-$look"
    See "own-once-$look" @('--look', $look, '--account', 'ended', '--own', 'once', '--alone') "says:Not_added shot:own-ended-$look press:Not_your_account?_Start_your_own says:Start_your_own press:Continue_with_Google says:This_PC_was_already_on_that_account._Continue_with_Google_once_more. shot:own-once-$look press:Continue_with_Google says:Finish_in_your_browser says:Save_your_recovery_code"
    See "own-pairs-$look" @('--look', $look, '--account', 'ended', '--own', 'pairs') "says:Not_added press:Not_your_account?_Start_your_own says:Start_your_own press:Continue_with_Google says:This_PC_was_already_on_that_account._If_you_continue,_you_have_to_pair_your_other_devices_again. shot:own-pairs-$look press:Back says:Not_added press:Not_your_account?_Start_your_own says:This_PC_was_already_on_that_account._If_you_continue,_you_have_to_pair_your_other_devices_again. press:Continue_with_Google says:Finish_in_your_browser press:Cancel says:Continue_with_Google_once_more,_then_pair_your_other_devices_again. wait:900 shot:own-pairs-gone-$look press:Back wait:700 silent:Start_your_own silent:Not_added silent:Ask_again shot:own-pairs-back-$look"
    See "own-unsure-$look" @('--look', $look, '--account', 'ended', '--own', 'unsure', '--alone') "says:Not_added press:Not_your_account?_Start_your_own says:Start_your_own press:Continue_with_Google says:Not_finished_yet wait:900 shot:own-unsure-$look says:This_PC_was_already_on_that_account._Continue_with_Google_once_more. press:Back says:Not_added says:Not_your_account?_Start_your_own"
    foreach ($end in @(@('made', "This_account_was_made_with_your_Google_sign-in,_so_Google_can’t_leave_it.", 'says'), @('closed', "New_accounts_aren’t_open_yet._Nothing_has_changed.", 'silent'), @('same', "That_didn’t_work._Nothing_was_changed.", 'silent'))) {
        See "own-$($end[0])-$look" @('--look', $look, '--account', 'ended', '--own', $end[0]) "says:Not_added press:Not_your_account?_Start_your_own says:Start_your_own press:Continue_with_Google says:$($end[1]) silent:Continue_with_Google shot:own-$($end[0])-$look press:Back says:Not_added $($end[2]):Not_your_account?_Start_your_own"
    }
    See "ways-$look" @('--look', $look, '--account', 'devices', '--own', 'well') "press:Settings says:Ways_to_sign_in scroll:900 wait:400 shot:ways-$look press:Take_Apple_off says:Take_Apple_off_your_account? shot:ways-question-$look press:Take_off wait:200 off:Take_Apple_off wait:1200 shot:ways-working-$look says:Not_on_this_account silent:Take_off shot:ways-off-$look"
}
See 'own-code' @('--look', 'light', '--account', 'ended', '--own', 'well', '--way', 'apple') "press:I_don’t_have_my_other_devices says:Enter_your_recovery_code shot:own-recover press:Not_your_account?_Start_your_own says:Start_your_own shot:own-apple press:Back says:Not_added"
See 'own-only' @('--look', 'light', '--account', 'only', '--own', 'well') "says:Use_your_recovery_code shot:own-only press:Not_your_account?_Start_your_own says:Start_your_own press:Back says:Use_your_recovery_code"
foreach ($end in @(@('closed', "New_accounts_aren’t_open_yet."), @('same', "That_didn’t_work."))) {
    See "own-new-$($end[0])" @('--look', 'light', '--account', 'ended', '--own', 'pairs', '--then', $end[0]) "says:Not_added press:Not_your_account?_Start_your_own says:Start_your_own press:Continue_with_Google says:This_PC_was_already_on_that_account._If_you_continue,_you_have_to_pair_your_other_devices_again. press:Continue_with_Google says:Finish_in_your_browser says:$($end[1]) silent:Continue_with_Google shot:own-new-$($end[0]) press:Back wait:700 silent:Start_your_own silent:Not_added"
}
See 'own-new-broken' @('--look', 'light', '--account', 'ended', '--own', 'pairs', '--then', 'broken') "says:Not_added press:Not_your_account?_Start_your_own says:Start_your_own press:Continue_with_Google says:This_PC_was_already_on_that_account._If_you_continue,_you_have_to_pair_your_other_devices_again. press:Continue_with_Google says:That_didn’t_work._Try_again. silent:Start_your_own says:Sign_in shot:own-new-broken"
See 'own-new-lost' @('--look', 'dark', '--account', 'ended', '--own', 'once', '--then', 'lost', '--first', '--alone') "says:Not_added press:Not_your_account?_Start_your_own says:Start_your_own press:Continue_with_Google says:This_PC_was_already_on_that_account._Continue_with_Google_once_more. press:Continue_with_Google says:Finish_in_your_browser says:Can’t_reach_the_Tiptop_server._Check_your_internet_connection. silent:Start_your_own says:Your_desktops_at_your_fingertips"
See 'own-refused' @('--look', 'light', '--account', 'waiting', '--own', 'refused') "says:Open_Tiptop_on_your_other_device press:Not_your_account?_Start_your_own says:Start_your_own press:Continue_with_Google says:Signing_in_didn’t_work._Try_again. shot:own-refused press:Continue_with_Google says:Finish_in_your_browser press:Cancel says:Start_your_own silent:Signing_in_didn’t_work._Try_again. wait:900 press:Back says:Not_added"
See 'own-offline' @('--look', 'dark', '--account', 'waiting', '--own', 'offline') "says:Open_Tiptop_on_your_other_device press:Not_your_account?_Start_your_own says:Start_your_own press:Continue_with_Google says:Can’t_reach_the_Tiptop_server._Check_your_internet_connection. says:Continue_with_Google shot:own-offline"
See 'own-lost' @('--look', 'light', '--account', 'waiting', '--own', 'lost', '--first', '--alone') "says:Open_Tiptop_on_your_other_device press:Not_your_account?_Start_your_own says:Start_your_own press:Continue_with_Google says:Can’t_reach_the_Tiptop_server._Check_your_internet_connection. silent:Start_your_own says:Your_desktops_at_your_fingertips shot:own-lost"
See 'ways-failed' @('--look', 'light', '--account', 'devices', '--own', 'failed') "press:Settings says:Ways_to_sign_in press:Take_Apple_off says:Take_Apple_off_your_account? press:Take_off says:That_didn’t_work._Try_again. says:Take_off shot:ways-failed press:Security wait:700 press:Account says:Ways_to_sign_in silent:That_didn’t_work._Try_again."
See 'ways-made' @('--look', 'light', '--account', 'devices', '--own', 'made') 'press:Settings says:Ways_to_sign_in press:Take_Apple_off says:Take_Apple_off_your_account? press:Take_off says:Apple_made_this_account,_so_it_stays. silent:Take_off shot:ways-made'
See 'ways-cancelled' @('--look', 'light', '--account', 'devices', '--own', 'cancelled') 'press:Settings says:Ways_to_sign_in press:Take_Apple_off says:Take_Apple_off_your_account? press:Take_off wait:5000 says:Take_off silent:Not_on_this_account'
See 'ways-offline' @('--look', 'light', '--account', 'offline') 'press:Settings wait:1200 silent:Ways_to_sign_in'
See 'own-small' @('--look', 'light', '--account', 'waiting', '--own', 'well') 'small wait:900 press:Not_your_account?_Start_your_own wait:900 shot:own-small'

Finish
