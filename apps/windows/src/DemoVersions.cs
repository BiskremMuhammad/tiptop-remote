#if DEMO
namespace Tiptop;

static partial class Demo
{
    /// As if there was something new: `--newer none`, `offline`, `found`, `loading`, `ready` or `unsafe`.
    public static NewVersions Newer(string scene, MainWindow window) => new(new PretendVersions(scene), new(), () => scene != "found", () => scene == "ready", () => TimeSpan.Zero,
        () => true, () => true, () => { }, act => window.DispatcherQueue.TryEnqueue(() => act()), () => DateTimeOffset.UtcNow.ToUnixTimeSeconds());

    sealed class PretendVersions(string scene) : IVersions, INewer, ILoaded
    {
        readonly TaskCompletionSource stopped = new();
        public string Name => "1.27.0130";
        public uint Build => 1900;
        public Task<INewer?> Look(uint highest) => scene switch { "none" => Task.FromResult<INewer?>(null), "offline" => throw new UpdateFailed(UpdateTrouble.Offline), _ => Task.FromResult<INewer?>(this) };
        public async Task<ILoaded> Load(Action<int> percent)
        {
            percent(40);
            if (scene == "loading") await stopped.Task;
            if (scene != "ready") throw new UpdateFailed(scene == "unsafe" ? UpdateTrouble.Unsafe : UpdateTrouble.Failed);
            return this;
        }
        public void Stop() => stopped.TrySetResult();
        public void Start(Afterwards after) { }
        public void Dispose() { }
    }
}
#endif
