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
        internal static List<Song> Read(IntPtr handle, bool ya, bool scroll, CancellationToken cancel, out bool moved) {
            moved = false;
            var root = AutomationElement.FromHandle(handle);
            if (root == null || Handle(ya) != handle)
                throw new IOException("Окно приложения закрылось.");
            var result = new List<Song>();
            AutomationElement first = null;
            var props = new[] { ControlType.DataItem, ControlType.ListItem, ControlType.Group };
            var rows = root.FindAll(
                TreeScope.Descendants,
                new OrCondition(props
                                    .Select(t => (System.Windows.Automation.Condition) new PropertyCondition(
                                                AutomationElement.ControlTypeProperty, t))
                                    .ToArray()));
            foreach (AutomationElement row in rows) {
                cancel.ThrowIfCancellationRequested();
                if (row.Current.IsOffscreen)
                    continue;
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
                if (parts.Count(x => x.url.Contains("/track/")) > 1)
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
