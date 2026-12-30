namespace Tiptop;

/// Whether to end now, so that Windows puts in the version it has ready. While it still puts that one aside, Windows can fail at any of these
/// questions, also right after a yes. That only means "not now": the next look asks again. `isReady`: Windows has one. `own`: the family and the
/// version of this app. `tried`: the last note, and `note` keeps a new one. `starts`: has Windows start this app a little after it ended.
sealed class WaitingVersion(Func<bool> isReady, Func<(string Family, string Version)> own, Func<string?> tried, Action<string> note, Func<string, bool> starts, Func<long> seconds)
{
    const long Day = 24 * 60 * 60;

    /// True: the app comes back by itself, and must end.
    public bool Look()
    {
        try
        {
            if (!isReady()) return false;
            // All that Windows is asked comes before the note, or a look that failed would count as a try.
            var (family, version) = own();
            var now = seconds();
            // Once a day at most, or a version that Windows can't put in would have it restart all day.
            if (tried()?.Split(' ') is [var last, var time] && last == version && long.TryParse(time, out var then) && now - then is >= 0 and < Day) return false;
            note($"{version} {now}");
            return starts(family);
        }
        catch (Exception) { return false; }
    }
}
