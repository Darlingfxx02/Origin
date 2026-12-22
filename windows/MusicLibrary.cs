using System;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Text;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Diagnostics;
using System.Text.RegularExpressions;
using System.Security.Cryptography;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using System.Web;
using System.Web.Script.Serialization;

namespace Origin {
    internal class Song {
        public string Id, Title, Artist, Album;
        public int Ms;
        public string Key {
            get { return KeyOf(Title, Artist); }
        }
        public string Unique {
            get { return Id ?? (Key + "|" + Album + "|" + Ms); }
        }
        internal static string Normal(string text) {
            return Regex.Replace((text ?? "").ToLowerInvariant().Replace('ё', 'е'), @"[^\p{L}\d]", "");
        }
        internal static string KeyOf(string title, string artist) {
            return Normal(title) + "|" + Normal(artist);
        }
        internal bool Same(Song other) {
            return Key == other.Key && !String.IsNullOrEmpty(Title) && !String.IsNullOrEmpty(Artist) &&
                   (Ms <= 0 || other.Ms <= 0 || Math.Abs((long)Ms - other.Ms) <= 3500) &&
                   (String.IsNullOrEmpty(Album) || String.IsNullOrEmpty(other.Album) ||
                    Normal(Album) == Normal(other.Album));
        }
    }

