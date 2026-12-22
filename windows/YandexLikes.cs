using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web;
using Accessibility;

namespace Origin {
    // The desktop client exposes track and artist links in a flat MSAA playlist.
    // Walking the same tree via the UI Automation proxy can take tens of seconds.
    internal sealed class YandexLikes {
        const uint Client = 0xfffffffc; // OBJID_CLIENT
        const int Pane = 16, Link = 30; // ROLE_SYSTEM_PANE, ROLE_SYSTEM_LINK
        const int Hidden = 0x8000 | 0x10000; // STATE_SYSTEM_INVISIBLE | STATE_SYSTEM_OFFSCREEN
        const string Playlist = "Список треков плейлиста «Мне нравится»";

        [DllImport("oleacc.dll")]
        static extern int AccessibleObjectFromWindow(IntPtr window, uint id, ref Guid iid,
            [MarshalAs(UnmanagedType.Interface)] out IAccessible root);
        [DllImport("oleacc.dll")]
        static extern int AccessibleChildren(IAccessible parent, int first, int count,
            [Out, MarshalAs(UnmanagedType.LPArray, SizeParamIndex=2)] object[] children, out int fetched);

        readonly List<Song> tracks = new List<Song>();
        Song current;
        int visited;
        bool found;

        internal void AddLink(string url, string label, bool visible) {
            Uri uri;
            if (!Uri.TryCreate(url, UriKind.Absolute, out uri) ||
                uri.Scheme != "music-application" || uri.Host != "desktop")
                return;
            if (uri.AbsolutePath == "/album/track") {
                // Even an offscreen or malformed track starts a new group of credits.
                current = null;
                var id = HttpUtility.ParseQueryString(uri.Query)["trackId"] ?? "";
                var title = Regex.Replace(label ?? "", @"^Трек\s+", "").Trim();
                if (visible && Regex.IsMatch(id, @"\A[0-9]{1,16}\z") && title.Length > 0) {
                    current = new Song {Id = id, Title = title};
                    tracks.Add(current);
                }
            } else if (visible && current != null && uri.AbsolutePath == "/artist") {
                var name = Regex.Replace(label ?? "", @"^Артист\s+", "").Trim();
                if (name.Length > 0)
                    current.Artist = current.Artist == null ? name : current.Artist + ", " + name;
            }
        }

        internal List<Song> Songs() {
            return tracks.Where(t => t.Artist != null).ToList();
        }

        void Visit(IAccessible node, bool playlist, int depth, CancellationToken stop) {
            stop.ThrowIfCancellationRequested();
            if (depth > 40 || ++visited > 12000)
                return;
            var role = node.get_accRole(0);
            if (!playlist && Equals(role, Pane) && node.get_accName(0) == Playlist)
                found = playlist = true;
            if (playlist && Equals(role, Link)) {
                bool visible = ((int)node.get_accState(0) & Hidden) == 0;
                AddLink(node.get_accValue(0), node.get_accName(0), visible);
                return;
            }
            int n = node.accChildCount;
            if (n <= 0 || n > 12000)
                return;
            var children = new object[n];
            int fetched;
            Marshal.ThrowExceptionForHR(AccessibleChildren(node, 0, n, children, out fetched));
            for (int i = 0; i < fetched; i++) {
                var child = children[i] as IAccessible;
                if (child != null)
                    Visit(child, playlist, depth + 1, stop);
                if (found && !playlist)
                    break;
            }
        }

        internal static List<Song> Read(IntPtr window, CancellationToken stop) {
            // Scrolling can invalidate MSAA children halfway through a snapshot.
            // Retry from the root so a partial row is never mixed with the next one.
            for (int attempt = 0; ; attempt++) {
                stop.ThrowIfCancellationRequested();
                try {
                    return Snapshot(window, stop);
                } catch (COMException e) {
                    if (attempt >= 2)
                        throw new IOException("Яндекс Музыка обновила список. Остановите прокрутку и повторите чтение.", e);
                    Thread.Sleep(150);
                }
            }
        }

        static List<Song> Snapshot(IntPtr window, CancellationToken stop) {
            var iid = typeof(IAccessible).GUID;
            IAccessible root;
            if (AccessibleObjectFromWindow(window, Client, ref iid, out root) != 0 || root == null)
                return null;
            var list = new YandexLikes();
            list.Visit(root, false, 0, stop);
            return list.found ? list.Songs() : null;
        }
    }
}
