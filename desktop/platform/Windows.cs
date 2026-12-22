using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Diagnostics;
using System.Net.Http;
using System.Collections.Generic;
using System.Security.Cryptography;
using System.Web.Script.Serialization;

// csc.exe alone defaults to legacy TLS. Use the OS protocol defaults for HttpClient.
[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.8")]

namespace Origin {
    // Only the parent process's anonymous pipes carry actions and metadata.
    internal static class Platform {
        sealed class Query {
            public int index {get;set;}
            public string title {get;set;}
            public string artist {get;set;}
        }
        sealed class Command {
            public string cmd {get;set;}
            public string link {get;set;}
            public bool scroll {get;set;}
            public string identity {get;set;}
            public string[] ids {get;set;}
            public Query[] queries {get;set;}
        }
        // A refresh credential is private to the Windows profile and the OAuth client.
        sealed class SavedReader {
            public string identity {get;set;}
            public string token {get;set;}
            static string PathName {
                get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                                          "Origin Music","spotify-reader.bin"); }
            }
            static byte[] Entropy { get {return Encoding.UTF8.GetBytes("Origin/Spotify/"+MusicLibrary.ClientId());} }
            internal static SavedReader Read() {
                if(!File.Exists(PathName)) return null;
                var bytes=ProtectedData.Unprotect(File.ReadAllBytes(PathName),Entropy,DataProtectionScope.CurrentUser);
                var data=Json().Deserialize<SavedReader>(Encoding.UTF8.GetString(bytes));
                if(data==null || String.IsNullOrEmpty(data.token) || String.IsNullOrEmpty(data.identity))
                    throw new IOException("Повреждены данные входа Spotify.");
                return data;
            }
            internal static void Save(string id,string token) {
                var data=Encoding.UTF8.GetBytes(Json().Serialize(new SavedReader{identity=id,token=token}));
                var bytes=ProtectedData.Protect(data,Entropy,DataProtectionScope.CurrentUser);
                Directory.CreateDirectory(Path.GetDirectoryName(PathName));
                string tmp=PathName+"."+Guid.NewGuid().ToString("N");
                try {
                    File.WriteAllBytes(tmp,bytes);
                    if(File.Exists(PathName))File.Replace(tmp,PathName,null);
                    else File.Move(tmp,PathName);
                } finally { if(File.Exists(tmp))File.Delete(tmp); }
            }
            internal static void Clear() { if(File.Exists(PathName))File.Delete(PathName); }
        }
        static readonly object gate = new object();
        static JavaScriptSerializer Json() {return new JavaScriptSerializer {MaxJsonLength=64*1024*1024};}
        static MusicLibrary reader;
        static string readerId;
        static CancellationTokenSource active;
        static string[] installed, installedIds;
        static readonly string folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyMusic), "Origin");
        // A temporary batch keeps Spotify metadata separate from verified originals in Music.
        static async Task<string> PrepareFile(string source,string id,string dir,CancellationToken stop) {
            var ext=Path.GetExtension(source);
            var target=Path.Combine(dir,Path.GetFileNameWithoutExtension(source));
            stop.ThrowIfCancellationRequested();
            if(new[]{".m4a",".mp3",".aac"}.Contains(ext)) {
                var filter=Environment.GetEnvironmentVariable("ORIGIN_FILTER");
                if(String.IsNullOrEmpty(filter) || !Path.IsPathRooted(filter)) throw new IOException("Перезапустите Origin.");
                using(var proc=Process.Start(new ProcessStartInfo(filter,"--prepare-import "+id){
                    UseShellExecute=false,CreateNoWindow=true,RedirectStandardInput=true,RedirectStandardOutput=true
                }))
                using(var reg=stop.Register(()=>{try{proc.Kill();}catch(InvalidOperationException){}}))
                using(var input=File.OpenRead(source))
                using(var output=new FileStream(target+".mp3",FileMode.CreateNew,FileAccess.Write,FileShare.None)) {
                    try {
                        await input.CopyToAsync(proc.StandardInput.BaseStream,81920,stop);
                        proc.StandardInput.Close();
                        await proc.StandardOutput.BaseStream.CopyToAsync(output,81920,stop);
                        proc.WaitForExit();
                        if(proc.ExitCode==0 && output.Length>0) return target+".mp3";
                    } finally {
                        if(!proc.HasExited) try{proc.Kill();}catch(InvalidOperationException){}
                    }
                }
                File.Delete(target+".mp3");
            }
            stop.ThrowIfCancellationRequested();
            File.Copy(source,target+ext);
            return target+ext;
        }
        static void Clean(string dir) {
            if(dir==null)return;
            try {Directory.Delete(dir,true);} catch(IOException){} catch(UnauthorizedAccessException){}
        }
        static void Send(object message) {
            lock(gate) { Console.WriteLine(Json().Serialize(message));Console.Out.Flush(); }
        }
        static object[] Songs(IEnumerable<Song> tracks) {
            return tracks.Select(s=>new {id=s.Id??"",title=s.Title??"",artist=s.Artist??"",album=s.Album??"",ms=s.Ms}).ToArray();
        }
        sealed class ProgressSink : IProgress<string> {
            public void Report(string text) { Send(new {kind="progress",text=text}); }
        }
        static string Hash(string id) {
            using(var h=SHA256.Create()) return BitConverter.ToString(h.ComputeHash(Encoding.UTF8.GetBytes(id))).Replace("-","").ToLowerInvariant();
        }
        // Commands are serialized, but a synchronous UI Automation call can outlive
        // cancellation. Keep at most one such read and never publish its late result.
        internal static Task PendingRead {get; private set;}
        static async Task DrainRead(Task work) {
            // A timed-out UIA call can still throw when the other window closes.
            try { await work; } catch(Exception) { }
        }
        internal static async Task<T> ReadWithTimeout<T>(Func<CancellationToken,T> read,
                                                         CancellationToken stop, int timeout = 10000) {
            stop.ThrowIfCancellationRequested();
            if(PendingRead != null && !PendingRead.IsCompleted)
                throw new IOException("Окно ещё не ответило. Повторите чтение позже или перезапустите Origin.");
            using(var limit=CancellationTokenSource.CreateLinkedTokenSource(stop)) {
                var token=limit.Token;
                var work=Task.Run(()=>read(token),token);
                try {
                    if(await Task.WhenAny(work,Task.Delay(timeout,token))!=work) {
                        PendingRead=DrainRead(work);
                        stop.ThrowIfCancellationRequested();
                        throw new IOException("Окно не ответило за 10 секунд. Откройте список треков и повторите чтение.");
                    }
                    var result=await work;
                    stop.ThrowIfCancellationRequested();
                    return result;
                } finally {
                    limit.Cancel();
                }
            }
        }
        static async Task Perform(Command q, CancellationToken c) {
            var ids=q.ids??new string[0];
            switch(q.cmd) {
            case "forget": SavedReader.Clear(); if(reader!=null) reader.Dispose(); reader=null; readerId=null; return;
            case "detect":
                var yandexState=LocalMusic.State(true);
                var spotifyState=LocalMusic.State(false);
                Send(new {kind="devices",yandex=yandexState,spotify=spotifyState,
                    yandexOpen=LocalMusic.Handle(true)!=IntPtr.Zero,spotifyOpen=LocalMusic.Handle(false)!=IntPtr.Zero,trusted=true});return;
            case "folder":
                if(!Directory.Exists(folder)) throw new IOException("Сначала установите треки.");
                Process.Start(new ProcessStartInfo(folder){UseShellExecute=true});return;
            case "playlist":
                using(var api=new MusicLibrary()) {
                    var tracks=await api.Playlist(q.link,c);
                    if(tracks.Count==0) throw new IOException("В плейлисте нет доступных треков.");
                    c.ThrowIfCancellationRequested();
                    Send(new {kind="source",songs=Songs(tracks),expected=api.SourceCount});
                }
                return;
            case "yandex": case "spotify":
                bool ya=q.cmd=="yandex";
                IntPtr handle=LocalMusic.Handle(ya);
                if(handle==IntPtr.Zero) throw new IOException("Откройте приложение и список любимых треков.");
                var seen=new HashSet<string>();
                int stale=0;
                for(int i=0;i<600;i++){
                    var page=await ReadWithTimeout(token=>{
                        bool moved;
                        var songs=LocalMusic.Read(handle,ya,q.scroll,token,out moved);
                        return new {songs,moved};
                    },c);
                    c.ThrowIfCancellationRequested();
                    var items=page.songs.Where(t=>seen.Add(t.Unique)).ToArray();
                    stale=items.Length==0?stale+1:0;
                    if(items.Length>0) Send(new {kind=q.cmd,songs=Songs(items)});
                    // Allow time for manual scrolling, but don't wait 600 cycles on a short list.
                    if(stale >= (page.moved ? 3 : 18)) break;
                    await Task.Delay(850,c);
                }
                return;
            case "resume": case "login":
                var session=new MusicLibrary();
                try {
                    var saved=SavedReader.Read();
                    if(saved!=null && !await session.Refresh(MusicLibrary.ClientId(),saved.token,c)) {
                        SavedReader.Clear(); saved=null;
                    }
                    if(saved==null && q.cmd=="resume") return;
                    var account=saved==null ? await session.Login(false,c) : await session.Who(c);
                    var id=account.account_id??account.id;
                    if(saved!=null && saved.identity!=Hash(id)) throw new IOException("Аккаунт Spotify изменился.");
                    if(!String.IsNullOrEmpty(q.identity) && q.identity!=Hash(id)) throw new IOException("Войдите в тот же аккаунт Spotify.");
                    if(!String.IsNullOrEmpty(session.Renewal) && (saved==null || session.Renewal!=saved.token))
                        SavedReader.Save(Hash(id),session.Renewal);
                    var likes=await session.Likes((n,total)=>Send(new {kind="progress",text="Spotify · "+n+" из "+total+" лайков"}),c);
                    c.ThrowIfCancellationRequested();
                    if(reader!=null) reader.Dispose();
                    reader=session; readerId=id;
                    Send(new {kind="library",songs=Songs(likes),identity=Hash(id),account=account.display_name??"Spotify"});
                } finally { if(reader!=session)session.Dispose(); }
                return;
            case "search":
                if(reader==null || q.identity!=Hash(readerId)) throw new IOException("Повторите вход в Spotify.");
                foreach(var t in q.queries) {
                    var options=await reader.Search(new Song{Title=t.title,Artist=t.artist},c);
                    Send(new {kind="result",index=t.index,songs=Songs(options)});
                    await Task.Delay(155,c);
                }
                return;
            case "save": case "remove": case "restore":
                if(reader==null || q.identity!=Hash(readerId)) throw new IOException("Повторите сверку в Spotify.");
                using(var editor=new MusicLibrary()) {
                    await editor.Login(true,c);
                    await editor.Save(ids,readerId,batch=>Send(new {kind="receipt",ids=batch}),c,q.cmd=="remove");
                }
                return;
            case "resolve": installed=null; installedIds=null; Send(new {kind="resolved"}); return;
            case "import":
            case "auto":
                if(!Path.IsPathRooted(folder) || ids.Length==0) throw new IOException("Проверьте папку «Музыка» и очередь.");
                var catalog=Catalog.Load().rows.ToDictionary(t=>t.id);
                if(ids.Any(id=>!catalog.ContainsKey(id)) || ids.Select(id=>catalog[id].oid).Distinct().Count()!=ids.Length)
                    throw new IOException("Проверьте состав очереди.");
                Directory.CreateDirectory(folder);
                if((File.GetAttributes(folder)&FileAttributes.ReparsePoint)!=0)
                    throw new IOException("Для установки нужна обычная папка «Музыка / Origin».");
                installed=null; installedIds=null;
                var files=new List<string>();
                using(var http=new HttpClient(new HttpClientHandler {AllowAutoRedirect=false,UseCookies=false,UseDefaultCredentials=false})) {
                    http.DefaultRequestHeaders.UserAgent.ParseAdd("Origin/0.4");
                    for(int i=0;i<ids.Length;i+=3) {
                        c.ThrowIfCancellationRequested();
                        Send(new {kind="progress",text="Скачиваем и проверяем файлы…"});
                        var next=ids.Skip(i).Take(3).Select(id=>catalog[id].Install(folder,http,c));
                        files.AddRange(await Task.WhenAll(next));
                        Send(new {kind="count",n=files.Count});
                    }
                }
                installed=files.ToArray();installedIds=ids;
                Send(new {kind="installed",ids=ids});
                if(q.cmd=="auto") goto case "cloud";
                return;
            case "cloud":
                if(installed==null || !ids.SequenceEqual(installedIds)) throw new IOException("Сначала установите выбранные файлы.");
                var batchFiles=installed;
                bool submitted=false;
                var pendingDirs=new List<string>();
                string dir=null;
                var fileIds=installed.Zip(installedIds,(path,id)=>new {path,id}).ToDictionary(x=>x.path,x=>x.id);
                try {
                    await Spotify.Present(batchFiles,new ProgressSink(),c,()=>{
                        pendingDirs.Add(dir);
                        dir=null;
                        submitted=true;
                    },
                        async group=>{
                            dir=Path.Combine(Path.GetTempPath(),"OriginBatch-"+Guid.NewGuid().ToString("N"));
                            Directory.CreateDirectory(dir);
                            var prepared=new List<string>();
                            for(int i=0;i<group.Length;i+=3) {
                                var tasks=group.Skip(i).Take(3).Select(file=>PrepareFile(file,fileIds[file],dir,c));
                                prepared.AddRange(await Task.WhenAll(tasks));
                            }
                            return prepared.ToArray();
                        },
                        (group,added)=>{
                            // A partial count alone cannot identify individual recordings.
                            Send(new {kind=added==group.Length?"received":"unconfirmed",ids=group.Select(file=>fileIds[file]).ToArray()});
                            submitted=false;
                            foreach(var folderToClean in pendingDirs) Clean(folderToClean);
                            pendingDirs.Clear();
                        }, group=>Send(new {kind="processing",ids=group.Select(file=>fileIds[file]).ToArray()}));
                } catch {
                    installed=null; installedIds=null;
                    Send(new {kind="reset_files"});
                    if(submitted) Send(new {kind="blocked"});
                    if(dir!=null) Clean(dir);
                    throw;
                }
                installed=null; installedIds=null;
                return;
            default: throw new IOException("Неизвестная команда.");
            }
        }
        static async Task Run(Command q,CancellationTokenSource current) {
            try { await Perform(q,current.Token); }
            catch(Exception e) {Send(new {kind="error",text=current.IsCancellationRequested?"Остановлено":e.Message});}
            finally {
                lock(gate) {current.Dispose();active=null;Send(new {kind="done"});}
            }
        }
        public static void Main() {
            if(!Console.IsInputRedirected || !Console.IsOutputRedirected) return;
            Console.InputEncoding=new UTF8Encoding(false);
            Console.OutputEncoding=new UTF8Encoding(false);
            string line;
            Task job=null;
            while((line=Console.ReadLine())!=null) {
                var cmd=Json().Deserialize<Command>(line);
                lock(gate) {
                    if(cmd.cmd=="cancel"){if(active!=null)active.Cancel();continue;}
                    if(active!=null) continue;
                    var current=new CancellationTokenSource();active=current;
                    job=Task.Run(()=>Run(cmd,current));
                }
            }
            lock(gate){if(active!=null)active.Cancel();}
            if(job!=null)job.Wait(3000);
            if(reader!=null)reader.Dispose();
        }
    }
}
