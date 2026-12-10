// NV Laptop-Desktop Patcher - a janela
// ====================================
// Este arquivo é só a interface: um assistente de 3 telas (escolher > preparar > pronto).
// Quem faz o trabalho de verdade é o NvLaptopDesktopPatcher.ps1, que vai embutido dentro
// do .exe. Na hora de rodar, o app copia o script pra uma pasta temporária, executa com
// o PowerShell escondido e vai lendo o que ele escreve (linhas tipo "@@PROG|42|texto")
// pra atualizar a tela.
//
// Por que essa divisão? A lógica do driver fica num script que qualquer um consegue ler
// e testar sozinho, e a janela pode ser trocada sem mexer nela.
//
// Escrito em C# 5 de propósito: é a versão que o compilador que já vem no Windows
// (.NET Framework 4.8) entende. Assim dá pra compilar sem instalar Visual Studio nem
// nada (veja build.ps1).
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Management;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Markup;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using Microsoft.Win32;
using Path = System.Windows.Shapes.Path;

[assembly: AssemblyTitle("NV Laptop-Desktop Patcher")]
[assembly: AssemblyProduct("NV Laptop-Desktop Patcher")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]

namespace NvPatcher
{
    static class Program
    {
        [STAThread]
        static void Main()
        {
            var app = new Application();
            app.ShutdownMode = ShutdownMode.OnMainWindowClose;
            app.DispatcherUnhandledException += (s, e) =>
            {
                MessageBox.Show(e.Exception.ToString(), "Erro inesperado", MessageBoxButton.OK, MessageBoxImage.Error);
                e.Handled = true;
            };
            var ui = new MainUi();
            app.Run(ui.Win);
        }
    }

    // Cores claras/escuras no estilo do Windows 11. O XAML tem marcadores como @BG@ e
    // @ACCENT@, que são trocados pelas cores do tema antes de a janela ser montada.
    // O tema segue a configuração do Windows (dá pra forçar com NVPATCHER_THEME=light/dark).
    class Theme
    {
        public bool Dark;
        public Dictionary<string, string> C = new Dictionary<string, string>();

        public static Theme Detect()
        {
            var t = new Theme();
            try
            {
                object v = Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1);
                t.Dark = v is int && (int)v == 0;
            }
            catch { }
            string forced = Environment.GetEnvironmentVariable("NVPATCHER_THEME");
            if (forced == "light") t.Dark = false; else if (forced == "dark") t.Dark = true;
            if (t.Dark)
            {
                t.Set("BG", "#202020"); t.Set("CARD", "#2B2B2B"); t.Set("CARDHOVER", "#323232"); t.Set("BORDER", "#3B3B3B");
                t.Set("TEXT", "#FFFFFF"); t.Set("SUB", "#C8C8C8"); t.Set("MUTED", "#8A8A8A");
                t.Set("ACCENT", "#4CC2FF"); t.Set("ACCENTHOVER", "#6FCEFF"); t.Set("ACCENTTEXT", "#000000"); t.Set("ACCENTSOFT", "#264CC2FF");
                t.Set("BTN", "#373737"); t.Set("BTNHOVER", "#404040"); t.Set("INPUT", "#1F1F1F"); t.Set("TRACK", "#3F3F3F");
                t.Set("SUCCESS", "#6CCB5F"); t.Set("SUCCESSSOFT", "#266CCB5F"); t.Set("ERROR", "#FF99A4"); t.Set("ERRORSOFT", "#26FF99A4");
                t.Set("WARN", "#FCE100"); t.Set("WARNSOFT", "#26FCE100"); t.Set("FOOTER", "#1C1C1C"); t.Set("ONSTATUS", "#000000");
            }
            else
            {
                t.Set("BG", "#F3F3F3"); t.Set("CARD", "#FFFFFF"); t.Set("CARDHOVER", "#FAFAFA"); t.Set("BORDER", "#E3E3E3");
                t.Set("TEXT", "#1B1B1B"); t.Set("SUB", "#5E5E5E"); t.Set("MUTED", "#A0A0A0");
                t.Set("ACCENT", "#0067C0"); t.Set("ACCENTHOVER", "#1975C5"); t.Set("ACCENTTEXT", "#FFFFFF"); t.Set("ACCENTSOFT", "#1A0067C0");
                t.Set("BTN", "#FBFBFB"); t.Set("BTNHOVER", "#F0F0F0"); t.Set("INPUT", "#FFFFFF"); t.Set("TRACK", "#E1E1E1");
                t.Set("SUCCESS", "#0F7B0F"); t.Set("SUCCESSSOFT", "#1A0F7B0F"); t.Set("ERROR", "#C42B1C"); t.Set("ERRORSOFT", "#1AC42B1C");
                t.Set("WARN", "#9D5D00"); t.Set("WARNSOFT", "#1A9D5D00"); t.Set("FOOTER", "#EDEDED"); t.Set("ONSTATUS", "#FFFFFF");
            }
            return t;
        }

        void Set(string k, string v) { C[k] = v; }

        public string Apply(string xaml)
        {
            foreach (var kv in C) xaml = xaml.Replace("@" + kv.Key + "@", kv.Value);
            return xaml;
        }

