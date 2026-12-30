using Avalonia;
using Avalonia.Controls;
using Avalonia.Threading;
using HanVGamepad.Desktop.Services;
using HanVGamepad.Desktop.Settings;
using System.Diagnostics;

namespace HanVGamepad.Desktop
{
    internal static class Program
    {
        /// <summary>
        /// 单实例：两个进程会抢同一个端口、抢同一份 settings.json，托盘里还会并排两个图标。
        /// Windows / macOS 继续用 Mutex；Linux 由 LinuxSingleInstance 的 Unix Socket 接管。
        /// </summary>
        private static Mutex? _singleInstance;

        // Avalonia 初始化前不能用 Application.Current：这里用原生消息框兜底。
        [STAThread]
        public static void Main(string[] args)
        {
            // 测试开关要在任何平台判定之前生效：槽位数、UI 密度、真实手柄扣减都读它。
            HanVGamepad.Driver.Abstractions.GamepadLimits.ApplyStartupOverride(args);

            AppSettings settings = AppSettings.Load();
            string language = settings.Language;

            LinuxSingleInstance? linuxInstance = null;
            if (OperatingSystem.IsLinux())
            {
                linuxInstance = new LinuxSingleInstance();
                if (!linuxInstance.Start())
                {
                    linuxInstance.Dispose();
                    return;
                }
            }
            else
            {
                _singleInstance = new Mutex(true, "HanVGamepad.SingleInstance", out bool createdNew);
                if (!createdNew)
                {
                    ShowNativeMessage(
                        Strings.T(language, "dialog.alreadyRunning.text"),
                        Strings.T(language, "dialog.alreadyRunning.title"));
                    return;
                }
            }

            try
            {
                BuildAvaloniaApp().StartWithClassicDesktopLifetime(args);
            }
            finally
            {
                linuxInstance?.Dispose();
            }
        }

        public static AppBuilder BuildAvaloniaApp()
            => AppBuilder.Configure<App>()
                .UsePlatformDetect()
                .With(new X11PlatformOptions
                {
                    WmClass = "HanVGamepad"
                })
                .WithInterFont()
                .LogToTrace();

        /// <summary>
        /// 启动早期的系统消息框（单实例冲突）。跨平台：
        /// Windows 用 Win32 MessageBox；其余平台依次尝试 zenity/kdialog/notify-send，都没有就写 stderr。
        /// </summary>
        private static void ShowNativeMessage(string text, string title)
        {
            try
            {
                if (OperatingSystem.IsWindows())
                {
                    Win32MessageBox(text, title);
                    return;
                }

                if (TryShowMessage("zenity", psi =>
                    {
                        psi.ArgumentList.Add("--info");
                        psi.ArgumentList.Add("--title");
                        psi.ArgumentList.Add(title);
                        psi.ArgumentList.Add("--text");
                        psi.ArgumentList.Add(text);
                    }))
                {
                    return;
                }

                if (TryShowMessage("kdialog", psi =>
                    {
                        psi.ArgumentList.Add("--title");
                        psi.ArgumentList.Add(title);
                        psi.ArgumentList.Add("--msgbox");
                        psi.ArgumentList.Add(text);
                    }))
                {
                    return;
                }

                if (TryShowMessage("notify-send", psi =>
                    {
                        psi.ArgumentList.Add("--app-name=HanVGamepad");
                        psi.ArgumentList.Add(title);
                        psi.ArgumentList.Add(text);
                    }))
                {
                    return;
                }

                Console.Error.WriteLine($"{title}: {text}");
            }
            catch
            {
                Console.Error.WriteLine($"{title}: {text}");
            }
        }

        private static bool TryShowMessage(string fileName, Action<ProcessStartInfo> configure)
        {
            try
            {
                var psi = new ProcessStartInfo
                {
                    FileName = fileName,
                    UseShellExecute = false
                };
                configure(psi);

                using Process? process = Process.Start(psi);
                if (process is null)
                {
                    return false;
                }

                if (!process.WaitForExit(5000))
                {
                    try
                    {
                        process.Kill(entireProcessTree: true);
                    }
                    catch
                    {
                    }

                    return false;
                }

                return process.ExitCode == 0;
            }
            catch
            {
                return false;
            }
        }

        [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
        private static extern int MessageBox(IntPtr hWnd, string text, string caption, uint type);

        private static void Win32MessageBox(string text, string title)
        {
            if (OperatingSystem.IsWindows())
            {
                MessageBox(IntPtr.Zero, text, title, 0x40); // MB_ICONINFORMATION
            }
        }
    }
}
