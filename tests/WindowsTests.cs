using System;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;

namespace Origin {
    // Built with the same compiler, references and framework settings as OriginKit.
    internal static class WindowsTests {
        static void Check(bool ok, string description) {
            if (!ok) throw new Exception(description);
        }

        static void Cells() {
            var song = LocalMusic.SpotifyCells("One Title An Artist", "Добавить в плейлист 4:18 Меню",
                                               new[] { "An Artist" });
            Check(song.Title == "One Title" && song.Artist == "An Artist" && song.Ms == 258000, "grid cells");
            song = LocalMusic.SpotifyCells("Duet First, Second", "3:07", new[] { "First", "Second" });
            Check(song.Title == "Duet" && song.Artist == "First, Second", "two artists");
            Check(LocalMusic.SpotifyCells("Song A", "1:60", new[] { "A" }) == null, "invalid time");
            Check(LocalMusic.SpotifyCells("Song A", "1:00", new[] { "B" }) == null, "other artist");
            Check(LocalMusic.SpotifyCells("Artist", "1:00", new[] { "Artist" }) == null, "missing title");
        }

        static void YandexRows() {
            var list = new YandexLikes();
            const string song = "music-application://desktop/album/track?albumId=1&trackId=";
            const string artist = "music-application://desktop/artist?artistId=";
            list.AddLink(artist + "9", "Артист Before", true);
            list.AddLink(song + "42", "Трек Duet", true);
            list.AddLink(artist + "1", "Артист First", true);
            list.AddLink(artist + "2", "Артист Second", true);
            list.AddLink(song + "43", "Трек Offscreen", false);
            list.AddLink(artist + "3", "Артист Offscreen", true);
            list.AddLink(song + "invalid", "Трек Invalid", true);
            list.AddLink(artist + "4", "Артист Other", true);
            var rows = list.Songs();
            Check(rows.Count == 1 && rows[0].Id == "42" && rows[0].Title == "Duet" &&
                  rows[0].Artist == "First, Second", "visible Yandex tracks and credits");
        }

        sealed class SpotifyStub : HttpMessageHandler {
            internal bool forbidden;
            protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage req, CancellationToken c) {
                if (forbidden)
                    return Task.FromResult(new HttpResponseMessage(HttpStatusCode.Forbidden) {
                        Content = new StringContent("The user may not be registered.")
                    });
                bool first = req.RequestUri.Query.EndsWith("offset=0");
                Check(first || req.RequestUri.Query.EndsWith("offset=1"), "pagination");
                const string item = @"{""track"":{""id"":""0123456789012345678901"",
                    ""uri"":""spotify:track:0123456789012345678901"",""name"":""Song"",
                    ""artists"":[{""name"":""Artist""}],""duration_ms"":120000}}";
                return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) {
                    Content = new StringContent("{\"total\":2,\"items\":[" + item + "],\"next\":" +
                                                (first ? "\"next\"" : "null") + "}")
                });
            }
        }

        static async Task Library() {
            var stub = new SpotifyStub();
            using (var api = new MusicLibrary(stub)) {
                int count = 0;
                var songs = await api.Likes((n, total) => count = n, CancellationToken.None);
                Check(count == 2 && songs.Count == 1 && songs[0].Ms == 120000, "likes and duplicates");
                stub.forbidden = true;
                try {
                    await api.Who(CancellationToken.None);
                    throw new Exception("expected rejection");
                } catch (IOException e) {
                    Check(e.Message.Contains("User Management"), "allowlist hint");
                }
            }
        }

        static async Task BlockedRead(bool cancel) {
            var started = new ManualResetEventSlim();
            var release = new ManualResetEventSlim();
            var stopped = new ManualResetEventSlim();
            using (var stop = new CancellationTokenSource()) {
                var read = Platform.ReadWithTimeout(token => {
                    started.Set();
                    release.Wait(5000);
                    if (token.IsCancellationRequested) stopped.Set();
                    return 1;
                }, stop.Token, cancel ? 5000 : 500);
                try {
                    Check(started.Wait(2000), "worker start");
                    if (cancel) stop.Cancel();
                    Check(await Task.WhenAny(read, Task.Delay(2000)) == read, "read did not stop");
                    await read;
                    throw new Exception("unexpected late result");
                } catch (OperationCanceledException) {
                    Check(cancel, "expected timeout");
                } catch (IOException) {
                    Check(!cancel, "expected cancellation");
                } finally {
                    release.Set();
                }
                Check(stopped.Wait(2000), "late worker was not cancelled");
                await Platform.PendingRead;
            }
        }

        public static void Main() {
            Check(AppDomain.CurrentDomain.SetupInformation.TargetFrameworkName == ".NETFramework,Version=v4.8",
                  "OriginKit must use .NET Framework 4.8 defaults");
            Cells();
            YandexRows();
            Library().GetAwaiter().GetResult();
            BlockedRead(true).GetAwaiter().GetResult();
            BlockedRead(false).GetAwaiter().GetResult();
            Console.WriteLine("Windows tests passed");
        }
    }
}
