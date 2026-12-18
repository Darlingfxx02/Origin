using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;
using System.Reflection;
using System.Web.Script.Serialization;
using System.Security.Cryptography;
using System.Collections.Generic;

namespace Origin {
    public sealed class Catalog {
        public string revision { get; set; }
        public Recording[] rows { get; set; }

        public static Catalog Load() {
            using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("replacements.json"))
            using (var reader = new StreamReader(stream, Encoding.UTF8)) {
                return new JavaScriptSerializer { MaxJsonLength = 16 * 1024 * 1024 }
                    .Deserialize<Catalog>(reader.ReadToEnd());
            }
        }

        public List<Recording> Decode(string value) {
            var invalid = new InvalidDataException("Проверьте код очереди и версию Origin. Скопируйте код на сайте заново.");
            if (value == null || value.Length > 4096) throw invalid;
            var parts = value.Trim().Split('.');
            int count;
            if (parts.Length != 4 || parts[0] != "Origin1" || parts[1] != revision ||
                !Regex.IsMatch(parts[2], @"\A[1-9][0-9]{0,5}\z") || !Int32.TryParse(parts[2], out count) ||
                !Regex.IsMatch(parts[3], @"\A[A-Za-z0-9_-]+\z")) throw invalid;
            string bits = parts[3].Replace('-', '+').Replace('_', '/');
            byte[] data;
            try { data = Convert.FromBase64String(bits.PadRight((bits.Length + 3) / 4 * 4, '=')); }
            catch (FormatException) { throw invalid; }
            if (data.Length != (rows.Length + 7) / 8) throw invalid;
            var blobs = new HashSet<string>();
            var result = new List<Recording>();
            for (int i = 0; i < data.Length * 8; i++) {
                if ((data[i / 8] & (1 << (i % 8))) == 0) continue;
                if (i >= rows.Length) throw invalid;
                if (blobs.Add(rows[i].oid)) result.Add(rows[i]);
                count--;
            }
            if (count != 0 || result.Count == 0) throw invalid;
            return result;
        }
    }

    public sealed class Recording {
        public string title {get;set;}
        public string artist {get;set;}
        public string id {get;set;}
        public string storage {get;set;}
        public string oid {get;set;}
        public int bytes {get;set;}

        public Uri Source() {
            if (!Regex.IsMatch(id, @"\A[0-9]{1,16}\z") || !Regex.IsMatch(storage, @"\A[0-9]{2}\z")
                || !Regex.IsMatch(oid, @"\A[0-9a-f]{40}\z") || bytes < 4 || bytes > 100 * 1024 * 1024)
                throw new InvalidDataException("Ошибка в каталоге Origin.");
            return new Uri("https://raw.githubusercontent.com/fcensor-data/FkCensorData_" +
                           storage + "/refs/heads/main/tracks/" + id);
        }

        public string Name(string folder) {
            string label = artist + " — " + title;
            label = Regex.Replace(label, @"[\\/:*?""<>|\p{Cc}\p{Cf}]", " ");
            label = Regex.Replace(label, @"\s+", " ").Trim(' ', '.');
            int len = Math.Min(135, 205 - folder.Length);
            if (len < 8) throw new IOException("Слишком длинный путь к папке музыки.");
            if (label.Length > len) label = label.Substring(0, Char.IsHighSurrogate(label[len-1]) ? len-1 : len);
            return Path.Combine(folder, label.Trim(' ', '.') + " [" + id + "]");
        }

        public static string Fingerprint(byte[] data) {
            byte[] prefix = Encoding.ASCII.GetBytes("blob " + data.Length + "\0");
            using (var hash = SHA1.Create()) {
                hash.TransformBlock(prefix, 0, prefix.Length, prefix, 0);
                hash.TransformFinalBlock(data, 0, data.Length);
                return BitConverter.ToString(hash.Hash).Replace("-", "").ToLowerInvariant();
            }
        }
        public string Verify(byte[] data) {
            if (data.Length != bytes || Fingerprint(data) != oid)
                throw new InvalidDataException("Файл отличается от записи в каталоге. Обновите Origin.");
            string sig = Encoding.ASCII.GetString(data, 0, Math.Min(data.Length, 12));
            if (sig.StartsWith("ID3") ||
                (data[0] == 255 && (data[1] & 224) == 224 && (data[1] & 6) != 0)) return ".mp3";
            if (sig.StartsWith("fLaC")) return ".flac";
            if (sig.StartsWith("OggS")) return ".ogg";
            if (sig.StartsWith("RIFF") && sig.EndsWith("WAVE")) return ".wav";
            if (sig.Length >= 8 && sig.Substring(4,4) == "ftyp") return ".m4a";
            if (data[0] == 255 && (data[1] & 246) == 240) return ".aac";
            throw new InvalidDataException("Неизвестный формат аудио.");
        }

        // Re-running the queue after cancellation never overwrites a user's files.
        public async Task<string> Install(string folder, HttpClient http, CancellationToken stop) {
            stop.ThrowIfCancellationRequested();
            Uri source = Source();
            string stem = Name(folder);
            foreach (string ext in new [] {".mp3",".flac",".ogg",".wav",".m4a",".aac"}) {
                string path = stem + ext;
                if (!File.Exists(path)) continue;
                var file = new FileInfo(path);
                if (file.Length != bytes || (file.Attributes & FileAttributes.ReparsePoint) != 0 ||
                    Verify(File.ReadAllBytes(path)) != ext)
                    throw new IOException("Файл с таким именем уже есть. Он оставлен без изменений.");
                return path;
            }
            using (var timeout = CancellationTokenSource.CreateLinkedTokenSource(stop)) {
                timeout.CancelAfter(TimeSpan.FromMinutes(3));
                var token = timeout.Token;
                using (var response = await http.GetAsync(source, HttpCompletionOption.ResponseHeadersRead, token)) {
                    if (response.StatusCode != System.Net.HttpStatusCode.OK ||
                        (response.Content.Headers.ContentLength.HasValue && response.Content.Headers.ContentLength != bytes))
                        throw new IOException("Файл недоступен или изменился на GitHub.");
                    using (var stream = await response.Content.ReadAsStreamAsync())
                    using (token.Register(stream.Dispose)) {
                        var data = new byte[bytes];
                        for (int offset = 0; offset < data.Length;) {
                            int n = await stream.ReadAsync(data, offset, Math.Min(65536, bytes-offset), token);
                            if (n <= 0) throw new EndOfStreamException("Загрузка прервалась.");
                            offset += n;
                        }
                        if (await stream.ReadAsync(new byte[1],0,1,token) != 0)
                            throw new InvalidDataException("Размер не совпадает с каталогом.");
                        string output = stem + Verify(data);
                        string tmp = Path.Combine(folder, Guid.NewGuid().ToString("N") + ".part");
                        token.ThrowIfCancellationRequested();
                        using (var file = new FileStream(tmp, FileMode.CreateNew, FileAccess.Write, FileShare.None)) {
                            try { file.Write(data, 0, data.Length); }
                            catch { file.Dispose(); File.Delete(tmp); throw; }
                        }
                        try { token.ThrowIfCancellationRequested(); File.Move(tmp, output); }
                        finally { if (File.Exists(tmp)) File.Delete(tmp); }
                        return output;
                    }
                }
            }
        }
    }
}
