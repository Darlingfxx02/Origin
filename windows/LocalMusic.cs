using System;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Collections.Generic;
using System.Diagnostics;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Automation;
using System.Windows.Media;

namespace Origin {
    internal static class LocalMusic {
        static readonly string[] Yandex = { "Яндекс Музыка", "Яндекс.Музыка", "Yandex Music", "YandexMusic",
                                            "Yandex.Music" };
        static string[] Names(bool ya) {
            return ya ? Yandex : new[] { "Spotify" };
        }
        internal static IntPtr Handle(bool ya) {
            foreach (var name in Names(ya))
                foreach (var p in Process.GetProcessesByName(name))
                    using (p) {
                        try {
                            if (p.MainWindowHandle != IntPtr.Zero)
                                return p.MainWindowHandle;
                        } catch (InvalidOperationException) {
                        }
                    }
            return IntPtr.Zero;
        }
        internal static string State(bool ya) {
            if (Handle(ya) != IntPtr.Zero)
                return "открыто";
            foreach (var path in new[] { Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
                                         Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                                         Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles) })
                foreach (var name in Names(ya))
                    foreach (var sub in new[] { "", "Programs" })
                        if (File.Exists(Path.Combine(path, sub, name, name + ".exe")))
                            return "установлено";
            using (var key = Microsoft.Win32.Registry.ClassesRoot.OpenSubKey(ya ? "yandexmusic"
                                                                                : "spotify")) return key == null
                ? "не найдено"
                : "установлено";
        }
        static string Url(AutomationElement el) {
            object p;
            return el.TryGetCurrentPattern(ValuePattern.Pattern, out p) ? ((ValuePattern)p).Current.Value ?? "" : "";
        }
        static bool Is(AutomationElement el, ControlType type) {
            return el.Current.ControlType == type;
        }
        static PropertyCondition OfType(ControlType type) {
            return new PropertyCondition(AutomationElement.ControlTypeProperty, type);
        }
        // Spotify 1.3 exposes the title and time as part of grid cell names.
        // Only the artist and album may be links. Never treat those as a track title.
        internal static Song SpotifyCells(string titleCell, string timeCell, string[] artists) {
            if (String.IsNullOrWhiteSpace(titleCell) || String.IsNullOrWhiteSpace(timeCell) ||
                artists.Length == 0 || artists.Any(String.IsNullOrWhiteSpace))
                return null;
            string title = titleCell.Trim();
            for (int i = artists.Length - 1; i >= 0; i--) {
                string artist = artists[i].Trim();
                int start = title.Length - artist.Length;
                if (start <= 0 || !title.EndsWith(artist, StringComparison.Ordinal) ||
                    !Char.IsWhiteSpace(title[start - 1]))
                    return null;
                title = title.Substring(0, start).TrimEnd();
                if (i > 0)
                    title = title.TrimEnd(',', '&').TrimEnd();
            }
            var time = Regex.Match(timeCell, @"(?<!\S)([0-9]{1,3}):([0-5][0-9])(?!\S)");
            if (title.Length == 0 || !time.Success)
                return null;
            return new Song { Title = title, Artist = String.Join(", ", artists),
                Ms = (60 * Int32.Parse(time.Groups[1].Value) + Int32.Parse(time.Groups[2].Value)) * 1000 };
        }
        static AutomationElement SpotifyGrid(AutomationElement root) {
            return root.FindFirst(TreeScope.Descendants, new AndCondition(OfType(ControlType.DataGrid),
                new OrCondition(new PropertyCondition(AutomationElement.NameProperty, "Любимые треки"),
                                new PropertyCondition(AutomationElement.NameProperty, "Liked Songs"))));
        }
        static Song GridSong(AutomationElement row) {
            var cells = row.FindAll(TreeScope.Children, OfType(ControlType.DataItem));
            if (cells.Count < 3)
                return null;
            var artists = cells[1].FindAll(TreeScope.Descendants, OfType(ControlType.Hyperlink))
                .Cast<AutomationElement>().Where(x => Url(x).Contains("/artist/"))
                .Select(x => x.Current.Name).ToArray();
            return SpotifyCells(cells[1].Current.Name, cells[cells.Count - 1].Current.Name, artists);
        }
        internal static List<Song> Read(IntPtr handle, bool ya, bool scroll, CancellationToken cancel, out bool moved) {
            moved = false;
            cancel.ThrowIfCancellationRequested();
            var root = AutomationElement.FromHandle(handle);
            if (root == null || Handle(ya) != handle)
                throw new IOException("Окно приложения закрылось.");
            if (ya) {
                var likes = YandexLikes.Read(handle, cancel);
                if (likes != null) {
                    if (likes.Count == 0)
                        throw new IOException("В «Мне нравится» не видно треков. Прокрутите список и повторите чтение.");
                    return likes; // The flat playlist exposes no ScrollPattern. Scroll manually.
                }
            }
            AutomationElement first = null;
            var result = new List<Song>();
            // Avoid walking every nested group (player, sidebar and recommendations) for each row.
            var grid = ya ? null : SpotifyGrid(root);
            cancel.ThrowIfCancellationRequested();
            var rows = grid != null ? grid.FindAll(TreeScope.Children, OfType(ControlType.DataItem)) :
                root.FindAll(TreeScope.Descendants, new OrCondition(OfType(ControlType.DataItem),
                    OfType(ControlType.ListItem), OfType(ControlType.Group)));
            foreach (AutomationElement row in rows) {
                cancel.ThrowIfCancellationRequested();
                if (row.Current.IsOffscreen)
                    continue;
                if (!ya && Is(row, ControlType.DataItem)) {
                    var item = GridSong(row);
                    if (item != null) {
                        result.Add(item);
                        if (first == null)
                            first = row;
                        continue;
                    }
                }
                var links =
                    row.FindAll(TreeScope.Descendants,
                                new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Hyperlink))
                        .Cast<AutomationElement>()
                        .ToArray();
                if (links.Length < 2 || links.Length > 12)
                    continue;
                var parts = links.Select(x => new { name = x.Current.Name, url = Url(x) })
                                .Where(x => !String.IsNullOrWhiteSpace(x.name))
                                .ToArray();
                if (parts.Length < 2)
                    continue;
                var track = parts.FirstOrDefault(x => x.url.Contains("/track/"));
                var artists = parts.Where(x => x.url.Contains("/artist/")).Select(x => x.name).Distinct().ToArray();
                if ((!ya && track == null && (artists.Length > 0 || grid != null)) ||
                    parts.Count(x => x.url.Contains("/track/")) > 1)
                    continue;
                var duration =
                    row.FindAll(TreeScope.Descendants,
                                new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text))
                        .Cast<AutomationElement>()
                        .Select(x => x.Current.Name ?? "")
                        .Where(x => Regex.IsMatch(x, @"^\d{1,3}:[0-5]\d$"))
                        .ToArray();
                if (duration.Length != 1 && (Is(row, ControlType.Group) || track == null))
                    continue;
                var song = new Song { Title = track == null ? parts[0].name : track.name,
                                      Artist = artists.Length > 0 ? String.Join(", ", artists) : parts[1].name };
                if (ya && track != null) {
                    var m = Regex.Match(track.url, @"/track/(\d{1,16})(?:[/?#]|$)");
                    if (m.Success)
                        song.Id = m.Groups[1].Value;
                }
                if (duration.Length == 1) {
                    var d = duration[0].Split(':');
                    song.Ms = (60 * Int32.Parse(d[0]) + Int32.Parse(d[1])) * 1000;
                }
                result.Add(song);
                if (first == null)
                    first = row;
            }
            if (result.Count == 0)
                throw new IOException("Клиент не показал строки треков. Откройте список лайков или используйте " +
                                      (ya ? "ссылку на плейлист." : "вход в Spotify."));
            if (scroll && result.Count >= 2) {
                var area = first;
                for (int level = 0; area != null && level < 12 && !Automation.Compare(area, root); level++) {
                    cancel.ThrowIfCancellationRequested();
                    object pattern;
                    if (area.TryGetCurrentPattern(ScrollPattern.Pattern, out pattern)) {
                        var list = (ScrollPattern)pattern;
                        if (list.Current.VerticallyScrollable) {
                            double top = list.Current.VerticalScrollPercent;
                            if (top >= 0 && top < 100) {
                                cancel.ThrowIfCancellationRequested();
                                try {
                                    list.Scroll(ScrollAmount.NoAmount, ScrollAmount.LargeIncrement);
                                    moved = true;
                                } catch (InvalidOperationException) {
                                }
                            } else if (top == 100)
                                moved = true;
                            break;
                        }
                    }
                    area = TreeWalker.ControlViewWalker.GetParent(area);
                }
            }
            return result;
        }
    }
}
