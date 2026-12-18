using System;
using System.IO;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Diagnostics;
using System.Windows.Automation;
using System.Text.RegularExpressions;
using System.Runtime.InteropServices;

namespace Origin {
    // Limit automation to the Spotify desktop window and the file picker it opens.
    // Only the explicit cloud action authorizes submission, after an exact preview.
    internal static class Spotify {
        internal static IEnumerable<string[]> Groups(string[] files) {
            for (int i=0; i<files.Length; i+=10) yield return files.Skip(i).Take(10).ToArray();
        }
        internal static string Paths(string[] group) {
            if (group.Length < 1 || group.Length > 10 || group.Distinct(StringComparer.OrdinalIgnoreCase).Count()!=group.Length ||
                group.Any(x => !Path.IsPathRooted(x) || x.Contains("\"") || x.Contains("\n") || x.Contains("\r")) ||
                group.Select(Path.GetDirectoryName).Distinct().Count()!=1)
                throw new InvalidDataException("Проверьте список файлов.");
            return String.Join(" ", group.Select(x => "\"" + x + "\""));
        }
        static readonly string[] pages = {"Добавленные файлы", "Local Files", "Added Files"};
        static readonly string[] titles = {"Импорт в медиатеку","Import to Your Library","Import to Library"};
        static readonly string[] open = {"Импортировать","Import"};
        static readonly string[] choose = {"Выбрать файлы","Select files","Select Files","Choose files"};
        static string Normal(string text) { return Regex.Replace(text.Trim(), @"\s+", " "); }
        internal static bool MatchesReview(string[] labels,int count) {
            if(count<1 || count>10 || !labels.Intersect(titles).Any()) return false;
            var counters=labels.Select(Normal).Where(t=>Regex.IsMatch(t,@"^\d+ (из|of) \d+$")).Distinct().ToArray();
            return counters.Length==1 && (counters[0]=="1 из "+count || counters[0]=="1 of "+count);
        }
        internal static int Count(string[] labels) {
            for (int i=0; i<labels.Length; i++) {
                string text = Normal(String.Join(" ", labels.Skip(i).Take(4)));
                if (!Regex.IsMatch(text, "часов импорта|import hours|hours of import",RegexOptions.IgnoreCase)) continue;
                var match=Regex.Match(text,@"^([0-9 ]+) (объект[а-я]*|трек[а-я]*|файл[а-я]*|items?|files?|tracks?)\b",RegexOptions.IgnoreCase);
                int n;
                if(match.Success && Int32.TryParse(match.Groups[1].Value.Replace(" ",""),out n)) return n;
            }
            return -1;
        }
        static AutomationElement Find(AutomationElement root, Condition condition, TreeScope scope = TreeScope.Descendants) {
            var results = root.FindAll(scope,condition);
            return results.Count == 1 ? results[0] : null;
        }
        static PropertyCondition Is(AutomationProperty p, object value) { return new PropertyCondition(p,value); }
        static Condition Type(ControlType kind) { return Is(AutomationElement.ControlTypeProperty,kind); }
        [DllImport("user32.dll")]
        static extern IntPtr GetLastActivePopup(IntPtr window);
        static AutomationElement Picker(AutomationElement window, int pid) {
            var popup=GetLastActivePopup(new IntPtr(window.Current.NativeWindowHandle));
            if (popup!=IntPtr.Zero && popup.ToInt64()!=window.Current.NativeWindowHandle) {
                var dialog=AutomationElement.FromHandle(popup);
                if(dialog.Current.ProcessId==pid && dialog.Current.ClassName=="#32770" &&
                   !dialog.Current.IsOffscreen) return dialog;
            }
            return Find(window,new AndCondition(Is(AutomationElement.ProcessIdProperty,pid),
                Is(AutomationElement.ClassNameProperty,"#32770"), Is(AutomationElement.IsOffscreenProperty,false)));
        }
        static AutomationElement Button(AutomationElement root, string[] names) {
            return Find(root, new AndCondition(Type(ControlType.Button),Is(AutomationElement.IsEnabledProperty,true),
                Is(AutomationElement.IsOffscreenProperty,false),
                new OrCondition(names.Select(s => (Condition)Is(AutomationElement.NameProperty,s)).ToArray())));
        }
        static void Press(AutomationElement el, CancellationToken stop) {
            stop.ThrowIfCancellationRequested();
            object action;
            if(el==null || !el.TryGetCurrentPattern(InvokePattern.Pattern,out action))
                throw new InvalidOperationException("Не найдена кнопка в Spotify. Проверьте раздел «Добавленные файлы».");
            ((InvokePattern)action).Invoke();
        }
        static string[] Labels(AutomationElement root) {
            return root.FindAll(TreeScope.Descendants,new AndCondition(Type(ControlType.Text),
                Is(AutomationElement.IsOffscreenProperty,false))).Cast<AutomationElement>()
                .Select(x=>Normal(x.Current.Name)).ToArray();
        }
        static async Task<T> Wait<T>(Func<T> probe, string failure, CancellationToken stop, int seconds=15) where T:class {
            var timer=Stopwatch.StartNew();
            while(timer.Elapsed.TotalSeconds<seconds) {
                stop.ThrowIfCancellationRequested();
                try { var result=probe(); if(result!=null) return result; } catch(ElementNotAvailableException) { }
                await Task.Delay(seconds>30 ? 1200 : 280,stop);
            }
            throw new InvalidOperationException(failure);
        }