    internal sealed class MusicLibrary : IDisposable {
        readonly HttpClient http;
        readonly bool nativePlaylist;
        readonly JavaScriptSerializer json = new JavaScriptSerializer { MaxJsonLength = 64 * 1024 * 1024 };
        string access;
        internal string Renewal { get; private set; }
        bool edit;
        public MusicLibrary(HttpMessageHandler handler = null) {
            nativePlaylist = handler == null;
            http = new HttpClient(handler ?? new HttpClientHandler { AllowAutoRedirect = false, UseCookies = false });
            http.DefaultRequestHeaders.UserAgent.ParseAdd("Origin/0.4");
            http.Timeout = TimeSpan.FromSeconds(45);
            http.MaxResponseContentBufferSize = 64 * 1024 * 1024;
        }
        public void Dispose() {
            access = null;
            http.Dispose();
        }
        internal static Uri PlaylistUrl(string link) {
            var invalid = new InvalidDataException("Вставьте ссылку на открытый плейлист Яндекс Музыки.");
            Uri u;
            if (link == null || link.Length > 3000 || !Uri.TryCreate(link.Trim(), UriKind.Absolute, out u) ||
                u.Scheme != "https" || !u.IsDefaultPort || u.UserInfo.Length != 0 ||
                !Regex.IsMatch(u.Host, @"^music\.yandex\.(ru|by|com|kz|uz)$"))
                throw invalid;
            string path = u.AbsolutePath.TrimEnd('/');
            var id = Regex.Match(path, @"^/playlists/([0-9a-fA-F-]{36})$");
            Guid uuid;
            if (id.Success && Guid.TryParseExact(id.Groups[1].Value, "D", out uuid))
                path = "/playlist/" + uuid.ToString("D");
            else if (!Regex.IsMatch(path, @"^/users/[a-zA-Z0-9_-][a-zA-Z0-9._-]{0,99}/playlists/[0-9]{1,14}$"))
                throw invalid;
            return new Uri("https://api.music.yandex.net" + path);
        }
        internal sealed class Name {
            public string name { get; set; }
            public string title { get; set; }
        }
        internal sealed class Track {
            public string id { get; set; }
            public string uri { get; set; }
            public string title { get; set; }
            public string version { get; set; }
            public string name { get; set; }
            public Name[] artists { get; set; }
            public Name[] albums { get; set; }
            public Name album { get; set; }
            public bool? is_local { get; set; }
            public bool? is_playable { get; set; }
            public object linked_from { get; set; }
            public int? durationMs { get; set; }
            public int? duration_ms { get; set; }
            public Song ConvertTrack(bool yandex) {
                if (!yandex && (!ValidId(id) || uri != "spotify:track:" + id || is_local == true ||
                                is_playable == false || linked_from != null || String.IsNullOrEmpty(name)))
                    return null;
                return new Song {
                    Id = id,
                    Title = yandex ? (title ?? "") + (String.IsNullOrEmpty(version) ? "" : " (" + version + ")") : name,
                    Artist = String.Join(", ", (artists ?? new Name[0]).Where(a => a != null).Select(a => a.name)),
                    Album = yandex ? (albums != null && albums.Length > 0 && albums[0] != null ? albums[0].title : null)
                                   : (album == null ? null : album.name),
                    Ms = duration_ms ?? durationMs ?? 0
                };
            }
        }
        internal sealed class Wrapper {
            public string id { get; set; }
            public Track track { get; set; }
        }
        internal sealed class ListData {
            public Wrapper[] tracks { get; set; }
            public int trackCount { get; set; }
        }
        internal sealed class Yandex {
            public ListData result { get; set; }
        }
        internal sealed class SearchPage {
            public Track[] items { get; set; }
        }
        internal sealed class Results {
            public SearchPage tracks { get; set; }
        }
        internal sealed class Page {
            public Wrapper[] items { get; set; }
            public int total { get; set; }
            public string next { get; set; }
        }
        internal sealed class Profile {
            public string id { get; set; }
            public string account_id { get; set; }
            public string display_name { get; set; }
        }
        internal sealed class Token {
            public string access_token { get; set; }
            public string refresh_token { get; set; }
            public string error { get; set; }
            public string scope { get; set; }
            public string token_type { get; set; }
        }
        internal int SourceCount { get; private set; }
        // Use the OS WinHTTP transport for public Yandex metadata. No browser session,
        // Spotify credentials, ambient Windows login, or redirects to another host.
        static string ReadPublic(Uri url, CancellationToken cancel) {
            cancel.ThrowIfCancellationRequested();
            Type type = Type.GetTypeFromProgID("WinHttp.WinHttpRequest.5.1", true);
            object request = Activator.CreateInstance(type);
            try {
                Action<string, object[]> call = (name, args) =>
                    type.InvokeMember(name, BindingFlags.InvokeMethod, null, request, args);
                call("SetTimeouts", new object[] { 6000, 6000, 10000, 20000 });
                call("Open", new object[] { "GET", url.AbsoluteUri, false });
                call("SetAutoLogonPolicy", new object[] { 2 });
                type.InvokeMember("Option", BindingFlags.PutDispProperty, null, request, new object[] { 6, false });
                call("SetRequestHeader", new object[] { "User-Agent", "Origin/0.4" });
                call("Send", new object[] { Type.Missing });
                cancel.ThrowIfCancellationRequested();
                int status = (int)type.InvokeMember("Status", BindingFlags.GetProperty, null, request, null);
                if (status != 200)
                    throw new IOException("Яндекс Музыка (" + status +
                                          "). Проверьте доступ к плейлисту или прочитайте окно.");
                var bytes = (byte[])type.InvokeMember("ResponseBody", BindingFlags.GetProperty, null, request, null);
                if (bytes.Length > 64 * 1024 * 1024)
                    throw new IOException("Слишком большой плейлист.");
                return Encoding.UTF8.GetString(bytes);
            } finally {
                Marshal.FinalReleaseComObject(request);
            }
        }
        internal async Task<List<Song>> Playlist(string link, CancellationToken cancel) {
            var url = PlaylistUrl(link);
            string payload;
            if (nativePlaylist)
                payload = await Task.Run(() => ReadPublic(url, cancel), cancel);
            else
                using (var response = await http.GetAsync(url, cancel)) {
                    response.EnsureSuccessStatusCode();
                    payload = await response.Content.ReadAsStringAsync();
                }
            return await Task.Run(() => {
                var data = json.Deserialize<Yandex>(payload).result;
                if (data == null || data.tracks == null || data.tracks.Length > 30000)
                    throw new IOException("Список треков недоступен.");
                SourceCount = Math.Max(data.trackCount, data.tracks.Length);
                return data.tracks.Where(w => w != null)
                    .Select(w => {
                        var song = (w.track ?? new Track()).ConvertTrack(true);
                        song.Id = (song.Id ?? w.id ?? "").Split(':')[0];
                        return song;
                    })
                    .Where(t => Regex.IsMatch(t.Id, "^[0-9]{1,16}$"))
                    .GroupBy(t => t.Id)
                    .Select(g => g.First())
                    .ToList();
            }, cancel);
        }
        static string Encode(byte[] b) {
            return Convert.ToBase64String(b).TrimEnd('=').Replace('+', '-').Replace('/', '_');
        }
        static string RandomCode() {
            var b = new byte[48];
            using (var rng = RandomNumberGenerator.Create()) rng.GetBytes(b);
            return Encode(b);
        }
        internal static string ClientId() {
            using (var reader =
                       new StreamReader(Assembly.GetExecutingAssembly().GetManifestResourceStream("client.txt"))) {
                var id = reader.ReadToEnd().Trim();
                if (!Regex.IsMatch(id, "^[A-Za-z0-9]{32}$"))
                    throw new InvalidDataException("Вход в Spotify не настроен.");
                return id;
            }
        }
        internal static string Callback(string header, string state, int port) {
            var lines = header.Split(new[] { "\r\n" }, StringSplitOptions.None);
            var first = lines[0].Split(' ');
            if (first.Length != 3 || first[0] != "GET" || !first[1].StartsWith("/?") || first[1].Contains("#") ||
                lines.Count(x => x.StartsWith("Host:", StringComparison.OrdinalIgnoreCase)) != 1 ||
                !lines.Any(x => String.Equals(x, "Host: 127.0.0.1:" + port, StringComparison.OrdinalIgnoreCase)))
                return null;
            var query = HttpUtility.ParseQueryString(first[1].Substring(2));
            if (query["state"] != state)
                return null;
            if (query["error"] != null || String.IsNullOrEmpty(query["code"]) || query.GetValues("code").Length != 1)
                throw new InvalidDataException("Вход отменён. Spotify не дал доступ.");
            return query["code"];
        }
        static async Task<string> Receive(TcpListener server, string state, int port, CancellationToken token) {
            using (token.Register(() => server.Stop())) {
                for (;;) {
                    token.ThrowIfCancellationRequested();
                    using (var peer = await server.AcceptTcpClientAsync()) using (
                        var timeout = CancellationTokenSource.CreateLinkedTokenSource(
                            token)) using (timeout.Token.Register(() => peer.Close())) {
                        timeout.CancelAfter(6000);
                        try {
                            var stream = peer.GetStream();
                            byte[] bytes = new byte[16384];
                            int n = 0;
                            string text = "";
                            while (n < bytes.Length && !text.Contains("\r\n\r\n")) {
                                int read = await stream.ReadAsync(bytes, n, bytes.Length - n, timeout.Token);
                                if (read == 0)
                                    break;
                                n += read;
                                text = Encoding.ASCII.GetString(bytes, 0, n);
                            }
                            if (!text.Contains("\r\n\r\n"))
                                continue;
                            string code = Callback(text, state, port);
                            if (code == null)
                                continue;
                            byte[] answer = Encoding.UTF8.GetBytes(
                                "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: " +
                                "no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\nВернитесь в " +
                                "Origin. Эту вкладку можно закрыть.");
                            await stream.WriteAsync(answer, 0, answer.Length, timeout.Token);
                            return code;
                        } catch (IOException) {
                            token.ThrowIfCancellationRequested();
                        }
                    }
                }
            }
        }
        internal async Task<Profile> Login(bool write, CancellationToken cancel) {
            string client = ClientId(), state = RandomCode(), verifier = RandomCode(), challenge;
            string scope = "user-library-read" + (write ? " user-library-modify" : "");
            using (var sha = SHA256.Create()) challenge = Encode(sha.ComputeHash(Encoding.ASCII.GetBytes(verifier)));
            var server = new TcpListener(IPAddress.Loopback, 0);
            server.ExclusiveAddressUse = true;
            server.Start();
            int port = ((IPEndPoint)server.LocalEndpoint).Port;
            string redirect = "http://127.0.0.1:" + port + "/", code;
            try {
                var uri = "https://accounts.spotify.com/authorize?response_type=code&client_id=" + client +
                          "&redirect_uri=" + Uri.EscapeDataString(redirect) +
                          "&scope=" + Uri.EscapeDataString(scope) + "&state=" + state +
                          "&code_challenge_method=S256&code_challenge=" + challenge;
                Process.Start(new ProcessStartInfo(uri) { UseShellExecute = true });
                using (var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancel)) {
                    timeout.CancelAfter(300000);
                    code = await Receive(server, state, port, timeout.Token);
                }
            } finally {
                server.Stop();
            }
            await Exchange(client, code, redirect, verifier, write, cancel);
            return await Who(cancel);
        }
        internal async Task Exchange(string client, string code, string redirect, string verifier, bool write,
                                     CancellationToken cancel) {
            var form = new Dictionary<string, string> { { "client_id", client },
                                                        { "code", code },
                                                        { "redirect_uri", redirect },
                                                        { "grant_type", "authorization_code" },
                                                        { "code_verifier", verifier } };
            await Grant(form,write,null,cancel);
        }
        internal Task<bool> Refresh(string client,string token,CancellationToken cancel) {
            var form=new Dictionary<string,string>{{"client_id",client},{"grant_type","refresh_token"},{"refresh_token",token}};
            return Grant(form,false,token,cancel);
        }
        async Task<bool> Grant(Dictionary<string,string> form,bool write,string previous,CancellationToken cancel) {
            using (var res = await http.PostAsync("https://accounts.spotify.com/api/token",
                                                  new FormUrlEncodedContent(form), cancel)) {
                var body=await res.Content.ReadAsStringAsync();
                if (previous!=null && (int)res.StatusCode==400 &&
                    json.Deserialize<Token>(body).error=="invalid_grant") return false;
                if (!res.IsSuccessStatusCode) throw new InvalidDataException("Ошибка входа в Spotify.");
                var grant = json.Deserialize<Token>(body);
                var scopes = (grant.scope ?? (previous==null ? "" : "user-library-read")).Split(' ');
                if (!String.Equals(grant.token_type, "Bearer", StringComparison.OrdinalIgnoreCase) ||
                    String.IsNullOrEmpty(grant.access_token) || !scopes.Contains("user-library-read") ||
                    (write && !scopes.Contains("user-library-modify")))
                    throw new InvalidDataException("Недостаточно прав Spotify.");
                access = grant.access_token;
                edit = write;
                Renewal = write || scopes.Contains("user-library-modify") ? null :
                    String.IsNullOrEmpty(grant.refresh_token) ? previous : grant.refresh_token;
                return true;
            }
        }
        static bool ValidId(string s) {
            return s != null && Regex.IsMatch(s, @"\A[a-zA-Z0-9]{22}\z");
        }
        async Task<string> Request(string path, CancellationToken cancel, HttpMethod method = null) {
            cancel.ThrowIfCancellationRequested();
            using (var req = new HttpRequestMessage(method ?? HttpMethod.Get,
                                                    "https://api.spotify.com/v1/" + path)) {
                req.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", access);
                using (var res = await http.SendAsync(req, cancel)) {
                    if (res.StatusCode == HttpStatusCode.Forbidden) {
                        var body = await res.Content.ReadAsStringAsync();
                        if (body.IndexOf("user may not be registered", StringComparison.OrdinalIgnoreCase) >= 0)
                            throw new IOException("Spotify (403). Попросите автора Origin добавить ваш аккаунт в User Management.");
                    }
                    if ((int)res.StatusCode == 429)
                        throw new IOException("Лимит запросов Spotify. Продолжите позже.");
                    if (!res.IsSuccessStatusCode)
                        throw new IOException("Ошибка Spotify (" + (int)res.StatusCode +
                                              "). Проверьте доступ аккаунта к Origin.");
                    return await res.Content.ReadAsStringAsync();
                }
            }
        }
        public async Task<Profile> Who(CancellationToken c) {
            var user = json.Deserialize<Profile>(await Request("me", c));
            if (String.IsNullOrEmpty(user.account_id ?? user.id))
                throw new InvalidDataException("Неизвестный аккаунт Spotify.");
            return user;
        }
        public async Task<List<Song>> Likes(Action<int, int> progress, CancellationToken c) {
            var songs = new List<Song>();
            int pos = 0;
            while (true) {
                var page = json.Deserialize<Page>(await Request("me/tracks?limit=50&offset=" + pos, c));
                songs.AddRange(page.items.Where(t => t != null && t.track != null)
                                   .Select(t => t.track.ConvertTrack(false))
                                   .Where(t => t != null));
                pos += page.items.Length;
                progress(pos, page.total);
                if (page.next == null)
                    break;
                if (page.items.Length == 0 || pos >= page.total)
                    throw new IOException("Неполный ответ Spotify.");
            }
            return songs.GroupBy(t => t.Id).Select(g => g.First()).ToList();
        }
        public async Task<List<Song>> Search(Song song, CancellationToken c) {
            string q = song.Title + " " + song.Artist;
            var data = json.Deserialize<Results>(await Request(
                "search?type=track&limit=10&q=" + Uri.EscapeDataString(q.Substring(0, Math.Min(180, q.Length))), c));
            return data.tracks.items.Where(t => t != null)
                .Select(t => t.ConvertTrack(false))
                .Where(t => t != null)
                .ToList();
        }
        static string Uris(IEnumerable<string> ids) {
            return Uri.EscapeDataString(String.Join(",", ids.Select(id => "spotify:track:" + id)));
        }
        async Task<bool[]> Saved(string[] ids, CancellationToken c) {
            var data = json.Deserialize<bool[]>(await Request("me/library/contains?uris=" + Uris(ids), c));
            if (data == null || data.Length != ids.Length)
                throw new InvalidDataException("Неполный ответ о лайках.");
            return data;
        }
        public async Task Save(string[] ids, string expected, Action<string[]> receipt, CancellationToken c,
                               bool remove = false) {
            if (!edit || ids.Length == 0 || !ids.All(ValidId) || ids.Distinct().Count() != ids.Length)
                throw new InvalidDataException("Проверьте выбранные треки.");
            var user = await Who(c);
            if ((user.account_id ?? user.id) != expected)
                throw new InvalidDataException("Вы вошли в другой аккаунт Spotify. Лайки не изменены.");
            for (int i = 0; i < ids.Length; i += 40) {
                var block = ids.Skip(i).Take(40).ToArray();
                var before = await Saved(block, c);
                var pending = block.Where((id, n) => before[n] == remove).ToArray();
                if (pending.Length > 0) {
                    await Request("me/library?uris=" + Uris(pending), c, remove ? HttpMethod.Delete : HttpMethod.Put);
                    if (remove) receipt(pending);
                    if (!(await Saved(pending, c)).All(x => x != remove))
                        throw new IOException("Проверьте результат в Spotify. Не все лайки подтверждены.");
                }
                if (!remove) receipt(block);
            }
        }
    }
}