        public Brush B(string key)
        {
            var b = (Brush)new BrushConverter().ConvertFromString(C[key]);
            b.Freeze();
            return b;
        }
    }

    class GpuInfo
    {
        public string Name, HardwareId, DriverVersion, NvVersion;
    }

    class Step
    {
        public string Id;
        public Grid IconHost;
        public TextBlock Title, Detail;
        public string State = "pending";
    }

    class MainUi
    {
        const string AppName = "NV Laptop-Desktop Patcher";
        const string DefaultHwid = @"PCI\VEN_10DE&DEV_2520&SUBSYS_000010DE";
        static readonly Regex HwidRx = new Regex(@"^PCI\\VEN_10DE&DEV_[0-9A-F]{4}&SUBSYS_[0-9A-F]{8}$", RegexOptions.IgnoreCase);

        public Window Win;
        Theme T;
        string DataDir = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "NvLaptopDesktopPatcher");
        string LogPath { get { return System.IO.Path.Combine(DataDir, "patcher.log"); } }

        // controles da janela (o XAML dá os nomes, Bind() liga eles aqui)
        Image imgLogo;
        TextBlock txtTitle, txtSubtitle, txtGpuName, txtGpuInfo, txtGpuPill, txtDrvName, txtDrvInfo, txtWarn, txtPct, txtProg, txtDoneTitle, txtDoneMsg;
        Border dot0, dot1, dot2, pillGpu, cardPick, cardTip;
        StackPanel pgSelect, pgWork, pgDone, stepsPanel, logArea;
        Grid advPanel;
        CheckBox chkSetup;
        TextBox txtHwid, txtInf, txtLog;
        ProgressBar bar;
        Viewbox doneIcon;
        Button btnAdv, btnDetails, btnLeft, btnSecondary, btnPrimary, btnPlanB;

        Action actLeft, actSecondary, actPrimary;
        GpuInfo gpu;
        string driverPath, scriptPath, tempDir;
        Process proc;
        bool running, cancelled;
        string resultRoot, errorMsg;
        bool nativeSupport;
        List<Step> steps = new List<Step>();
        Step currentStep;

        public MainUi()
        {
            T = Theme.Detect();
            string xaml;
            using (var s = Assembly.GetExecutingAssembly().GetManifestResourceStream("MainWindow.xaml"))
            using (var r = new StreamReader(s, Encoding.UTF8)) xaml = r.ReadToEnd();
            Win = (Window)XamlReader.Parse(T.Apply(xaml));
            Bind();

            var logo = LoadPng("icon.png");
            if (logo != null) { imgLogo.Source = logo; Win.Icon = logo; }
            Win.SourceInitialized += (s, e) => DarkTitleBar();
            Win.Closing += OnClosing;
            Win.Closed += (s, e) => CleanupTemp();

            cardPick.MouseLeftButtonUp += (s, e) => PickDriver();
            btnAdv.Click += (s, e) => { advPanel.Visibility = advPanel.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible; };
            btnDetails.Click += (s, e) => ToggleLog(txtLog.Visibility != Visibility.Visible);
            btnLeft.Click += (s, e) => { if (actLeft != null) actLeft(); };
            btnSecondary.Click += (s, e) => { if (actSecondary != null) actSecondary(); };
            btnPrimary.Click += (s, e) => { if (actPrimary != null) actPrimary(); };
            btnPlanB.Click += (s, e) => PlanB();
            txtHwid.TextChanged += (s, e) => UpdateNext();

            BuildSteps();
            ShowSelect();
            Win.Loaded += (s, e) =>
            {
                Check7Zip();
                // arrastar o .exe do driver em cima do ícone do app também funciona
                var argv = Environment.GetCommandLineArgs();
                if (argv.Length > 1 && File.Exists(argv[1])) SetDriver(System.IO.Path.GetFullPath(argv[1]), false);
                else SuggestDriver();
                Task.Factory.StartNew(() => DetectGpu()).ContinueWith(t => OnGpu(t.Result), TaskScheduler.FromCurrentSynchronizationContext());
            };
        }

        T2 F<T2>(string name) where T2 : class { return (T2)Win.FindName(name); }

        void Bind()
        {
            imgLogo = F<Image>("imgLogo");
            txtTitle = F<TextBlock>("txtTitle"); txtSubtitle = F<TextBlock>("txtSubtitle");
            txtGpuName = F<TextBlock>("txtGpuName"); txtGpuInfo = F<TextBlock>("txtGpuInfo"); txtGpuPill = F<TextBlock>("txtGpuPill");
            txtDrvName = F<TextBlock>("txtDrvName"); txtDrvInfo = F<TextBlock>("txtDrvInfo"); txtWarn = F<TextBlock>("txtWarn");
            txtPct = F<TextBlock>("txtPct"); txtProg = F<TextBlock>("txtProg");
            txtDoneTitle = F<TextBlock>("txtDoneTitle"); txtDoneMsg = F<TextBlock>("txtDoneMsg");
            dot0 = F<Border>("dot0"); dot1 = F<Border>("dot1"); dot2 = F<Border>("dot2");
            pillGpu = F<Border>("pillGpu"); cardPick = F<Border>("cardPick"); cardTip = F<Border>("cardTip");
            pgSelect = F<StackPanel>("pgSelect"); pgWork = F<StackPanel>("pgWork"); pgDone = F<StackPanel>("pgDone");
            stepsPanel = F<StackPanel>("stepsPanel"); logArea = F<StackPanel>("logArea");
            advPanel = F<Grid>("advPanel"); chkSetup = F<CheckBox>("chkSetup");
            txtHwid = F<TextBox>("txtHwid"); txtInf = F<TextBox>("txtInf"); txtLog = F<TextBox>("txtLog");
            bar = F<ProgressBar>("bar"); doneIcon = F<Viewbox>("doneIcon");
            btnAdv = F<Button>("btnAdv"); btnDetails = F<Button>("btnDetails"); btnLeft = F<Button>("btnLeft");
            btnSecondary = F<Button>("btnSecondary"); btnPrimary = F<Button>("btnPrimary"); btnPlanB = F<Button>("btnPlanB");
        }

        // ------------------------------------------------------------ páginas
        // As 3 telas estão todas no XAML; aqui só mostro uma e escondo as outras. Os botões
        // do rodapé mudam de texto e de função em cada tela (SetFooter).
        void SetPage(int i, string title, string subtitle)
        {
            pgSelect.Visibility = i == 0 ? Visibility.Visible : Visibility.Collapsed;
            pgWork.Visibility = i == 1 ? Visibility.Visible : Visibility.Collapsed;
            pgDone.Visibility = i == 2 ? Visibility.Visible : Visibility.Collapsed;
            logArea.Visibility = i == 0 ? Visibility.Collapsed : Visibility.Visible;
            dot0.Background = T.B(i >= 0 ? "ACCENT" : "TRACK");
            dot1.Background = T.B(i >= 1 ? "ACCENT" : "TRACK");
            dot2.Background = T.B(i >= 2 ? "ACCENT" : "TRACK");
            txtTitle.Text = title;
            txtSubtitle.Text = subtitle;
        }

        void SetFooter(string left, Action l, string sec, Action s, string pri, Action p)
        {
            btnLeft.Content = left; actLeft = l; btnLeft.Visibility = left == null ? Visibility.Collapsed : Visibility.Visible;
            btnSecondary.Content = sec; actSecondary = s; btnSecondary.Visibility = sec == null ? Visibility.Collapsed : Visibility.Visible;
            btnPrimary.Content = pri; actPrimary = p; btnPrimary.Visibility = pri == null ? Visibility.Collapsed : Visibility.Visible;
            btnPrimary.IsEnabled = true;
        }

        void ShowSelect()
        {
            SetPage(0, "Instalar driver NVIDIA", "Escolha o driver que você baixou e clique em Avançar. O resto é automático.");
            SetFooter("Ferramentas  \u25BE", ShowToolsMenu, "Fechar", () => Win.Close(), "Avançar", Start);
            UpdateNext();
        }

        void UpdateNext()
        {
            if (pgSelect.Visibility != Visibility.Visible) return;
            btnPrimary.IsEnabled = driverPath != null && HwidRx.IsMatch(txtHwid.Text.Trim()) && Find7Zip() != null;
        }

        void ShowToolsMenu()
        {
            var m = new ContextMenu();
            m.Items.Add(MenuItem("Plano B: reiniciar com F7 (sem verificação de assinatura)", PlanB));
            m.Items.Add(MenuItem("Remover certificado e catálogos deste app", RemoveTrust));
            m.Items.Add(new Separator());
            m.Items.Add(MenuItem("Abrir o log", OpenLog));
            m.PlacementTarget = btnLeft;
            m.Placement = System.Windows.Controls.Primitives.PlacementMode.Top;
            m.IsOpen = true;
        }

        static MenuItem MenuItem(string text, Action a)
        {
            var mi = new MenuItem { Header = text };
            mi.Click += (s, e) => a();
            return mi;
        }

        // ------------------------------------------------------------ GPU
        // Pergunta pro WMI quais dispositivos PCI são da NVIDIA (VEN_10DE) e fica com o que
        // é placa de vídeo (CC_03). Demora uns segundos, por isso roda em segundo plano.
        // Também lê a versão do driver atual, só pra mostrar na tela.
        static GpuInfo DetectGpu()
        {
            try
            {
                var q = new ManagementObjectSearcher("SELECT Name, PNPDeviceID, HardwareID, CompatibleID FROM Win32_PnPEntity WHERE PNPDeviceID LIKE 'PCI\\\\VEN_10DE%'");
                foreach (ManagementObject o in q.Get())
                {
                    var compat = o["CompatibleID"] as string[];
                    bool isDisplay = false;
                    if (compat != null) foreach (var c in compat) if (c.IndexOf("CC_03", StringComparison.OrdinalIgnoreCase) >= 0) isDisplay = true;
                    if (!isDisplay) continue;
                    var ids = o["HardwareID"] as string[];
                    string hw = null;
                    if (ids != null) foreach (var id in ids) if (hw == null && HwidRx.IsMatch(id)) hw = id.ToUpperInvariant();
                    if (hw == null) continue;
                    var g = new GpuInfo { Name = (o["Name"] as string) ?? "GPU NVIDIA", HardwareId = hw };
                    try
                    {
                        string pnp = ((string)o["PNPDeviceID"]).Replace("\\", "\\\\");
                        var vq = new ManagementObjectSearcher("SELECT DriverVersion FROM Win32_VideoController WHERE PNPDeviceID = '" + pnp + "'");
                        foreach (ManagementObject v in vq.Get()) g.DriverVersion = v["DriverVersion"] as string;
                        g.NvVersion = ToNvVersion(g.DriverVersion);
                    }
                    catch { }
                    return g;
                }
            }
            catch { }
            return null;
        }

        // O Windows mostra a versão do driver como 32.0.16.1088; a NVIDIA chama de 610.88.
        // A regra: junta os dois últimos blocos ("16" + "1088") e pega os 5 últimos dígitos.
        static string ToNvVersion(string winVer)
        {
            if (string.IsNullOrEmpty(winVer)) return null;
            var p = winVer.Split('.');
            if (p.Length < 4) return null;
            string d = p[2] + p[3].PadLeft(4, '0');
            if (d.Length < 5) return null;
            d = d.Substring(d.Length - 5);
            return d.Substring(0, 3) + "." + d.Substring(3);
        }

        void OnGpu(GpuInfo g)
        {
            gpu = g;
            if (g != null)
            {
                txtGpuName.Text = g.Name;
                txtGpuInfo.Text = g.HardwareId + (g.NvVersion != null ? "   ·   driver atual " + g.NvVersion : "");
                SetPill("Detectada", "SUCCESS", "SUCCESSSOFT");
                txtHwid.Text = g.HardwareId;
            }
            else
            {
                txtGpuName.Text = "Nenhuma placa NVIDIA encontrada";
                txtGpuInfo.Text = "Vou usar o ID padrão: " + DefaultHwid + " (dá pra mudar em Opções avançadas)";
                SetPill("Não detectada", "WARN", "WARNSOFT");
                txtHwid.Text = DefaultHwid;
            }
            RefreshDriverInfo();
            UpdateNext();
        }

        void SetPill(string text, string fg, string bg)
        {
            txtGpuPill.Text = text;
            txtGpuPill.Foreground = T.B(fg);
            pillGpu.Background = T.B(bg);
        }

        // ------------------------------------------------------------ driver
        // Escolha do .exe. Pra facilitar, se tiver um driver da NVIDIA na pasta Downloads
        // (nome tipo "610.88-desktop-win10-win11-...exe"), ele já vem selecionado.
        // Obs.: arrastar e soltar arquivo na janela não funciona, porque o Windows bloqueia
        // arrastar de um programa comum (o Explorer) pra um programa rodando como admin.
        // Por isso o jeito é clicar, ou soltar o .exe em cima do ícone do app.
        static string DownloadsDir()
        {
            try
            {
                IntPtr p;
                if (SHGetKnownFolderPath(new Guid("374DE290-123F-4565-9164-39C4925E467B"), 0, IntPtr.Zero, out p) == 0)
                {
                    string s = Marshal.PtrToStringUni(p);
                    Marshal.FreeCoTaskMem(p);
                    if (Directory.Exists(s)) return s;
                }
            }
            catch { }
            return System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
        }

        void SuggestDriver()
        {
            try
            {
                var dir = new DirectoryInfo(DownloadsDir());
                if (!dir.Exists) return;
                FileInfo best = null;
                foreach (var f in dir.GetFiles("*.exe"))
                {
                    if (!Regex.IsMatch(f.Name, @"^\d{3}\.\d{2}.*(desktop|notebook)", RegexOptions.IgnoreCase) || f.Length < 300L * 1024 * 1024) continue;
                    if (best == null || f.LastWriteTime > best.LastWriteTime) best = f;
                }
                if (best != null) SetDriver(best.FullName, true);
            }
            catch { }
        }

        void PickDriver()
        {
            var d = new OpenFileDialog();
            d.Title = "Escolha o driver da NVIDIA";
            d.Filter = "Driver NVIDIA (*.exe)|*.exe";
            d.InitialDirectory = driverPath != null ? System.IO.Path.GetDirectoryName(driverPath) : DownloadsDir();
            if (d.ShowDialog(Win) == true) SetDriver(d.FileName, false);
        }

        void SetDriver(string path, bool suggested)
        {
            driverPath = path;
            txtDrvName.Text = System.IO.Path.GetFileName(path);
            icoPick.Text = "\uE73E";
            RefreshDriverInfo();
            if (suggested) txtDrvInfo.Text += "   ·   encontrado em Downloads (clique para trocar)";
            UpdateNext();
        }

        TextBlock icoPick { get { return F<TextBlock>("icoPick"); } }

        void RefreshDriverInfo()
        {
            if (driverPath == null) return;
            var parts = new List<string>();
            var m = Regex.Match(System.IO.Path.GetFileName(driverPath), @"^(\d{3}\.\d{2})");
            if (m.Success)
            {
                string v = "Versão " + m.Groups[1].Value;
                if (gpu != null && gpu.NvVersion == m.Groups[1].Value) v += " (a mesma instalada)";
                parts.Add(v);
            }
            try { parts.Add(string.Format("{0:N0} MB", new FileInfo(driverPath).Length / 1048576.0)); } catch { }
            parts.Add("pasta " + new DirectoryInfo(System.IO.Path.GetDirectoryName(driverPath)).Name);
            txtDrvInfo.Text = string.Join("   ·   ", parts);
            txtDrvInfo.ToolTip = driverPath;

            // Conferência simples pra evitar acidentes: o .exe oficial vem assinado pela NVIDIA.
            // (Só olho quem assinou; não é uma verificação completa da cadeia.)
            string signer = null;
            try { signer = X509Certificate.CreateFromSignedFile(driverPath).Subject; } catch { }
            if (signer == null || signer.IndexOf("NVIDIA", StringComparison.OrdinalIgnoreCase) < 0)
                ShowWarn("Atenção: esse arquivo não tem a assinatura digital da NVIDIA. Confira se baixou do site oficial.");
            else if (Find7Zip() != null)
                txtWarn.Visibility = Visibility.Collapsed;
        }

        void ShowWarn(string s) { txtWarn.Text = s; txtWarn.Visibility = Visibility.Visible; }

        static string Find7Zip()
        {
            var c = new List<string>();
            try
            {
                using (var k = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64).OpenSubKey(@"SOFTWARE\7-Zip"))
                    if (k != null && k.GetValue("Path") != null) c.Add(System.IO.Path.Combine((string)k.GetValue("Path"), "7z.exe"));
            }
            catch { }
            c.Add(System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), @"7-Zip\7z.exe"));
            c.Add(@"C:\Program Files\7-Zip\7z.exe");
            c.Add(@"C:\Program Files (x86)\7-Zip\7z.exe");
            foreach (var p in c) if (File.Exists(p)) return p;
            return null;
        }

        void Check7Zip()
        {
            if (Find7Zip() == null)
                ShowWarn("O 7-Zip não está instalado e ele é necessário para extrair o driver. Instale pelo site 7-zip.org e abra o app de novo.");
        }

        // ------------------------------------------------------------ etapas
        // A lista de etapas da tela 2. Os ícones (círculo vazio, girando, ✓, ✗) são desenhados
        // com formas, sem depender de fonte de ícones.
        void BuildSteps()
        {
            AddStep("extract", "Extrair o driver");
            AddStep("inf", "Adicionar tua placa ao driver (INF)");
            AddStep("catalog", "Gerar e assinar o catálogo");
            AddStep("register", "Registrar a assinatura original da NVIDIA");
            AddStep("setup", "Abrir o instalador da NVIDIA");
        }

        void AddStep(string id, string title)
        {
            var row = new Grid { Margin = new Thickness(0, 7, 0, 7) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var host = new Grid { Width = 22, Height = 22, VerticalAlignment = VerticalAlignment.Center };
            var sp = new StackPanel { Margin = new Thickness(14, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
            var tt = new TextBlock { Text = title, FontSize = 14 };
            var dd = new TextBlock { FontSize = 12, Foreground = T.B("SUB"), Visibility = Visibility.Collapsed };
            sp.Children.Add(tt); sp.Children.Add(dd);
            Grid.SetColumn(sp, 1);
            row.Children.Add(host); row.Children.Add(sp);
            stepsPanel.Children.Add(row);
            var st = new Step { Id = id, IconHost = host, Title = tt, Detail = dd };
            steps.Add(st);
            SetStepState(st, "pending", null);
        }

        Step GetStep(string id) { foreach (var s in steps) if (s.Id == id) return s; return null; }

        void SetStepState(Step s, string state, string detail)
        {
            if (s == null) return;
            s.State = state;
            s.IconHost.Children.Clear();
            s.IconHost.Children.Add(StatusIcon(state));
            s.Title.Foreground = T.B(state == "pending" || state == "skip" ? "SUB" : "TEXT");
            s.Title.FontWeight = state == "run" ? FontWeights.SemiBold : FontWeights.Normal;
            if (detail == null && state == "skip") detail = "não foi necessário";
            s.Detail.Text = detail ?? "";
            s.Detail.Visibility = string.IsNullOrEmpty(detail) ? Visibility.Collapsed : Visibility.Visible;
            if (state == "run") currentStep = s;
        }

        UIElement StatusIcon(string state)
        {
            var g = new Grid { Width = 22, Height = 22 };
            Func<string, string, Path> path = (data, brush) => new Path
            {
                Data = Geometry.Parse(data), Stroke = T.B(brush), StrokeThickness = 2,
                StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, StrokeLineJoin = PenLineJoin.Round
            };
            switch (state)
            {
                case "run":
                    g.Children.Add(new Ellipse { Stroke = T.B("TRACK"), StrokeThickness = 2.5, Margin = new Thickness(1) });
                    var arc = path("M 11,2.25 A 8.75,8.75 0 0 1 19.75,11", "ACCENT");
                    arc.StrokeThickness = 2.5;
                    arc.RenderTransformOrigin = new Point(0.5, 0.5);
                    arc.Width = 22; arc.Height = 22;
                    var rt = new RotateTransform();
                    arc.RenderTransform = rt;
                    rt.BeginAnimation(RotateTransform.AngleProperty,
                        new DoubleAnimation(0, 360, new Duration(TimeSpan.FromSeconds(0.9))) { RepeatBehavior = RepeatBehavior.Forever });
                    g.Children.Add(arc);
                    break;
                case "done":
                    g.Children.Add(new Ellipse { Fill = T.B("SUCCESS") });
                    g.Children.Add(path("M 6.5,11.5 L 9.5,14.5 L 15.5,8.5", "ONSTATUS"));
                    break;
                case "error":
                    g.Children.Add(new Ellipse { Fill = T.B("ERROR") });
                    g.Children.Add(path("M 7.5,7.5 L 14.5,14.5 M 14.5,7.5 L 7.5,14.5", "ONSTATUS"));
                    break;
                case "skip":
                    g.Children.Add(new Ellipse { Stroke = T.B("MUTED"), StrokeThickness = 1.5, Margin = new Thickness(1) });
                    g.Children.Add(path("M 7.5,11 L 14.5,11", "MUTED"));
                    break;
                default:
                    g.Children.Add(new Ellipse { Stroke = T.B("MUTED"), StrokeThickness = 1.5, Margin = new Thickness(1) });
                    break;
            }
            return g;
        }

        // ------------------------------------------------------------ execução
        // Roda o script e traduz cada linha dele em mudança na tela:
        //   @@STEP|id|estado   -> ícone da etapa
        //   @@PROG|n|texto     -> barra de progresso
        //   @@LOG|nível|texto  -> área "Mostrar detalhes"
        //   @@RESULT / @@ERROR -> qual tela final mostrar
        // A janela não trava porque o PowerShell roda em outro processo e as linhas chegam
        // por eventos, que são repassados pra thread da interface com Dispatcher.BeginInvoke.
        void Start()
        {
            string hwid = txtHwid.Text.Trim().ToUpperInvariant();
            if (!HwidRx.IsMatch(hwid)) { MessageBox.Show(Win, "Hardware ID inválido.", AppName); return; }
            if (driverPath == null || !File.Exists(driverPath)) { MessageBox.Show(Win, "Escolha o arquivo do driver.", AppName); return; }

            foreach (var s in steps) SetStepState(s, "pending", null);
            if (!chkSetup.IsChecked.GetValueOrDefault()) SetStepState(GetStep("setup"), "skip", "desmarcado");
            txtLog.Clear();
            bar.Value = 0; txtPct.Text = "0%"; txtProg.Text = "Iniciando...";
            resultRoot = null; errorMsg = null; nativeSupport = false; cancelled = false; currentStep = null;

            SetPage(1, "Preparando o driver", "Isso leva alguns minutos. Pode deixar rodando.");
            SetFooter(null, null, "Cancelar", CancelRun, null, null);

            string args = string.Format("-Machine -DriverPath \"{0}\" -HardwareId \"{1}\" -TargetInf \"{2}\"",
                driverPath, hwid, txtInf.Text.Trim().Length > 0 ? txtInf.Text.Trim() : "nvami.inf");
            RunBackend(args, OnBackendLine, OnBackendExit);
        }

        void RunBackend(string args, Action<string> onLine, Action<int> onExit)
        {
            EnsureScript();
            var psi = new ProcessStartInfo(System.IO.Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
                "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"" + scriptPath + "\" " + args);
            // NVPATCHER_TESTONLY=1: roda tudo sem mexer em certificados nem no Windows (pra testar a interface)
            if (Environment.GetEnvironmentVariable("NVPATCHER_TESTONLY") == "1") psi.Arguments += " -TestOnly";
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.RedirectStandardOutput = true;
            psi.RedirectStandardError = true;
            psi.StandardOutputEncoding = new UTF8Encoding(false);
            psi.StandardErrorEncoding = new UTF8Encoding(false);
            var p = new Process { StartInfo = psi };
            var disp = Win.Dispatcher;
            p.OutputDataReceived += (s, e) => { if (e.Data != null) disp.BeginInvoke(onLine, e.Data); };
            p.ErrorDataReceived += (s, e) => { if (!string.IsNullOrWhiteSpace(e.Data)) disp.BeginInvoke(onLine, "@@LOG|ERR|" + e.Data); };
            p.Start();
            p.BeginOutputReadLine();
            p.BeginErrorReadLine();
            proc = p;
            running = true;
            // WaitForExit() sem tempo espera também a saída terminar de ser lida, assim a
            // última linha (@@RESULT/@@ERROR) sempre chega antes de decidir o resultado.
            Task.Factory.StartNew(() =>
            {
                p.WaitForExit();
                int code = p.ExitCode;
                disp.BeginInvoke(new Action(() => { running = false; proc = null; onExit(code); }));
            });
        }

        void OnBackendLine(string line)
        {
            if (line.StartsWith("@@"))
            {
                var p = line.Split(new[] { '|' }, 3);
                switch (p[0])
                {
                    case "@@STEP":
                        if (p.Length >= 3) SetStepState(GetStep(p[1]), p[2], null);
                        return;
                    case "@@PROG":
                        int v;
                        if (p.Length >= 2 && int.TryParse(p[1], out v)) { bar.Value = v; txtPct.Text = v + "%"; }
                        if (p.Length >= 3) txtProg.Text = p[2];
                        return;
                    case "@@LOG":
                        if (p.Length >= 3) AppendLog((p[1] == "ERR" ? "ERRO: " : p[1] == "WARN" ? "AVISO: " : "") + p[2]);
                        return;
                    case "@@RESULT":
                        var q = line.Split('|');
                        if (q.Length >= 3) { resultRoot = q[1]; nativeSupport = q[2] == "1"; }
                        return;
                    case "@@ERROR":
                        errorMsg = line.Substring(8);
                        return;
                    case "@@EXIT":
                        return;
                }
            }
            AppendLog(line);
        }

        void AppendLog(string s)
        {
            txtLog.AppendText(DateTime.Now.ToString("HH:mm:ss") + "  " + s + Environment.NewLine);
            txtLog.ScrollToEnd();
        }

        void OnBackendExit(int code)
        {
            if (cancelled) return;
            if (resultRoot != null && errorMsg == null && code == 0) Success();
            else Fail(errorMsg ?? ("O processo terminou com código " + code + ". Veja os detalhes."));
        }

        void Success()
        {
            bool launched = false;
            var setupStep = GetStep("setup");
            if (chkSetup.IsChecked.GetValueOrDefault())
            {
                SetStepState(setupStep, "run", null);
                launched = LaunchSetup(false);
                SetStepState(setupStep, launched ? "done" : "error", launched ? null : "setup.exe não encontrado");
            }
            bar.Value = 100; txtPct.Text = "100%";

            SetPage(2, "Tudo pronto", "O driver está preparado para a tua placa.");
            SetDoneIcon(true);
            txtDoneTitle.Text = nativeSupport ? "Esse driver já suporta tua placa" : "Driver preparado e assinado";
            string msg = nativeSupport
                ? "Não precisou modificar nada: esse driver já reconhece o teu ID. "
                : "Tua placa foi adicionada ao driver e o pacote foi assinado com o certificado local, então o Windows deve aceitar sem desligar a verificação de assinatura. ";
            msg += launched
                ? "O instalador da NVIDIA foi aberto: é só seguir normalmente."
                : "Clique em \"Abrir instalador da NVIDIA\" para instalar.";
            txtDoneMsg.Text = msg;
            cardTip.Visibility = Visibility.Visible;
            SetFooter("Abrir pasta do driver", OpenResultFolder, "Concluir", () => Win.Close(), "Abrir instalador da NVIDIA", () => LaunchSetup(true));
        }

        void Fail(string msg)
        {
            if (currentStep != null && currentStep.State == "run") SetStepState(currentStep, "error", null);
            SetPage(2, "Não deu certo", "Nada foi instalado. Veja o motivo abaixo.");
            SetDoneIcon(false);
            txtDoneTitle.Text = "Não foi possível preparar o driver";
            txtDoneMsg.Text = msg;
            cardTip.Visibility = Visibility.Visible;
            ToggleLog(true);
            SetFooter("Abrir o log", OpenLog, "Fechar", () => Win.Close(), "Tentar de novo", ShowSelect);
        }

        void SetDoneIcon(bool ok)
        {
            var g = (Grid)StatusIcon(ok ? "done" : "error");
            doneIcon.Child = g;
        }

        bool LaunchSetup(bool showError)
        {
            if (resultRoot == null) return false;
            string setup = System.IO.Path.Combine(resultRoot, "setup.exe");
            if (!File.Exists(setup))
            {
                if (showError) MessageBox.Show(Win, "Não achei o setup.exe em:\n" + resultRoot, AppName, MessageBoxButton.OK, MessageBoxImage.Warning);
                return false;
            }
            try
            {
                Process.Start(new ProcessStartInfo(setup) { WorkingDirectory = resultRoot, UseShellExecute = true });
                AppendLog("Instalador da NVIDIA aberto.");
                return true;
            }
            catch (Exception ex)
            {
                if (showError) MessageBox.Show(Win, ex.Message, AppName, MessageBoxButton.OK, MessageBoxImage.Error);
                return false;
            }
        }

        void CancelRun()
        {
            if (!running) { ShowSelect(); return; }
            if (MessageBox.Show(Win, "Cancelar a preparação do driver?", AppName, MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes) return;
            cancelled = true;
            KillTree();
            AppendLog("Cancelado pelo usuário.");
            ShowSelect();
        }

        // Cancelar precisa matar o PowerShell E o 7-Zip que ele abriu; o taskkill /T faz os dois.
        void KillTree()
        {
            var p = proc;
            if (p == null) return;
            try
            {
                var k = Process.Start(new ProcessStartInfo("taskkill.exe", "/PID " + p.Id + " /T /F") { CreateNoWindow = true, UseShellExecute = false });
                k.WaitForExit(5000);
            }
            catch { }
        }

        void OnClosing(object sender, System.ComponentModel.CancelEventArgs e)
        {
            if (!running) return;
            if (MessageBox.Show(Win, "O driver ainda está sendo preparado. Fechar mesmo assim?", AppName, MessageBoxButton.YesNo, MessageBoxImage.Warning) != MessageBoxResult.Yes)
            { e.Cancel = true; return; }
            cancelled = true;
            KillTree();
        }

        void ToggleLog(bool show)
        {
            txtLog.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
            btnDetails.Content = show ? "Ocultar detalhes  \u25B4" : "Mostrar detalhes  \u25BE";
        }

        // ------------------------------------------------------------ ferramentas
        // Plano B: o jeito antigo. "onetimeadvancedoptions" faz o PRÓXIMO boot (só ele) abrir
        // o menu de Configurações de Inicialização, onde o 7/F7 desliga a verificação de
        // assinatura até reiniciar de novo.
        void PlanB()
        {
            string msg = "O PC vai reiniciar e mostrar o menu \"Configurações de Inicialização\".\n\n" +
                         "Aperte 7 (ou F7) para desativar a imposição de assinatura de driver só nesse boot. " +
                         "Depois abra este app de novo e instale.\n\nSalve teus arquivos antes. Reiniciar agora?";
            if (MessageBox.Show(Win, msg, AppName, MessageBoxButton.YesNo, MessageBoxImage.Warning) != MessageBoxResult.Yes) return;
            try
            {
                var b = Process.Start(new ProcessStartInfo("bcdedit.exe", "/set {current} onetimeadvancedoptions on") { CreateNoWindow = true, UseShellExecute = false });
                b.WaitForExit();
                if (b.ExitCode != 0) throw new Exception("bcdedit falhou (código " + b.ExitCode + ").");
                Process.Start(new ProcessStartInfo("shutdown.exe", "/r /t 5 /c \"No menu, aperte 7 (F7) para desativar a imposição de assinatura de driver.\"") { CreateNoWindow = true, UseShellExecute = false });
            }
            catch (Exception ex) { MessageBox.Show(Win, ex.Message, AppName, MessageBoxButton.OK, MessageBoxImage.Error); }
        }

        void RemoveTrust()
        {
            if (running) return;
            string msg = "Isso remove o certificado local (Root, TrustedPublisher e a chave privada) e os catálogos que este app registrou no Windows.\n\n" +
                         "O driver já instalado continua funcionando; só não dá para instalar outro modificado sem rodar o app de novo.\n\nRemover?";
            if (MessageBox.Show(Win, msg, AppName, MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes) return;
            var sb = new StringBuilder();
            Win.Cursor = Cursors.Wait;
            RunBackend("-Machine -RemoveTrust", line =>
            {
                var p = line.Split(new[] { '|' }, 3);
                if (p[0] == "@@LOG" && p.Length >= 3) sb.AppendLine("• " + p[2]);
                else if (p[0] == "@@ERROR") sb.AppendLine("ERRO: " + line.Substring(8));
            }, code =>
            {
                Win.Cursor = null;
                MessageBox.Show(Win, sb.Length > 0 ? sb.ToString() : "Nada para remover.", AppName, MessageBoxButton.OK,
                    code == 0 ? MessageBoxImage.Information : MessageBoxImage.Error);
            });
        }

        void OpenLog()
        {
            if (File.Exists(LogPath)) Process.Start(new ProcessStartInfo("notepad.exe", "\"" + LogPath + "\"") { UseShellExecute = true });
            else MessageBox.Show(Win, "Ainda não há log.", AppName);
        }

        void OpenResultFolder()
        {
            if (resultRoot != null && Directory.Exists(resultRoot))
                Process.Start(new ProcessStartInfo("explorer.exe", "\"" + resultRoot + "\"") { UseShellExecute = true });
        }

        // ------------------------------------------------------------ infraestrutura
        // O script vai numa pasta temporária nova a cada execução (dentro do TEMP do admin)
        // e é apagado quando a janela fecha.
        void EnsureScript()
        {
            if (scriptPath != null && File.Exists(scriptPath)) return;
            tempDir = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "NvPatcher_" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(tempDir);
            scriptPath = System.IO.Path.Combine(tempDir, "NvLaptopDesktopPatcher.ps1");
            using (var s = Assembly.GetExecutingAssembly().GetManifestResourceStream("backend.ps1"))
            using (var f = File.Create(scriptPath)) s.CopyTo(f);
        }

        void CleanupTemp()
        {
            try { if (tempDir != null && Directory.Exists(tempDir)) Directory.Delete(tempDir, true); } catch { }
        }

        static BitmapSource LoadPng(string res)
        {
            try
            {
                var s = Assembly.GetExecutingAssembly().GetManifestResourceStream(res);
                if (s == null) return null;
                var dec = new PngBitmapDecoder(s, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
                return dec.Frames[0];
            }
            catch { return null; }
        }

        // Sem isso a barra de título fica branca mesmo com a janela escura.
        void DarkTitleBar()
        {
            if (!T.Dark) return;
            try
            {
                var h = new WindowInteropHelper(Win).Handle;
                int on = 1;
                DwmSetWindowAttribute(h, 20, ref on, 4);
            }
            catch { }
        }

        [DllImport("dwmapi.dll")]
        static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

        [DllImport("shell32.dll")]
        static extern int SHGetKnownFolderPath([MarshalAs(UnmanagedType.LPStruct)] Guid rfid, uint flags, IntPtr token, out IntPtr path);
    }
}