        internal static bool LibraryReady(string[] state, bool importEnabled, bool dialogOpen) {
            return importEnabled && !dialogOpen && state.Intersect(pages).Any() &&
                !state.Intersect(titles).Any() && !state.Intersect(choose).Any();
        }
        internal static bool Pending(string[] state) {
            return state.Any(t=>Regex.IsMatch(t,"загружаем|загружается|обработка|обрабатывается|processing|uploading",RegexOptions.IgnoreCase));
        }
        internal sealed class ProgressCounter {
            int last=-1,stable;
            double since;
            internal bool Observe(int before,int count,int total,bool busy,double seconds) {
                if(busy || total<0) {last=-1;stable=0;return false;}
                int added=total-before;
                if(added<0 || added>count) throw new IOException("Во время отправки изменился список файлов Spotify.");
                if(last!=total) {last=total;stable=0;since=seconds;}
                if(++stable<3) return false;
                if(added==0 && seconds-since>=90) throw new IOException("Spotify не добавил ни одного файла. Проверьте раздел «Добавленные файлы».");
                return added==count || (added>0 && seconds-since>=30);
            }
        }
        public static async Task Present(string[] files, IProgress<string> progress, CancellationToken stop, Action submitting=null,
            Func<string[],Task<string[]>> prepare=null,Action<string[],int> settled=null,Action<string[]> handedOff=null) {
            const string missing = "Откройте «Добавленные файлы» в Spotify. Если в вашем клиенте нет импорта, используйте локальные файлы.";
            var apps=Process.GetProcessesByName("Spotify").Where(p=>p.MainWindowHandle!=IntPtr.Zero).ToArray();
            if(apps.Length!=1) throw new InvalidOperationException(missing);
            var app=apps[0];
            var window=AutomationElement.FromHandle(app.MainWindowHandle);
            int batch=0, expected=-1, initial=-1, sent=0;
            bool pipeline=submitting!=null && settled!=null;
            foreach(var originals in Groups(files)) {
                stop.ThrowIfCancellationRequested();
                if(prepare!=null) progress.Report("Готовим копии для Spotify…");
                var group=prepare==null ? originals : await prepare(originals);
                if(group.Length!=originals.Length) throw new IOException("Не удалось подготовить партию.");
                string input=Paths(group);
                var labels=Labels(window);
                int before=Count(labels);
                if(initial<0) initial=before;
                if (before<0 || (pipeline ? before<initial || before>initial+sent : expected>=0 && expected!=before) || !labels.Intersect(pages).Any() ||
                    labels.Intersect(titles).Any() || Picker(window,app.Id)!=null ||
                    Button(window,choose)!=null) throw new InvalidOperationException(missing);
                string msg = "Партия " + (++batch) + " из " + ((files.Length+9)/10);
                progress.Report(msg+" · Выбираем файлы в Spotify…");
                Press(Button(window,open),stop);
                var select=await Wait(()=>Button(window,choose),"Закройте подсказку первого импорта в Spotify и повторите.",stop);
                Press(select,stop);
                var picker=await Wait(()=>Picker(window,app.Id),"Не удалось найти системный диалог Spotify.",stop);
                var target=Find(picker,new AndCondition(Type(ControlType.ComboBox),Is(AutomationElement.AutomationIdProperty,"1148")));
                var field=target==null ? null : Find(target,Type(ControlType.Edit));
                var accept=Find(picker,new AndCondition(Type(ControlType.Button),Is(AutomationElement.AutomationIdProperty,"1")));
                object value;
                if(field==null || accept==null || !new[]{"Открыть","Open"}.Contains(accept.Current.Name) ||
                    !field.TryGetCurrentPattern(ValuePattern.Pattern,out value))
                    throw new InvalidOperationException("Диалог выбора файлов отличается. Проверьте его в Spotify.");
                var edit=(ValuePattern)value;
                stop.ThrowIfCancellationRequested();
                edit.SetValue(input);
                if(edit.Current.Value!=input || group.Any(x=>!File.Exists(x))) throw new IOException("Список файлов изменился.");
                Press(accept,stop);
                if (submitting!=null) {
                    progress.Report(msg+" · Проверяем предпросмотр в Spotify…");
                    var submit=await Wait(()=>{
                        if(Picker(window,app.Id)!=null ||
                           !MatchesReview(Labels(window),group.Length)) return null;
                        return Button(window,open);
                    },"Spotify не подтвердил состав партии. Проверьте предпросмотр.",stop,35);
                    if(!MatchesReview(Labels(window),group.Length) || submit.Current.ProcessId!=app.Id ||
                       !submit.Current.IsEnabled || submit.Current.IsOffscreen)
                        throw new IOException("Окно импорта изменилось. Ничего не отправлено.");
                    stop.ThrowIfCancellationRequested();
                    submitting();
                    Press(submit,stop);
                    sent+=group.Length;
                    progress.Report(msg+" · Передано в Spotify. Проверяем окно импорта…");
                } else {
                    progress.Report(msg+" · Проверьте файлы в Spotify ("+group.Length+") и нажмите «Импортировать».");
                }
                var counter=new ProgressCounter();
                var clock=Stopwatch.StartNew();
                int reported=-1;
                bool announced=false;
                await Wait(()=>{
                    var state=Labels(window);
                    if (state.Any(t=>Regex.IsMatch(t,"ошибка импорта|не удалось импортировать|import failed|upload failed",RegexOptions.IgnoreCase)))
                        throw new IOException("Spotify сообщил об ошибке импорта.");
                    bool ready=LibraryReady(state,Button(window,open)!=null,Picker(window,app.Id)!=null || Button(window,choose)!=null);
                    int total=Count(state);
                    int start=pipeline ? initial : before;
                    int size=pipeline ? sent : group.Length;
                    if(pipeline && ready && !announced) {
                        announced=true;
                        if(handedOff!=null) handedOff(originals);
                    }
                    if(pipeline && sent<files.Length) {
                        if(!ready || total<0) return null;
                        if(total<initial || total>initial+sent) throw new IOException("Список файлов Spotify изменился.");
                        return "queued";
                    }
                    if(total>=start && total!=reported) {
                        reported=total;
                        progress.Report("Проверяем импорт в Spotify · "+(total-start)+" из "+size);
                    }
                    bool uploading=Pending(state) || window.FindFirst(TreeScope.Descendants,
                        new AndCondition(Type(ControlType.ProgressBar),Is(AutomationElement.IsOffscreenProperty,false)))!=null;
                    if(!counter.Observe(start,size,total,!ready || uploading,clock.Elapsed.TotalSeconds)) return null;
                    if(settled==null && total!=start+size) throw new IOException("Проверьте последнюю партию в Spotify.");
                    expected=total;
                    return "ok";
                },"Проверьте отправленные треки в Spotify. Повторной отправки не будет.",stop,pipeline && sent<files.Length ? 120 : 1200);
                if(pipeline) {
                    if(sent==files.Length) settled(files,expected-initial);
                } else if(settled!=null) settled(originals,expected-before);
            }
        }
    }
}
