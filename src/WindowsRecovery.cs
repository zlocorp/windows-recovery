// Copyright (C) 2026 LWGAME TEAM
// SPDX-License-Identifier: GPL-3.0-only
using System;
using System.IO;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Windows.Forms;

[assembly: AssemblyTitle("LWGAME Windows Recovery")]
[assembly: AssemblyProduct("Windows Recovery")]
[assembly: AssemblyCompany("LWGAME TEAM")]
[assembly: AssemblyCopyright("Copyright (C) 2026 LWGAME TEAM")]

namespace LWGAME
{
    public static class NativeButton
    {
        [DllImport("user32.dll", ExactSpelling = true)]
        public static extern IntPtr SendMessageW(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);
    }
}

// Framework WinForms can require an external app.config for its DpiChanged event.
public sealed class RecoveryWindow : Form
{
    [DllImport("user32.dll")]
    private static extern uint GetDpiForWindow(IntPtr hwnd);
    public event EventHandler MonitorChanged;
    public int MonitorDpi { get; private set; }

    private void UpdateMonitor(int dpi)
    {
        if (dpi <= 0 || MonitorChanged == null) return;
        MonitorDpi = dpi;
        MonitorChanged(this, EventArgs.Empty);
    }

    protected override void OnShown(EventArgs e)
    {
        try { UpdateMonitor((int)GetDpiForWindow(Handle)); }
        catch (EntryPointNotFoundException) { } // Windows before 10 version 1607.
        base.OnShown(e);
    }

    protected override void WndProc(ref Message m)
    {
        const int WM_DPICHANGED = 0x02E0;
        if (m.Msg == WM_DPICHANGED && MonitorChanged != null && Visible)
        {
            // Use the suggested origin. The content determines our fixed size.
            SetBounds(Marshal.ReadInt32(m.LParam), Marshal.ReadInt32(m.LParam, 4), 0, 0, BoundsSpecified.Location);
            UpdateMonitor((int)(m.WParam.ToInt64() & 0xffff));
            m.Result = IntPtr.Zero;
            return;
        }
        base.WndProc(ref m);
    }
}

internal static class WindowsRecovery
{
    private static bool UseRussian()
    {
        try
        {
            var languages = Microsoft.Win32.Registry.GetValue(
                @"HKEY_CURRENT_USER\Control Panel\Desktop", "PreferredUILanguages", null) as string[];
            if (languages != null && languages.Length > 0 && !String.IsNullOrWhiteSpace(languages[0]))
                return languages[0].Equals("ru", StringComparison.OrdinalIgnoreCase)
                    || languages[0].StartsWith("ru-", StringComparison.OrdinalIgnoreCase);
        }
        catch (System.Security.SecurityException) { }
        catch (UnauthorizedAccessException) { }
        catch (IOException) { }
        return System.Globalization.CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "ru";
    }

    [STAThread]
    private static int Main(string[] args)
    {
        var assembly = Assembly.GetExecutingAssembly();
        bool russian = UseRussian();
        string stage = russian ? "загрузка PowerShell" : "loading PowerShell";
        try
        {
            using (var reader = new StreamReader(assembly.GetManifestResourceStream("WindowsRecovery.ps1")))
            using (var space = RunspaceFactory.CreateRunspace())
            using (var ps = PowerShell.Create())
            {
                space.ThreadOptions = PSThreadOptions.UseCurrentThread;
                space.Open();
                ps.Runspace = space;
                ps.AddScript(reader.ReadToEnd());
                // Only accept the arguments used by the GUI when it requests elevation.
                if (args.Length != 0)
                {
                    if ((args.Length != 2 && args.Length != 8) || args[0] != "-Task")
                        throw new ArgumentException("Windows Recovery could not start this operation. Open the app and choose an operation from the list.");
                    ps.AddParameter("Task", args[1]);
                    if (args.Length == 8)
                    {
                        if (args[2] != "-WimPath" || args[4] != "-WimIndex" || args[6] != "-WimStamp")
                            throw new ArgumentException("Check the WIM file path and image index, then try again.");
                        ps.AddParameter("WimPath", args[3]);
                        ps.AddParameter("WimIndex", args[5]);
                        ps.AddParameter("WimStamp", args[7]);
                    }
                }
                stage = russian ? "открытие окна" : "opening window";
                ps.Invoke();
                return 0;
            }
        }
        catch (Exception error)
        {
            // Only our fixed input diagnostics may pass through. Runtime errors can include paths or arguments.
            string message = error.Message;
            switch (message)
            {
                case "Windows Recovery could not start this operation. Open the app and choose an operation from the list.":
                    if (russian) message = "Не удалось запустить операцию. Откройте Windows Recovery и выберите операцию из списка.";
                    break;
                case "Check the WIM file path and image index, then try again.":
                    if (russian) message = "Проверьте путь к WIM и индекс образа, затем повторите попытку.";
                    break;
                case "Операция недоступна.":
                case "This operation is unavailable on this PC.":
                case "Неверные или неполные параметры WIM.":
                case "Invalid or missing WIM arguments.":
                    break;
                case "You need administrator rights to run this operation.":
                    if (russian) message = "Для этой операции нужны права администратора.";
                    break;
                default:
                    message = String.Format("{0} | {1} | EXE | {2} | {3:s}",
                        russian ? "Сбой программы" : "Application error",
                        assembly.GetName().Version, stage, DateTime.Now);
                    break;
            }
            MessageBox.Show(message, "LWGAME Windows Recovery",
                MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}
