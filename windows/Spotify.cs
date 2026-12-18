using System;
using System.IO;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Diagnostics;
using System.Windows.Automation;
using System.Text.RegularExpressions;

namespace Origin {
    // Limit automation to the Spotify desktop window and the file picker it opens.
    // Origin never invokes the final upload button in the Windows client.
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

        public static async Task Present(string[] files, IProgress<string> progress, CancellationToken stop) {
            const string missing = "Откройте «Добавленные файлы» в Spotify. Если в вашем клиенте нет импорта, используйте локальные файлы.";
            var apps=Process.GetProcessesByName("Spotify").Where(p=>p.MainWindowHandle!=IntPtr.Zero).ToArray();
            if(apps.Length!=1) throw new InvalidOperationException(missing);
            var app=apps[0];
            var window=AutomationElement.FromHandle(app.MainWindowHandle);
            var pickerQuery = new AndCondition(Is(AutomationElement.ProcessIdProperty,app.Id),Is(AutomationElement.ClassNameProperty,"#32770"));
            int batch=0, expected=-1;
            foreach(var group in Groups(files)) {
                string input=Paths(group);
                var labels=Labels(window);
                int before=Count(labels);
                if (before<0 || (expected>=0 && expected!=before) || !labels.Intersect(pages).Any() ||
                    labels.Intersect(titles).Any() || window.FindFirst(TreeScope.Descendants,pickerQuery)!=null ||
                    Button(window,choose)!=null) throw new InvalidOperationException(missing);
                string msg = "Партия " + (++batch) + " из " + ((files.Length+9)/10);
                progress.Report(msg+" · Выбираем файлы в Spotify…");
                Press(Button(window,open),stop);
                var select=await Wait(()=>Button(window,choose),"Закройте подсказку первого импорта в Spotify и повторите.",stop);
                Press(select,stop);
                var picker=await Wait(()=>Find(window,pickerQuery),"Не удалось найти системный диалог Spotify.",stop);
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
                progress.Report(msg+" · Проверьте файлы в Spotify ("+group.Length+") и нажмите «Импортировать». Ждём окончания обработки.");
                expected=before+group.Length;
                int stable=0;
                await Wait(()=>{
                    var state=Labels(window);
                    if (state.Any(t=>Regex.IsMatch(t,"ошибка импорта|не удалось импортировать|import failed|upload failed",RegexOptions.IgnoreCase)))
                        throw new IOException("Spotify сообщил об ошибке импорта.");
                    bool ready=state.Intersect(pages).Any() && !state.Intersect(titles).Any() &&
                        Count(state)==expected && Button(window,open)!=null && !state.Any(t=>Regex.IsMatch(t,
                        "загружается|обработка|обрабатывается|processing|uploading",RegexOptions.IgnoreCase));
                    stable=ready?stable+1:0;
                    return stable>=3 ? "ok" : null;
                },"Проверьте отправленные треки в Spotify. Повторной отправки не будет.",stop,1200);
            }
        }
    }
}
