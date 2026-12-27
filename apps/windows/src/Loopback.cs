using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;

namespace Tiptop;

/// Where the person's browser brings back an answer, on this PC only. Any program here can knock.
sealed class Loopback : IDisposable
{
    readonly TcpListener listener = new(IPAddress.Loopback, 0) { ExclusiveAddressUse = true };
    public Loopback() => listener.Start();
    public ushort Port => (ushort)((IPEndPoint)listener.LocalEndpoint).Port;
    public void Dispose() => listener.Dispose();

    /// What came with the right `state`: nobody else gets listened to, and nobody can keep the browser waiting. Can be asked again, at the same port.
    public async Task<Dictionary<string, string>> Answer(string state, CancellationToken stop)
    {
        var answer = new TaskCompletionSource<Dictionary<string, string>>(TaskCreationOptions.RunContinuationsAsynchronously);
        using var registered = stop.Register(() => answer.TrySetCanceled(stop));
        using var room = new SemaphoreSlim(16);
        using var done = CancellationTokenSource.CreateLinkedTokenSource(stop);
        var hearing = new List<Task>();
        async Task Accept()
        {
            while (true)
            {
                await room.WaitAsync(done.Token);
                var caller = await listener.AcceptTcpClientAsync(done.Token);
                hearing.RemoveAll(one => one.IsCompleted);
                hearing.Add(Hear(caller));
            }
        }
        async Task Hear(TcpClient caller)
        {
            using var _ = caller;
            using var limit = CancellationTokenSource.CreateLinkedTokenSource(stop);
            limit.CancelAfter(TimeSpan.FromSeconds(5));
            try
            {
                var stream = caller.GetStream();
                var said = Read(await FirstLine(stream, limit.Token));
                var isOurs = said != null && said.TryGetValue("state", out var theirs) && CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(theirs), Encoding.UTF8.GetBytes(state));
                await Reply(stream, isOurs, isOurs && said!.ContainsKey("code") ? "Now go back to Tiptop." : "You’re not signed in.", limit.Token);
                if (isOurs) answer.TrySetResult(said!);
            }
            catch (Exception error) when (error is IOException or SocketException or OperationCanceledException or ObjectDisposedException) { }
            finally { room.Release(); }
        }
        var accepting = Accept();
        try { return await answer.Task; }
        finally
        {
            done.Cancel();
            try { await accepting; } catch (Exception error) when (error is OperationCanceledException or SocketException or ObjectDisposedException) { }
            await Task.WhenAll(hearing);
        }
    }

    /// "GET /?code=… HTTP/1.1", and nothing of what follows.
    static async Task<string> FirstLine(NetworkStream stream, CancellationToken stop)
    {
        var (bytes, count) = (new byte[8192], 0);
        while (count < bytes.Length)
        {
            var more = await stream.ReadAsync(bytes.AsMemory(count), stop);
            if (more == 0) break;
            count += more;
            var end = bytes.AsSpan(0, count).IndexOf("\r\n"u8);
            if (end >= 0) return Encoding.ASCII.GetString(bytes, 0, end);
        }
        return "";
    }

    static Dictionary<string, string>? Read(string line)
    {
        if (line.Split(' ') is not ["GET", var path, _] || !path.StartsWith("/?")) return null;
        var said = new Dictionary<string, string>();
        foreach (var pair in path[2..].Split('&'))
            if (pair.Split('=', 2) is [var name, var value] && !said.TryAdd(name, WebUtility.UrlDecode(value))) return null;
        return said;
    }

    static async Task Reply(NetworkStream stream, bool isOurs, string text, CancellationToken stop)
    {
        var page = Encoding.UTF8.GetBytes(!isOurs ? "" : $$"""
            <!doctype html><meta charset="utf-8"><meta name="color-scheme" content="light dark"><title>Tiptop Remote</title>
            <style>body{font:600 24px "Segoe UI",sans-serif;display:grid;place-items:center;height:90vh;margin:0}</style><p>{{text}}</p>
            """);
        var head = $"HTTP/1.1 {(isOurs ? "200 OK" : "404 Not Found")}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {page.Length}\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Security-Policy: default-src 'none'; style-src 'unsafe-inline'\r\nConnection: close\r\n\r\n";
        await stream.WriteAsync(Encoding.ASCII.GetBytes(head).Concat(page).ToArray(), stop);
    }
}
