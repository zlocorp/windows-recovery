# Copyright (C) 2026 LWGAME TEAM
# SPDX-License-Identifier: GPL-3.0-only
# Synthetic data and local child processes only. No elevation.
[CmdletBinding(DefaultParameterSetName='Logic', PositionalBinding=$false)]
param(
    [Parameter(ParameterSetName='Logic')][switch]$Logic,
    [Parameter(ParameterSetName='Integration')][switch]$Integration,
    [Parameter(ParameterSetName='Gui')][switch]$Gui,
    [Parameter(ParameterSetName='Logic')]
    [Parameter(ParameterSetName='Integration')]
    [Parameter(ParameterSetName='Gui')]
    [ValidateNotNullOrEmpty()][string]$Group,
    [Parameter(ParameterSetName='Exe')][switch]$TestExe,
    [Parameter(ParameterSetName='Pipe')][switch]$PipeTest,
    [Parameter(ParameterSetName='Session')][guid]$SessionTest
)
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot 'src\WindowsRecovery.ps1')
# Only file scenarios opt into writing. They supply their own temporary paths.
$logFolders = @()
if ($TestExe) {
    . Initialize-RecoveryHost
} else {
    $ru = $admin = $false
    $drive = 'C:'
    $build = 26300
    $windows = @{ ProductName='Windows 10 Pro'; CurrentBuildNumber=$build; DisplayVersion='26H2'; UBR=42; InstallationType='Client'; EditionID='Professional' }
    $reportIdentity = '\bExampleHost\b'
    function Test-SystemDriveNtfs { $true }
    function Get-VolumeSample { @{ Id='A'; Bytes=64L; Time='12:41' } }
    if (!$Gui -and !$PipeTest) {
        function Initialize-RecoveryWindow { throw 'Console tests must not create a window' }
        function New-RecoveryWindow { throw 'Console tests must not create a window' }
    }
}
$serviceLockName = 'Local\WR-Test-' + [guid]::NewGuid()
function Test-ExternalServicing { $false }
function Get-InstallerState { 'Ready' }
function Get-UpdateRestart { $false }
function Get-CbsRestart { $false }
function Get-CimInstance { throw 'Unexpected system query' }
function Start-ElevatedPlan { throw 'Unexpected elevation' }

function Assert-Check($condition, $name) {
    if (!$condition) { throw "FAIL: $name" }
    Write-Output "PASS: $name"
}

function Test-LivePipes([bool]$both) {
    function Save-RecoveryLog { 'mock.txt' }
    $ru = $false
    . Initialize-RecoveryWindow
    try {
        $start.Enabled = $choice.Enabled = $false
        [void]$gate.Reset()
        $run.Steps = @(('WindowsPowerShell\v1.0\powershell.exe -NoProfile -NonInteractive -Command "[Console]::WriteLine(''first''); if (-not [Threading.EventWaitHandle]::OpenExisting(''{0}'').WaitOne(7000)) {{ exit 89 }}; [Console]::WriteLine((''a'' * 100000)); [Console]::Error.WriteLine((''b'' * 100000)); [Console]::Error.WriteLine(''tail'')"' -f $gateName), 'cmd.exe /d /c echo unexpected')
        $run.Started = Get-Date
        $run.Index = 0
        $readChunk = ${function:Read-OutputChunk}
        function Read-OutputChunk($reader) {
            if ($both) { throw 'before EndRead' }
            $chunk = & $readChunk $reader
            if ($reader -eq $run.Out -and $chunk) { throw 'after EndRead' }
            $chunk
        }
        Start-RecoveryStep
        $timer.Start()
        do {
            Update-Recovery
            if ($run.Process -and !$run.Process.HasExited -and $run.OutputLost -and !$start.Enabled) { $locked = $true; [void]$gate.Set() }
            Start-Sleep -Milliseconds 15
        } while ($timer.Enabled)
        $failure = if ($both) { 'before EndRead' } else { 'after EndRead' }
        if (!$locked -or !$start.Enabled -or $outputBox.Text -match $failure -or $outputBox.Text -notmatch 'reading output' -or $outputBox.Text -notmatch 'Exit 0 ' -or
            $outputBox.Text -match 'unexpected' -or $status.Text -notmatch 'incomplete' -or (!$both -and $outputBox.Text -notmatch 'tail')) {
            throw "Unexpected pipe result: $failure"
        }
    } finally { $timer.Dispose(); $form.Dispose() }
}

function Test-LongOutput {
    function Save-RecoveryLog { 'mock.txt' }
    . Initialize-RecoveryWindow
    try {
        $start.Enabled = $choice.Enabled = $false
        [void]$gate.Reset()
        $run.Steps = @(('WindowsPowerShell\v1.0\powershell.exe -NoProfile -NonInteractive -Command "[Console]::WriteLine(''header''); if (-not [Threading.EventWaitHandle]::OpenExisting(''{0}'').WaitOne(7000)) {{ exit 89 }}; [Console]::WriteLine((''a'' * 120000)); [Console]::Error.WriteLine((''b'' * 120000)); [Console]::WriteLine(''tail'')"' -f $gateName), 'cmd.exe /d /c echo second')
        $run.Started = Get-Date
        $run.Index = 0
        Start-RecoveryStep
        $timer.Start()
        do {
            Update-Recovery
            if ($outputBox.Text -match '(?m)^header$' -and $outputBox.Text -notmatch '(?m)^tail$' -and !$start.Enabled -and $run.Index -eq 0) { $pauseSeen = $true; [void]$gate.Set() }
            Start-Sleep -Milliseconds 10
        } while ($timer.Enabled)
        if (!$pauseSeen -or !$start.Enabled -or !$outputBox.Text.Contains('a'*120000) -or !$outputBox.Text.Contains('b'*120000) -or
            $outputBox.Text -notmatch '(?s)\ntail\n.*\nsecond\s*\n' -or ([regex]::Matches($outputBox.Text,'Exit 0 /')).Count -ne 2) {
            throw 'Long output or pause interrupted the queue'
        }
    } finally { $timer.Dispose(); $form.Dispose() }
}

if ($Gui -or $TestExe) {
    # Opacity alone still lets Show() take keyboard focus from another application.
    $windowType = 'RecoveryTests.BackgroundForm'
    if (!($windowType -as [type])) {
        Add-Type -AssemblyName System.Windows.Forms
        $refs = 'System.Windows.Forms','System.Drawing',[ComponentModel.Component].Assembly.Location
        Add-Type -ReferencedAssemblies $refs -TypeDefinition @'
using System.Windows.Forms;
namespace RecoveryTests {
    public sealed class BackgroundForm : Form {
        public static int Activations;
        public BackgroundForm() {
            ShowInTaskbar = false;
            Opacity = 0;
        }
        protected override bool ShowWithoutActivation { get { return true; } }
        protected override CreateParams CreateParams {
            get {
                var p = base.CreateParams;
                p.ExStyle |= 0x08000000; // WS_EX_NOACTIVATE
                return p;
            }
        }
        protected override void OnActivated(System.EventArgs e) {
            Activations++;
            base.OnActivated(e);
        }
    }
}
'@
    }
}

if ($TestExe) {
    'Testing standalone WindowsRecovery.exe'
    $exePath = Join-Path $repoRoot 'WindowsRecovery.exe'
    if (![IO.File]::Exists($exePath)) { throw 'WindowsRecovery.exe is missing. Run Build.cmd first.' }
    # MainWindowHandle skips hidden windows. Inspect only the test child's form.
    Add-Type -Namespace RecoveryTests -Name Startup -MemberDefinition @'
    private delegate bool Callback(IntPtr window, IntPtr data);
    [DllImport("user32.dll")] private static extern bool EnumThreadWindows(int id, Callback callback, IntPtr data);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    private static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string text);
    [DllImport("user32.dll")] private static extern bool PostMessage(IntPtr window, int msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] private static extern IntPtr SendMessage(IntPtr window, int msg, IntPtr w, int[] rect);
    public static void ChangeDpi(IntPtr window, int dpi, int x, int y) {
        SendMessage(window, 0x02E0, (IntPtr)(dpi | dpi << 16), new int[] {x, y, x + 800, y + 600});
    }

    public static bool CloseForm(System.Diagnostics.Process child, string run, string error) {
        bool closed = false;
        foreach (System.Diagnostics.ProcessThread thread in child.Threads) {
            EnumThreadWindows(thread.Id, delegate(IntPtr window, IntPtr data) {
                bool expected = String.IsNullOrEmpty(run)
                    ? FindWindowEx(window, IntPtr.Zero, "Static", error) != IntPtr.Zero &&
                      FindWindowEx(window, IntPtr.Zero, "Button", null) != IntPtr.Zero
                    : FindWindowEx(window, IntPtr.Zero, null, "Windows Recovery") != IntPtr.Zero &&
                      FindWindowEx(window, IntPtr.Zero, null, run) != IntPtr.Zero;
                if (expected)
                    closed = PostMessage(window, 0x0010, IntPtr.Zero, IntPtr.Zero); // WM_CLOSE
                return !closed;
            }, IntPtr.Zero);
            if (closed) break;
        }
        return closed;
    }
'@
    # Exercise WM_DPICHANGED in the actual EXE form class without changing monitor settings.
    $assembly = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($exePath))
    $built = $assembly.GetName().Version
    $properties = [Diagnostics.FileVersionInfo]::GetVersionInfo($exePath)
    Assert-Check ($built -eq $projectVersion -and $built.Revision -gt 0 -and
        $properties.FileVersion -eq $built.ToString()) 'EXE and file properties match VERSION including build'
    Assert-Check ($properties.CompanyName -ceq 'LWGAME TEAM' -and
        $properties.LegalCopyright -cmatch '^Copyright \(C\) \d{4} LWGAME TEAM$') 'EXE publisher and copyright'
    Assert-Check ($assembly.GetType('LWGAME.NativeButton', $false)) 'native shield helper compiled into EXE'
    $windowType = $assembly.GetType('RecoveryWindow', $true).FullName
    . Initialize-RecoveryWindow -layoutDpi 120
    $parent = New-Object RecoveryTests.BackgroundForm
    try {
        # Exercise the real WndProc as a child of a non-activating window.
        $form.TopLevel = $false
        $parent.Controls.Add($form)
        $parent.Show()
        $form.Show()
        [Windows.Forms.Application]::DoEvents()
        Assert-Check ($build -lt 14393 -or ($form.MonitorDpi -and $form.Design.Dpi -eq $form.MonitorDpi)) 'EXE window and monitor DPI binding'
        $area = [Windows.Forms.Screen]::FromControl($form).WorkingArea
        $outputBox.Text = 'Visible after scaling'
        foreach ($dpi in 144,192,96) {
            [RecoveryTests.Startup]::ChangeDpi($form.Handle,$dpi,($area.Left+10),($area.Top+10))
            Assert-Check ($form.Design.Dpi -eq $dpi -and $area.Contains($form.Bounds) -and
                $outputBox.Text -eq 'Visible after scaling') "EXE handles WM_DPICHANGED at $dpi DPI"
        }
        Assert-Check (![RecoveryTests.BackgroundForm]::Activations) 'EXE DPI test never activated'
    } finally { $timer.Dispose(); $form.Dispose(); $parent.Dispose() }
    $created = $false
    $signal = [Threading.EventWaitHandle]::new($false, 'AutoReset', 'Local\LWGAME.WindowsRecovery.Window', [ref]$created)
    try {
        if (!$created) { throw 'Windows Recovery is already running in this session.' }
        $duplicate = Start-Process -FilePath $exePath -WorkingDirectory $system -WindowStyle Hidden -PassThru
        try {
            Assert-Check ($duplicate.WaitForExit(10000) -and $duplicate.ExitCode -eq 0 -and $signal.WaitOne(0)) 'second EXE signals the first instance and exits'
        } finally {
            if (!$duplicate.HasExited) { $duplicate.Kill() }
            $duplicate.Dispose()
        }
    } finally { $signal.Dispose() }
    foreach ($suffix in 'plain','Проверка [1] & !','read-only','invalid task','incomplete WIM','invalid WIM flags') {
        $base = if ($suffix -eq 'plain') { [IO.Path]::GetTempPath() } else { $repoRoot }
        $folder = [IO.Path]::Combine($base, ([guid]::NewGuid().ToString() + $suffix))
        $exe = [IO.Path]::Combine($folder, 'WindowsRecovery.exe')
        [void][IO.Directory]::CreateDirectory($folder)
        try {
            [IO.File]::Copy($exePath, $exe)
            if ($suffix -eq 'read-only') { [IO.File]::SetAttributes($exe, 'ReadOnly') }
            $options = @{}
            $text = ''
            $button = LocalText 'Запустить' 'Run'
            $invalid = $suffix -in 'invalid task','incomplete WIM','invalid WIM flags'
            if ($invalid) {
                $options.ArgumentList = '-Task missing_test_task'
                $text = LocalText 'Операция недоступна.' 'This operation is unavailable on this PC.'
                $button = ''
                if ($suffix -eq 'invalid WIM flags') {
                    $options.ArgumentList = '-Task missing_test_task -Wrong unused -WimIndex 1 -WimStamp unused'
                    $text = LocalText 'Проверьте путь к WIM и индекс образа, затем повторите попытку.' 'Check the WIM file path and image index, then try again.'
                }
                if ($suffix -eq 'incomplete WIM') {
                    $options.ArgumentList = '-Task missing_test_task -WimPath "C:\Test Image.wim" -WimIndex 1'
                    $text = LocalText 'Не удалось запустить операцию. Откройте Windows Recovery и выберите операцию из списка.' 'Windows Recovery could not start this operation. Open the app and choose an operation from the list.'
                }
            }
            $watch = [Diagnostics.Stopwatch]::StartNew()
            $child = Start-Process -FilePath $exe @options -WorkingDirectory $system -WindowStyle Hidden -PassThru
            try {
                $ready = $false
                while (!$child.HasExited -and $watch.ElapsedMilliseconds -lt 15000) {
                    $ready = [RecoveryTests.Startup]::CloseForm($child, $button, $text)
                    if ($ready) { break }
                    Start-Sleep -Milliseconds 25
                    $child.Refresh()
                }
                Assert-Check $ready "standalone EXE expected window: $suffix"
                if (!$invalid) { "Startup ($suffix) ms: $($watch.ElapsedMilliseconds)" }
                Assert-Check ($child.WaitForExit(5000) -and $child.ExitCode -eq [int]$invalid) "EXE exit code: $suffix"
            } finally {
                try {
                    if (!$child.HasExited) { $child.Kill() }
                    if (!$child.WaitForExit(5000)) { throw 'EXE test did not exit' }
                } finally { $child.Dispose() }
            }
        } finally {
            if ($suffix -eq 'read-only' -and [IO.File]::Exists($exe)) { [IO.File]::SetAttributes($exe, 'Normal') }
            [IO.File]::Delete($exe)
            [IO.Directory]::Delete($folder)
        }
    }
    return
}

function Test-InterruptedSession {
    $id = [guid]::NewGuid()
    $serviceLockName = "Local\WR-Test-$id"
    $folder = [IO.Path]::Combine([IO.Path]::GetTempPath(), "WR-$id")
    $ready = [Threading.EventWaitHandle]::new($false, 'ManualReset', "$serviceLockName-ready")
    $run = @{}
    $child = New-Object Diagnostics.Process
    try {
        $child.StartInfo.FileName = (Get-Process -Id $PID).Path
        $child.StartInfo.Arguments = '-NoProfile -NonInteractive -STA -ExecutionPolicy RemoteSigned -File "{0}" -SessionTest {1}' -f $PSCommandPath,$id
        $child.StartInfo.UseShellExecute = $false
        $child.StartInfo.CreateNoWindow = $true
        [void]$child.Start()
        try {
            if (!$ready.WaitOne(15000)) { throw 'Session test did not start' }
            Assert-Check (!(Enter-Servicing) -and !$run.ServiceLock) 'second instance waits outside the active servicing queue'
        } finally {
            # Only this synthetic child is terminated. It never starts a servicing tool.
            if (!$child.HasExited) { $child.Kill() }
            if (!$child.WaitForExit(5000)) { throw 'Session test did not exit' }
        }
        Assert-Check (Enter-Servicing) 'another instance can start after interruption'
        $files = @([IO.Directory]::GetFiles($folder, '*.txt'))
        Assert-Check ($files.Count -eq 1 -and [IO.File]::ReadAllText($files[0]) -ceq "first line`r`n[== 20% ==]`r`nsecond line`r`n") 'crash retains flushed lines without stale progress or a false result'
    } finally {
        if ($run.ServiceLock) { $run.ServiceLock.Dispose() }
        $ready.Dispose()
        $child.Dispose()
        if ([IO.Directory]::Exists($folder)) {
            foreach ($file in [IO.Directory]::GetFiles($folder, '*.txt')) { [IO.File]::Delete($file) }
            [IO.Directory]::Delete($folder)
        }
    }
}

if ($PipeTest) {
    $gateName = 'Local\WR-Pipe-' + [guid]::NewGuid()
    $gate = [Threading.EventWaitHandle]::new($false, 'ManualReset', $gateName)
    try {
        Test-LivePipes $true
        Test-LivePipes $false
        Test-LongOutput
    } finally { $gate.Dispose() }
    return
}

$modern = @(Get-RecoveryPlans 19045 $true)
$clean = "Повреждение хранилища компонентов не обнаружено.`r`nЗащита ресурсов Windows не обнаружила нарушений целостности."

function Test-Plans {
    $seven = @(Get-RecoveryPlans 7601 $true)
    $eight = @(Get-RecoveryPlans 9200 $true)
    $blue = @(Get-RecoveryPlans 9600 $false)
    Assert-Check ($seven.Count -eq 2 -and ($seven[0].Steps + $seven[1].Steps -join ',') -eq 'sfc.exe /verifyonly,sfc.exe /scannow') '7 SP1 SFC only'
    Assert-Check ($eight.Count -eq 10 -and $eight[1].Steps[0] -match '/RestoreHealth') '8 DISM'
    Assert-Check ($blue.Count -eq 11 -and $blue[9].Steps[0] -match '/AnalyzeComponentStore') '8.1 non-NTFS'
    Assert-Check ($modern.Count -eq 12 -and $modern[0].Id -eq 'diagnose' -and
        ($modern[0].Steps -join ',') -eq 'dism.exe /Online /Cleanup-Image /ScanHealth,sfc.exe /verifyonly' -and
        ($modern.Id | Sort-Object -Unique).Count -eq $modern.Count) 'unique plans and online diagnostic default'
    $drive = 'R:'
    Assert-Check (((Get-RecoveryPlans 19045 $true | Where-Object Id -eq disk).Steps -join ' ') -eq 'chkdsk.exe R: /scan' -and
        'disk' -notin (Get-RecoveryPlans 19045 $false).Id) 'only scan the current NTFS system volume'
    Assert-Check ('diagnose' -notin (Get-RecoveryPlans 9199 $true).Id -and
        'analyze' -notin (Get-RecoveryPlans 9599 $true).Id -and 'cleanup' -notin (Get-RecoveryPlans 9599 $true).Id) 'DISM availability below build cutoffs'
    Assert-Check ($modern[2].Id -eq 'info' -and !$modern[2].Steps.Count -and $eight[2].Id -eq 'info' -and $blue[2].Id -eq 'info') 'system information third, no repair commands'
    Assert-Check ($modern[3].Id -eq 'health' -and !$modern[3].Steps.Count -and $eight[3].Id -eq 'health' -and $blue[3].Id -eq 'health') 'Windows health fourth, no repair commands'
    Assert-Check ($modern[1].Steps[0] -eq 'dism.exe /Online /Cleanup-Image /RestoreHealth /NoRestart' -and $modern[1].Steps[1] -eq 'sfc.exe /scannow') 'DISM before SFC'
    Assert-Check ((Get-StepResult 'dism.exe /test' 3010) -match 'перезагруз|restart') 'restart required'
    Assert-Check ((Get-StepResult 'dism.exe /test' 0x800F081F) -match 'источник|source') 'missing source'
    Assert-Check ((Get-StepResult 'sfc.exe /test' 1) -match '0x00000001') 'failure code'
    Assert-Check (!(Get-StepResult 'dism.exe /test' 0)) 'exit 0'
    $example = @{ ProductName='Windows 10 Pro'; CurrentBuildNumber=26300; DisplayVersion='26H2'; UBR=10251; InstallationType='Client' }
    Assert-Check ((Get-WindowsLabel $example) -match 'Windows 11 Pro 26H2.*26300\.10251') 'Windows 11 edition, version and revision'
    $example.CurrentBuildNumber = 21999
    Assert-Check ((Get-WindowsLabel $example) -match '^Windows 10 Pro') 'last build below Windows 11 cutoff'
    $example.CurrentBuildNumber = 22000
    Assert-Check ((Get-WindowsLabel $example) -match '^Windows 11 Pro') 'first Windows 11 client build'
    $example.InstallationType = 'Server'
    Assert-Check ((Get-WindowsLabel $example) -match '^Windows 10 Pro') 'client rename does not apply to server installations'
    $server = @{ ProductName='Windows Server 2025'; CurrentBuildNumber=26100; InstallationType='Server'; UBR=0 }
    Assert-Check ((Get-WindowsLabel $server) -match '^Windows Server 2025 \| .*26100\.0$') 'server name and zero revision'
    $legacy = @{ ProductName='Windows 10 Home'; CurrentBuildNumber=18363; InstallationType='Client'; ReleaseId='1909' }
    Assert-Check ((Get-WindowsLabel $legacy) -match '^Windows 10 Home 1909 \| .*18363$') 'ReleaseId fallback without UBR'
    $legacy.CurrentBuildNumber = 10239
    Assert-Check ((Get-WindowsLabel $legacy) -notmatch '1909') 'ignore ReleaseId before Windows 10'
    $legacy.CurrentBuildNumber = 10240
    Assert-Check ((Get-WindowsLabel $legacy) -match '1909') 'use ReleaseId from Windows 10'
    foreach ($plan in $modern) {
        Assert-Check ((Test-NeedsConfirmation $plan.Steps) -eq ($plan.Id -in 'repair','sfc','restore','disk','cleanup')) "confirmation $($plan.Id)"
        $admin = $false
        $request = Test-NeedsElevation $plan.Steps
        $admin = $true
        Assert-Check ($request -eq ($plan.Id -notin 'info','health') -and !(Test-NeedsElevation $plan.Steps)) "UAC only when needed for $($plan.Id)"
    }
}

function Test-Summaries {
    $scan, $verify = $modern[0].Steps
    $restore, $sfc = $modern[1].Steps
    $analyze = $modern[10].Steps[0]
    $disk = $modern[9].Steps[0]
    $ru = $false
    $healthy, $intact = $clean -split '\r\n'
    Assert-Check ((Get-RecoverySummary $scan $healthy) -match 'no component store corruption' -and (Get-RecoverySummary $verify $intact) -match 'no integrity violations') 'clean RU tools with EN UI'
    Assert-Check ((Get-RecoverySummary $scan "$healthy`nThe component store is repairable.") -match 'Could not determine') 'conflicting health'
    Assert-Check ((Get-RecoverySummary $modern[6].Steps[0] 'Хранилище компонентов подлежит восстановлению.') -match 'can be repaired.*No scan') 'quick check and repairable'
    Assert-Check ((Get-RecoverySummary $scan 'The component store cannot be repaired.') -match 'cannot repair') 'unrepairable'
    Assert-Check ((Get-RecoverySummary $restore 'Восстановление выполнено успешно.') -match 'successfully' -and (Get-RecoverySummary $restore 'The operation completed successfully.') -match 'Could not determine') 'restore needs specific evidence'
    Assert-Check ((Get-RecoverySummary $modern[11].Steps[0] 'The operation completed successfully.') -match 'cleanup') 'cleanup'
    $analysis = "Число освобождаемых пакетов : 6`nРекомендуется очистка хранилища компонентов : Да"
    Assert-Check ((Get-RecoverySummary $analyze $analysis) -match 'recommends cleanup.*6.*did not run') 'WinSxS fields'
    Assert-Check ((Get-RecoverySummary $analyze "$analysis`nComponent Store Cleanup Recommended : No") -match 'Could not determine' -and (Get-RecoverySummary $analyze 'Number of Reclaimable Packages : 0') -match 'Could not determine') 'conflicting or incomplete analysis'
    Assert-Check ((Get-RecoverySummary $analyze $analysis.Replace(': 6',': 0')) -match 'No packages' -and (Get-RecoverySummary $analyze $analysis.Replace('Да','Нет')) -match 'does not recommend') 'no cleanup advice without reclaimable packages or recommendation'
    foreach ($count in '', '-1', '1.5', '1e3', '12 files', '６') {
        $invalid = $analysis.Replace(': 6', ": $count")
        Assert-Check ((Get-RecoverySummary $analyze $invalid) -match 'Could not determine') "reject invalid package count '$count'"
    }
    foreach ($count in '6','7') {
        Assert-Check ((Get-RecoverySummary $analyze "$analysis`nNumber of Reclaimable Packages : $count") -match 'Could not determine') "duplicate package count $count"
    }
    Assert-Check ((Get-RecoverySummary $analyze $analysis.Replace('Да','Maybe')) -match 'Could not determine') 'unknown cleanup recommendation'
    $fixed = "Программа защиты ресурсов Windows обнаружила поврежденные файлы и успешно `r`nих восстановила."
    Assert-Check ((Get-RecoverySummary $sfc $fixed) -match 'repaired all' -and (Get-RecoverySummary $verify $fixed) -match 'Could not determine') 'repair only in scannow'
    Assert-Check ((Get-RecoverySummary $sfc "$fixed`n$intact") -match 'Could not determine' -and (Get-RecoverySummary $sfc $intact 1) -match 'Could not determine') 'contradictory SFC'
    Assert-Check ((Get-RecoverySummary $verify 'Windows Resource Protection did not find any integrity violations but cannot guarantee the integrity of the system because component metadata is corrupt.') -match 'Could not determine') 'metadata uncertainty'
    $wrapped = "Windows Resource Protection did not find any`r`nintegrity violations."
    Assert-Check ((Get-RecoverySummary $verify $wrapped) -match 'no integrity violations') 'wrapped SFC result'
    Assert-Check ((Get-RecoverySummary $verify "$wrapped`nComponent metadata is`ncorrupt.") -match 'Could not determine') 'wrapped metadata warning'
    Assert-Check ((Get-RecoverySummary $verify "Защита ресурсов Windows не обнаружила`nнарушений целостности.") -match 'no integrity violations') 'wrapped RU result with EN UI'
    Assert-Check ((Get-RecoverySummary $sfc "Программа защиты ресурсов Windows обнаружила поврежденные файлы, но не `nможет восстановить некоторые из них." 1) -match 'could not repair all') 'partial despite nonzero code'
    Assert-Check ((Get-RecoverySummary $verify 'Программа защиты ресурсов Windows обнаружила нарушения целостности. Подробные сведения см. в файле CBS.Log') -match 'found integrity violations') 'detected only'
    Assert-Check ((Get-RecoverySummary $verify 'Windows Resource Protection could not perform the requested operation.' 1) -match 'could not perform') 'check failed'
    Assert-Check ((Get-StepResult $disk 1) -match 'fixed' -and (Get-StepResult $disk 2) -match 'performed or skipped' -and (Get-StepResult $disk 3) -match 'could not check') 'disk codes'
    Assert-Check ((Get-RecoverySummary $restore '' 3010 $sfc) -match 'skipped.*Restart.*Repair system files' -and (Get-RecoverySummary $scan '' 3010 $verify) -match 'Check system files' -and (Get-RecoverySummary $restore '' 3010) -notmatch 'SFC') 'restart follows actual queue'
    $ru = $true
    Assert-Check ((Get-RecoverySummary $analyze "Number of Reclaimable Packages : 0`nComponent Store Cleanup Recommended : No") -match 'не рекомендует.*0') 'zero packages'
    Assert-Check ((Get-RecoverySummary $sfc 'Windows Resource Protection found corrupt files but was unable to fix some of them.') -match 'не смог восстановить все' -and (Get-RecoverySummary $sfc 'Windows Resource Protection found corrupt files and successfully repaired them.') -match 'восстановил все') 'EN results with RU UI'
}

function Test-HistoryFiles {
    $ru = $false
    $dir = [IO.Directory]::CreateDirectory([IO.Path]::Combine([IO.Path]::GetTempPath(),[guid]::NewGuid().ToString('N'))).FullName
    try {
        $other = [IO.Directory]::CreateDirectory("$dir\other").FullName
        $first = "$dir\a.txt"
        $full = "$other\a.txt"
        $second = "$dir\b.txt"
        $header = "Windows 11 | build 1234`nPowerShell 5.1`n2025-01-02T03:04:05   Check`nWR Access: User`n"
        $body = $header + "> dism.exe /Online /CheckHealth`n[Exit 0 / 0x00000000]`n`n`nClean`n`nTime taken   00:01:00`n"
        [IO.File]::WriteAllText($first,$header)
        [IO.File]::WriteAllText($full,$body)
        [IO.File]::WriteAllText($second,($body.Replace('1234','1235').Replace('User','Admin').Replace('/CheckHealth','/ScanHealth')))
        $index = Get-HistoryIndex @($dir,$other)
        $item = $index.Rows | Where-Object Partial
        Assert-Check ($index.Rows.Count -eq 2 -and $item.Path -eq $full -and $item.Partial -eq $first -and $item.Summary -eq 'Clean') 'one complete report plus fallback checkpoint'
        $a = Open-IndexedReport $item @($dir,$other)
        $b = Read-HistoryReport $second
        $diff = (Compare-HistoryReports $a $b) -join '|'
        Assert-Check ($diff -match 'Different Windows' -and $diff -match 'not comparable' -and $diff -match 'different commands' -and $diff -match 'DISM.*CheckHealth.*ScanHealth') 'comparison distinguishes builds, access and DISM target'
        $lease = [IO.File]::Open($full,'Open','Read','None')
        try {
            $failed = $false
            try { Open-IndexedReport $item @($other) } catch { $failed = $true }
            Assert-Check ($failed -and $item.Finished) 'locked report keeps metadata'
        } finally { $lease.Dispose() }
        [IO.File]::Delete($full)
        $failed = $false
        try { Open-IndexedReport $item @($other) } catch { $failed = $true }
        Assert-Check ($failed -and $item.Label -match 'Clean') 'removed report keeps summary'
        Assert-Check (!(Read-HistoryReport $first).Finished) 'missing command footer remains unfinished'
        foreach ($end in 'System information collected.','Сведения о состоянии Windows собраны.','Incomplete report. See Sources.') {
            [IO.File]::WriteAllText($second,(($header -split 'WR Access')[0] + $end))
            $row = Read-HistoryReport $second
            Assert-Check ($row.Finished -and $row.Access -eq '?' -and $row.Summary -eq $end) "old inventory footer $end"
        }
        $one = Read-HistoryReport $second
        [IO.File]::WriteAllText($second,($header + "[Services]`nDemo`nSystem information collected."))
        $diff = (Compare-HistoryReports $one (Read-HistoryReport $second)) -join '|'
        Assert-Check ($diff -match 'not comparable.*Services.*Demo') 'missing service in incomplete report is not removal'
        $log = "$dir\dism.log.bak"
        $day = [datetime]'2026-01-02'
        [IO.File]::WriteAllText($log,"2026-01-01 23:59:59, previous`n" + ("2026-01-02 00:00:00, next`n"*201))
        $left = (Find-HistoryLines @($log) $day.AddDays(-1) $day) -join '|'
        $right = (Find-HistoryLines @($full,$log) $day $day.AddDays(1)) -join '|'
        Assert-Check ($left -match 'previous' -and $left -notmatch 'next' -and $right -match 'unavailable.*next.*Found: 201. Shown: 200' -and $right -notmatch 'previous') 'half-open midnight, repeated rows, missing source and display limit'
        [IO.File]::WriteAllText($log,'')
        Assert-Check ((Find-HistoryLines $log $day $day.AddDays(1)) -match 'Found: 0') 'empty log'
        [IO.File]::WriteAllText($log,"2026-01-02 01:00:00, one")
        Assert-Check ((Find-HistoryLines $log $day $day.AddDays(1)) -match 'Found: 1') 'single line file without final newline'
        $lease = [IO.File]::Open($log,'Open','Read','None')
        try { Assert-Check ((Find-HistoryLines $log $day $day.AddDays(1)) -match 'unavailable') 'busy log' }
        finally { $lease.Dispose() }
        [IO.File]::WriteAllText($log,('x'*130000))
        Assert-Check ((Find-HistoryLines $log $day $day.AddDays(1)) -match 'Partial') 'long torn line'
        $xml = "$dir\setup.xml"
        [IO.File]::WriteAllText($xml,'<Results xmlns="urn:windows"><SetupDiag><UpgradeStartTime>2020-01-02</UpgradeStartTime><RollbackStartTime>2020-01-02T12:05:00</RollbackStartTime><LogErrorLine>2020-01-02 12:00:01, PRIVATE 0x80000001</LogErrorLine><FailureData>Last Setup Phase = Rollback&#10;0x80000002</FailureData></SetupDiag><SetupDiag><LastPhase>SafeOS</LastPhase><ErrorCode>0x80000003</ErrorCode></SetupDiag></Results>')
        $setup = (Read-SetupResult $xml $xml) -join '|'
        Assert-Check ($setup -match 'automatic.*Rollback began.*2020-01-02 12:00:01.*80000001.*Rollback.*80000002.*80000003.*SafeOS' -and $setup -notmatch 'PRIVATE') 'two SetupDiag attempts and multiple errors without raw logs'
        foreach ($bad in '<broken','<!DOCTYPE x><SetupDiag/>','<x/>') {
            [IO.File]::WriteAllText($xml,$bad)
            Assert-Check ((Read-SetupResult $xml '') -match 'damaged') "reject XML $bad"
        }
        Assert-Check ((Read-SetupResult $full '') -match 'missing') 'absent SetupDiag'
    } finally { [IO.Directory]::Delete($dir,$true) }
}

function Test-HistoryLogic {
    $ru = $false
    $probe = [pscustomobject]@{ Count=7; Shift=0 }
    Add-Member -InputObject $probe ScriptMethod GetTotalHistoryCount { $this.Count }
    Add-Member -InputObject $probe ScriptMethod QueryHistory {
        if ($args[0] -ne 0 -or $args[1] -gt 1000) { throw 'range' }
        $this.Count += $this.Shift
        foreach ($rc in 2,3,5,4,4,4) {
            @{Date=[datetime]::new(2026,1,1,23,58,0,[DateTimeKind]::Utc); Operation=1; ResultCode=$rc; Title='KB123'; HResult=-1
              UpdateIdentity=@{ UpdateID='PRIVATE'; RevisionNumber=([int]($rc -eq 2)+1) } }
        }
        @{Date=[datetime]::Today; Operation=2; ResultCode=2; Title='Feature'}
    }
    $rows = @(Get-UpdateTimeline $probe '123')
    Assert-Check ($rows.Count -eq 8 -and $rows[2] -match '#1/2' -and $rows[3] -match '#1/1.*success with errors' -and $rows[4] -match 'aborted' -and $rows[7] -match 'failed.*FFFFFFFF' -and !($rows -match 'PRIVATE')) 'same KB different revisions, repeated attempts and cancellation'
    Assert-Check ($rows[2].StartsWith([datetime]::new(2026,1,1,23,58,0,[DateTimeKind]::Utc).ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss'))) 'WUA local time rollover'
    $probe.Shift = 1
    $rows = @(Get-UpdateTimeline $probe '')
    Assert-Check ($rows -match 'incomplete' -and $rows[-1] -match 'Feature.*uninstall') 'history changed while reading and no KB'
    $probe.Count = 0
    Assert-Check ((Get-UpdateTimeline $probe '') -match 'empty') 'empty history'
    Assert-Check ((Get-UpdateTimeline @{} '') -match 'Cannot read') 'unavailable history'
    $sizes = (Get-StoreSizes "Windows Explorer Reported Size of Component Store : 10 GB`nActual Size of Component Store : 8 GB`nShared with Windows : 7 GB`nDate of Last Cleanup : 2025-01-01") -join '|'
    Assert-Check ($sizes -match '10 GB.*8 GB.*7 GB.*2025.*Hard links') 'store size and date are not savings'
    $sample = @{ Id='A'; Time='12:30'; Bytes=64L }
    foreach ($delta in -2,0,3) {
        $change = (Get-SpaceChange $sample @{Id='A';Time='12:41';Bytes=64+$delta} $true) -join '|'
        Assert-Check ($change -match "12:30.*12:41.*Change: $delta\..*Preliminary") "free bytes delta $delta"
    }
    Assert-Check ((Get-SpaceChange $sample @{Id='B'} $false) -match 'unknown' -and (Get-SpaceChange $null $sample $false) -match 'unknown') 'changed volume and missing sample'
}

function Test-HistoryWindow([bool]$ru) {
    function Wait-History {
        $watch = [Diagnostics.Stopwatch]::StartNew()
        do {
            [Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 10
            if ($watch.Elapsed.TotalSeconds -gt 10) { throw 'History dialog timeout' }
        } while ($ui.Worker)
    }
    . Initialize-RecoveryWindow -layoutDpi 96 -workArea (New-Object Drawing.Size 2560,1392)
    $folder = [IO.Directory]::CreateDirectory([IO.Path]::Combine([IO.Path]::GetTempPath(),[guid]::NewGuid().ToString('N'))).FullName
    try {
        $logFolders = @($folder)
        $outputBox.Text = 'untouched'
        $run.Unsaved = $true
        foreach ($i in 1,2) {
            [IO.File]::WriteAllText("$folder\$i.txt","Windows 11`nPowerShell 5`n2026-01-0${i}T00:00:00   Check`n> sfc.exe /verifyonly`n[Exit 0 / 0x00000000]`n`nClean$i`n`nTime taken   00:01:00")
        }
        $dialog = New-HistoryDialog
        $ui = $dialog.Tag
        try {
            Assert-DialogLayout $dialog "history $ru"
            $dialog.Show()
            Wait-History
            Assert-Check ($ui.Rows.Count -eq 2 -and $ui.Compare.Enabled) "history worker $ru $($ui.Body.Text)"
            $ui.Open.PerformClick()
            Wait-History
            Assert-Check ($ui.Body.Text -match 'Clean2') "open report $ru"
            $ui.Compare.PerformClick()
            Wait-History
            Assert-Check ($ui.Body.Text -match '(?s)Clean1.*Clean2.*SFC') "compare chronological $ru"
            $ui.Second.SelectedIndex = 0
            $ui.Compare.PerformClick()
            Assert-Check ($ui.Body.Text -match (LocalText 'разных' 'different')) "same report $ru"
            $ui.From.Value = [datetime]::new(2026,1,2)
            $ui.Until.Value = $ui.From.Value.AddDays(1)
            [IO.File]::WriteAllText("$folder\CBS.log",'2026-01-02 00:00:00, matches')
            Start-HistoryView $dialog logs @("$folder\CBS.log")
            Wait-History
            Assert-Check ($ui.Body.Text -match 'matches') "selected log worker $ru"
            $ui.Automatic = "$folder\missing.xml"
            $ui.Setup.PerformClick()
            Wait-History
            Assert-Check ($ui.Body.Text -match (LocalText 'отсутствует' 'missing')) "missing setup $ru"
            $ui.KB.Text = 'invalid'
            $ui.Updates.PerformClick()
            Wait-History
            Assert-Check ($ui.Body.Text -match (LocalText 'номер KB' 'KB number')) "invalid filter $ru"
            [IO.File]::Delete("$folder\2.txt")
            $ui.Open.PerformClick()
            Wait-History
            Assert-Check ($ui.Body.Text -match 'Clean2' -and $ui.Body.Text -match (LocalText 'недоступен' 'unavailable')) "vanished report $ru"
            $ui.Refresh.PerformClick()
            Wait-History
            Assert-Check (!$ui.Compare.Enabled -and $ui.Rows.Count -eq 1) "history refresh $ru"
            $dialog.Close()
        } finally { $dialog.Dispose() }
        $dialog = New-HistoryDialog
        $ui = $dialog.Tag
        try {
            $dialog.Show()
            Wait-History
            Assert-Check ($ui.Rows.Count -eq 1 -and $run.Unsaved -and $outputBox.Text -eq 'untouched') "reopen keeps unsaved output $ru"
            $dialog.Close()
        } finally { $dialog.Dispose() }
    } finally { $timer.Dispose(); $form.Dispose(); [IO.Directory]::Delete($folder,$true) }
}

function Test-LocalizedResults([bool]$ru) {
    $unknown = LocalText 'Не удалось определить' 'Could not determine'
    foreach ($step in ($modern.Steps | Sort-Object -Unique)) {
        Assert-Check ((Get-RecoverySummary $step '???') -match $unknown -and
            (Get-RecoverySummary $step $clean 5) -match '0x00000005') "unknown result and failure code $ru $step"
    }
    $plans = $modern
    foreach ($text in 'Another servicing or repair operation is currently running.', 'Сейчас выполняется другая операция обслуживания или восстановления.') {
        Assert-Check ((Get-RecoverySummary 'sfc.exe /verifyonly' $text 1) -match 'другая операция|another servicing') "SFC servicing busy $ru $($text[0])"
    }
    Assert-Check ((Get-RecoverySummary 'sfc.exe /scannow' 'There is a system repair pending which requires reboot to complete.' 1) -match 'Перезагрузите|Restart') "pending SFC repair $ru"
    $store = Get-RecoverySummary $plans[0].Steps[0] 'Microsoft Store is not installed for the current user.'
    Assert-Check ($store -match 'Не удалось определить|Could not determine') "missing Store app does not diagnose component store damage $ru"
    $restore, $next = $plans[1].Steps
    $sourceError = Get-RecoverySummary $restore '' 0x800F081F $next
    $download = Get-RecoverySummary $restore '' 0x800F0906 $next
    $network = Get-RecoverySummary $restore '' 0x80072EE7 $next
    Assert-Check ($sourceError -match 'источник|repair source' -and $download -match 'Windows Update' -and
        $network -match '0x80072EE7' -and $network -notmatch 'WIM|DNS|proxy|прокси' -and
        $network -match 'пропущен|skipped') "separate source and download errors without guessing network cause $ru"
    foreach ($case in @(
        @(112,'места|space'),@(0x80070070,'места|space'),@(32,'занят|in use'),@(5,'доступ|access'),
        @(2,'файл|file'),@(3,'путь|path'),@(87,'параметр|parameter'),@(0x800F0831,'CBS.log'),
        @(0x80073712,'хранилища|component store'),@(0x800F0922,'разные причины|several causes')
    )) {
        $summary = Get-RecoverySummary $restore '' $case[0] $next
        Assert-Check ($summary.Contains(('0x{0:X8}' -f $case[0])) -and $summary -match $case[1] -and
            $summary -match 'пропущен|skipped') "DISM exit and advice $ru $($case[0])"
    }
    foreach ($code in 0,1,3010) {
        $summary = Get-RecoverySummary $restore "Error: 0x80070070`r`n" $code $next
        Assert-Check ($summary -match " $code\b" -and $summary -match '0x80070070' -and $summary -match 'места|space' -and
            $summary -match 'пропущен|skipped') "DISM output and exit stay distinct $ru $code"
    }
    $many = Get-RecoverySummary $restore "Ошибка: 112`nError: 0x80070005" 1
    $old = Get-RecoverySummary $restore 'Earlier Windows Update Error: 0x80070070' 1
    Assert-Check ($many -match '112, 0x80070005' -and $many -notmatch 'места|space' -and
        $old -notmatch '80070070' -and $old -match 'журнал DISM за этот шаг|DISM log for this step') "ambiguous or unrelated DISM codes $ru"
    $local = Get-RecoverySummary "$restore /Source:WIM:X:\test.wim:2 /LimitAccess" 'Ошибка: 0x800F0906' 1
    Assert-Check ($local -match 'WIM' -and $local -match 'отключён|cannot use') "offline source hint from output $ru"
    $disk = $modern[9].Steps[0]
    $good = LocalText 'Windows проверила файловую систему и не обнаружила проблем.' 'Windows has scanned the file system and found no problems.'
    $bad = LocalText 'Windows проверила файловую систему и обнаружила проблемы.' 'Windows has checked the file system and found problems.'
    $fixed = LocalText 'Windows внесла исправления в файловую систему.' 'Windows has made corrections to the file system.'
    $expected = LocalText 'CHKDSK не обнаружил проблем с файловой системой.' 'CHKDSK found no file system problems.'
    Assert-Check ((Get-RecoverySummary $disk $good 0) -ceq $expected) "clean CHKDSK verdict $ru"
    Assert-Check ((Get-RecoverySummary $disk "$good`n$fixed") -match $unknown -and (Get-RecoverySummary $disk "$fixed`n$good") -match $unknown) "CHKDSK clean and corrected conflict $ru"
    Assert-Check ((Get-RecoverySummary $disk "$good`n$bad") -match $unknown -and (Get-RecoverySummary $disk "$bad`n$good") -match $unknown -and
        (Get-RecoverySummary $disk $good 1) -match 'противореч|conflict') "CHKDSK conflicting results $ru"
    foreach ($step in $disk,'sfc.exe /verifyonly') {
        Assert-Check ((Get-RecoverySummary $step '' 3010) -match '0x00000BC2') "3010 is not DISM $ru $step"
    }
}

function Test-WriteErrors([bool]$ru) {
    $protected = LocalText 'защищён от записи' 'write-protected'
    $full = LocalText 'недостаточно места' 'disk space'
    $denied = LocalText 'прав на запись' 'access denied'
    foreach ($code in 19,39,112) {
        $cause = [IO.IOException]::new('PRIVATE', (0x80070000 -bor $code))
        $expected = if ($code -eq 19) { $protected } else { $full }
        Assert-Check ((Get-WriteFailure ([Exception]::new('wrapper',$cause))) -match $expected) "nested write failure $code $ru"
    }
    Assert-Check ((Get-WriteFailure ([UnauthorizedAccessException]::new('PRIVATE'))) -match $denied) "access denied $ru"
    Assert-Check ((Get-WriteFailure ([IO.IOException]::new('Media removed'))) -notmatch 'Media removed') "unclassified write failure $ru"
}

function Test-HardwareFormatting {
    $ru = $false
    $unit = 'GiB'
    Assert-Check ((Format-Space 512MB) -eq '512 MiB' -and (Format-Space 1GB) -eq '1 GiB') 'storage unit boundary'
    $sections = @{}
    Add-PeripheralSections $sections @{
        Monitors=@(@{Name='Left';ScalePercent=125},@{Name='Right';ScalePercent=150},@{Name='Other'})
    } $false
    Assert-Check (($sections.Monitors -join ',') -match '^Left +\| 125%,Right +\| 150%,Other +\| -$') 'distinct monitor scales and unknown scale'
    Add-PeripheralSections $sections @{ Monitors=@{Name='Panel'; Width=1280; Height=720; ScalePercent=0} } $false
    Assert-Check ($sections.Monitors[0] -eq 'Panel | 1280 x 720') 'missing scale keeps resolution without a default percentage'
    $reportIdentity = '\bExampleHost\b'
    Assert-Check ((Format-HardwareName '  Audio [HD]  ') -ceq 'Audio [HD]') 'trim device names'
    $snapshot = @{CollectedAt=[datetime]'2026-01-02T12:34:56'; OperatingSystem=@{LastBootUpTime=[datetime]'2026-01-01T12:00:00'}}
    Assert-Check ((Get-WindowsLines $snapshot $false $false) -contains 'Uptime: 1 d 00:34:56') 'uptime belongs to the captured inventory'
    foreach ($name in ' Default   string ','N/A','To be filled by O.E.M.','Unknown') {
        Assert-Check (!(Format-HardwareName $name)) "omit placeholder $name"
    }
    foreach ($name in 'ExampleHost CPU','C:\Private\Model','Device@Bus','00:11:22:33:44:55','192.0.2.1',"GPU`nSerial") {
        Assert-Check (!(Format-HardwareName $name)) "suppress identifying hardware field $([regex]::Escape($name))"
    }
    $detailed = $true
    $data = @{ Drivers=@{ sample=@{DriverVersion='1.2.3'; Manufacturer='Vendor'} } }
    $device = @{PNPDeviceID='sample'}
    $driver = Get-DriverDetails $device
    Assert-Check ($driver.Version -eq 'Driver: 1.2.3' -and $driver.Manufacturer -eq 'Vendor') 'driver version by device ID'
    $data.Drivers.sample.DriverVersion = '1.2 PRIVATE'
    Assert-Check (!(Get-DriverDetails $device).Version) 'reject malformed driver version'
}

function Test-StepLogs([bool]$ru) {
    $root = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
    $dir = Join-Path $root 'DISM Logs'
    $paths = @()
    try {
        $choice = @{ SelectedIndex=0 }
        $source = @{}
        foreach ($id in 'quick','scan','restore','analyze','cleanup') {
            $plan = $modern | Where-Object Id -eq $id
            $plain = $plan.Steps[0]
            $step = New-DismStep $plain $root
            Assert-Check ($step.Command -match '^dism.exe /Online /LogPath:"[^"]+DISM Logs\\.+\.log" /Cleanup-Image ' -and
                $step.Path -notin $paths) "per-step DISM path $id $ru"
            $paths += $step.Path
            $plans = @(@{Id=$id;Steps=@($plain)})
            $help = Get-PlanHelp
            $plans[0].Steps = @($step.Command)
            $line = 'No component store corruption detected.'
            $result = Get-RecoverySummary $step.Command $line
            Assert-Check ((Get-PlanHelp).Replace($step.Command,$plain) -ceq $help -and
                $result -ceq (Get-RecoverySummary $plain $line) -and
                (Test-NeedsConfirmation $plain) -eq (Test-NeedsConfirmation $step.Command)) "same help, result and confirmation $id $ru"
            if ($id -eq 'quick') { Assert-Check ($result -match 'Сканирование не проводилось|No scan') 'quick caveat with log' }
        }
        $cmd = $modern[1].Steps[0] + ' /Source:"WIM:C:\Media Files\example.wim:1" /LimitAccess'
        $step = New-DismStep $cmd $root
        $paths += $step.Path
        Assert-Check ((Test-NeedsConfirmation $step.Command) -and (Get-SourceNotice $step.Command) -match 'LimitAccess' -and
            (Get-StepResult $step.Command 0x800F081F) -match 'WIM') "WIM with log $ru"
        Assert-Check ((New-DismStep $cmd $step.Path).Command -ceq $cmd) 'unwritable log directory keeps original command'
        $backup = $step.Path + '.bak'
        $paths += $backup
        foreach ($part in 'old-record','recent') {
            [IO.File]::WriteAllText($backup,"2026-01-01 10:00:00, Error   $part")
        }
        [IO.File]::WriteAllText($step.Path,"2026-01-01 10:00:01, Error   current")
        $details = (Get-DismDetails $step) -join ' '
        Assert-Check ($details -match '\.bak.*recent.*current' -and $details -notmatch 'old-record') 'only latest rotation available'
        $lock = [IO.File]::Open($step.Path,'Open','Read','None')
        try {
            $details = (Get-DismDetails $step) -join ' '
            Assert-Check ($details -match 'recent' -and $details -match 'недоступен|unreadable') 'locked log preserves backup evidence'
        } finally { $lock.Dispose() }
    } finally {
        foreach ($path in $paths) { [IO.File]::Delete($path) }
        if ([IO.Directory]::Exists($dir)) { [IO.Directory]::Delete($dir) }
        if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root) }
    }
}

function Test-StoreSession([bool]$ru) {
    $start = '2026-01-01 10:00:00'
    $end = '2026-01-01 10:00:10'
    $open = "2026-01-01 10:00:01, Info CBS Session: 123_45 initialized by client DISM Package Manager Provider`r`n"
    $close = "2026-01-01 10:00:05, Info CBS Session: 123_45 finalized`r`n"
    $counts = "Summary:`r`nOperation: Detect and Repair`r`nOperation result: 0x00000000`r`nTotal Detected Corruption: 7`r`n"
    foreach ($n in 7,6) {
        $block = $counts + "Total Repaired Corruption: $n`r`n"
        Assert-Check ((Get-StoreSession ($open+$block+$close) $start $end) -match "7.*$n") "CBS counts $n of 7 $ru"
    }
    foreach ($bad in @($block+$close
        $open+$block
        $open+$counts+$close
        $open+$block+'Scavenge'+$close
        $open+$open.Replace('DISM','Arbiter')+$block+$close
        $open+$block+$close.Replace('123_45','123_46')
        $open+$block+$close.Trim()
        $open+$block+$block+$close
        $open.Replace('10:00:01','09:59:59')+$block+$close)) {
        Assert-Check ((Get-StoreSession $bad $start $end) -match 'не установлена|not attributed') "ambiguous CBS $ru"
    }
}

function Test-SupportCopy([bool]$ru) {
    $admin = $true
    $plans = $modern
    $private = 'PRIVATE \\server\share R:\Profiles\someone D:\Moved\file.wim S-1-5-18 10.1.1.1 00:11:22:33:44:55'
    $run = @{ Copy=@{Ready=$true; Id='info'}; Unsaved=$true; PartialFile=$private; LogPath=$private }
    $outputBox.Text = $private
    Set-SupportInventory $run.Copy @{ Processor=@{Name=$private}; DiskDrive=@{SerialNumber=$private}; Encryption=@{Protection=0;Conversion=1}
        UnexpectedShutdowns=2; Sources=@{Test='Empty'}; Error=$private }
    $dialog = New-SupportDialog
    try {
        $workArea = [Drawing.Size]::new(2560,1392)
        Assert-DialogLayout $dialog "copy $ru"
        $body = $dialog.Controls['SupportText']
        Assert-Check ($body.ReadOnly -and $body.Text -notmatch 'PRIVATE|BitLocker|UnexpectedShutdowns|Processors|Процессоры') "private default $ru"
        foreach ($key in 'Hardware','Protection','History') { $dialog.Controls[$key].Checked = $true }
        $text = $body.Text
        Assert-Check ($text -match (LocalText 'BitLocker.*отключена' 'BitLocker.*off') -and $text -match 'UnexpectedShutdowns' -and $text -match (LocalText 'Процессоры' 'Processors') -and
            $text -notmatch 'PRIVATE|someone|Moved|S-1-5|10\.1|00:11|server') "selected details only $ru"
        $path = Join-Path ([IO.Path]::GetTempPath()) (([guid]::NewGuid().ToString()) + '.txt')
        try {
            Write-SupportCopy $path $text
            $rejected = $false
            try { Write-SupportCopy $path 'replacement' } catch { $rejected = $true }
            Assert-Check ($rejected -and [IO.File]::ReadAllText($path) -ceq $text -and $run.Unsaved -and $outputBox.Text -ceq $private) "verified copy does not overwrite original $ru"
        } finally { [IO.File]::Delete($path) }
    } finally { $dialog.Dispose() }
    $run.Copy = @{ Id='repair'; Ready=$true; Steps=@(@{ Tool='dism'; Code=1; State='source'; ErrorCode='0x800F081F'; Text=$private }) }
    $dialog = New-SupportDialog
    try {
        Assert-Check ($dialog.Controls['SupportText'].Text -match '0x800F081F' -and !$dialog.Controls['History'].Enabled) 're-enter without old details'
        $run.Copy = $null
        try { Update-SupportPreview $dialog } catch { }
        Assert-Check (!$dialog.AcceptButton.Enabled -and !$dialog.Controls['SupportText'].Text) 'failure clears preview and blocks saving'
    } finally { $dialog.Dispose() }
}

function Test-SupportDestination([bool]$ru) {
    $original = $null
    $root = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
    $target = Join-Path $root 'TestCloud\Documents\Копия.txt'
    $run = @{ Preview='Cancel'; Save='OK'; Text=(LocalText 'Одобренный текст' 'Approved content'); Unsaved=$true }
    function Show-SupportResult($message) { $run.Message = $message }
    function New-SupportDialog {
        $d = [pscustomobject]@{Controls=@{SupportText=@{Text=$run.Text}}}
        Add-Member -InputObject $d ScriptMethod ShowDialog { $run.Preview }
        Add-Member -InputObject $d ScriptMethod Dispose {}
        $d
    }
    function New-ReportDialog {
        $d = [pscustomobject]@{FileName=''; Title=''; OverwritePrompt=$true}
        Add-Member -InputObject $d ScriptMethod ShowDialog {
            $run.SaveAsked = $true
            $run.Title = $this.Title
            $this.FileName = $target
            $run.Save
        }
        Add-Member -InputObject $d ScriptMethod Dispose {}
        $d
    }
    try {
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        $outputBox.Text = 'PRIVATE'
        Save-SupportCopy
        Assert-Check (!$run.SaveAsked -and !$run.Message -and ![IO.File]::Exists($target)) "cancel preview $ru"
        $run.Preview = 'OK'
        $run.Save = 'Cancel'
        Save-SupportCopy
        Assert-Check ($run.SaveAsked -and $run.Title -match (LocalText '^Копия для передачи' '^Support copy') -and
            !$run.Message -and ![IO.File]::Exists($target)) "cancel destination $ru"
        $run.Save = 'OK'
        Save-SupportCopy
        Assert-Check ($run.Message -ceq $target -and [IO.File]::ReadAllText($target) -ceq $run.Text -and
            $run.Unsaved -and $outputBox.Text -ceq 'PRIVATE') "redirected target and original preserved $ru"
        $original = $target
        $approved = $run.Text
        $target = Join-Path $root 'empty.txt'
        $run.Text = if ($ru) { '' } else { '  ' }
        $run.Message = $null
        $run.SaveAsked = $false
        Save-SupportCopy
        Assert-Check (!$run.SaveAsked -and $run.Message -match (LocalText '^Копия не сохранена' '^Copy not saved') -and
            ![IO.File]::Exists($target) -and [IO.File]::ReadAllText($original) -ceq $approved -and
            $run.Unsaved -and $outputBox.Text -ceq 'PRIVATE') "no raw fallback on empty preview $ru"
    } finally {
        [IO.File]::Delete($target)
        if ($original) { [IO.File]::Delete($original) }
        foreach ($dir in "$root\TestCloud\Documents","$root\TestCloud",$root) {
            if ([IO.Directory]::Exists($dir)) { [IO.Directory]::Delete($dir) }
        }
    }
}

function Test-CbsDetails {
    $ru = $false
    $path = [IO.Path]::GetTempFileName()
    try {
        $old = "[SR] Cannot repair member file [l:7]'old.dll' of Test`r`n"
        [IO.File]::WriteAllText($path, $old)
        $boundary = Get-CbsBoundary $path
        $lines = @(
            "$($boundary.Start), Info CSI [SR] Repairing corrupted file delayed.dll from store"
            'CSI [SR] Repairing corrupted file C:\Another\one.dll from store'
            "CSI [SR] Cannot repair member file [l:7]'new.dll' of Test"
            'CSI [SR] Cannot repair member file [l:14{7}]"NEW.dll" of Test'
            'CSI [SR] Repairing corrupted file \??\C:\Windows\System32\one.dll from store'
            'CSI [SR] Repairing corrupted file [ml:520{260},l:12{6}]"??\C:\Windows"[l:14{7}]"two.dll" from store'
            'CSI [SR] Repaired file \SystemRoot\WinSxS\Manifests\[ml:24{12},l:18{9}]"three.inf" by copying from backup'
            'CSI [SR] Repairing file: \??\C:\PRIVATE\four.dll from store'
            'CSI [SR] Could not reproject corrupted file \??\C:\PRIVATE\five.dll; source file in store is also corrupted'
            'CSI [SR] Cannot repair member file [l:7] "six.dll" of Test'
            'CSI Repairing corrupted file hidden.dll from store'
            '2019-01-01 12:34:56, Info CSI [SR] Repairing corrupted file old-buffered.dll from store'
        )
        [IO.File]::AppendAllLines($path, [string[]]$lines)
        $details = Get-CbsDetails $boundary
        Assert-Check ($details -match 'four\.dll' -and $details -match 'five\.dll' -and $details -match 'six\.dll' -and $details -notmatch 'PRIVATE') 'CBS recognizes additional SR formats without paths'
        foreach ($ru in $true,$false) {
            $empty = Get-CbsBoundary $path
            [IO.File]::AppendAllText($path,"CSI [SR] Verify complete`r`n")
            Assert-Check ((Get-CbsDetails $empty) -match (LocalText 'определить имена' 'no file names')) "SR without filenames $ru"
            $empty = Get-CbsBoundary $path
            [IO.File]::AppendAllText($path,"CSI other client`r`n")
            Assert-Check ((Get-CbsDetails $empty) -match (LocalText 'нет записей SFC' 'No SFC entries')) "unrelated CBS data $ru"
        }
        Assert-Check ($details -notmatch 'old|hidden|repaired|CSI|Windows' -and $details -match '(?s)new.dll.*one.dll.*three.inf.*two.dll' -and [regex]::Matches($details,'(?i)new.dll').Count -eq 1) 'only distinct current SR names without repair claims'
        Assert-Check ($details -notmatch 'delayed.dll' -and [regex]::Matches($details,'one\.dll').Count -eq 1 -and $details -match 'grouped') 'CBS same-second ambiguity and duplicate base names'
        $second = Get-CbsBoundary $path
        $second.Start = $boundary.Start
        [IO.File]::AppendAllLines($path, [string[]]@(
            "$($second.Start), Info CSI [SR] Repairing corrupted file late.dll from store"
            'CSI [SR] Repairing corrupted file C:\Example\next.dll from store'
        ))
        $names = Get-CbsDetails $second
        Assert-Check ($names -match 'next\.dll' -and $names -notmatch 'late\.dll|one\.dll|repaired') 'second CBS snapshot within same second excludes previous and delayed entries'
        [IO.File]::WriteAllText($path, ('x' * 600) + $old)
        Assert-Check ((Get-CbsDetails $boundary) -match 'unavailable') 'replaced CBS longer than old offset'
        [IO.File]::WriteAllText($path, '')
        Assert-Check ((Get-CbsDetails $boundary) -match 'unavailable' -and (Get-CbsDetails $null) -match 'unavailable') 'truncated or missing CBS'
        $large = Get-CbsBoundary $path
        $padding = ('x' * 1022 + "`r`n") * 2048
        [IO.File]::AppendAllText($path, $padding)
        $entries = 1..101 | ForEach-Object { "CSI [SR] Repaired file f$_.dll from store" }
        [IO.File]::AppendAllLines($path, [string[]]$entries)
        $details = Get-CbsDetails $large
        Assert-Check ($details -match 'first 100' -and $details.Contains('f100.dll') -and !$details.Contains('f101.dll')) 'multi-megabyte CBS bounds the displayed list'
        $file = [IO.File]::OpenWrite($path)
        try { $file.SetLength(16MB + 1) } finally { $file.Dispose() }
        Assert-Check ((Get-CbsDetails $large) -match 'unavailable') 'oversized CBS growth is rejected before decoding'
    } finally { [IO.File]::Delete($path) }
}

function Test-WindowsVersionLink {
    $mock = @{}
    function Start-Process($FilePath, $Verb) { $mock.Path = $FilePath; $mock.Verb = $Verb }
    $firstLine = ($osLabel.Text -split '\r?\n')[0]
    Assert-Check ($osLabel.LinkArea.Start -eq 0 -and $osLabel.LinkArea.Length -eq $firstLine.Length -and $firstLine -eq (Get-WindowsLabel $windows)) 'only Windows version links to winver'
    ([Windows.Forms.IButtonControl]$osLabel).PerformClick()
    Assert-Check ($mock.Path -eq (Join-Path $system 'winver.exe') -and !$mock.Verb -and !$timer.Enabled) 'winver uses system path without elevation or repair'
}

function Assert-WindowLayout($window, $context) {
    $uiScale = $window.Design.Dpi / 96.0
    $window.PerformLayout()
    if ($window.Width -gt $workArea.Width -or $window.Height -gt $workArea.Height) {
        throw "$context - window exceeds the working area: $($window.Size) vs $workArea"
    }
    $bounds = $window.DisplayRectangle
    $margin = [int](24 * $uiScale)
    $content = [Drawing.Rectangle]::Inflate($bounds, -$margin, -$margin)
    if ($window -ne $form) {
        $ok = $window.AcceptButton
        $cancel = $window.CancelButton
        if ($window.StartPosition -ne 'CenterParent' -or $cancel.Right -ne $content.Right -or
            $cancel.Bottom -ne $content.Bottom -or $ok.Top -ne $cancel.Top) {
            throw "$context - dialog owner alignment or button position"
        }
        $gap = $cancel.Left - $ok.Right
        if ($ok -ne $cancel -and ($gap -lt 8 * $uiScale -or $gap -gt 12 * $uiScale -or
            $ok.TabIndex -ge $cancel.TabIndex -or $ok.DialogResult -ne 'OK' -or $cancel.DialogResult -ne 'Cancel')) {
            throw "$context - expected OK then Cancel"
        }
    }
    $seen = @()
    foreach ($c in $window.Controls) {
        # The help dialog is measured without displaying a modal window.
        if ($window.Visible -and !$c.Visible) { continue }
        if (!$content.Contains($c.Bounds) -or $c.Width -le 0 -or $c.Height -le 0) {
            throw "$context - outside margins: $($c.GetType().Name) $($c.Bounds) in $content"
        }
        foreach ($other in $seen) {
            if ($c.Bounds.IntersectsWith($other.Bounds)) {
                throw "$context - overlapping controls: $($c.GetType().Name) $($c.Bounds) and $($other.GetType().Name) $($other.Bounds)"
            }
        }
        $seen += $c
        if ($c -is [Windows.Forms.Label] -or $c -is [Windows.Forms.Button]) {
            if ($c -is [Windows.Forms.Button]) {
                if ($c.FlatStyle -ne 'System' -or $c.Image -or $c.Height -ne 36 * $uiScale) {
                    throw "$context - expected a standard 36 px button: $($c.Text)"
                }
                # System buttons can report their current size as the preferred size.
                $need = [Windows.Forms.TextRenderer]::MeasureText($c.Text, $c.Font)
                $padding = if ($c -eq $start -and $c.AccessibleDescription) { 32 } else { 12 }
                $need.Width += [int]($padding * $uiScale)
            } else {
                $need = $c.GetPreferredSize([Drawing.Size]::Empty)
            }
            if ($need.Width -gt $c.Width -or $need.Height -gt $c.Height) {
                throw "$context - clipped '$($c.Text)': needs $need, got $($c.Size)"
            }
        } elseif ($c -is [Windows.Forms.ComboBox] -or $c -is [Windows.Forms.NumericUpDown]) {
            $textSize = [Windows.Forms.TextRenderer]::MeasureText($c.Text, $c.Font)
            if ($textSize.Width + [int](22 * $uiScale) -gt $c.Width -or $textSize.Height -gt $c.Height) {
                throw "$context - clipped selection: $($c.Text)"
            }
        } elseif ($c -is [Windows.Forms.RichTextBox]) {
            if (!$c.WordWrap -or $c.ScrollBars -ne 'Vertical' -or $c.ClientSize.Height -lt $c.Font.Height) {
                throw "$context - inaccessible multiline text: $($c.AccessibleName)"
            }
        }
    }
}

function Get-Luminance($color) {
    $rgb = foreach ($channel in $color.R,$color.G,$color.B) {
        $v = $channel / 255.0
        if ($v -le 0.04045) { $v / 12.92 } else { [Math]::Pow((($v + 0.055) / 1.055), 2.4) }
    }
    0.2126 * $rgb[0] + 0.7152 * $rgb[1] + 0.0722 * $rgb[2]
}

function Assert-Contrast($foreground, $background) {
    $a = (Get-Luminance $foreground) + 0.05
    $b = (Get-Luminance $background) + 0.05
    if ([Math]::Max($a/$b, $b/$a) -lt 4.5) { throw "Low text contrast: $foreground on $background" }
}

function Assert-RunShield([bool]$expected) {
    # BM_GETIMAGE / IMAGE_ICON reads the actual Win32 button icon.
    $icon = [LWGAME.NativeButton]::SendMessageW($start.Handle, 0xF6, [IntPtr]1, [IntPtr]::Zero)
    $message = if ($expected) { LocalText 'Требуются права администратора.' 'Administrator rights are required.' } else { '' }
    if (($icon -ne [IntPtr]::Zero) -ne $expected -or $startTip.GetToolTip($start) -ne $message -or
        [string]$start.AccessibilityObject.Description -ne $message) {
        throw "Unexpected UAC shield or tip: $($choice.Text), $($form.Design.Dpi) DPI"
    }
}

function Test-LocalizedPlans([bool]$ru, [int]$dpi) {
    $admin = $false
    # WinForms caps even hidden windows at the host's maximum tracking size.
    . Initialize-RecoveryWindow -layoutDpi $dpi -workArea (New-Object Drawing.Size 1920,1040)
    try {
        $form.Show()
        $locale = LocalText 'RU' 'EN'
        $context = "$locale $dpi DPI"
        foreach ($c in $heading,$start,$preview,$outputBox) {
            $name = if ($c -eq $heading) { 'Segoe UI Semibold' } elseif ($c -eq $start) { 'Segoe UI' } else { 'Consolas' }
            $points = if ($c -eq $heading) { 16 } else { 10 }
            Assert-Check ($c.Font.Name -eq $name -and [Math]::Abs($c.Font.SizeInPoints * $deviceDpi - $points * $dpi) -lt 1) "$context $name $points pt"
        }
        Assert-Check (!$heading.UseCompatibleTextRendering -and !$preview.UseCompatibleTextRendering -and
            !$detailBox.UseCompatibleTextRendering -and !$about.UseCompatibleTextRendering) "$context TextRenderer"
        $margin = 24 * $dpi / 96
        Assert-Check ($form.FormBorderStyle -eq 'FixedSingle' -and !$form.MaximizeBox -and
            $heading.Left -eq $margin -and $heading.Top -eq $margin -and $form.ClientSize.Width - $start.Right -eq $margin -and
            $form.ClientSize.Height - $save.Bottom -eq $margin -and $start.Left - $choice.Right -eq 12 * $dpi / 96 -and
            $explain.Top - $start.Bottom -eq 8 * $dpi / 96) "$context fixed window, margins and spacing"
        Assert-Check ($start.Height -eq (36 * $dpi / 96) -and $start.Size -eq $explain.Size -and $start.Left -eq $explain.Left) "$context aligned buttons"
        foreach ($theme in 'Light','Dark','Contrast') {
            Set-RecoveryTheme $theme
            if ($theme -ne 'Contrast') {
                Assert-Contrast $osLabel.ForeColor $form.BackColor
                Assert-Contrast $osLabel.LinkColor $form.BackColor
            }
            Assert-RunShield $true
            Assert-WindowLayout $form "$context $theme"
        }
        Update-RecoveryTheme
        foreach ($i in 0..($plans.Count-1)) {
            $choice.SelectedIndex = $i
            Assert-RunShield ($plans[$i].Id -notin 'info','health')
            $case = "$context $($plans[$i].Id)"
            if ($dpi -eq 96) {
                Assert-Check ($choice.Text -eq $plans[$i].Name) "$case selected plan name"
                Assert-Check ($detailBox.Visible -eq ($plans[$i].Id -in 'info','health')) "$case report checkbox visibility"
            }
            Assert-WindowLayout $form $case
            if ($source.Visible) {
                $warning = LocalText 'Возможны изменения Windows' 'Windows may be modified'
                Assert-Check ($sourceInfo.Text -match $warning -and $sourceInfo.Text -match 'Системный источник|System source') "$case default source and warning"
                $source.Tag = 'C:\' + ('long path\' * 18) + 'install.wim'
                $indexBox.Value = 65535
                Assert-WindowLayout $form "$case WIM"
                Assert-Check ($sourceInfo.Lines[0] -match $warning -and $sourceInfo.Lines[0].EndsWith('install.wim') -and
                    $sourceInfo.GetPositionFromCharIndex($sourceInfo.Text.IndexOf('install.wim')).Y -lt $sourceInfo.ClientSize.Height) "$case visible WIM and warning"
                if (!$sourceInfo.Text.Contains($source.Tag) -or !(Get-PlanHelp).Contains($source.Tag)) { throw "$case - lost WIM path" }
                $source.PerformClick()
            }
        }
        $choice.SelectedIndex = -1
        Assert-RunShield $false
        $admin = $true
        foreach ($i in 0..($plans.Count-1)) {
            $choice.SelectedIndex = $i
            Assert-RunShield $false
        }
        Assert-Check $start.Enabled "$context Run stays available after elevation"
        $run.FirstSummary = 'DISM ' * 60
        $logFolders = @('C:\Logs','C:\Fallback')
        Set-ReportLink 'C:\Fallback\20261221-120000-000-health-12345.txt' (LocalText 'Журнал' 'Log file')
        Assert-WindowLayout $form "$context report folder link"
        Assert-Check ($logLink.LinkColor -eq $about.LinkColor -and $logLink.Text.Contains('%LOCALAPPDATA%') -and
            $logLink.AccessibleName -notmatch 'Fallback') "$context anonymous fallback folder link"
        $restart = LocalText 'Перезагрузите Windows.' 'Restart Windows.'
        Complete-Recovery (('SFC ' * 40) + $restart)
        $y = $status.GetPositionFromCharIndex($status.TextLength - 1).Y
        Assert-Check ($status.Text.EndsWith($restart) -and $y -ge 0 -and $y -lt $status.ClientSize.Height) "$context final restart warning visible"
    } finally { $timer.Dispose(); $form.Dispose() }
}

function Assert-DialogLayout($dialog, $context) {
    foreach ($dpi in 96,120,144,192) {
        Set-WindowLayout $dialog $dpi $workArea
        Assert-WindowLayout $dialog "$context $dpi DPI"
    }
}

function Test-LocalizedDialogs([bool]$ru) {
    $admin = $false
    . Initialize-RecoveryWindow -layoutDpi 96 -workArea (New-Object Drawing.Size 2560,1392)
    try {
        $locale = LocalText 'RU' 'EN'
        Assert-Check ($form.Controls.Text -notcontains (LocalText 'Копия…' 'Support copy…')) "$locale no support copy link"
        Test-Guide $ru
        foreach ($theme in 'Light','Dark','Contrast') {
            Set-RecoveryTheme $theme
            $dialog = New-HelpDialog
            try {
                if ($theme -eq 'Light') {
                    Assert-Check ($dialog.Controls['RecoveryGuide'] -and !$dialog.Controls['UpdateGuide']) "help offers recovery without the update dialog $ru"
                    if (!$ru) { Test-HelpAppearance $dialog }
                }
                Assert-DialogLayout $dialog "$locale $theme help"
            } finally { $dialog.Dispose() }
            $sourceVersion = $appVersion
            if ($theme -eq 'Dark') { $appVersion = [version]"$sourceVersion.12345" }
            $dialog = New-AboutDialog
            try {
                Assert-DialogLayout $dialog "$locale $theme About"
                if ($theme -ne 'Contrast') {
                    $copy = $dialog.Controls.Text -join ' '
                    $version = LocalText "Версия $sourceVersion" "Version $sourceVersion"
                    if ($theme -eq 'Dark') { $version += LocalText ' (сборка 12345)' ' (build 12345)' }
                    Assert-Check ($dialog.Text -eq $about.Text -and $dialog.AcceptButton -eq $dialog.CancelButton -and
                        $copy.Contains($appName) -and
                        $dialog.Controls.Text -ccontains $version -and $copy -match '(?s)DISM.*SFC.*CHKDSK.*LWGAME TEAM [|] GNU GPLv3' -and
                        $copy -notmatch 'PowerShell|GPL-3.0-only|LICENSE' -and !$copy.Contains($windowsLabel)) "$locale $theme localized About"
                }
            } finally { $dialog.Dispose(); $appVersion = $sourceVersion }
        }
        Update-RecoveryTheme
        foreach ($i in 0..($plans.Count-1)) {
            $choice.SelectedIndex = $i
            $helpText = Get-PlanHelp
            if (!$helpText.Contains($save.Text) -or $helpText -match 'Копия…|Support copy') { throw "Unexpected $locale report action in help" }
            $case = "$locale $($plans[$i].Id)"
            $dialog = New-HelpDialog
            try {
                Assert-DialogLayout $dialog "$case help"
            } finally { $dialog.Dispose() }
        }
    } finally { $timer.Dispose(); $form.Dispose() }
}

function Test-CompactLayout([int]$dpi) {
    . Initialize-RecoveryWindow -layoutDpi $dpi -workArea (New-Object Drawing.Size 1366,728)
    try {
        $form.Show()
        $choice.SelectedIndex = 1
        Assert-WindowLayout $form "$dpi DPI compact window"
        $dialog = New-HelpDialog
        try { Assert-WindowLayout $dialog "$dpi DPI compact help" }
        finally { $dialog.Dispose() }
        if ($dpi -eq 192) {
            $form.ScrollControlIntoView($save)
            Assert-Check ($form.AutoScroll -and $form.ClientRectangle.Contains($save.Bounds)) '200% small screen can reach the bottom row'
        }
        Assert-Check ($outputBox.Height -ge 2 * $outputBox.Font.Height) "$dpi DPI compact report"
    } finally { $timer.Dispose(); $form.Dispose() }
}

function Test-PortablePaths {
    $local = 'C:\Example'
    foreach ($folder in '\\files.invalid\Tools\Проверка [1]', 'R:\', 'R:\Tools & [1]') {
        $entry = $hostPath = [IO.Path]::Combine($folder,'WindowsRecovery.exe')
        $paths = @(Get-LogFolders $entry $local)
        Assert-Check ($paths.Count -eq 2 -and $paths[0] -eq [IO.Path]::Combine($folder,'logs') -and
            $paths[1] -eq 'C:\Example\LWGAME\WindowsRecovery\logs') "portable paths without drive resolution $folder"
    }
    $other = @(Get-LogFolders $entry 'C:\UserB\Local')
    Assert-Check ($other[0] -eq $paths[0] -and $other[1] -eq 'C:\UserB\Local\LWGAME\WindowsRecovery\logs') 'profile change recomputes the fallback path'
    Assert-Check (@(Get-LogFolders $entry '').Count -eq 1) 'missing profile does not select a relative log path'
}

function Test-MissingIcon {
    # Neither a UNC share nor removable hardware is required.
    foreach ($entry in '\\files.invalid\Tools\WindowsRecovery.exe', ([IO.Path]::Combine([IO.Path]::GetTempPath(),([guid]::NewGuid().ToString()+'.exe')))) {
        $hostPath = $entry
        . Initialize-RecoveryWindow
        try { Assert-Check ($start.Enabled -and $choice.SelectedIndex -eq 0 -and !$appIcon) 'unavailable EXE icon does not prevent diagnostics' }
        finally { $timer.Dispose(); $form.Dispose() }
    }
}

function Test-MonitorChange([bool]$ru) {
    $admin = $false
    $large = New-Object Drawing.Size 2560,1392
    . Initialize-RecoveryWindow -layoutDpi 96 -workArea $large
    try {
        $form.Show()
        $choice.SelectedIndex = 1
        $source.Tag = 'C:\Images\install.wim'
        $indexBox.Value = 3
        $outputBox.Text = 'Test report'
        $start.Enabled = $false
        $original = $form.Controls.Bounds -join ' '
        $help = New-HelpDialog
        $info = New-AboutDialog
        $picker = New-WimDialog @{ 1 = @{ NAME = 'Example'; WINDOWS = @{ EDITIONID = 'Home' } } }
        foreach ($dpi in 144,192,168,120,96) {
            $workArea = if ($dpi -eq 192) { New-Object Drawing.Size 1366,728 } else { $large }
            foreach ($window in $form,$help,$info,$picker) {
                Set-WindowLayout $window $dpi $workArea
                Assert-WindowLayout $window "$dpi DPI switch $($window.Text)"
            }
            Assert-RunShield $true
            Assert-Check ($start.Height -eq 36 * $dpi / 96 -and !$start.Enabled -and $choice.SelectedIndex -eq 1 -and
                $indexBox.Value -eq 3 -and $sourceInfo.Text.Contains($source.Tag) -and $outputBox.Text -eq 'Test report' -and
                $help.Controls['HelpBody'].Text.Contains($source.Tag)) "$dpi DPI switch preserves selection, WIM, report and help"
            if ($dpi -eq 192) { $form.ScrollControlIntoView($save) }
        }
        Assert-Check (!$form.AutoScroll -and ($form.Controls.Bounds -join ' ') -eq $original) 'no rounding drift after DPI round trip'
        $choice.SelectedIndex = 3
        $detailBox.Checked = $true
        $elapsed.Text = '25:01:02'
        $status.Text = 'Example status'
        $progress.Value = 53
        foreach ($theme in 'Dark','Contrast','Light') {
            Set-RecoveryTheme $theme
            $save.Enabled = $true
            $guide = New-GuideDialog
            try {
                $body = $guide.Controls | Where-Object { $_ -is [Windows.Forms.RichTextBox] }
                Assert-Contrast $body.ForeColor $body.BackColor
                Set-WindowLayout $guide 192 ([Drawing.Size]::new(1366,728))
                Assert-WindowLayout $guide "compact guide $theme $ru"
            } finally { $guide.Dispose() }
            Set-WindowLayout $form 144 ([Drawing.Size]::new(1024,600))
            $form.ScrollControlIntoView($save)
            Set-WindowLayout $form 144 $large
            Assert-Check (!$form.AutoScroll -and $detailBox.Visible -and $detailBox.Checked -and $outputBox.Text -eq 'Test report') "same DPI, different monitor size $theme $ru"
            Assert-Check ($elapsed.AccessibilityObject.Name -eq ((LocalText 'Время работы' 'Time taken') + ' 25:01:02') -and
                $status.AccessibilityObject.Value -match 'Example status' -and $outputBox.AccessibilityObject.Value -match 'Test report' -and
                $progress.AccessibilityObject.Name -eq (LocalText 'Ход текущей операции' 'Progress for this step') -and
                $detailBox.AccessibilityObject.Name -eq $detailBox.Text) "accessible status, time, report and detail option $theme $ru"
        }
    } finally {
        if ($help) { $help.Dispose() }
        if ($info) { $info.Dispose() }
        if ($picker) { $picker.Dispose() }
        $timer.Dispose()
        $form.Dispose()
    }
}

function Test-ElevationRequest($task) {
    $admin = $false
    $mock = @{}
    function Start-ElevatedPlan($arguments) {
        $mock.Args = $arguments
        throw [ComponentModel.Win32Exception]::new(1223)
    }
    function Start-RecoveryStep { throw 'Unexpected command' }
    Update-Selection
    Assert-RunShield $true
    Start-Selection
    Assert-RunShield $true
    Assert-Check ($mock.Args.EndsWith((' -Task {0} -WimPath "{1}" -WimIndex 4 -WimStamp {2}' -f $task,$fixture,$sourceInfo.Tag.Stamp))) "UAC gets $task, quoted WIM and metadata stamp"
    Assert-Check ($status.Text -match (LocalText 'UAC отменён' 'UAC cancelled') -and !$timer.Enabled -and !$form.IsDisposed -and $start.Enabled) 'UAC cancellation'
}

function Test-ElevationHandoff([bool]$ru) {
    $admin = $false
    . Initialize-RecoveryWindow -layoutDpi 96
    $child = [pscustomobject]@{ HasExited=$false; MainWindowTitle=''; Disposed=$false }
    Add-Member -InputObject $child ScriptMethod Refresh {}
    Add-Member -InputObject $child ScriptMethod Dispose { $this.Disposed = $true }
    function Start-ElevatedPlan { $run.Requests++; $child }
    function Start-RecoveryStep { throw 'Unexpected servicing command' }
    function Request-ReportChoice { 'No' }
    try {
        $form.Show()
        $outputBox.Text = 'previous report'
        $run.Unsaved = $true
        Start-Selection
        Start-Selection
        Assert-Check ($run.Requests -eq 1 -and $run.Elevating -and $form.Visible -and !$form.Enabled) "keep original window during elevation $ru"
        $run.ElevationTime = @{Elapsed=[timespan]::FromSeconds(16)}
        $child.MainWindowTitle = $appName
        Update-Elevation
        Assert-Check ($form.Visible -and !$form.Enabled -and $status.Text -match 'ещё не готово|Still waiting') "startup error dialog is not readiness $ru"
        $child.HasExited = $true
        Update-Elevation
        Assert-Check ($form.Enabled -and $run.Unsaved -and !$run.Elevating -and $child.Disposed -and $outputBox.Text -eq 'previous report') "restore original on early exit $ru"
        $child.HasExited = $child.Disposed = $false
        Start-Selection
        $child.MainWindowTitle = $appName + (LocalText ' [Администратор]' ' [Administrator]')
        Update-Elevation
        Assert-Check ($form.IsDisposed -and !$run.Unsaved -and $child.Disposed -and $run.Requests -eq 2) "close only after selected elevated window appears $ru"
    } finally { $timer.Dispose(); $form.Dispose() }
}

function Test-NativeTools {
    $wow = [Environment]::Is64BitOperatingSystem -and ![Environment]::Is64BitProcess
    $expected = if ($wow) { "$env:windir\Sysnative" } else { [Environment]::SystemDirectory }
    Assert-Check ($system -eq $expected -and $hostPath -eq "$expected\WindowsPowerShell\v1.0\powershell.exe" -and
        [IO.File]::Exists($hostPath)) "native tool directory with $([IntPtr]::Size * 8)-bit PowerShell"
    function Get-WimCatalog { @{ Images=@{ 1=@{ WINDOWS=@{ ARCH=$image } } } } }
    $cpu = $env:PROCESSOR_ARCHITECTURE
    $native = $env:PROCESSOR_ARCHITEW6432
    try {
        foreach ($target in 'x86','AMD64','ARM64') {
            $env:PROCESSOR_ARCHITECTURE = 'x86'
            $env:PROCESSOR_ARCHITEW6432 = if ($target -ne 'x86') { $target }
            foreach ($image in '0','5','9','12') {
                $accepted = $true
                try { [void](Get-WimSelection 'model.wim' 1) }
                catch { if ($_.Exception.Message -notmatch 'архитектур|architecture') { throw }; $accepted = $false }
                Assert-Check ($accepted -eq ($image -eq @{'x86'='0';'AMD64'='9';'ARM64'='12'}[$target])) "WIM architecture $image on $target"
            }
        }
    } finally { $env:PROCESSOR_ARCHITECTURE = $cpu; $env:PROCESSOR_ARCHITEW6432 = $native }
}

function Test-WimComparison([bool]$ru) {
    $build = 26100
    $windows = @{ EditionID='Professional'; InstallationType='Client'; CurrentMajorVersionNumber=10; UBR=20 }
    $target = @{ Arch='AMD64'; Languages=@('ru-RU','en-US'); Incomplete=$false; Text='Example AMD64 Client 26100.20 ru-RU, en-US' }
    function Get-WimTarget { $target }
    $os = @{ ARCH='9'; INSTALLATIONTYPE='Client'; VERSION=@{MAJOR=10; BUILD=26100; SPBUILD=20}; LANGUAGES=@{LANGUAGE=@('ru-RU','en-US')} }
    if (!$Gui) {
        foreach ($edition in 'Core','Professional','ProfessionalN','Education','ProfessionalWorkstation','Enterprise','Unknown','Custom') {
            $windows.EditionID = $os.EDITIONID = $edition
            $check = Compare-WimImage $os $target
            Assert-Check ($check.Suggest -eq ($edition -notin 'Unknown','Custom')) "WIM edition selection $edition"
        }
        $windows.EditionID = $os.EDITIONID = 'Professional'
        $os.LANGUAGES.LANGUAGE = 'ru-RU'
        $os.VERSION.SPBUILD = 19
        $check = Compare-WimImage $os $target
        Assert-Check (!$check.Suggest -and !$check.Conflict -and $check.Notes -match 'Some PC languages' -and
            $check.Notes -match 'older update') 'partial languages and older servicing level'
        return
    }
    $windows.EditionID = $os.EDITIONID = 'Custom'
    $picker = New-WimDialog @{7=@{NAME='Example';WINDOWS=$os}}
    try {
        $list = $picker.Controls['Images']
        Assert-Check ($list.SelectedIndex -eq -1 -and !$picker.AcceptButton.Enabled -and
            $list.Items[0].Index -eq 7) "custom WIM needs explicit selection $ru"
    } finally { $picker.Dispose() }
    $windows.EditionID = $os.EDITIONID = 'Professional'
    $wrong = $os.Clone()
    $wrong.ARCH = '12'
    foreach ($both in $false,$true) {
        $images = @{2=@{NAME='Pro';WINDOWS=$wrong}}
        if ($both) { $images[7] = @{NAME='Pro';WINDOWS=$os} }
        $picker = New-WimDialog $images
        try {
            $list = $picker.Controls['Images']
            Assert-Check ($list.SelectedIndex -eq -1 -and $list.Items[0].Text -match (LocalText 'архитектура' 'architecture') -and
                $list.Items[0].Text -match 'ARM64.*26100.20.*ru-RU, en-US') "mismatched WIM visible before selection $both $ru"
            $list.SelectedIndex = 0
            Assert-Check (!$picker.AcceptButton.Enabled) "block conflicting WIM index 2 $both $ru"
            if ($both) {
                $list.SelectedIndex = 1
                Assert-Check ($picker.AcceptButton.Enabled -and $list.SelectedItem.Index -eq 7 -and
                    $list.SelectedItem.Text -match 'AMD64') "use actual WIM index 7 $ru"
            }
        } finally { $picker.Dispose() }
    }
    $other = $os.Clone()
    $other.LANGUAGES = @{LANGUAGE='de-DE'}
    $other.VERSION = @{MAJOR=10;BUILD=26100;SPBUILD=30}
    $picker = New-WimDialog @{9=@{NAME='Pro';WINDOWS=$other};2=@{NAME='Pro';WINDOWS=$os}}
    try {
        $list = $picker.Controls['Images']
        $list.SelectedIndex = 1
        Assert-Check ($list.Items[0].Text -match '26100.20.*ru-RU' -and $list.SelectedItem.Index -eq 9 -and
            $list.SelectedItem.Text -match '26100.30.*de-DE') "identical WIM labels keep revision, language and real index $ru"
    } finally { $picker.Dispose() }
    $os.LANGUAGES.LANGUAGE = 'ru-RU'
    $os.VERSION.SPBUILD = 19
    $os.VERSION.BUILD = 19045
    $picker = New-WimDialog @{7=@{NAME='Pro';WINDOWS=$os}}
    try { Assert-Check (!$picker.AcceptButton.Enabled) "WIM with warnings needs review $ru" }
    finally { $picker.Dispose() }
}

function Test-WimMetadata {
    $sample.Xml = '<WIM><IMAGE INDEX="1"><NAME>Home</NAME><DISPLAYNAME>Домашняя</DISPLAYNAME></IMAGE><IMAGE INDEX="2"><DISPLAYNAME> </DISPLAYNAME><NAME>Pro</NAME></IMAGE><IMAGE INDEX="3"/></WIM>'
    $names = (Get-WimCatalog $fixture).Images
    Assert-Check ($names[1].NAME -ceq 'Домашняя' -and $names[2].NAME -ceq 'Pro' -and $names[3].NAME -eq '—') "WIM display name, fallback and unnamed image $ru"
    $wrongArch = if ($env:PROCESSOR_ARCHITECTURE -eq 'AMD64' -or $env:PROCESSOR_ARCHITEW6432 -eq 'AMD64') { 12 } else { 9 }
    $cases = @{
        '<WIM/>' = 'Cannot read the WIM'
        '<WIM><IMAGE INDEX="4"/></WIM>' = 'No Windows data'
        ($valid.Replace('Client','Server')) = 'Different installation type'
        ($valid.Replace('<MAJOR>10','<MAJOR>6')) = 'Different Windows version'
        ($valid.Replace('<VERSION>',"<ARCH>$wrongArch</ARCH><VERSION>")) = 'Different architecture'
    }
    foreach ($bad in $cases.Keys) {
        $sample.Xml = $bad
        $reason = $null
        try { [void](Get-WimSelection $fixture 4) } catch { $reason = $_.Exception.Message }
        Assert-Check ($reason -match $cases[$bad]) "reject WIM: $($cases[$bad])"
    }
    $sample.Xml = $valid
    foreach ($field in '<WINDOWS/>','<EDITIONID>Core</EDITIONID>','<ARCH>9</ARCH><ARCH>12</ARCH>','<ARCH>9.0</ARCH>','<VERSION/>','<BUILD>19045</BUILD>') {
        $tag = if ($field -like '<WINDOWS*') { '</IMAGE>' } elseif ($field -like '<BUILD*') { '</VERSION>' } else { '</WINDOWS>' }
        $sample.Xml = $valid.Replace($tag, $field + $tag)
        $invalid = $false
        try { [void](Get-WimCatalog $fixture) } catch { $invalid = $_.Exception.Message -match 'Cannot read the WIM' }
        Assert-Check $invalid "ambiguous or malformed WIM field $field $ru"
    }
    $sample.Xml = $valid
    Assert-Check ((Get-WimSelection $fixture 4).Description -match 'неполны|incomplete') "missing optional WIM fields warn $ru"
    foreach ($badIndex in '1.2','1e1','0','65536','4') {
        $sample.Xml = $valid.Replace('INDEX="1"', ('INDEX="' + $badIndex + '"'))
        $invalid = $false
        try { [void](Get-WimCatalog $fixture) } catch { $invalid = $_.Exception.Message -match 'Cannot read the WIM' }
        Assert-Check $invalid "invalid or duplicate WIM index $badIndex $ru"
    }
    $sample.Xml = $valid.Substring(0, $valid.Length - 1)
    $invalid = $false
    try { [void](Get-WimCatalog $fixture) } catch { $invalid = $_.Exception.Message -match 'Cannot read the WIM' }
    Assert-Check $invalid "truncated WIM metadata $ru"
    $sample.Xml = $valid.Replace('</VERSION>', "</VERSION><LANGUAGES><LANGUAGE>$other</LANGUAGE></LANGUAGES>")
    $description = (Get-WimSelection $fixture 4).Description
    Assert-Check ($description -match 'язык установки|installation language' -and $description -match 'Сборки Windows различаются|builds differ') "WIM language and build warnings $ru"
}

function Test-WimSource([bool]$ru) {
    $build = 19045
    $windows = @{ EditionID='Professional'; InstallationType='Client'; CurrentMajorVersionNumber=10 }
    function Read-WimXml { $sample.Xml }
    $sample = @{ Xml='<WIM><IMAGE INDEX="1"><NAME>Home</NAME><WINDOWS><EDITIONID>Core</EDITIONID></WINDOWS></IMAGE><IMAGE INDEX="4"><NAME>Internal</NAME><DISPLAYNAME>Pro</DISPLAYNAME><WINDOWS><EDITIONID>Professional</EDITIONID><INSTALLATIONTYPE>Client</INSTALLATIONTYPE><VERSION><MAJOR>10</MAJOR><BUILD>26100</BUILD></VERSION></WINDOWS></IMAGE></WIM>' }
    $valid = $sample.Xml
    $locale = [Globalization.CultureInfo]::InstalledUICulture.Name
    $other = if ($locale -eq 'de-DE') { 'fr-FR' } else { 'de-DE' }
    function Get-ChildItem { $locale }
    if (!$Gui) { Test-WimMetadata }
    $sample.Xml = $valid.Replace('26100', [string]$build).Replace('</VERSION>', "</VERSION><LANGUAGES><LANGUAGE>$other</LANGUAGE><LANGUAGE>$locale</LANGUAGE></LANGUAGES>")
    if (!$Gui) {
        Assert-Check ((Get-WimSelection $fixture 4).Description -notmatch 'язык установки|installation language|различаются|builds differ') "multilingual matching WIM $ru"
    }
    $native = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    $archId = @{AMD64=9; ARM64=12; x86=0}[$native]
    $windows.UBR = 42
    $sample.Xml = $sample.Xml.Replace('<VERSION>',"<ARCH>$archId</ARCH><VERSION>").Replace('</VERSION>', '<SPBUILD>42</SPBUILD></VERSION>')
    if (!$Gui) {
        $windows.EditionID = $null
        $missing = (Get-WimSelection $fixture 4).Description
        Assert-Check ($missing -match 'Данные ПК неполны|PC details are incomplete' -and $missing -notmatch 'Данные WIM неполны|WIM details are incomplete') "incomplete PC only $ru"
        return
    }
    $admin = $true
    $run = @{}
    function Start-RecoveryStep { $run.Launched = $true }
    function Start-Process { throw 'Unexpected elevation' }
    $source.Tag = $fixture
    $catalog = Get-WimCatalog $fixture
    $picker = New-WimDialog $catalog.Images
    try {
        $list = $picker.Controls['Images']
        Assert-Check ($list.Items.Count -eq 2 -and $list.SelectedItem.Index -eq 4 -and $list.Text -match '^4 +Pro ' -and $picker.AcceptButton.Enabled) "WIM unique edition $ru"
        Assert-WindowLayout $picker "WIM $ru"
    } finally { $picker.Dispose() }
    $catalog.Images[1] = $catalog.Images[4]
    $picker = New-WimDialog $catalog.Images
    try {
        Assert-Check (!$picker.AcceptButton.Enabled -and $picker.Controls['Images'].SelectedIndex -eq -1) "ambiguous WIM requires choice $ru"
        $picker.Controls['Images'].SelectedIndex = 0
        Assert-Check $picker.AcceptButton.Enabled "explicit WIM choice $ru"
    } finally { $picker.Dispose() }
    $sample.Xml = $valid
    $sourceInfo.Tag = @{ Stamp=(Get-WimCatalog $fixture).Stamp }
    $indexBox.Value = 4
    $steps = @(Get-SelectedSteps)
    Assert-Check ($sourceInfo.Tag.Description -match (LocalText 'Данные WIM неполны' 'WIM details are incomplete')) "unknown WIM metadata is explicit $ru"
    Assert-Check ($sourceInfo.Tag.Description -match 'WIM 4 +Pro +Professional.*26100' -and $steps[0].EndsWith((' /Source:"WIM:{0}:4" /LimitAccess' -f $fixture)) -and $steps[1] -eq 'sfc.exe /scannow') "WIM with spaces and index $ru"
    Assert-Check ((Get-PlanHelp).Contains($steps[0]) -and (Get-StepResult $steps[0] 0x800F0906) -match 'WIM') "help and errors refer to local image $ru"
    function Confirm-RecoverySteps {
        $run.Confirmed = $true
        if ($run.DenyAccess) { $run.Lock = [IO.File]::Open($fixture,'Open','ReadWrite','None') }
        elseif ($run.SwitchIndex) { $indexBox.Value = 3 }
        elseif (!$run.Stable) { $sample.Xml = $sample.Xml.Replace('26100','26200') }
        $true
    }
    foreach ($index in 1,3,65535) {
        $indexBox.Value = $index
        $status.Clear()
        Start-Selection
        Assert-Check (!$run.Confirmed -and !$run.Launched -and $status.Text -match 'WIM') "reject incompatible or missing WIM index $index $ru"
    }
    $indexBox.Value = 4
    $previous = $outputBox.Text
    $run.DenyAccess = $true
    try {
        Start-Selection
        Assert-Check ($run.Confirmed -and !$run.Launched -and !$run.ServiceLock -and !$run.WimFile -and $status.Text -match (LocalText 'доступ' 'access') -and $previous -ceq $outputBox.Text) "WIM access lost during confirmation $ru"
    } finally { $run.Lock.Dispose() }
    $run.DenyAccess = $run.Confirmed = $false
    $run.SwitchIndex = $true
    Start-Selection
    Assert-Check ($run.Confirmed -and !$run.Launched -and $status.Text -match (LocalText 'Выбор WIM изменился' 'WIM selection changed') -and !$run.ServiceLock) "WIM selection changed during confirmation $ru"
    $run.SwitchIndex = $run.Confirmed = $false
    $indexBox.Value = 4
    Start-Selection
    Assert-Check ($run.Confirmed -and !$run.Launched -and !$timer.Enabled -and $status.Text -match (LocalText 'Файл WIM изменился' 'WIM has changed') -and $previous -ceq $outputBox.Text) "WIM replaced during confirmation $ru"
    $run.Confirmed = $false
    $status.Clear()
    Start-Selection
    Assert-Check (!$run.Confirmed -and !$run.Launched -and $status.Text -match (LocalText 'Файл WIM изменился' 'WIM has changed')) "stale WIM stamp blocks elevated launch $ru"
    $sourceInfo.Tag = $null
    $status.Clear()
    Start-Selection
    Assert-Check (!$run.Confirmed -and !$run.Launched -and $status.Text -match 'WIM') "no launch without original WIM stamp $ru"
    $sourceInfo.Tag = @{ Stamp=(Get-WimCatalog $fixture).Stamp }
    $lock = [IO.File]::Open($fixture,'Open','ReadWrite','None')
    try {
        $status.Clear()
        Start-Selection
        Assert-Check (!$run.Confirmed -and !$run.Launched -and $status.Text -match (LocalText 'доступ' 'access') -and (Get-PlanHelp).Contains('/LimitAccess')) "inaccessible WIM after elevation, no fallback $ru"
    } finally { $lock.Dispose() }
    Test-ElevationRequest 'repair'
    $choice.SelectedIndex = [array]::IndexOf($plans.Id,'restore')
    Test-ElevationRequest 'restore'
    # Resume with the verified image in an elevated session, without starting DISM.
    function Save-RecoveryLog { $run.Report = Get-ReportText; 'mock.txt' }
    $run.Confirmed = $false
    $run.Stable = $true
    Start-Selection
    Assert-Check ($run.Confirmed -and $run.Launched -and $run.Steps.Count -eq 1 -and $run.Steps[0] -eq $steps[0]) "standalone WIM restore after elevation $ru"
    $locked = $false
    try { [IO.File]::OpenWrite($fixture).Dispose() } catch [IO.IOException] { $locked = $true }
    Assert-Check $locked "WIM held while DISM runs $ru"
    Set-SyntheticOutput 'The restore operation completed successfully.' 0
    [IO.File]::OpenWrite($fixture).Dispose()
    Assert-Check (!$timer.Enabled -and $start.Enabled -and $run.Report.Contains($steps[0]) -and
        $run.Report -notmatch 'sfc\.exe' -and $status.Text -match (LocalText 'успешно' 'successfully')) "WIM restore finishes without SFC $ru"
    $sourceInfo.Tag = $null
    $choice.SelectedIndex = 1
}

function Test-StartupArguments {
    $plans = $modern
    $valid = @{ Task='repair'; WimPath='R:\Мои образы [2] & тест\install.WIM'; WimIndex='65535'; WimStamp=('12-34-' + 'A'*64) }
    Assert-Check ((Get-StartupPlan $valid).Id -eq 'repair' -and (Get-StartupPlan @{Task='diagnose'}).Id -eq 'diagnose') 'valid UAC plans with and without WIM'
    $restore = $valid.Clone()
    $restore.Task = 'restore'
    $restore.WimIndex = '1'
    $plan = Get-StartupPlan $restore
    Assert-Check ($plan.Id -eq 'restore' -and $plan.Steps.Count -eq 1 -and $plan.Steps[0] -match '/RestoreHealth ') 'standalone restore with first WIM index'

    function Assert-RejectedPlan($options, $expected, $case) {
        $reason = $null
        try { [void](Get-StartupPlan $options) } catch { $reason = $_.Exception.Message }
        Assert-Check ($reason -eq $expected) $case
    }
    $unavailable = LocalText 'Операция недоступна.' 'This operation is unavailable on this PC.'
    $invalid = LocalText 'Неверные или неполные параметры WIM.' 'Invalid or missing WIM arguments.'
    foreach ($key in 'Task','WimPath','WimIndex','WimStamp') {
        $options = $valid.Clone()
        $options.Remove($key)
        $expected = if ($key -eq 'Task') { $unavailable } else { $invalid }
        Assert-RejectedPlan $options $expected "reject omitted $key"
    }
    foreach ($task in 'missing','info','health','') {
        $options = $valid.Clone()
        $options.Task = $task
        Assert-RejectedPlan $options $unavailable "reject unavailable task '$task'"
    }
    foreach ($bad in @{Task='disk'},@{WimIndex='0'},@{WimIndex='1.5'},@{WimIndex='65536'},@{WimStamp='invalid'}) {
        $options = $valid.Clone()
        foreach ($key in $bad.Keys) { $options[$key] = $bad[$key] }
        Assert-RejectedPlan $options $invalid "reject invalid $key $($bad[$key])"
    }
    foreach ($path in '', 'install.wim', '\\files.invalid\share\a.wim', 'R:\a.esd', 'R:\a:w.wim', 'R:\a".wim',
        'R:\*.wim', 'R:\a?.wim', 'R:\a|b.wim', 'R:\a<b>.wim', "R:\a`tb.wim", "R:\a.wim`n", "R:\a`rb.wim") {
        $options = $valid.Clone()
        $options.WimPath = $path
        Assert-RejectedPlan $options $invalid "reject WIM path '$([regex]::Escape($path))'"
    }
}

function Test-ToolFailures([bool]$ru) {
    $admin = $true
    $run = @{}
    $choice.SelectedIndex = 0
    function Test-ExternalServicing { $busy }
    function Get-CbsBoundary {}
    function Save-RecoveryLog { 'mock.txt' }
    function New-Object($TypeName) {
        if ($TypeName -ne 'System.Diagnostics.Process') { throw 'Unexpected object' }
        $p = [pscustomobject]@{ StartInfo=[Diagnostics.ProcessStartInfo]::new() }
        Add-Member -InputObject $p ScriptMethod Start { throw [ComponentModel.Win32Exception]::new($failure) }
        Add-Member -InputObject $p ScriptMethod Dispose { $run.Disposed = $true }
        $p
    }
    $busy = $true
    $outputBox.Text = 'retained'
    Start-Selection
    Assert-Check (!$run.ServiceLock -and !$run.Operation -and $outputBox.Text -eq 'retained' -and
        $status.Text -match (LocalText 'идёт обслуживание' 'already in progress')) "external servicing preserves report $ru"
    $busy = $false
    foreach ($failure in 2,5) {
        $run.Disposed = $false
        $start.PerformClick()
        $expected = if ($failure -eq 2) { (LocalText 'Не найдена' 'not found') } else { (LocalText 'Нет прав' 'Access denied') }
        Assert-Check ($run.Disposed -and !$run.Dism.Path -and !$run.ServiceLock -and !$timer.Enabled -and $start.Enabled -and
            $status.Text -match $expected -and $outputBox.Text -notmatch 'verifyonly') "launch failure $failure releases queue $ru"
    }
}

function Test-EmptySelection([bool]$ru) {
    $run = @{}
    function Start-ElevatedPlan { $run.Elevated = $true; throw 'Unexpected elevation' }
    function Start-RecoveryStep { throw 'Unexpected servicing command' }
    $admin = $false
    $choice.SelectedIndex = -1
    Start-Selection
    Assert-Check (!$run.Elevated -and !$start.Enabled -and !$preview.Text -and !(Get-SelectedSteps) -and
        (Get-PlanHelp) -eq (LocalText 'Выберите операцию.' 'Select an operation.')) "empty selection cannot request cleanup $ru"
    $choice.SelectedIndex = 0
}

function Test-PlanBoundaries([bool]$unsaved) {
    . Initialize-LogicOutput
    $drive = 'R:'
    $plans = @(Get-RecoveryPlans 19045 $true)
    $source = @{}
    $choice.Enabled = $start.Enabled = $true
    function Start-RecoveryStep { throw 'Unexpected servicing command' }
    function Confirm-RecoverySteps($steps,$serviceInfo) { $run.Confirmed = $steps; $run.Preflight = $serviceInfo; $false }
    $admin = $true
    $outputBox.Text = 'Previous report'
    $run.Unsaved = $unsaved
    function Confirm-ReportReplacement { throw 'Unexpected report replacement' }
    foreach ($id in 'repair','sfc','restore','disk','cleanup') {
        $choice.SelectedIndex = [array]::IndexOf($plans.Id, $id)
        $run.Confirmed = $null
        $plan = $plans[$choice.SelectedIndex]
        Start-Selection
        Assert-Check (($id -eq 'disk' -and !$run.Preflight) -or ($id -ne 'disk' -and $run.Preflight -match '(?s)TrustedInstaller.*R:')) "confirmation uses Windows volume only for servicing $id"
        Assert-Check ($start.Enabled -and $run.Confirmed -and ($run.Confirmed -join ',') -ceq ($plan.Steps -join ',') -and
            !$timer.Enabled -and !$run.Operation -and $run.Unsaved -eq $unsaved -and
            $outputBox.Text -ceq 'Previous report') "reject $id before replacing report unsaved=$unsaved"
    }
}

function Test-PlanHelp([bool]$ru) {
    $plans = @(Get-RecoveryPlans 19045 $true)
    $choice = @{}
    $source = @{}
    foreach ($i in 0..($plans.Count-1)) {
        $choice.SelectedIndex = $i
        $helpText = Get-PlanHelp
        if (!$helpText.Contains('%LOCALAPPDATA%\LWGAME\WindowsRecovery\logs')) { throw "Missing fallback log path ($ru)" }
        foreach ($step in $plans[$i].Steps) {
            if ($helpText -notmatch ([regex]::Escape($step) + '\r\n\S')) { throw "Missing help for $step ($ru)" }
        }
        if ($plans[$i].Id -eq 'cleanup') {
            Assert-Check ($helpText -match '30' -and $helpText -match (LocalText 'Часовой' 'one-hour') -and
                $helpText -match (LocalText 'сразу' 'immediately')) "cleanup timing $ru"
        }
    }
}

function Test-LongReport([bool]$ru) {
    $run = @{ Operation='diagnose'; Started=Get-Date; Clock=@{}; Process=@{HasExited=$false}; Steps=$modern[0].Steps; Index=0 }
    $logFolders = @("$fixture.checkpoint")
    $outputBox.Clear()
    try {
        $block = 'x' * 4096
        foreach ($i in 1..4) {
            $run.Clock.Elapsed = [timespan]::FromSeconds($i * 5)
            Add-RecoveryOutput (("part$i $block`n" * 64) + "[=== $i% ===]`n") @{}
            Update-Recovery
        }
        $path = $run.LogPath
        $saved = Get-Content -LiteralPath $path -Raw
        Assert-Check ($saved.Length -gt 1MB -and $saved -match '(?s)part1.*part4' -and !$saved.Contains('4%')) "long report flushes stable text $ru"
        $run.Process = $null
        Complete-Recovery 'done'
        $full = [IO.File]::ReadAllText($path)
        Assert-Check ($full.StartsWith($saved) -and $full.Contains('4%') -and $full.Contains('done') -and
            [regex]::Matches($full, 'part[1-4] ').Count -eq 256) "final append skips already saved text $ru"
    } finally {
        if ($run.Writer) { $run.Writer.Dispose() }
        if ($run.LogPath) { [IO.File]::Delete($run.LogPath) }
        if ([IO.Directory]::Exists($logFolders[0])) { [IO.Directory]::Delete($logFolders[0]) }
        $outputBox.Clear()
    }
    $logFolders = @($fixture)
    $run = @{ Operation='diagnose'; Started=Get-Date; Clock=@{Elapsed=[timespan]'00:00:10'}; Process=@{HasExited=$false} }
    $outputBox.Text = "retained`n"
    $save.Enabled = $false
    Update-Recovery
    $run.Clock.Elapsed = [timespan]'00:00:20'
    Update-Recovery
    Assert-Check ($run.Process -and !$run.Writer -and [regex]::Matches($outputBox.Text,'промежуточный отчёт|interim report').Count -eq 1) "checkpoint failure warns once without abandoning process $ru"
    $run.Process = $null
    Complete-Recovery 'done'
    Assert-Check ($run.Unsaved -and $save.Enabled -and $outputBox.Text -match '(?s)retained.*done') "failed checkpoints allow manual recovery $ru"
}

function Test-TimerTick {
    # Exercise the actual Tick handler with a synthetic running step.
    $run = @{ Process=@{HasExited=$false}; Clock=@{Elapsed=[timespan]'00:01:23'} }
    $elapsed.Text = ''
    $timer.Start()
    try {
        $wait = [Diagnostics.Stopwatch]::StartNew()
        while (!$elapsed.Text -and $wait.ElapsedMilliseconds -lt 3000) {
            [Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 10
        }
        Assert-Check ($timer.Enabled -and $elapsed.Text -eq '00:01:23') 'timer tick updates elapsed label'
    } finally { $timer.Stop() }
}

function Test-ProgressPause([bool]$ru) {
    $run = @{ Title='1/2   dism.exe'; Process=@{HasExited=$false}; Clock=@{Elapsed=[timespan]::Zero} }
    $outputBox.Clear()
    $elapsed.Text = $status.Text = ''
    $progress.Value = 0
    $start.Enabled = $false
    $stop.Enabled = $true
    $pipe = @{Pending=$true}
    Add-RecoveryOutput "[== 80% ==]`r" $pipe
    $normal = '1/2   dism.exe   80%'
    $paused = $normal + (LocalText '   Процесс ещё выполняется. Ждём обновления.' '   The process is still running. Waiting for an update.')
    $run.Clock.Elapsed = [timespan]::FromMilliseconds(29999)
    Update-Recovery
    Assert-Check ($status.Text -eq $normal) "no pause message before 30 seconds $ru"
    $run.Clock.Elapsed = [timespan]::FromSeconds(30)
    Update-Recovery
    Assert-Check ($status.Text -eq $paused) "pause message at 30 seconds $ru"
    $run.Clock.Elapsed = [timespan]::FromSeconds(45)
    Update-Recovery
    Assert-Check ($status.Text -eq $paused -and !$start.Enabled -and $stop.Enabled -and
        $elapsed.Text -eq '00:00:45') "silent step still running $ru"
    $warning = LocalText 'Ошибка 50% файлов' 'Warning: 50% of files'
    Add-RecoveryOutput ($warning + "`n") @{}
    Update-Recovery
    Assert-Check ($progress.Value -eq 80 -and $status.Text -eq $run.StepStatus -and $status.Text -match '80%' -and
        (Get-ReportText).Contains($warning)) "warning resets silence without changing percent $ru"
    $run.Clock.Elapsed = [timespan]::FromSeconds(74)
    Update-Recovery
    Assert-Check ($status.Text -eq $normal) "pause timer restarts after output $ru"
    $run.Clock.Elapsed = [timespan]::FromSeconds(75)
    Update-Recovery
    Assert-Check ($status.Text -eq $paused) "pause message returns after another 30 seconds $ru"
    Add-RecoveryOutput '[== 98,' $pipe
    Add-RecoveryOutput "5% ==]`r" $pipe
    Update-Recovery
    Assert-Check ($progress.Value -eq 98 -and $status.Text -eq '1/2   dism.exe   98,5%') "progress resumes after silence $ru"
    $start.Enabled = $true
    $stop.Enabled = $false
}

function Test-ManualCancel([bool]$existing) {
    $run = @{ Unsaved=$true }
    $path = Join-Path ([IO.Path]::GetTempPath()) ("WR-" + [guid]::NewGuid() + '.txt')
    function New-ReportDialog {
        $d = [pscustomobject]@{FileName=$path}
        Add-Member -InputObject $d ScriptMethod ShowDialog { $run.Asked=$true; 'Cancel' }
        Add-Member -InputObject $d ScriptMethod Dispose {}
        $d
    }
    function Show-ReportError { throw 'Cancel must not report an error' }
    try {
        if ($existing) { [IO.File]::WriteAllText($path,'existing') }
        $outputBox.Text = 'retained'
        Assert-Check (!(Save-ReportAs) -and $run.Asked -and $run.Unsaved -and $outputBox.Text -ceq 'retained' -and
            [IO.File]::Exists($path) -eq $existing -and (!$existing -or [IO.File]::ReadAllText($path) -ceq 'existing')) "manual cancel existing=$existing"
    } finally { [IO.File]::Delete($path) }
}

function Test-ManualDestination([bool]$ru) {
    $run = @{ Unsaved=$true }
    $root = Join-Path ([IO.Path]::GetTempPath()) ('WR-' + [guid]::NewGuid())
    $logFolders = @("$root\absent\logs","$root\Профиль Б\logs")
    $path = Join-Path $logFolders[1] 'Копия 1.txt'
    try {
        $dialog = New-ReportDialog
        try {
            Assert-Check ($dialog.InitialDirectory -eq $logFolders[1] -and $dialog.RestoreDirectory -and
                $dialog.Title -match (LocalText '^Сохранить отчёт' '^Save report') -and
                [IO.Directory]::Exists($dialog.InitialDirectory)) "manual directory uses current local profile $ru"
        } finally { $dialog.Dispose() }
        function New-ReportDialog {
            $d = [pscustomobject]@{FileName=$path}
            Add-Member -InputObject $d ScriptMethod ShowDialog { $run.Answer }
            Add-Member -InputObject $d ScriptMethod Dispose {}
            $d
        }
        $outputBox.Text = 'retained'
        $run.Answer = 'Cancel'
        $save.Enabled = $true
        $form.ActiveControl = $choice
        $save.PerformClick()
        Assert-Check ($form.ActiveControl -eq $save -and $run.Unsaved -and ![IO.File]::Exists($path)) "focus after cancelling save $ru"
        $run.Answer = 'OK'
        function Show-ReportError($message) { $run.Warning = $message }
        $goodPath = $path
        $path = Join-Path $logFolders[0] 'missing.txt'
        $form.ActiveControl = $choice
        $save.PerformClick()
        $path = $goodPath
        Assert-Check ($run.Warning -match (LocalText 'сохранение копии' 'saving copy') -and
            $form.ActiveControl -eq $save -and $run.Unsaved -and $outputBox.Text -eq 'retained') "focus and report after save error $ru"
        foreach ($v in 'first','second') {
            $outputBox.Text = $v
            Assert-Check ((Save-ReportAs) -and !$run.Unsaved -and [IO.File]::ReadAllText($path) -ceq $v -and
                $logLink.Tag -eq $path -and $startTip.GetToolTip($logLink) -eq $path -and
                $logLink.Text -ceq ((LocalText 'Открыть папку с отчётом   Сохранено' 'Open report folder   Saved') + '   Копия 1.txt')) "manual final path and text $v $ru"
        }
    } finally {
        Set-ReportLink $null
        [IO.File]::Delete($path)
        foreach ($dir in $logFolders[1],"$root\Профиль Б",$root) {
            if ([IO.Directory]::Exists($dir)) { [IO.Directory]::Delete($dir) }
        }
    }
}

function Test-LogFallback {
    $run = @{ Started=Get-Date; Operation='health' }
    $root = Join-Path ([IO.Path]::GetTempPath()) ('WR-' + [guid]::NewGuid())
    $logFolders = @("$root\absent\logs","$root\Профиль Б\logs")
    try {
        [void][IO.Directory]::CreateDirectory($root)
        # A removed drive or a path the host cannot represent must not redirect output to Documents.
        $outputBox.Text = 'retained'
        foreach ($blocked in 'Носитель',('x' * 270)) {
            $logFolders[0] = [IO.Path]::Combine($root,$blocked)
            if ($blocked.Length -lt 260) { [IO.File]::WriteAllText($logFolders[0],'unrelated') }
            $saved = $null
            try {
                $saved = Save-RecoveryLog -Final
                Assert-Check ([IO.Path]::GetDirectoryName($saved) -eq $logFolders[1] -and
                    [IO.File]::ReadAllText($saved) -ceq 'retained') "fallback for unavailable or long primary path $($blocked.Length)"
            } finally {
                if ($saved -and [IO.File]::Exists($saved)) { [IO.File]::Delete($saved) }
                if ($blocked.Length -lt 260) { [IO.File]::Delete($logFolders[0]) }
            }
        }
    } finally {
        foreach ($dir in $logFolders[1],"$root\Профиль Б",$root) {
            if ([IO.Directory]::Exists($dir)) { [IO.Directory]::Delete($dir) }
        }
    }
}

function Test-ElapsedTime {
    $elapsed = @{}
    $run = @{ Process=@{ HasExited=$false }; Clock=@{}; Started=Get-Date }
    foreach ($hours in 23,24,25,60,101) {
        $run.Clock.Elapsed = [timespan]::FromHours($hours).Add([timespan]'00:02:03')
        $run.Started = (Get-Date).AddDays(2)
        Update-Recovery
        $forward = $elapsed.Text
        $run.Started = (Get-Date).AddDays(-9)
        Update-Recovery
        Assert-Check ($forward -eq "$($hours):02:03" -and $elapsed.Text -eq $forward) "monotonic timer $hours hours despite wall-clock changes"
    }
}

function Test-Resume {
    $run = @{ Operation='diagnose'; Process=[IO.MemoryStream]::new(); Clock=@{}; Steps=$modern[0].Steps; Index=0; NextSave=5; Saves=0 }
    function Save-RecoveryLog { $run.Saves++ }
    function Start-RecoveryStep { throw 'Unexpected next step' }
    Add-Member -InputObject $run.Process NoteProperty HasExited $false
    Add-Member -InputObject $run.Process NoteProperty ExitCode 87
    $outputBox.Clear()
    $start.Enabled = $false
    $progress.Value = 0
    try {
        Add-RecoveryOutput "[= 42% =]" @{}
        foreach ($seconds in 3600,172800) {
            $run.Clock.Elapsed = [timespan]::FromSeconds($seconds)
            $before = $run.Saves
            Update-Recovery
            Update-Recovery
            Assert-Check ($run.Saves -eq $before + 1 -and $run.Index -eq 0 -and !$start.Enabled -and $progress.Value -eq 42 -and
                $elapsed.Text -eq ('{0:00}:00:00' -f ($seconds / 3600))) "resume after $seconds seconds without duplicate checkpoints or early completion"
        }
        $run.Process.HasExited = $true
        $run.OutputStart = 0
        Update-Recovery
        Assert-Check ($start.Enabled -and !$run.Process -and $outputBox.Text -match 'Exit 87' -and $run.Index -eq 1) 'exit during hibernation is handled once on resume'
    } finally { if ($run.Process) { $run.Process.Dispose() } }
}

function Test-StorageHistory([bool]$ru) {
    $admin = $true
    $run = @{ ReportKind='health'; Detailed=$true }
    $event = @{ ProviderName='Microsoft-Windows-Wininit'; TimeCreated=Get-Date }
    $clean = 'Windows has scanned the file system and found no problems.'
    foreach ($pair in 'CD','DC','CC') {
        $outputBox.Clear()
        $event.Message = "Checking file system on $($pair[0]):`r`nПроверка файловой системы на $($pair[1]):`r`nPRIVATE`r`n$clean"
        Complete-SystemInfo @{DiskTest=$event}
        $expected = if ($pair -eq 'CC') { 'C:.*(Проблем не обнаружено|No problems found)' } else { 'Несколько томов|Multiple volumes' }
        Assert-Check ($outputBox.Text -match $expected -and $outputBox.Text -notmatch 'PRIVATE' -and
            ($pair -eq 'CC' -or $outputBox.Text -notmatch '[CD]:|No problems found|Проблем не обнаружено')) "CHKDSK volume attribution $pair $ru"
    }
    foreach ($denied in $true,$false) {
        $outputBox.Clear()
        Complete-SystemInfo @{DiskTestUnavailable=$denied; Processor=@{Name='Example'}}
        Assert-Check (($outputBox.Text -match 'CHKDSK.*Application') -eq $denied) "unavailable versus empty Application log $ru $denied"
    }
    $outputBox.Clear()
    $storage = @{
        DiskDrive=@(@{DeviceId='1'; Model='Twin'; Size=100GB; BusType=8; HealthStatus=0},@{DeviceId='0'; Model='Twin'; Size=100GB; BusType=8})
        Disks=@(@{Number=0; Model='Twin'; Size=100GB; BusType=8; HealthStatus=2},@{Number=1; Model='Twin'; Size=100GB; BusType=8; HealthStatus=0},
            @{Number=7; Model='Twin'; Size=12GB; BusType=14; HealthStatus=0; LogicalSectorSize=512})
        Partitions=@(@{DiskNumber=1; PartitionNumber=3; MbrType=0xEF; Size=100MB},@{DiskNumber=7; PartitionNumber=2; DriveLetter='V'})
        LogicalDisk=@{DeviceID='V:'; FileSystem='NTFS'; Size=12GB}
    }
    Complete-SystemInfo $storage
    $run.ReportKind = 'info'
    Complete-SystemInfo $storage
    Assert-Check ($outputBox.Text -match '(Диск|Disk) 0 +\| MSFT_Disk: (Неисправен|Unhealthy)' -and
        $outputBox.Text -notmatch '(Диск|Disk) 1.*(Неисправен|Unhealthy)' -and $outputBox.Text -match 'RAID') "RAID twins keep provider warnings on the correct drive $ru"
    Assert-Check ($outputBox.Text -match '(Диск|Disk) 1.*3.*EFI' -and $outputBox.Text -match '(Диск|Disk) 7.*512' -and
        $outputBox.Text -match 'V:.*(Диск|Disk) 7.*2.*NTFS') "letterless EFI and independent virtual volume $ru"
}

function Test-ServicingGuard {
    $root = 'R:\Windows'
    foreach ($path in '%SystemRoot%\servicing\TrustedInstaller.exe','"%windir%\servicing\TrustedInstaller.exe"','R:\Windows\servicing\TrustedInstaller.exe') {
        Assert-Check (Test-InstallerPath $path ExpandString $root) "supported installer path $path"
    }
    foreach ($bad in 'R:\Windows\servicing\TrustedInstaller.exe -other','"R:\Windows\servicing\TrustedInstaller.exe" arg','%TEMP%\TrustedInstaller.exe','R:\Windows\other.exe','') {
        Assert-Check (!(Test-InstallerPath $bad ExpandString $root)) "reject foreign service command $bad"
    }
    Assert-Check (!(Test-InstallerPath '%SystemRoot%\servicing\TrustedInstaller.exe' String $root)) 'literal variables are not an expanded path'
    function Get-InstallerState { $state }
    foreach ($state in 'Ready','Missing','Mismatch','Unknown') {
        foreach ($cmd in 'sfc.exe /verifyonly','dism.exe /Online /Cleanup-Image /CheckHealth') {
            Assert-Check (([bool](Get-ServicingBlock $cmd -BeforeElevation) -eq ($state -in 'Missing','Mismatch')) -and
                ([bool](Get-ServicingBlock $cmd) -eq ($state -ne 'Ready'))) "service state before and after elevation $state $cmd"
        }
        Assert-Check (!(Get-ServicingBlock 'chkdsk.exe R: /scan') -and !(Get-ServicingBlock '')) 'independent actions stay available'
    }
    foreach ($ru in $true,$false) {
        $policy = LocalText 'политика' 'policy'
        $cancel = LocalText 'отменён' 'cancelled'
        Assert-Check ((Get-LaunchFailure ([ComponentModel.Win32Exception]::new(1260)) 'powershell.exe') -match $policy) "policy block $ru"
        Assert-Check ((Get-LaunchFailure ([ComponentModel.Win32Exception]::new(1223)) 'powershell.exe') -match $cancel) "native cancellation $ru"
    }
}

function Test-NextSteps([bool]$ru) {
    function Get-UpdateRestart { $wua }
    function Get-CbsRestart { $pending }
    foreach ($wua in $true,$false,$null) {
        foreach ($pending in $true,$false,$null) {
            $info = Get-RestartInfo
            $expected = if ($true -in $wua,$pending) { $true } elseif ($null -notin $wua,$pending) { $false }
            Assert-Check ($info.Required -eq $expected -and $info.Text -match 'Windows Update.*CBS') "independent restart sources $wua/$pending $ru"
        }
    }
    function Get-CimInstance($ClassName,$Filter) {
        if ($Filter -ne "Name='TrustedInstaller'") { throw 'unexpected service' }
        if (!$sampleMode) { throw 'Denied' }
        @{StartMode=$sampleMode;State='Stopped'}
    }
    function Get-VolumeSample { if ($sampleMode) { @{ Bytes=2GB } } }
    $sampleMode = 'Manual'
    Assert-Check ((Get-ServicingInfo) -match '(?s)(по требованию|on demand).*C:.*2 (ГиБ|GiB)') "stopped on demand and free space $ru"
    $sampleMode = 'Disabled'
    Assert-Check ((Get-ServicingInfo) -match 'отключена|disabled') "disabled service $ru"
    $sampleMode = $null
    Assert-Check ((Get-ServicingInfo) -match '(?s)(неизвестно|unknown).*C:.*(неизвестно|unknown)') "unavailable service and volume $ru"
    $scan = $modern[0].Steps[0]
    $restore = $modern[1].Steps[0]
    foreach ($line in 'Метаданные компонентов повреждены.', 'Component metadata is corrupt.') {
        $state = @{}
        $summary = Get-RecoverySummary 'sfc.exe /verifyonly' $line 0 $null $state
        Assert-Check ($state.State -eq 'metadata' -and $summary -match 'DISM') "metadata warning $ru"
    }
    foreach ($code in 3017,3018) {
        $state = @{}
        $message = Get-RecoverySummary $restore 'The restore operation completed successfully.' $code 'sfc.exe /scannow' $state
        Assert-Check ($state.State -eq 'restart' -and $message.Contains("$code") -and $message -match 'откат|roll' -and $message -match 'пропущен|skipped') "rollback $code $ru"
    }
    $state = @{}
    [void](Get-RecoverySummary $scan "3018`nNo component store corruption detected." 0 $null $state)
    Assert-Check ($state.State -eq 'clean') 'numbers in output are not exit codes'
    Assert-Check ((Get-RestartNotice $null) -match 'неизвестно|unknown' -and (Get-RestartNotice $false) -ne (Get-RestartNotice $true)) "three WUA states $ru"
    Assert-Check ((Get-SourceNotice $restore) -match 'политик|polic' -and (Get-SourceNotice "$restore /Source:WIM:R:\test.wim:1 /LimitAccess") -match '/LimitAccess' -and !(Get-SourceNotice $scan)) "repair source rules $ru"
    foreach ($case in @(
        @('diagnose','clean','found','repair'), @('diagnose','repairable','clean','repair'),
        @('diagnose','broken','found','details'), @('diagnose','unknown','clean',$null),
        @('repair','restored','fixed','diagnose'), @('repair','unknown','clean',$null),
        @('sfc','partial','partial','details'), @('verify','metadata','metadata','scan'),
        @('restore','source','source','wim'), @('repair','restored','restart',$null))) {
        $advice = Get-NextAction $case[0] $case[1] $case[2] $false $false
        Assert-Check ($advice.Target -eq $case[3] -and $advice.Text -notmatch '«Далее»|\bNext\b') "report advice without Next $case $ru"
    }
    $clean = Get-NextAction diagnose clean clean $false $false
    Assert-Check (!$clean.Target -and $clean.Text -match 'perfmon /rel' -and $clean.Text -notmatch 'KB|Далее|Next') "clean diagnosis has no update prompt $ru"
    Assert-Check (!(Get-NextAction repair restored fixed $true $false).Target) 'restart defers verification'
    $run = @{Title='dism.exe'; Clock=@{Elapsed=[timespan]::Zero}; Process=@{ HasExited=$false }}
    $outputBox.Clear()
    Add-RecoveryOutput '[===100%===]' @{}
    $run.Clock.Elapsed = [timespan]::FromSeconds(12)
    Update-Recovery
    Assert-Check ($status.Text -match '100%.*(завершения|completion).*12' -and !$run.Index) "100 percent still running $ru"
    $display = $status.Text
    $run.Clock.Elapsed = [timespan]::FromSeconds(13)
    Update-Recovery
    Assert-Check ($status.Text -ceq $display) "no repeated wait announcement each second $ru"
    Add-RecoveryOutput '[===10%===]' @{}
    Update-Recovery
    Assert-Check ($null -eq $run.AtHundred -and $status.Text -match '10%') 'new progress cycle'
    foreach ($pipe in 'Out','Err') {
        $run.Process.HasExited = $true
        $run[$pipe] = @{Pending=@{IsCompleted=$false}}
        Update-Recovery
        Assert-Check ($status.Text -match 'читаем вывод|reading output' -and !$run.Index) "await late $pipe $ru"
        $run[$pipe] = $null
    }
}

function Test-GuidedResult([bool]$ru) {
    $admin = $true
    $realStartStep = ${function:Start-RecoveryStep}
    $run = @{}
    $state = 'Ready'
    function Get-InstallerState { $state }
    function Confirm-RecoverySteps { $true }
    function Save-RecoveryLog { $run.Report = Get-ReportText; 'mock.txt' }
    function Start-RecoveryStep { $run.Calls++ }
    $choice.SelectedIndex = 1
    $source.Tag = $null
    Start-Selection
    Set-SyntheticOutput 'The restore operation completed successfully.' 0
    Set-SyntheticOutput 'Windows Resource Protection found corrupt files and successfully repaired them.' 0
    Assert-Check ($form.Controls.Text -notcontains (LocalText 'Далее' 'Next') -and $save.Enabled -and $run.Report -match (LocalText 'контрольную' 'verification')) "offer verification without Next $ru"
    Assert-WindowLayout $form "follow-up $ru"
    Assert-Check ($status.AccessibilityObject.Value -match 'Windows Update' -and $status.SelectionStart -eq $status.TextLength) "restart notice follows both results $ru"
    $choice.SelectedIndex = 0
    Assert-Check ($choice.SelectedIndex -eq 0 -and $run.Calls -eq 2 -and $status.Text.Contains($plans[1].Name)) "select only and identify original result $ru"
    Start-Selection
    Set-SyntheticOutput 'No component store corruption detected.' 0
    Set-SyntheticOutput 'Windows Resource Protection did not find any integrity violations.' 0
    Assert-Check ($run.Control -and !$run.Unsaved -and $run.Report -match (LocalText 'Предыдущее восстановление' 'Previous repair') -and
        $run.Report -match 'perfmon /rel' -and $run.Report -notmatch '«Далее»|\bNext\b') "manual control distinct from repair $ru"
    Start-Selection
    Set-SyntheticOutput 'No component store corruption detected.' 0
    Set-SyntheticOutput 'Windows Resource Protection did not find any integrity violations.' 0
    Assert-Check (!$run.Control -and $save.Enabled -and $run.Report -match 'perfmon /rel') "ordinary clean diagnosis ends with a savable report $ru"
    $choice.SelectedIndex = 1
    Start-Selection
    Set-SyntheticOutput '[==100%==]' 1 'Error: 0x800F081F'
    Update-Selection
    Assert-Check ($run.Action.Target -eq 'wim' -and $run.Report -match '0x800F081F' -and !$run.ServiceLock) "late source error stops queue $ru"
    Assert-Check ($source.Enabled -and !$timer.Enabled) 'source can be changed without starting repair'
    $choice.SelectedIndex = 0
    $state = 'Mismatch'
    $before = Get-ReportText
    Start-Selection
    Assert-Check (!$run.ServiceLock -and !$timer.Enabled -and $status.Text -match 'TrustedInstaller' -and $before -ceq (Get-ReportText)) 'unsafe service does not replace report'
    $state = 'Ready'
    Start-Selection
    $run.Index = 1
    $state = 'Unknown'
    $system = $fixture
    & $realStartStep
    Assert-Check (!$run.ServiceLock -and !$timer.Enabled -and $run.Report -match 'TrustedInstaller') 'service changed between steps'
    $before = Get-ReportText
    Update-Recovery
    Assert-Check ((Get-ReportText) -ceq $before) 'late timer callback ignored'
    $state = 'Ready'
    function Test-ExternalServicing { $other }
    $other = $false
    Start-Selection
    $run.Index = 1
    $other = $true
    & $realStartStep
    Assert-Check (!$timer.Enabled -and !$run.ServiceLock -and $run.Report -match (LocalText 'идёт обслуживание' 'already in progress')) 'external operation between steps'
    $other = $false
    Start-Selection
    Assert-Check ($timer.Enabled -and $run.ServiceLock) 'retry after other process exits'
    Complete-Recovery 'done'
}

function Test-AdminSession {
    $admin = $true
    $Task = ''
    $run = @{}
    $caption = $start.Text
    function Start-Process { throw 'Unexpected elevation' }
    function Start-RecoveryStep { $run.Launched = $run.Operation }
    function Save-RecoveryLog { 'mock.txt' }
    foreach ($id in 'diagnose','analyze','verify') {
        if ($id -eq 'analyze') { $Task = 'diagnose' }
        $choice.SelectedIndex = [array]::IndexOf($plans.Id, $id)
        $run.Stop = $true
        Start-Selection
        Assert-Check (!$run.Elevating -and !$form.IsDisposed -and $form.Enabled) "already elevated without task or UAC stays in same window $id"
        Assert-Check ($run.Launched -eq $id -and !$choice.Enabled -and $timer.Enabled -and !$run.Stop -and
            $run.ServiceLock -and $run.Clock.IsRunning) "elevated operation $id starts locked with a new timer"
        Complete-Recovery 'Test result'
        Update-Selection
        Assert-Check (!$run.ServiceLock -and $choice.Enabled -and $start.Enabled -and $start.Text -eq $caption -and $save.Enabled -and $outputBox.Text.Contains('Test result')) "ready after operation $id"
    }
}

function Test-SystemInfo([int]$index) {
    $admin = $false
    $run = @{}
    function Start-Process { throw 'Unexpected elevation' }
    function Start-RecoveryStep { throw 'Unexpected command' }
    function Save-RecoveryLog { $run.Automatic = Get-ReportText; 'C:\PRIVATE\mock.txt' }
    function Get-HardwareData {
        param([bool]$isAdmin, $data, $isHealth, $detailed)
        if (!$PSBoundParameters.ContainsKey('isAdmin') -or $isAdmin) { throw 'Expected an unprivileged query' }
        @{
            OperatingSystem = @{ OSArchitecture = '64-bit'; InstallDate = [datetime]'2024-04-25'; OSLanguage = 1049; LastBootUpTime = (Get-Date).AddHours(-49); TotalVisibleMemorySize = 16MB; FreePhysicalMemory = 4MB; NumberOfProcesses = 135; SystemDrive = 'C:' }
            RunningServices = 81
            UpdateRestart = $false
            Hotfixes = foreach ($n in 1..6) { [pscustomobject]@{ HotFixID = "KB100$n"; InstalledOn = ([datetime]'2025-01-01').AddDays($n) } }
            Battery = @{ Charge = 0.75; AC = 0; Seconds = 3650 }
            Sound = $(if ($detailed -and !$isHealth) { @{ Name = 'Test audio' } })
            BIOSOwner = 'PRIVATE'
            ComputerName = 'PRIVATE'
            UserName = 'PRIVATE'
            UpdateFailures = @{ Date=[datetime]'2025-01-02'; KB='KB987'; Code='0x80000001'; Title='PRIVATE' }
            LastUpdate = $(if ($isHealth) { [datetime]'2025-01-03' })
            DeviceProblems = @{ PNPClass = 'MEDIA'; Description = 'PRIVATE'; ConfigManagerErrorCode = 28; DeviceID = 'PRIVATE' }
            TimeZone = 'UTC+03:00'
            PowerPlan = 'PRIVATE plan'
            Network = @(
                @{ InterfaceDescription = 'Wireless'; MediaConnectState = 1; ReceiveLinkSpeed = 288000000; TransmitLinkSpeed = 216000000; PermanentAddress = 'PRIVATE' }
                @{ InterfaceDescription = 'Ethernet'; MediaConnectState = 2; ReceiveLinkSpeed = 1000000000; TransmitLinkSpeed = 0 }
            )
            Firmware = 2
            SecureBoot = 0
            ComputerSystem = @{ Manufacturer = 'Test'; Model = 'PC'; TotalPhysicalMemory = 15GB; AutomaticManagedPagefile = $false }
            PageFiles = @(@{ Name = 'C:\PRIVATE\pagefile.sys'; AllocatedBaseSize = 4096; CurrentUsage = 0; PeakUsage = 96 }, @{ Name = 'D:\pagefile.sys'; AllocatedBaseSize = 512 })
            Monitors = @(@{ Name = 'Panel'; Width = 2560; Height = 1440; Frequency = 144; Primary = $true }, @{ Width = 1920; Height = 1080; Frequency = 1; Primary = $false })
            Processor = @{ Name = 'Test CPU              '; NumberOfCores = 4; NumberOfLogicalProcessors = 8; L2CacheSize = 6144; L3CacheSize = 32768; SocketDesignation = 'AM5'; MaxClockSpeed = 4500; VirtualizationFirmwareEnabled = $false }
            PhysicalMemory = foreach ($slot in 'A2','B2') {
                [pscustomobject]@{ Capacity = 8GB; DeviceLocator = $slot; SMBIOSMemoryType = 34; ConfiguredClockSpeed = 5200; Manufacturer = 'Vendor'; PartNumber = '  Model X '; FormFactor = 12; ConfiguredVoltage = 1100 }
            }
            PhysicalMemoryArray = [pscustomobject]@{ MemoryDevices = 4; MaxCapacityEx = 64MB }
            BaseBoard = @{ Manufacturer = 'Test'; Product = 'Board'; SerialNumber = 'PRIVATE' }
            BIOS = @{ Manufacturer = 'Vendor'; SMBIOSBIOSVersion = 'v1'; ReleaseDate = [datetime]'2024-02-01' }
            VideoController = @(@{ Name = 'GPU1'; DriverVersion = '2.5'; DriverDate = [datetime]'2025-01-02' }, @{ Name = 'GPU2' })
            DiskDrive = @(
                @{ DeviceId = '0'; Model = 'First'; MediaType = 4; BusType = 17; Size = 512GB; HealthStatus = 0; FirmwareVersion = 'V8'; FriendlyName = 'PRIVATE' }
                @{ DeviceId = '1'; Model = 'Second'; MediaType = 3; BusType = 11; Size = 1TB; HealthStatus = 1 }
                @{ DeviceId = '2'; Model = 'Stick'; BusType = 7; Size = 8GB; HealthStatus = 5 }
            )
            Disks = @(
                @{ Number = 1; Model = 'Second'; BusType = 11; Size = 1TB; PartitionStyle = 1 }
                @{ Number = 0; Model = 'First'; BusType = 17; Size = 512GB; PartitionStyle = 2 }
                @{ Number = 2; Model = 'Stick'; BusType = 7; Size = 16GB; PartitionStyle = 2 }
            )
            Partitions = @(@{ DiskNumber = 1; PartitionNumber = 1; DriveLetter = 'D' }, @{ DiskNumber = 0; PartitionNumber = 3; DriveLetter = [char]'C' })
            LogicalDisk = @(@{ DeviceID = 'C:'; FileSystem = 'NTFS'; VolumeName = 'PRIVATE'; Size = 100GB; FreeSpace = 0 }, @{ DeviceID = 'D:'; Size = 50GB; FreeSpace = 8GB })
        }
    }
    if (!$Gui) {
        Test-ReportContents
        return
    }
    $choice.SelectedIndex = 2
    if ($index -eq 2) {
        Assert-Check ($choice.Text -eq (LocalText 'Информация о системе' 'System information') -and (Get-PlanHelp).Contains('CIM/WMI') -and !$source.Visible -and $preview.Text.Contains('BIOS')) 'information preview and help'
        Assert-Check ($detailBox.Visible -and !$detailBox.Checked) 'reports start in standard mode'
    }
    $ru = $true
    $choice.SelectedIndex = $index
    foreach ($detailed in $false,$true) {
        $detailBox.Checked = $detailed
        Start-Selection
        Assert-Check ($timer.Enabled -and !$detailBox.Enabled -and !$choice.Enabled -and !$start.Enabled -and $stop.Enabled -and $stop.Text -match 'Остановить') 'background report can be stopped'
        Assert-Check (!$logLink.Visible -and !$logLink.Tag) 'no stale link while collecting'
        $wait = [Diagnostics.Stopwatch]::StartNew()
        while ($timer.Enabled -and $wait.Elapsed.TotalSeconds -lt 10) {
            Update-Recovery
            Start-Sleep -Milliseconds 20
        }
        Assert-Check (!$run.Worker -and !$timer.Enabled -and $save.Enabled -and $start.Enabled -and $choice.Enabled -and $detailBox.Enabled -and $status.Text -match 'собраны') 'report finished and unlocked form'
        Assert-Check ($logLink.Visible -and $logLink.Text.EndsWith('logs\mock.txt') -and
            $logLink.Text.Substring($logLink.LinkArea.Start, $logLink.LinkArea.Length) -eq 'Открыть папку с отчётом') 'explicit open folder action'
        $expected = if ($index -eq 2) { 'Test CPU' } else { 'Обнаруженные проблемы' }
        Assert-Check ($outputBox.Text.Contains($expected) -and $run.Automatic -ceq (Get-ReportText) -and $status.Text -notmatch 'PRIVATE' -and $outputBox.Text -notmatch 'PRIVATE|mock.txt|WIM' -and
            $outputBox.Text.Contains($detailBox.Text) -eq $detailed) "same private report in both exports $index $detailed"
    }
    if ($index -eq 3) {
        Assert-Check (!$outputBox.WordWrap -and $outputBox.ScrollBars -eq 'Both' -and $outputBox.Text.Contains('Процессов: 135 | Запущено служб: 81')) 'system counts and unwrapped tables'
    }
    $detailBox.Checked = $false
    $choice.SelectedIndex = 0
}

function Test-ReportContents {
    $ru = $true
    $reports = @{}
    foreach ($index in 2,3) {
        foreach ($detailed in $false,$true) {
            $kind = if ($index -eq 2) { 'info' } else { 'health' }
            $run = @{ ReportKind=$kind; Detailed=$detailed }
            $outputBox.Clear()
            Complete-SystemInfo (Get-HardwareData $false @{} ($kind -eq 'health') $detailed)
            $reports["$index-$detailed"] = $outputBox.Text
        }
    }
    $info = $reports['2-False']
    $health = $reports['3-False']
    foreach ($detail in $false,$true) {
        $inventory = $reports["2-$detail"]
        $state = $reports["3-$detail"]
        foreach ($model in 'Test PC','Test Board','Vendor v1','Test CPU','DDR5','GPU1','Panel','Wireless','First','NTFS') {
            Assert-Check ($inventory.Contains($model)) "configuration includes $model detailed=$detail"
        }
        Assert-Check ($state -match 'Занято: 12' -and $state -match 'MEDIA' -and
            $state -notmatch 'Test CPU|Заряд:|Second|NTFS|Файл подкачки|Служебные разделы') "health excludes inventory detailed=$detail"
    }
    Assert-Check ($info -match '(?s)Test CPU \| ядер 4, потоков 8\nКэш L2: 6 МиБ \| Кэш L3: 32 МиБ.*Максимум по данным BIOS: 64 ГиБ.*1[.,]1 В' -and
        $info -match 'Предупреждение' -and $info -notmatch 'Проблемы|Обнаруженные|С ошибками|Код 28|Служб:|KB100|Заряд:|Файл подкачки|SO-DIMM|Test audio|Приём:|Прошивка:') 'standard configuration with caches, memory limit and voltage'
    Assert-Check ($health -match 'Обнаруженные проблемы' -and $health -match 'Последняя успешная установка' -and
        $health -notmatch 'KB987|Файл подкачки|Test Board|GPU1|DDR5|Panel|Wireless|Прошивка:') 'standard health excludes inventory and historical failures'
    Assert-Check ($reports['3-True'] -match 'KB987' -and $reports['3-True'] -notmatch 'Test Board|GPU1|DDR5|Panel|Wireless|Прошивка:' -and
        $reports['2-True'] -match 'Файл подкачки' -and $reports['2-True'] -match 'Заряд: 75%' -and
        $reports['2-True'] -notmatch 'KB987|Обнаруженные проблемы|Код 28') 'details remain separate'
    $report = $reports['2-True'] + $reports['3-True']
    Assert-Check ($report -match '(?s)\[Обнаруженные проблемы\]\nУстройства +\| С ошибками: 1\nДрайверы +\| Устройств без драйвера: 1\nДиск 1 +\| Предупреждение\n\n\[Windows\]') 'current issues are aligned and precede Windows'
    Assert-Check ($report -match '(?s)не запрашивает перезагрузку.*KB1006.*KB1002' -and !$report.Contains('KB1001')) 'update restart status and five newest dated fixes'
    Assert-Check ($report -match 'Заряд: 75%\nПитание от аккумулятора\nОсталось примерно 61 мин' -and $report.Contains('Test audio') -and $report.Contains('MEDIA | Код 28 | Драйвер не установлен')) 'battery, sound and device errors'
    Assert-Check ($report.Contains('4500 МГц | Сокет: AM5 | Виртуализация в BIOS: отключена') -and $report.Contains('SO-DIMM | Vendor | Model X')) 'processor and memory details'
    Assert-Check ($report.Contains("Дата установки: $(([datetime]'2024-04-25').ToString('d'))") -and $report -match '(?s)Язык Windows: .+ \(ru-RU\).*Часовой пояс: UTC\+03:00.*Схема электропитания: Пользовательская') 'Windows install date, language, time zone and power plan'
    Assert-Check ($report -match 'Wireless \| Подключён \| Приём: 288 Мбит/с \| Передача: 216 Мбит/с\nEthernet \| Нет связи \| - +\| -\n') 'link speeds only for connected adapters'
    Assert-Check ($report.Contains('Занято: 12 ГиБ (75%) | Свободно: 4 ГиБ') -and $report -notmatch 'Точек восстановления') 'visible memory usage without privileged data'
    Assert-Check ($report -match '(?s)Автоматическое управление: отключено.*C: \| Размер: 4096 МиБ \| Занято: 0 МиБ \| Пик: 96 МиБ.*D: \| Размер: 512 МиБ +\| - +\| -') 'multiple page files and zero usage'
    Assert-Check ($report -match 'Panel \| 2560 x 1440 \| 144 Гц \| Основной\n- +\| 1920 x 1080 \| - +\| -\n') 'primary monitor, resolution and unspecified refresh rate'
    Assert-Check ($report -match '(?s)Разрядность: 64-bit.*Последняя загрузка: .+Время работы: 2 д 01:.*Test PC.*Test Board.*BIOS: Vendor v1.*Режим загрузки: UEFI.*Secure Boot: отключена') 'Windows, uptime, firmware and explicit disabled state'
    Assert-Check ($report -match '(?s)Установлено: 16 ГиБ.*занято 2, свободно 2.*A2 \| 8 ГиБ \| DDR5 \| 5200 МТ/с.*B2 \| 8 ГиБ') 'installed memory, slots and modules'
    Assert-Check ($report.Contains(([datetime]'2024-02-01').ToString('d')) -and $report.Contains("GPU1 | Драйвер: 2.5 | $(([datetime]'2025-01-02').ToString('d'))") -and $report.Contains("GPU2 | -            | -`n")) 'BIOS and driver dates'
    Assert-Check ($reports['2-True'] -match 'Диск 0 \| First  \| SSD \| NVMe \| 512 ГиБ  \| GPT \| Исправен +\| Прошивка: V8\nДиск 1 \| Second \| HDD \| SATA \| 1024 ГиБ \| MBR \| Предупреждение \| -\n- +\| Stick  \| -   \| USB  \| 8 ГиБ +\| - +\| - +\| -\n') 'reordered drives with health and firmware together'
    Assert-Check ($report.Contains("C: | Диск 0 | Раздел 3 | NTFS | Всего: 100 ГиБ | Свободно: 0 ГиБ (0%)  | Windows`nD: | Диск 1 | Раздел 1 | -    | Всего: 50 ГиБ  | Свободно: 8 ГиБ (16%) | -") -and !$report.Contains('mock.txt') -and $report -notmatch 'PRIVATE|WIM') 'aligned volumes, confirmed partition and Windows drive, no identifiers'
}

function Show-BothReports($data) {
    foreach ($kind in 'info','health') {
        $run.ReportKind = $kind
        Complete-SystemInfo $data
    }
}

function Test-HardwareReport {
    $run = @{Detailed=$true}
    $admin = $false
    $ru = $false
    $outputBox.Clear()
    Show-BothReports @{
        DiskDrive = @{ Model = 'Test'; HealthStatus = 2; PartitionStyle = 1 }
        Network = @{ InterfaceDescription = 'LAN'; MediaConnectState = 1; ReceiveLinkSpeed = [uint64]::MaxValue; TransmitLinkSpeed = 0 }
        OperatingSystem = @{ OSLanguage = -1 }
    }
    Assert-Check ($outputBox.Text.Contains('Test | MBR | Unhealthy') -and $outputBox.Text.Contains('LAN | Connected') -and $outputBox.Text -notmatch 'Mbps|Windows language:|Power plan:') 'native disk fields, invalid language and unknown speeds'
    $outputBox.Clear()
    $latest = [datetime]'2026-02-14T12:30:00'
    Show-BothReports @{
        Processor = @{ LoadPercentage=0; Architecture=9; VMMonitorModeExtensions=$true }
        ComputerSystem = @{ HypervisorPresent=$true }
        BIOS = @{ SMBIOSMajorVersion=3; SMBIOSMinorVersion=0 }
        BaseBoard = @{ Version='rev2' }
        PhysicalMemory = @{ Capacity=8GB; Speed=5600; ConfiguredVoltage=1100 }
        PhysicalMemoryArray = @{ MaxCapacityEx=64MB; MemoryDevices=2 }
        Sound = @{ Name='Audio'; PNPDeviceID='PRIVATE1' }
        Network = @{ InterfaceDescription='NIC'; PNPDeviceID='PRIVATE2' }
        Drivers = @{ PRIVATE2=@{ Manufacturer='NetVendor'; DriverVersion='2.3'; DriverDate=$latest }; PRIVATE1=@{ DriverVersion='1.2'; DriverDate=$latest } }
        Monitors = @{ Name='Panel'; Year=2021; Port=5; WidthCm=[byte]53; HeightCm=[byte]30 }
        Battery = @{ Packs=@(@{ Design=50000; Full=40000; Cycles=70 },@{ Design=0; Full=0; Cycles=0 }) }
        Sleep = "The following sleep states are available on this system:`n    Standby (S3)`n    Hibernate`n    Fast Startup`n`nUnavailable:`n    Standby (S1)"
        FastBoot = 0
        License = 1
        Boot = @{ Date=$latest; Milliseconds=24000 }
        Crash = @{ DebugInfoType=3; AutoReboot=$false }
        UpdateFailures = @{ KB='KB999'; Date=$latest; Code='0x80000001' }
        LogicalDisk = @(@{ DeviceID='C:'; DriveType=3; Size=100GB; FreeSpace=10GB },@{ DeviceID='F:'; DriveType=2; Size=1GB; FreeSpace=0 })
        DeviceProblems = @{ PNPClass='USB'; Description='PRIVATE'; ConfigManagerErrorCode=22 }
    }
    $report = $outputBox.Text
    Assert-Check ($report -notmatch 'Detected issues|PRIVATE|S1' -and $report.Contains('KB999 | 0x80000001')) 'no warning at ten percent, removable media, historical failure or disabled device'
    Assert-Check ($report -match '(?s)Activated.*Hypervisor running.*Memory dump: small.*Automatic restart disabled.*Sleep states: S3.*Hibernation available.*Fast startup disabled' -and $report -match '24 s') 'Windows, crash settings and available sleep states'
    Assert-Check ($report -match '(?s)rev2.*SMBIOS: 3.0.*Load: 0%.*x64.*Virtualization supported.*64 GiB.*Rated: 5600 MT/s.*1[.,]1 V') 'hardware details with zero CPU load'
    Assert-Check ($report -match '(?s)50000 mWh.*40000 mWh.*20%.*Cycles: 70.*Audio \| Driver: 1\.2.*HDMI \| 53 x 30 cm \(~24″\) \| 2021.*NIC \| NetVendor \| Driver: 2\.3') 'battery wear, matched drivers, monitor dimensions and connection'
    $run.ReportKind = 'info'
    $outputBox.Clear()
    Complete-SystemInfo @{ ComputerSystem = @{ TotalPhysicalMemory = 15GB }; Firmware = 1; DiskDrive = @{ Model = 'External'; MediaType = 0; BusType = 7 } }
    Assert-Check ($outputBox.Text -match '(?s)Boot mode: Legacy BIOS.*Usable by Windows: 15 GiB.*External \| USB\n' -and $outputBox.Text -notmatch 'unavailable|Secure Boot|SSD|HDD|\[Processor\]|\[Local volumes\]') 'omit unavailable fields and sections without guessing disk or boot status'
    $outputBox.Clear()
    Complete-SystemInfo @{ SecureBoot = 1; PhysicalMemory = [pscustomobject]@{ Capacity = 4GB; MemoryType = 24 }; DiskDrive = @{ Model = 'Basic'; Size = 64GB } }
    Assert-Check ($outputBox.Text -match '(?s)Secure Boot: enabled.*4 GiB \| DDR3.*Basic \| 64 GiB' -and $outputBox.Text -notmatch 'Slots:|Boot mode:') 'enabled Secure Boot and legacy hardware fields'
    $outputBox.Clear()
    Complete-SystemInfo @{ PhysicalMemory = @(@{ Capacity = 8GB }, @{ DeviceLocator = 'A2'; SMBIOSMemoryType = 34 }); Processor = @{ NumberOfCores = 4 } }
    Assert-Check ($outputBox.Text.Contains('cores 4') -and $outputBox.Text.Contains("`n-  | 8 GiB | -`nA2 | -     | DDR5`n") -and $outputBox.Text -notmatch 'Installed:|threads|Slots:') 'partial memory rows align with dashes without implying a total'
    $outputBox.Clear()
    Complete-SystemInfo @{}
    Assert-Check ($status.Text -match 'Could not read system information' -and $outputBox.Text -notmatch '\[') 'no hardware data'
    foreach ($kind in 'info','health') {
        $run.ReportKind = $kind
        $outputBox.Clear()
        Complete-SystemInfo @{
            Processor = @{ Name='PRIVATE@localhost' }
            DiskDrive = @{Model='C:\PRIVATE'; FriendlyName='PRIVATE'; Size=16GB}
            ComputerSystem = @{ Model='192.0.2.10'; Manufacturer='00:11:22:33:44:55' }
            VideoController = @{ Name='S-1-5-18'; DriverVersion='PRIVATE' }
            Network = @{InterfaceDescription='PRIVATE\Adapter'}
            Monitors = @{Name='00000000-0000-0000-0000-000000000001'; Width=1280; Height=720}
            LogicalDisk = @{DeviceID='PRIVATE'; FileSystem='NTFS'}
            PowerPlan = '381b4222-f694-41f0-9685-ff5bb260df2e'
        }
        Assert-Check ($outputBox.Text -notmatch 'PRIVATE|381b4222|00000000-|S-1-|00:11:|192\.0\.2' -and
            ($outputBox.Text -match 'Balanced') -eq ($kind -eq 'info')) "no identifying device strings $kind"
    }
}

function Test-HealthReport {
    $run = @{Detailed=$true}
    $admin = $false
    $ru = $false
    $latest = [datetime]'2026-02-14T12:30:00'
    $outputBox.Clear()
    $points = @(
        @{ CreationTime = [Management.ManagementDateTimeConverter]::ToDmtfDateTime($latest) }
        @{ CreationTime = [Management.ManagementDateTimeConverter]::ToDmtfDateTime($latest.AddDays(-1)) }
    )
    $ssd = @{ DeviceId = '0'; Model = 'SSD1'; MediaType = 4 }
    $sample = @{
        RestorePoints = $points
        OperatingSystem = @{ TotalVisibleMemorySize = 4MB; FreePhysicalMemory = 0 }
        Tpm = @{ TpmPresent = $true; TpmReady = $false }
        TpmVersion = '2.0, 0, 1'
        WinRE = "Windows RE status: Enabled`r`nWindows RE location: \\?\GLOBALROOT\device\harddisk1\partition4\Recovery\WindowsRE"
        Encryption = @(@{ Drive = 'C:'; Protection = 0; Conversion = 1; Key = 'PRIVATE' }, @{ Drive = 'D:'; Protection = 2 })
        DiskDrive = $ssd
        Reliability = @{ Disk = $ssd; Stats = @{ Temperature = 32; Wear = 0; PowerOnHours = 70; ReadErrorsTotal = 0; WriteErrorsTotal = 4 } }
        MemoryTest = @{ Id = 1202; TimeCreated = $latest }
        DiskTest = @{ ProviderName = 'Wininit'; TimeCreated = $latest; Message = "Checking file system on C:`nPRIVATE`nWindows has made corrections to the file system." }
        UnexpectedShutdowns = 0
        BugChecks = 1
        Whea = 3
        LastCrash = $latest
        StopCode = '0x0000007E'
        Services = @{ Name='BITS'; State='Stopped'; StartMode='Manual' }
        Dirty = @{ DeviceID='C:'; VolumeDirty=$true }
        Volumes = @(@{ DeviceID='PRIVATE1'; DriveLetter='C:' }, @{ DeviceID='PRIVATE2'; FreeSpace=110MB })
        Shadows = @{ Volume=@{ DeviceID='PRIVATE1' }; DiffVolume=@{ DeviceID='PRIVATE1' }; UsedSpace=1GB; MaxSpace=5GB }
        Disks = @{ Number=1; Size=100GB; AllocatedSize=90GB; LogicalSectorSize=512; PhysicalSectorSize=4096 }
        Partitions = @{ DiskNumber=1; PartitionNumber=4; Size=900MB; AccessPaths=@('PRIVATE2'); GptType='{de94bba4-06d1-4d40-a16a-bfd50179d6ac}' }
    }
    $sample.Reliability.Stats.ReadErrorsCorrected = 0
    $sample.Reliability.Stats.ReadErrorsUncorrected = 4
    Show-BothReports $sample
    Assert-Check ($outputBox.Text.Contains('In use: 4 GiB (100%) | Free: 0 GiB') -and $outputBox.Text -notmatch 'System Restore|WinRE|TPM|BitLocker|checks|Stability|statistics|PRIVATE|Detected issues|BITS|Dirty|Shadow|WHEA|Stop code|Uncorrected') 'ordinary report hides all privileged fields even if provided'
    $admin = $true
    $outputBox.Clear()
    Show-BothReports $sample
    $report = $outputBox.Text
    Assert-Check ($report.Contains('TPM 2.0 | Not ready') -and $report.Contains('C: | Encrypted | Protection off') -and $report.Contains('Encryption and protection unknown') -and $report.Contains("WinRE: enabled`nDisk 1 | Partition 4") -and $report -notmatch 'PRIVATE|GLOBALROOT|\bD:') 'admin firmware, encryption distinct from protection, registered WinRE location only'
    Assert-Check ($report.Contains('SSD1 | 32 °C | Wear: 0% | Power-on: 70 h | Read errors: 0 | Write errors: 4')) 'drive statistics including zeros'
    Assert-Check ($report -match '(?s)Logical: 512 B.*Physical: 4096 B.*Unallocated: 10 GiB.*Recovery \| 900 MiB.*Corrected: 0.*Uncorrected: 4.*Detected issues.*Dirty bit set') 'disk geometry, special partition, dirty bit and separate error counts'
    Assert-Check ($report -match '(?s)BITS \| Stopped \| Manual.*C: \| Used: 1 GiB \| Limit: 5 GiB.*Partition size: 900 MiB \| Free: 110 MiB.*WHEA-Logger events: 3.*Stop code: 0x0000007E') 'service state, shadow space, exact WinRE match, WHEA and stop code'
    Assert-Check ($report -match 'Windows Memory Diagnostic .+ Hardware errors detected\nCHKDSK \(Wininit\) .+ C: \| Errors corrected' -and $report.Contains("Unexpected shutdowns: 0`nBlue screens (bug checks): 1")) 'previous checks and logged crash counts'
    Assert-Check ($outputBox.Text.Contains('Restore points: 2') -and $outputBox.Text.Contains("Latest restore point: $($latest.ToString('g'))")) 'admin sees count and newest restore point'
    $outputBox.Clear()
    Complete-SystemInfo @{ RestorePoints = @() }
    Assert-Check ($outputBox.Text.Contains('Restore points: 0') -and !$outputBox.Text.Contains('Latest restore point')) 'empty restore point list'
    $outputBox.Clear()
    $run.ReportKind = 'info'
    Complete-SystemInfo @{ ComputerSystem = @{ AutomaticManagedPagefile = $true } }
    Assert-Check ($outputBox.Text.Contains('Automatic management: enabled') -and !$outputBox.Text.Contains('System Restore')) 'inaccessible restore points do not imply zero'
    $ru = $true
    $outputBox.Clear()
    Show-BothReports @{
        UpdateRestart=$true
        LogicalDisk=@{ DeviceID='D:'; DriveType=3; Size=100GB; FreeSpace=9GB }
        Sleep="В данной системе доступны следующие состояния спящего режима:`n    Ждущий режим (S3)`n`nНедоступны:`n    Гибернация"
        WinRE="Windows RE status: Disabled`nWindows RE status: Enabled"
    }
    Assert-Check ($outputBox.Text -match '(?s)Режимы сна: S3.*Гибернация недоступна.*Обнаруженные проблемы.*Требуется перезагрузка.*Том D: +\| Свободно: 9 ГиБ \(9%\)' -and $outputBox.Text -match 'WinRE: конфликт' -and $outputBox.Text -notmatch 'WinRE: (включена|отключена)') 'low disk, restart and conflicting WinRE statuses'
    $outputBox.Clear()
    Show-BothReports @{
        WinRE = "Состояние среды восстановления Windows: Disabled`nРасположение образа для восстановления: \\?\GLOBALROOT\device\harddisk0\partition8"
        MemoryTest = @{ Id = 1103; TimeCreated = $latest }
        DiskTest = @{ ProviderName = 'Chkdsk'; TimeCreated = $latest; Message = 'PRIVATE' }
        Tpm = @{ TpmPresent = $false }
        Battery = @{ Charge = 2.55; AC = 1; Seconds = -1 }
        LogicalDisk = @{ DeviceID = 'E:'; FileSystem = 'NTFS' }
        Partitions = @(@{ DiskNumber = 1; DriveLetter = 'E' }, @{ DiskNumber = 2; DriveLetter = 'E' })
    }
    Assert-Check ($outputBox.Text -match '(?s)TPM: не обнаружен.*Питание от сети.*E: \| NTFS.*WinRE: отключена.*Проверка отменена\nCHKDSK \(Chkdsk\) +\| [^\n]+ \| -\n' -and $outputBox.Text -notmatch 'Диск |Раздел |PRIVATE|Стабильность|Заряд:|Осталось') 'ambiguous drive, missing counters, unrelated recovery image and unknown event do not imply a result'
}

function Test-ReportFiles {
    $run = @{}
    # The GUI group exercises the actual link and click handler separately.
    function Set-ReportLink($path) { $run.Linked = $path }
    $folder = Join-Path ([IO.Path]::GetTempPath()) ('PRIVATE [1] & ' + [guid]::NewGuid())
    $manual = Join-Path $folder 'manual.txt'
    $logFolders = @($folder)
    try {
        $sample = @{
            Processor = @(@{Name='Example'},@{Name='PRIVATE fe80::1%12'},@{Name='PRIVATE ::1'},@{Name='PRIVATE 0011.2233.4455'},
                @{Name='PRIVATE 00 11 22 33 44 55'},@{Name='PRIVATE 001122334455'},@{Name='PRIVATE PCI\VEN_1234'})
            DiskDrive = @{ Model='PRIVATE 2001:db8::1'; Size=32GB; FirmwareVersion='PRIVATE 00-11-22-33-44-55' }
            PageFiles = @{Name='C:\PRIVATE\pagefile.sys'; AllocatedBaseSize=1024}
            DeviceProblems = @{PNPClass='PRIVATE fe80::1'; ConfigManagerErrorCode=28}
        }
        foreach ($kind in 'info','health') {
            foreach ($detail in $false,$true) {
                if ($detail) { $logFolders = @($manual,$folder) } else { $logFolders = @($folder) }
                $run = @{ Operation=$kind; ReportKind=$kind; Started=Get-Date; Detailed=$detail }
                $outputBox.Text = $kind
                Complete-SystemInfo $sample
                Write-ReportFile $manual
                $auto = [IO.File]::ReadAllText($run.LogPath)
                Assert-Check ($run.Linked -eq $run.LogPath -and !$run.Unsaved -and
                    $auto -ceq [IO.File]::ReadAllText($manual) -and $auto -ceq (Get-ReportText) -and
                    ($auto -match 'Example') -eq ($kind -eq 'info') -and $auto -match 'Example|28' -and $auto -notmatch 'PRIVATE') "matching private TXT $kind detailed=$detail"
                [IO.File]::Delete($run.LogPath)
            }
        }
        $logFolders = @($manual)
        $run = @{ Operation='health'; ReportKind='health'; Started=Get-Date }
        $outputBox.Text = 'Example'
        Complete-SystemInfo @{ Processor=@{Name='Example'} }
        Assert-Check ($run.Unsaved -and !$run.Linked -and (Get-ReportText) -notmatch 'PRIVATE' -and
            $status.Text -match 'Save the report manually') 'failed log path stays outside report'
    } finally {
        if ($run.LogPath) { [IO.File]::Delete($run.LogPath) }
        [IO.File]::Delete($manual)
        if ([IO.Directory]::Exists($folder)) { [IO.Directory]::Delete($folder) }
    }
}

function Test-ReportLinks {
    $run = @{}
    $initial = $outputBox.Text
    $choice.SelectedIndex = 2
    Assert-Check ($outputBox.Text -match 'Здесь появится отчёт|The report for' -and !$logLink.Tag) 'information hint before first report'
    $choice.SelectedIndex = 0
    Assert-Check ($initial -and $outputBox.Text -eq $initial) 'command hint restored before starting'
    $outputBox.Text = 'Existing report'
    $choice.SelectedIndex = 3
    Assert-Check ($outputBox.Text -eq 'Existing report') 'only the initial hint can be replaced'
    $launch = @{}
    function Start-Process($FilePath, $ArgumentList, $Verb) {
        if ($launch.Deny) { throw 'Explorer blocked' }
        $launch.Program = $FilePath
        $launch.Arguments = $ArgumentList
        $launch.Verb = $Verb
    }
    $folder = Join-Path ([IO.Path]::GetTempPath()) ('PRIVATE [1] & ' + [guid]::NewGuid())
    $blocked = Join-Path $folder 'blocked'
    try {
        [void][IO.Directory]::CreateDirectory($folder)
        [IO.File]::WriteAllText($blocked,'blocked')
        $logFolders = @($folder)
        $run = @{ Operation='diagnose'; Started=Get-Date }
        $outputBox.Text = 'Progress'
        Save-InterimReport -Checkpoint
        $status.Text = '37%'
        Assert-Check ($logLink.Visible -and $logLink.Tag -eq $run.LogPath -and $logLink.Text -match 'Writing|Идёт запись') 'first checkpoint survives status changes'
        Complete-Recovery 'done'
        $choice.SelectedIndex = 2
        Assert-Check ($logLink.Visible -and $logLink.Tag -eq $run.LogPath -and $logLink.Text -notmatch 'Writing|Идёт запись') 'servicing report stays linked across selection'
        [IO.File]::Delete($run.LogPath)
        $long = Join-Path $folder (('long ' * 30) + 'report.txt')
        Set-ReportLink $long 'Saved' -Manual
        Assert-Check ($logLink.Text.EndsWith('report.txt') -and $logLink.Text.Contains('...') -and $startTip.GetToolTip($logLink) -eq $long) 'long report keeps full tooltip and extension'
        $result = $status.Text
        Set-ReportLink (Join-Path $folder 'missing\file.txt') 'Saved' -Manual
        ([Windows.Forms.IButtonControl]$logLink).PerformClick()
        Assert-Check ($status.Text -eq $result -and $logLink.Text -match 'недоступна|unavailable' -and $save.Enabled) 'missing folder keeps result and save action'
        foreach ($fallback in $false,$true) {
            $logFolders = @($folder)
            if ($fallback) { $logFolders = @($blocked,$folder) }
            $run = @{ Operation='health'; ReportKind='health'; Started=Get-Date }
            $outputBox.Text = 'Example'
            Complete-SystemInfo @{ DeviceProblems=@{PNPClass='Example';ConfigManagerErrorCode=28} }
            $launch.Clear()
            $launch.Deny = $true
            $result = $status.Text
            $linkText = $logLink.Text
            $form.ActiveControl = $status
            [void]$form.SelectNextControl($status,$true,$true,$true,$true)
            Assert-Check ($form.ActiveControl -eq $logLink -and $logLink.TabStop) 'report folder reachable via Tab'
            ([Windows.Forms.IButtonControl]$logLink).PerformClick()
            Assert-Check ($logLink.Text -match 'Проводник|Explorer' -and $status.Text -eq $result -and $save.Enabled) 'Explorer refusal keeps result and export'
            $launch.Clear()
            ([Windows.Forms.IButtonControl]$logLink).PerformClick()
            Assert-Check ($logLink.Text -eq $linkText) 'retry restores file label'
            Assert-Check ($launch.Program -eq (Join-Path $env:windir 'explorer.exe') -and !$launch.Verb -and
                $launch.Arguments -eq ('/select,"{0}"' -f $run.LogPath) -and $logLink.Text -notmatch 'PRIVATE' -and
                $logLink.Text.Contains('%LOCALAPPDATA%') -eq $fallback) "select exact automatic report fallback=$fallback"
            [IO.File]::Delete($run.LogPath)
            $launch.Clear()
            ([Windows.Forms.IButtonControl]$logLink).PerformClick()
            Assert-Check ($launch.Arguments -eq ('"{0}"' -f $folder)) "open folder when report was removed fallback=$fallback"
        }
        $logFolders = @($blocked)
        $run = @{ Operation='health'; ReportKind='health'; Started=Get-Date }
        $outputBox.Text = 'Example'
        Complete-SystemInfo @{ Processor=@{Name='Example'} }
        Assert-Check (!$logLink.Visible -and !$logLink.Tag) 'failed write leaves no report link'
    } finally {
        if ($run.LogPath) { [IO.File]::Delete($run.LogPath) }
        [IO.File]::Delete($blocked)
        if ([IO.Directory]::Exists($folder)) { [IO.Directory]::Delete($folder) }
    }
}

function Get-SampleHardware($case) {
    $probe = @{}
    function Get-CimInstance($Query) {
        switch -Wildcard ($Query) {
            '*FROM Win32_Processor' { @{Name='Test CPU'} }
            '*FROM Win32_PnPSignedDriver*' {
                @{ DeviceID='NET1'; InfName='same.inf'; Manufacturer='Vendor A'; DriverVersion='1.0' }
                @{ DeviceID='NET2'; InfName='same.inf'; Manufacturer='Vendor B'; DriverVersion='2.0' }
                @{ DeviceID='NET3'; DriverVersion='3.1' }
                @{ DeviceID='net3'; DriverVersion='3.2' }
                @{ DeviceID='NET3'; DriverVersion='3.3' }
                @{ DeviceID='NET4'; DriverVersion='4..1' }
            }
            '*FROM MSFT_NetAdapter*' {
                foreach ($id in 4,3,2,1) { @{ InterfaceDescription="Adapter$id"; PNPDeviceID="net$id" } }
            }
            '*FROM Win32_BaseBoard' {
                if ($case -eq 'denied') { throw [InvalidOperationException]::new('PRIVATE', [UnauthorizedAccessException]::new()) }
                if ($case -eq 'offline') { Write-Error 'PRIVATE' -Category ResourceUnavailable -ErrorAction Stop }
                if ($case -eq 'query') { throw 'PRIVATE' }
                if ($case -eq 'mixed') { Write-Error 'PRIVATE' -Category PermissionDenied -ErrorAction Stop }
            }
            '*FROM Win32_VideoController' { if ($case -eq 'mixed') { Write-Error 'PRIVATE' -Category ResourceUnavailable -ErrorAction Stop } }
        }
    }
    function Get-WinEvent($FilterHashtable,$MaxEvents) {
        if ($FilterHashtable.Id -eq 4502 -and $FilterHashtable.ProviderName -eq 'Microsoft-Windows-WinREAgent' -and $FilterHashtable.LogName -eq 'System') {
            if ($case -eq 'recovery-denied') { throw [UnauthorizedAccessException]::new('PRIVATE') }
            $msg = switch ($case) {
                'recovery-ru' { 'Сбой обслуживания Windows RE.' }
                'recovery-message' { 'PRIVATE' }
                default { 'Windows Recovery Environment servicing failed.' }
            }
            $item = [pscustomobject]@{TimeCreated=[datetime]'2026-01-03'; Message=$msg}
            Add-Member -InputObject $item ScriptMethod ToXml {
                $phase = if ($case -eq 'recovery-other') { 1 } else { 2 }
                $field = "<Data Name='ErrorPhase'>$phase</Data>"
                if ($case -eq 'recovery-duplicate') { $field += $field }
                "<Event><EventData>$field</EventData></Event>"
            }
            return $item
        }
        if ($FilterHashtable.ProviderName -eq 'Microsoft-Windows-MemoryDiagnostics-Results') {
            if ($case -eq 'memory-denied') { throw [UnauthorizedAccessException]::new('PRIVATE') }
            if ($case -eq 'memory-empty') { return }
            $id = [int]($case -replace '^memory-','')
            if ($id -in $FilterHashtable.Id -and $MaxEvents -eq 1) {
                return [pscustomobject]@{ Id=$id; TimeCreated=[datetime]'2026-03-01'; Message='PRIVATE' }
            }
        }
        if ($FilterHashtable.Id -ne 100 -or $MaxEvents -ne 1) { throw 'Unexpected event query' }
        if ($case -eq 'denied') { throw [UnauthorizedAccessException]::new('PRIVATE') }
        if ($case -eq 'offline') { return }
        $event = [pscustomobject]@{ TimeCreated=[datetime]'2026-01-02' }
        Add-Member -InputObject $event ScriptMethod ToXml {
            $fields = '<Data Name="BootTime">23500</Data>'
            if ($case -eq 'query') { $fields = '' }
            if ($case -eq 'duplicate') { $fields += '<Data Name="BootTime">32000</Data>' }
            if ($case -eq 'overflow') { $fields = '<Data Name="BootTime">99999999999999999999999</Data>' }
            if ($case -eq 'mixed') { $fields = '<Data Name="BootTime">-200</Data>' }
            '<Event><EventData><Data Name="BootPostBootTime">4000</Data>' + $fields + '</EventData></Event>'
        }
        $event
    }
    function Get-ItemProperty {}
    function Add-Type { throw 'No hardware probe' }
    function New-Object($TypeName,$ComObject) {
        if ($ComObject -eq 'Microsoft.Update.Session') {
            $session = [pscustomobject]@{}
            Add-Member -InputObject $session ScriptMethod CreateUpdateSearcher { $this }
            Add-Member -InputObject $session ScriptMethod GetTotalHistoryCount { if ($case -eq 'history') { 101 } elseif ($case -eq 'updates') { 8 } else { 3 } }
            Add-Member -InputObject $session ScriptMethod QueryHistory {
                if ($case -eq 'bad-properties') {
                    $date = [datetime]'2026-01-01'
                    $unknown = [pscustomobject]@{UpdateID='PRIVATE'}
                    Add-Member -InputObject $unknown ScriptProperty RevisionNumber { throw 'PRIVATE' }
                    @{Operation=1; ResultCode=4; UpdateIdentity=$unknown; Title='KB501'; Date=$date; HResult=-1}
                    $entry = [pscustomobject]@{Operation=1; ResultCode=4; Title='KB501'; Date=$date; UpdateIdentity=@{UpdateID='B';RevisionNumber=1}}
                    Add-Member -InputObject $entry ScriptProperty HResult { throw 'PRIVATE' }
                    $entry
                    @{Operation=1; ResultCode=4; UpdateIdentity=@{UpdateID='B';RevisionNumber=2}; Date=$date; HResult=7}
                    @{Operation=1; ResultCode=4; UpdateIdentity=@{UpdateID='B';RevisionNumber=1}; Title='KBOLD'; Date=$date; HResult=8}
                    @{Operation=1; ResultCode=4; Title='KB503'; HResult=9}
                    @{Operation=1; ResultCode=4; Title='KB504'; Date=$date; HResult=''}
                    @{Operation=1; ResultCode=4; Title='KB505'; Date=$date; HResult=10}
                    return
                }
                if ($case -eq 'partial-update') {
                    $date = [datetime]'2026-02-04'
                    @{ Operation=1; ResultCode=4; Title='KB101'; Date=$date; HResult=-1 }
                    @{ Operation=1; ResultCode=4; Title='KB102'; Date=$date; HResult='PRIVATE' }
                    @{ Operation=1; ResultCode=4; Title='KB103'; HResult=3; UpdateIdentity=@{UpdateID='X'; RevisionNumber=1} }
                    @{ Operation=1; ResultCode=4; Title='KB103'; Date=$date; HResult=4; UpdateIdentity=@{UpdateID='X'; RevisionNumber=1} }
                    @{ Operation=1; ResultCode=4; Title='KB104'; Date=$date; HResult=5 }
                    return
                }
                if ($case -eq 'updates') {
                    $date = [datetime]'2026-01-03'
                    @{Operation=2; ResultCode=2; Date=$date; Title='KB500'}
                    @{Operation=1; ResultCode=5; Date=$date; Title='KB501'}
                    @{Operation=1; ResultCode=4; Date=$date; Title='KB501'; HResult=1}
                    @{Operation=1; ResultCode=3; Date=$date; Title='KB502'}
                    @{Operation=1; ResultCode=2; Date=$date; Title='KB500'; UpdateIdentity=@{UpdateID='PRIVATE'}}
                    @{Operation=1; ResultCode=4; Date=$date; Title='PRIVATE'; HResult=-1; UpdateIdentity=@{UpdateID='PRIVATE'}}
                    @{Operation=1; ResultCode=4; Date=$date; Title='KB503'; HResult=3; UpdateIdentity=@{RevisionNumber=5}}
                    @{Operation=1; ResultCode=4; Date=$date; Title='KB504'}
                    return
                }
                if ($case -eq 'history') {
                    $probe.Range = $args -join ','
                    foreach ($rev in 2,2,1) {
                        $result = if (!$probe.First) { 2 } else { 4 }
                        $probe.First = $true
                        @{ Operation=1; ResultCode=$result; UpdateIdentity=@{ UpdateID='PRIVATE'; RevisionNumber=$rev }
                           Title='KB333'; Date=[datetime]'2026-01-03'; HResult=$rev }
                    }
                    foreach ($n in 1..5) { @{ Operation=1; ResultCode=4; Date=[datetime]'2026-01-02'; Title="KB40$n"; HResult=$n } }
                    return
                }
                @{ Operation=1; ResultCode=2; Date=[datetime]'2026-01-03'; Title='PRIVATE KB111'; UpdateIdentity=@{ UpdateID='same'; RevisionNumber=1 } }
                @{ Operation=1; ResultCode=4; Date=[datetime]'2026-01-02'; Title='PRIVATE KB111'; HResult=2; UpdateIdentity=@{ UpdateID='same'; RevisionNumber=1 } }
                @{ Operation=1; ResultCode=4; Date=[datetime]'2026-01-01'; Title='PRIVATE KB222'; HResult=1 }
            }
            return $session
        }
        if ($TypeName -ne 'Diagnostics.Process') { throw 'No COM provider' }
        $p = [pscustomobject]@{ StartInfo=[Diagnostics.ProcessStartInfo]::new() }
        Add-Member -InputObject $p ScriptMethod Start { $probe.Tool = $this.StartInfo.FileName; $false }
        Add-Member -InputObject $p ScriptMethod Dispose {}
        $p
    }
    if ($case -like 'memory-*' -or $case -like 'recovery-*') { return Get-HardwareData $true @{} $true $true $system }
    if ($case -in 'updates','superseded','partial-update','bad-properties') { return Get-HardwareData $false @{} $true $true $system }
    # Limit inventory to the providers under test. No screens, battery or firmware.
    $sample = @{}
    Read-LWInventory $sample $false $false $true @('Windows','Processor','Network','Motherboard','Graphics') $system
    $health = Get-HardwareData $false @{} $true $true $system
    if ($health.Network) { throw 'Report queries overlap' }
    if ($probe.Tool -ne "$system\powercfg.exe") { throw 'Report worker bypassed native system directory' }
    if ($case -eq 'history') {
        if ($probe.Range -ne '0,100' -or ($health.UpdateFailures.KB -join ',') -ne 'KB333,KB401,KB402,KB403,KB404' -or
            $health.UpdateFailures[0].Code -ne '0x00000001') { throw 'Update identity, revision or history limits' }
        $sample.UpdateFailures = $health.UpdateFailures
    }
    $sample.Boot = $health.Boot
    $sample.BootUnavailable = $health.BootUnavailable
    [pscustomobject]$sample | Select-Object Processor,Network,Drivers,Boot,BootUnavailable,CimDenied,CimFailed,CimUnavailable,UpdateFailures
}

function Test-InfoQueries {
    $health = Get-SampleHardware superseded
    Assert-Check ($health.LastUpdate -eq [datetime]'2026-01-03' -and @($health.UpdateFailures).Count -eq 1 -and
        $health.UpdateFailures.KB -eq 'KB222' -and $health.UpdateFailures.Code -eq '0x00000001') 'later successful KB supersedes previous failure'
    $data = Get-SampleHardware overflow
    Assert-Check (!$data.BootUnavailable -and !$data.Boot) 'invalid duration is not a denied event log'
    $data = Get-SampleHardware mixed
    Assert-Check ($data.CimDenied -and $data.CimUnavailable -and !$data.CimFailed) 'independent CIM errors coexist'
}

function Test-InfoSources([bool]$ru) {
    $admin = $false
    $run = @{}
    foreach ($case in 'valid','denied','offline','query','duplicate','mixed','overflow','history') {
        $data = Get-SampleHardware $case
        $outputBox.Clear()
        foreach ($kind in 'info','health') {
            $run.ReportKind = $kind
            $run.Detailed = $true
            Complete-SystemInfo $data
        }
        $report = $outputBox.Text
        Assert-Check ($report -match 'Test CPU' -and $report -notmatch 'PRIVATE|Microsoft Store|NET[123]|same\.inf' -and
            ($report -match 'Recorded boot|Загрузка по журналу') -eq ($case -in 'valid','history')) "optional boot event $case $ru"
        switch ($case) {
            valid {
                $run = @{ReportKind='info'; Detailed=$false}
                $outputBox.Clear()
                Complete-SystemInfo $data
                Assert-Check ($outputBox.Text -match 'Adapter1.*Vendor A' -and $outputBox.Text -match 'Adapter2.*Vendor B' -and
                    $outputBox.Text -notmatch 'Driver:|Драйвер:|Adapter3.*Vendor') "standard report matches adapter vendors $ru"
                Assert-Check ($report -match '23[.,]5 [сs]' -and $report -notmatch 'Detected issues|Обнаруженные проблемы') "boot duration without diagnosis $ru"
                Assert-Check ($report -match 'Adapter1.*Vendor A.*1\.0' -and $report -match 'Adapter2.*Vendor B.*2\.0' -and
                    $report -match 'Adapter3' -and $report -notmatch 'Adapter3.*3\.[123]|4\.\.1') "driver identity and ambiguous versions $ru"
            }
            history { Assert-Check ($report -match 'KB333' -and $report -notmatch 'KB405') "report respects revision and history limits $ru" }
            denied { Assert-Check ($data.CimDenied -and !$data.CimFailed -and $report -match 'журнал загрузки недоступен|boot log is unavailable') "denied CIM and event log $ru" }
            offline { Assert-Check ($data.CimUnavailable -and !$data.CimFailed -and $report -match 'источник.*CIM/WMI|CIM/WMI providers') "unavailable CIM provider $ru" }
            query { Assert-Check ($data.CimFailed -and !$data.CimDenied -and $report -match 'запросов CIM/WMI|CIM/WMI queries') "failed CIM query $ru" }
        }
    }
}

function Test-HealthHistory([bool]$ru) {
    $admin = $false
    $run = @{ReportKind='health'; Detailed=$true}
    $outputBox.Clear()
    $bad = Get-SampleHardware bad-properties
    $run.Copy = @{}
    Complete-SystemInfo $bad
    $text = Get-ReportText
    Assert-Check ($bad.UpdatePartial -and $run.Copy.Incomplete -and $run.Copy.History -match '   5$' -and
        ($run.Copy.History -join '') -notmatch 'KB|0x|PRIVATE' -and $text -match '(?s)KB501.*0xFFFFFFFF.*KB501.*0x00000007.*KB503.*KB504' -and
        $text -notmatch 'PRIVATE|0x00000008|KB505|0x00000000') "unreadable WUA properties keep five latest failures and count only in copy $ru"
    $run = @{ReportKind='health'; Detailed=$true}
    $outputBox.Clear()
    $partial = Get-SampleHardware partial-update
    Complete-SystemInfo $partial
    $report = Get-ReportText
    Assert-Check ($partial.UpdatePartial -and $report -match (LocalText 'история обновлений неполная' 'update history is incomplete') -and
        $report -match '(?s)KB101.*0xFFFFFFFF.*KB102.*(Дата неизвестна|Unknown date).*KB103.*0x00000003.*KB104.*0x00000005' -and
        $report -notmatch 'PRIVATE|0x00000004') "one malformed update keeps valid rows and latest attempt $ru"
    $run = @{ReportKind='health'; Detailed=$true}
    $outputBox.Clear()
    $data = Get-SampleHardware updates
    $data.UpdateFailures += @(@{KB='KB505'; Date=[datetime]'2026-01-04'; Code='0x80073712'})
    Complete-SystemInfo $data
    Assert-Check ($outputBox.Text -match '0x80073712.*(при обновлении|during update)') "update history identifies store error $ru"
    Assert-Check ($outputBox.Text -match '100 (событий|events)' -and $outputBox.Text -notmatch '«История…»|See History') "update summary without a history link $ru"
    Assert-Check ($data.LastUpdate -eq [datetime]'2026-01-03' -and $outputBox.Text -match '0xFFFFFFFF' -and
        $outputBox.Text -match 'KB503' -and $outputBox.Text -match 'KB504' -and $outputBox.Text -match 'KB501' -and $outputBox.Text -notmatch 'PRIVATE|KB50[02]|0x00000000') "uninstall, canceled installation, missing KB, code and incomplete revision $ru"
    $admin = $true
    foreach ($case in 'recovery-ru','recovery-en','recovery-other','recovery-message','recovery-duplicate','recovery-denied') {
        $eventData = Get-SampleHardware $case
        Assert-Check ([bool]$eventData.WinREFailure -eq ($case -in 'recovery-ru','recovery-en')) "WinRE servicing event $case $ru"
        if ($case -eq 'recovery-denied') { Assert-Check ($eventData.Sources['WinREAgent 4502'] -eq 'Denied') "WinRE event permission $ru" }
    }
    $path = 'Windows RE location: \\?\GLOBALROOT\device\harddisk1\partition4\Recovery\WindowsRE'
    foreach ($state in '', $path, 'Windows RE status: Unbekannt', "Windows RE status: Enabled`n$path`n$path") {
        $outputBox.Clear()
        Complete-SystemInfo @{WinRE=$state}
        Assert-Check ($outputBox.Text -match 'недоступны|unavailable|неизвестно|unknown|Несколько путей|Multiple WinRE' -and $outputBox.Text -notmatch 'Partition 4|Раздел 4') "WinRE path and status ambiguity $ru"
    }
    $outputBox.Clear()
    Complete-SystemInfo @{
        WinRE="Windows RE status: Enabled`n$path"
        WinREFailure=[datetime]'2026-01-03'
        Partitions=@{DiskNumber=1;PartitionNumber=4;AccessPaths=@('A','B');Size=900MB}
        Volumes=@(@{DeviceID='A';FreeSpace=20MB},@{DeviceID='B';FreeSpace=21MB})
        UpdateFailures=@{ Date=[datetime]'2026-01-03'; Code='0x80070643' }
    }
    Assert-Check ($outputBox.Text -match '4502, ErrorPhase 2' -and $outputBox.Text -match '0x80070643.*(причина|cause)' -and $outputBox.Text -match 'Свободное место неизвестно|Free space unknown') "possible WinRE failure and ambiguous space $ru"
    $expected = @{
        '1101'='Ошибок не обнаружено|No errors detected'; '1201'='Ошибок не обнаружено|No errors detected'
        '1102'='аппаратные ошибки|Hardware errors detected'; '1202'='аппаратные ошибки|Hardware errors detected'
        '1103'='Проверка отменена|Test canceled'; '1104'='Проверка не завершена|Test incomplete'
        '2001'='нет результата проверки|No test result'; 'denied'='Журнал System недоступен|System log unavailable'
        'empty'='Нет записей о проверке|No test events'
    }
    foreach ($id in $expected.Keys) {
        $outputBox.Clear()
        Complete-SystemInfo (Get-SampleHardware "memory-$id")
        Assert-Check ($outputBox.Text -match $expected[$id] -and $outputBox.Text -notmatch 'PRIVATE' -and
            ($id -in 'empty','denied' -or $outputBox.Text.Contains(([datetime]'2026-03-01').ToString('g')))) "memory history $id $ru"
    }
}

function Test-HardwareLimits([bool]$ru) {
    $admin = $true
    $run = @{Detailed=$true}
    $disk = @{Model='Sample'; DeviceId='1'; Size=-1GB; MediaType=4}
    $sample = @{
        Processor=@{Name='Example'; NumberOfCores=-1; MaxClockSpeed=-10; LoadPercentage=101; L2CacheSize=-2048}
        PhysicalMemory=@{DeviceLocator='DIMM'; Capacity=-1GB; Speed=65535}
        OperatingSystem=@{TotalVisibleMemorySize=8MB; FreePhysicalMemory=9MB}
        DiskDrive=$disk; Disks=@{Number=1; Size=1GB; AllocatedSize=-1GB; PhysicalSectorSize=-4096}
        Battery=@{Charge=1.5; Packs=@{Design=0; Full=-1}}
        Monitors=@{Name='Panel'; Width=0; Height=1080; Frequency=-60}
        PageFiles=@{AllocatedBaseSize=-10; CurrentUsage=-5; PeakUsage=-2}
        Shadows=@{UsedSpace=-2GB; MaxSpace=-3GB}
        Reliability=@{Disk=$disk; Stats=@{Wear=-1; Temperature=255; ReadErrorsTotal=-3; WriteErrorsTotal=0}}
        LogicalDisk=@(@{DeviceID='D:';DriveType=3;Size=3GB;FreeSpace=-1GB},@{DeviceID='E:';DriveType=3;Size=3GB;FreeSpace=4GB})
    }
    foreach ($kind in 'info','health') {
        $run.ReportKind = $kind
        $outputBox.Clear()
        Complete-SystemInfo $sample
        Assert-Check (($outputBox.Text -match 'Example') -eq ($kind -eq 'info') -and $outputBox.Text -notmatch '-\d|65535|101%|150%|255 °C|0 x 1080|4 (GiB|ГиБ)|Свободно:|Free:|Обнаруженные проблемы|Detected issues|Не распределено|Unallocated') "omit impossible hardware measurements $kind $ru"
        Assert-Check (($outputBox.Text -match 'Ошибки записи: 0|Write errors: 0') -eq ($kind -eq 'info')) "zero error counter only in configuration $kind $ru"
    }
}

function Test-PartialInfo([bool]$ru) {
    $run = @{}
    $admin = $false
    $partial = LocalText 'Неполный отчёт' 'Incomplete report'
    foreach ($kind in 'info','health') {
        foreach ($detail in $false,$true) {
            $run = @{ReportKind=$kind; Detailed=$detail}
            $data = @{ TimeZone='UTC'; Processor=@{Name='Visible CPU'} }
            Set-SourceState $data 'Win32_Processor' $data.Processor
            Set-SourceState $data 'Win32_Battery' @()
            try { throw [UnauthorizedAccessException]::new('PRIVATE') } catch { Set-SourceState $data 'Win32_BIOS' $null $_ }
            try { throw 'PRIVATE' } catch { Set-SourceState $data 'Win32_BaseBoard' $null $_ }
            $outputBox.Clear()
            Complete-SystemInfo $data
            $report = Get-ReportText
            Assert-Check ($report -match '(?s)Win32_BIOS.*Win32_BaseBoard' -and
                ($report -match 'Win32_Battery') -eq ($detail -or $kind -eq 'health') -and
                ($report -match 'Win32_Processor') -eq ($detail -or $kind -eq 'health') -and
                $report -notmatch 'PRIVATE' -and $status.Text -match $partial) "query outcomes $kind $detail $ru"
        }
    }
    $run = @{}
    $outputBox.Clear()
    Complete-SystemInfo @{ TimeZone='UTC'; Sleep='The following sleep states are available on this system:' }
    Assert-Check ($status.Text -match $partial -and $outputBox.Text -match 'UTC' -and
        $outputBox.Text -notmatch 'Hibernate|Hibernation|Fast startup|Гибернация|Быстрый запуск') "partial powercfg and timezone only $ru"
    foreach ($flag in 'CimFailed','CimDenied','EventsUnavailable') {
        $data = @{ Processor=@{Name='Example CPU'} }
        $data[$flag] = $true
        $outputBox.Clear()
        Complete-SystemInfo $data
        Assert-Check ($status.Text -match $partial -and $outputBox.Text -match 'Example CPU' -and $outputBox.Text -notmatch 'PRIVATE') "one unavailable source $ru $flag"
    }
    $run.ReportKind = 'info'
    $run.Detailed = $true
    foreach ($states in @(
        "The following sleep states are available on this system:`n  Standby (S3)`nThe following sleep states are not available on this system:`n  Hibernate`n  Fast Startup"
        "В данной системе доступны следующие состояния спящего режима:`r`n  Ждущий режим (S3)`r`nВ данной системе недоступны следующие состояния спящего режима:`r`n  Гибернация`r`n  Быстрый запуск"
    )) {
        $outputBox.Clear()
        Complete-SystemInfo @{Sleep=$states; FastBoot=1}
        Assert-Check ($outputBox.Text -match 'S3' -and $outputBox.Text -match 'Hibernation unavailable|Гибернация недоступна' -and
            $outputBox.Text -match 'Fast startup unavailable|Быстрый запуск недоступен') "unavailable power states without a blank separator $ru"
    }
    $run.ReportKind = 'health'
    foreach ($delta in -1,0,1) {
        $outputBox.Clear()
        Complete-SystemInfo @{ LogicalDisk=@{DeviceID='D:';DriveType=3;Size=100GB;FreeSpace=(10GB+$delta)} }
        Assert-Check (($outputBox.Text -match '<10%') -eq ($delta -lt 0) -and ($outputBox.Text -match 'Том D:|Volume D:') -eq ($delta -lt 0)) "10 percent boundary $ru $delta"
    }
    foreach ($health in 0,2) {
        $outputBox.Clear()
        Complete-SystemInfo @{
            DiskDrive=@{DeviceId='0';Model='Test';Size=100GB;BusType=17;HealthStatus=$health}
            Disks=@{Number=0;Model='Test';Size=100GB;BusType=17;HealthStatus=(2-$health)}
        }
        Assert-Check ($outputBox.Text -match '(?s)(Detected issues|Обнаруженные проблемы).*MSFT_PhysicalDisk: .*MSFT_Disk: ') "storage providers disagree $ru $health"
    }
    $admin = $true
    $outputBox.Clear()
    Complete-SystemInfo @{
        WinRE="Windows RE status: Enabled`r`nWindows RE location: \\?\GLOBALROOT\device\harddisk1\partition4`r`n"
        Partitions=@{DiskNumber=1; PartitionNumber=4; Size=900MB; AccessPaths=@('PRIVATE1')}
        Volumes=@(@{DeviceID='PRIVATE2'; DriveLetter='C:'; FreeSpace=800MB},@{DeviceID='PRIVATE1'; DriveLetter='R:'; FreeSpace=110MB})
    }
    Assert-Check ($outputBox.Text -match '(Disk|Диск) 1.*(Partition|Раздел) 4' -and $outputBox.Text -match '110 ' -and
        $outputBox.Text -notmatch '800 |PRIVATE') "WinRE partition with CRLF and reassigned drive letters $ru"
    foreach ($storage in 'D:','-') {
        $outputBox.Clear()
        Complete-SystemInfo @{
            Volumes=@(@{DeviceID='PRIVATE1'; DriveLetter='C:'},@{DeviceID='PRIVATE2'; DriveLetter=$storage})
            Shadows=@{Volume=@{DeviceID='PRIVATE1'}; DiffVolume=@{DeviceID='PRIVATE2'}; UsedSpace=25GB}
        }
        Assert-Check ($outputBox.Text -match "C: \| (Хранилище|Storage): $storage \| .*25 " -and $outputBox.Text -notmatch 'PRIVATE') "shadow storage destination $ru $storage"
    }
}

function Test-CollectionStop([bool]$ru) {
    $run = @{}
    $admin = $false
    function Start-Process { throw 'Unexpected elevation' }
    function Start-RecoveryStep { throw 'Unexpected servicing command' }
    function Save-RecoveryLog { $run.Report = Get-ReportText; 'mock.txt' }
    $partial = LocalText 'Неполный отчёт' 'Incomplete report'
    $choice.SelectedIndex = 2
    function Get-HardwareData($isAdmin,$data) {
        $data.TimeZone = 'early'
        $limit = [Diagnostics.Stopwatch]::StartNew()
        while ($limit.Elapsed.TotalSeconds -lt 15) { Start-Sleep -Milliseconds 20 }
        $data.TimeZone = 'late'
        $data
    }
    foreach ($cancel in $true,$false) {
        Start-Selection
        $wait = [Diagnostics.Stopwatch]::StartNew()
        while (!$run.InfoData.TimeZone) {
            if ($wait.Elapsed.TotalSeconds -ge 10) { throw 'No partial worker data' }
            Start-Sleep -Milliseconds 10
        }
        if ($cancel) { $stop.PerformClick() }
        else { $run.Clock = @{Elapsed=[timespan]::FromSeconds(61)}; Update-Recovery }
        $reason = if ($cancel) { (LocalText 'остановлен' 'stopped') } else { (LocalText 'истекло' 'timed out') }
        Assert-Check (!$timer.Enabled -and !$run.Worker -and $run.Report -match $reason -and $run.Report -match 'early' -and
            $run.Report -notmatch 'late' -and $start.Enabled -and $choice.Enabled) "bounded partial information $ru cancel=$cancel"
        Assert-Check ($run.Stopping.AsyncWaitHandle.WaitOne(3000)) "information worker stops $ru cancel=$cancel"
    }
    function Get-HardwareData($isAdmin,$data) { $data.TimeZone='new query'; throw 'PRIVATE' }
    Start-Selection
    if (!$run.Pending.AsyncWaitHandle.WaitOne(10000)) { throw 'Restarted worker did not finish' }
    Update-Recovery
    Assert-Check (!$run.Retired -and !$run.Worker -and $run.Report -match 'new query' -and
        $run.Report -match $partial -and $run.Report -notmatch 'PRIVATE|early|late') "restart after cancellation and provider error $ru"
    $choice.SelectedIndex = 0
}

function Test-ReportCompletion([bool]$ru) {
    $admin = $false
    . Initialize-RecoveryWindow
    function Get-HardwareData($isAdmin,$data) { $data.Processor = @{Name='Final CPU'}; $data }
    function Save-RecoveryLog { $run.Writes++; $run.Saved = Get-ReportText; 'mock.txt' }
    try {
        $form.Show()
        foreach ($action in 'stop','timeout','close') {
            $choice.SelectedIndex = 2
            $run.Writes = 0
            Start-Selection
            if (!$run.Pending.AsyncWaitHandle.WaitOne(5000)) { throw 'Report did not finish' }
            $run.Clock = @{Elapsed=[timespan]::FromSeconds(60)}
            switch ($action) {
                stop { $stop.PerformClick() }
                timeout { Update-Recovery }
                close { $form.Close() }
            }
            Assert-Check (!$run.Worker -and !$run.Retired -and !$timer.Enabled -and $run.Writes -eq 1 -and
                $run.Saved -match 'Final CPU' -and $run.Saved -notmatch 'Неполный|Incomplete' -and
                $form.IsDisposed -eq ($action -eq 'close')) "completed report wins race with $action $ru"
        }
    } finally { $timer.Dispose(); $form.Dispose() }
}

function Test-OutputLoss([bool]$ru, $pipeName, [switch]$LowMemory) {
    # Close() raises FormClosing only after WinForms has created the handle.
    [void]$form.Handle
    $run = @{ Operation='repair'; Started=Get-Date; Steps=$modern[1].Steps; Index=0; OutputStart=0
        Process=New-Object IO.MemoryStream; Out=@{Line='stdout'}; Err=@{Line='stderr'} }
    $process = $run.Process
    $stream = [pscustomobject]@{ Order='' }
    Add-Member -InputObject $stream -MemberType ScriptMethod -Name EndRead -Value { $this.Order += 'end' }
    Add-Member -InputObject $stream -MemberType ScriptMethod -Name CopyToAsync -Value { $this.Order += 'drain' }
    $pending = @{ IsCompleted=$false }
    $run[$pipeName].Pending = $pending
    $run[$pipeName].Stream = $stream
    Add-Member -InputObject $process -MemberType NoteProperty -Name HasExited -Value $false
    if ($pipeName -eq 'Out') { Add-Member -InputObject $process -MemberType NoteProperty -Name ExitCode -Value 0 }
    function Read-OutputChunk($reader) {
        if ($reader -eq $run[$pipeName]) {
            if ($LowMemory) { throw [OutOfMemoryException]::new('read failure') }
            throw 'read failure'
        }
    }
    function Save-RecoveryLog { $run.Report = Get-ReportText; 'mock.txt' }
    function Start-RecoveryStep { throw 'Unexpected next step' }
    function Start-Process { throw 'Unexpected elevation' }
    $outputBox.Text = "first line`n"
    $status.Clear()
    $start.Enabled = $choice.Enabled = $false
    function Show-RunningNotice { $run.Notice = $true }
    $timer.Start()
    try {
        try { Update-Recovery } catch { Complete-Recovery $_.Exception.Message }
        Assert-Check ($timer.Enabled -and $run.Process -and !$start.Enabled -and !$choice.Enabled -and
            $status.Text -match (LocalText 'потерян' 'lost') -and !$stop.Enabled) "read failure keeps process locked $ru $pipeName lowMemory=$LowMemory"
        Start-Selection
        $form.Close()
        Assert-Check ($run.Notice -and !$form.IsDisposed -and $run.Process -eq $process) "cannot close or restart after lost output $ru $pipeName"
        Update-Recovery
        Assert-Check (!$stream.Order -and $timer.Enabled) "no concurrent read on a pending pipe $ru $pipeName"
        $pending.IsCompleted = $true
        Update-Recovery
        Assert-Check ($stream.Order -eq 'enddrain' -and !$start.Enabled -and $timer.Enabled) "end pending read before drain and await exit $ru $pipeName"
        $process.HasExited = $true
        Update-Recovery
        $expected = if ($pipeName -eq 'Out') { 'Exit 0' } else { (LocalText 'недоступен' 'unavailable') }
        Assert-Check (!$timer.Enabled -and !$run.Process -and $start.Enabled -and $run.Report -match $expected -and
            $run.Report -match 'first line' -and $run.Report -match 'stdout' -and $run.Report -match 'stderr' -and
            $run.Report -notmatch 'read failure' -and $run.Report -match (LocalText 'чтение вывода' 'reading output') -and
            $status.Text -match (LocalText 'неполн' 'incomplete') -and $status.Text -match (LocalText 'пропущен' 'skipped')) "incomplete report $ru $pipeName"
    } finally { $timer.Stop(); $process.Dispose() }
}

function Set-SyntheticOutput($text, $code, $stderr) {
    $run.Process = New-Object IO.MemoryStream
    Add-Member -InputObject $run.Process -MemberType NoteProperty -Name HasExited -Value $true
    Add-Member -InputObject $run.Process -MemberType NoteProperty -Name ExitCode -Value $code
    $outputBox.AppendText("> $($run.Steps[$run.Index])`n")
    $run.OutputStart = $outputBox.TextLength
    if ($PSBoundParameters.ContainsKey('stderr')) {
        # Both readers have a final unterminated line when the process exits.
        $run.Out = @{ Line=$text }
        $run.Err = @{ Line=$stderr }
    } else {
        $run.Out = $run.Err = $null
        $outputBox.AppendText("$text`n")
    }
    Update-Recovery
}

function Test-ConflictingResults([bool]$ru) {
    $restore = $modern[1].Steps[0]
    $success = LocalText 'Восстановление выполнено успешно.' 'The restore operation completed successfully.'
    $prefix = LocalText 'Хранилище компонентов восстановить' 'The component store cannot'
    $suffix = LocalText 'невозможно.' 'be repaired.'
    foreach ($separator in "   ", "`n", "`r`n  ", "`t") {
        $failure = "$prefix$separator$suffix"
        foreach ($text in $failure, "$failure`n$success", "$success`n$failure") {
            foreach ($code in 0,3010) {
                $state = @{}
                $summary = Get-RecoverySummary $restore $text $code $null $state
                Assert-Check ($summary -match 'противореч|conflict' -and $summary -notmatch 'SFC' -and
                    $state.State -ne 'restored') "standalone wrapped restore failure $ru $code"
            }
        }
    }
    foreach ($line in "Info: $prefix`n$suffix", "$prefix`n`n$suffix", "$prefix`nInfo`n$suffix", "$prefix`n$suffix More") {
        Assert-Check (!(Test-DismFailure $restore $line)) "separate DISM messages $ru"
    }
    $disk = ($modern | Where-Object Id -eq 'disk').Steps[0]
    $snapshot = LocalText 'снимк' 'snapshot'
    $clean = 'Windows has scanned the file system and found no problems.'
    $failed = 'A snapshot error occured while scanning this drive.'
    $deleted = LocalText 'Моментальный снимок удален. CHKDSK не может продолжать работу.' 'Snapshot was deleted.  CHKDSK cannot continue.'
    $creation = LocalText 'Сбой создания моментального снимка.' 'Snapshot creation failed.'
    foreach ($errorText in $failed,$failed.Replace('occured','occurred')) {
        foreach ($good in $clean,'Windows проверила файловую систему и не обнаружила проблем.') {
            foreach ($lines in "$good`n$errorText","$errorText`n$good") {
                $summary = Get-RecoverySummary $disk $lines 0
                Assert-Check ($summary -match $snapshot -and $summary -notmatch 'не обнаружил проблем|found no file system problems') "mixed snapshot $ru $($lines.Substring(0,12)) $errorText"
            }
        }
    }
    foreach ($line in $failed,'При сканировании этого диска произошла ошибка моментального снимка.',$creation,$deleted) {
        foreach ($code in 0,1,3) {
            $summary = Get-RecoverySummary $disk $line $code
            Assert-Check ($summary -match $snapshot -and $summary.Contains(('0x{0:X8}' -f $code)) -and
                $summary -notmatch 'исправил ошибки|found and fixed') "snapshot failure $ru $code $line"
        }
    }
    $normal = "Chkdsk was executed in scan mode on a volume snapshot.`nСоздание моментального снимка тома на диске C:…`n$clean"
    Assert-Check ((Get-DiskResult $normal) -eq 'clean') "snapshot use is not failure $ru"
    $conflict = LocalText 'противореч' 'conflict'
    $restart = LocalText 'перезагруз' 'restart'
    $skip = LocalText 'пропущен' 'skipped'
    foreach ($plan in $modern[0],$modern[1],$modern[8]) {
        $result = Get-RecoverySummary $plan.Steps[0] 'Error: 112' 3010 $plan.Steps[1]
        Assert-Check ($result -match $conflict -and $result -match $restart -and
            ($result -match $skip) -eq ($plan.Steps.Count -gt 1)) "restart conflict $ru $($plan.Id)"
    }
}

function Test-DiskHistoryConflicts([bool]$ru) {
    $snapshot = LocalText 'снимк' 'snapshot'
    $clean = 'Windows has scanned the file system and found no problems.'
    $deleted = LocalText 'Моментальный снимок удален. CHKDSK не может продолжать работу.' 'Snapshot was deleted.  CHKDSK cannot continue.'
    $admin = $true
    $run = @{ ReportKind='health'; Detailed=$true }
    $outputBox.Clear()
    Complete-SystemInfo @{DiskTest=@{ProviderName='Chkdsk'; TimeCreated=Get-Date; Message="$clean`nPRIVATE`n$deleted"}}
    Assert-Check ($outputBox.Text -match "CHKDSK.*$snapshot" -and $outputBox.Text -notmatch 'PRIVATE|Проблем не обнаружено|No problems found') "snapshot history $ru"

    $good = LocalText 'Windows проверила файловую систему и не обнаружила проблем.' 'Windows has scanned the file system and found no problems.'
    $bad = LocalText 'Windows проверила файловую систему и обнаружила проблемы.' 'Windows has checked the file system and found problems.'
    $outputBox.Clear()
    Complete-SystemInfo @{ DiskTest=@{ ProviderName='Chkdsk'; TimeCreated=Get-Date; Message="$bad`nPRIVATE`n$good" } }
    Assert-Check ($outputBox.Text -match 'Противоречивые сведения|Conflicting results' -and $outputBox.Text -notmatch 'PRIVATE') "CHKDSK history conflict $ru"
}

function Test-CompletionNotice([bool]$ru) {
    . Initialize-LogicOutput
    $form = @{ WindowState='Minimized' }
    function Save-RecoveryLog { 'PRIVATE.txt' }
    function Show-CompletionNotice($text) { $run.Signals += @($text) }
    $run.Signals = @()
    $run.Operation = 'diagnose'
    $run.Index = $run.OutputStart = 0
    $run.Clock = @{Elapsed=[timespan]::FromMinutes(2)}
    $run.NextSave = 200
    $run.Steps = @('dism.exe /Online /Cleanup-Image /ScanHealth','sfc.exe /verifyonly')
    $run.Process = [IO.MemoryStream]::new()
    Add-Member -InputObject $run.Process NoteProperty HasExited $false
    Add-Member -InputObject $run.Process NoteProperty ExitCode 3010
    $run.Err = @{Pending=@{IsCompleted=$false}}
    Update-Recovery
    Add-RecoveryOutput "[==100%==]`r" @{}
    Update-Recovery
    $run.Process.HasExited = $true
    Update-Recovery
    Assert-Check (!$run.Signals.Count -and $run.Process) "no signal during silence, at 100 percent or before stderr EOF $ru"
    $run.Err = @{ Line="PRIVATE`rError: 50" }
    Update-Recovery
    Update-Recovery
    Assert-Check ($run.Signals.Count -eq 1 -and $run.Signals[0] -match 'перезагруз|restart' -and
        $run.Signals[0] -notmatch 'PRIVATE|Error:|50' -and $outputBox.Text -match 'Error: 50' -and $save.Enabled) "one private restart notification after late error $ru"
    $form.WindowState = 'Normal'
    $run.Operation = 'verify'
    Complete-Recovery 'PRIVATE'
    Assert-Check ($run.Signals.Count -eq 1) "no notification for restored window $ru"
}

function Test-SplitOutput([bool]$ru) {
    . Initialize-LogicOutput
    $prefix = LocalText 'Хранилище компонентов восстановить' 'The component store cannot'
    $suffix = LocalText 'невозможно.' 'be repaired.'
    $run.Operation = 'repair'
    $run.Index = 0
    $run.Clock = @{ Elapsed=[timespan]::Zero }
    $out = @{ Pending=$true }
    $err = @{}
    Add-RecoveryOutput "$prefix`r" $out
    Add-RecoveryOutput $suffix $err
    Assert-Check (!$out.Unrepairable -and !$err.Unrepairable) "separate pipes cannot form a refusal $ru"
    Add-RecoveryOutput ("`n " + $suffix.Substring(0,2)) $out
    $out.Pending = $null
    Add-RecoveryOutput $suffix.Substring(2) $out
    Assert-Check ($out.Unrepairable -and !$err.Unrepairable) "split CRLF and word across reads $ru"
}

function Test-ConflictingOutput([bool]$ru) {
    . Initialize-LogicOutput
    $plans = @(Get-RecoveryPlans 19045 $true)
    $source = @{}
    function Update-Selection {}
    Add-Member -InputObject $outputBox NoteProperty WordWrap $false
    Add-Member -InputObject $outputBox NoteProperty ScrollBars 'Vertical'
    $timer = [pscustomobject]@{ Enabled=$false }
    Add-Member -InputObject $timer ScriptMethod Start { $this.Enabled=$true }
    Add-Member -InputObject $timer ScriptMethod Stop { $this.Enabled=$false }
    $snapshot = LocalText 'снимк' 'snapshot'
    $creation = LocalText 'Сбой создания моментального снимка.' 'Snapshot creation failed.'
    $admin = $true
    $conflict = LocalText 'противореч' 'conflict'
    $restart = LocalText 'перезагруз' 'restart'
    $skip = LocalText 'пропущен' 'skipped'
    $logFolders = @((Join-Path ([IO.Path]::GetTempPath()) ('WR-conflict-' + [guid]::NewGuid())))
    $run = @{ SfcCalls=0 }
    function Start-Process { throw 'Unexpected elevation' }
    function Confirm-RecoverySteps { $true }
    function Start-RecoveryStep { if ($run.Steps[$run.Index] -like 'sfc.exe *') { $run.SfcCalls++ } }
    try {
        $choice.SelectedIndex = 1
        $success = LocalText 'Восстановление выполнено успешно.' 'The restore operation completed successfully.'
        $prefix = LocalText 'Хранилище компонентов восстановить' 'The component store cannot'
        $suffix = LocalText 'невозможно.' 'be repaired.'
        foreach ($code in 0,3010) {
            Start-Selection
            Set-SyntheticOutput $success $code "$prefix`r`n   $suffix"
            Assert-Check (!$run.SfcCalls -and !$timer.Enabled) "no SFC after wrapped refusal $ru $code"
            $report = [IO.File]::ReadAllText($run.LogPath)
            $copy = Get-SupportText $run.Copy @{}
            Assert-Check (!$run.SfcCalls -and !$run.Action.Target -and $status.Text -match $conflict -and $status.Text -match $skip -and
                $report.Contains($success) -and $report.Contains($prefix) -and $report.Contains($suffix) -and $report.Contains($status.Text) -and
                $copy -match $conflict -and $copy -notmatch 'restored' -and $copy -match (LocalText 'Неполный' 'Incomplete')) "late wrapped DISM error stops SFC $ru $code"
            [IO.File]::Delete($run.LogPath)
        }
        foreach ($line in 'Ошибка: 112','Error: 112','The restore operation failed.','Хранилище компонентов восстановить невозможно.') {
            Start-Selection
            Set-SyntheticOutput 'The restore operation completed successfully.' 3010 $line
            $report = [IO.File]::ReadAllText($run.LogPath)
            Assert-Check (!$run.SfcCalls -and !$timer.Enabled -and $start.Enabled -and $status.Text -match $conflict -and
                $status.Text -match $restart -and $status.Text -match $skip -and $status.Text -notmatch 'вручную|manually' -and
                $report.Contains($status.Text) -and $report.Contains($line) -and $report.Contains('[Exit 3010 / 0x00000BC2]')) "DISM conflict $ru $line"
            # Consecutive synthetic repairs can share a timestamp on a coarse clock.
            [IO.File]::Delete($run.LogPath)
        }
        $choice.SelectedIndex = [array]::IndexOf($plans.Id,'disk')
        Start-Selection
        Set-SyntheticOutput $creation 1 'Windows has made corrections to the file system.'
        $report = [IO.File]::ReadAllText($run.LogPath)
        Assert-Check ($status.Text -match $snapshot -and $report.Contains($status.Text) -and $report.Contains($creation) -and
            $report.Contains('Windows has made corrections') -and $report.Contains('[Exit 1 /')) "streamed snapshot failure $ru"
        $choice.SelectedIndex = 1
        Start-Selection
        Set-SyntheticOutput $success 0
        Set-SyntheticOutput 'Windows Resource Protection did not find any integrity violations.' 0
        $report = [IO.File]::ReadAllText($run.LogPath)
        Assert-Check ($run.SfcCalls -eq 1 -and $report.Contains('> sfc.exe /scannow') -and $report -notmatch 'Exit 3010|snapshot|снимк' -and
            $start.Enabled -and !$timer.Enabled) "restart after conflict $ru"
        [IO.File]::Delete($run.LogPath)
        Start-Selection
        Set-SyntheticOutput "$success`n$prefix" 0 $suffix
        Assert-Check ($run.SfcCalls -eq 2) "no refusal across stdout and stderr $ru"
        Set-SyntheticOutput 'Windows Resource Protection did not find any integrity violations.' 0
    } finally {
        if ($run.Writer) { $run.Writer.Dispose() }
        if ($run.ServiceLock) { $run.ServiceLock.Dispose() }
        if ([IO.Directory]::Exists($logFolders[0])) {
            foreach ($path in [IO.Directory]::GetFiles($logFolders[0], '*.txt')) { [IO.File]::Delete($path) }
            [IO.Directory]::Delete($logFolders[0])
        }
    }
}

function Test-CommandResults([bool]$ru) {
    $scan = $modern[0].Steps[0]
    foreach ($pair in @(@(21,'не готово|not ready'),@(50,'не поддерживается|not supported'),@(1223,'отменена|cancelled'),@(1392,'не читаются|unreadable'),@(1460,'время ожидания|timed out'),@(112,'Недостаточно места|Not enough disk space'))) {
        foreach ($code in $pair[0],(0x80070000 -bor $pair[0])) {
            $summary = Get-RecoverySummary $scan '' $code
            Assert-Check ($summary -match $pair[1] -and $summary.Contains("$code") -and $summary -notmatch 'UAC') "DISM exit $code $ru"
        }
        $outcome = @{}
        $summary = Get-RecoverySummary $scan "Error: $($pair[0])" 0 'sfc.exe /verifyonly' $outcome
        Assert-Check ($outcome.DismFailure -and $summary -match $pair[1] -and $summary -match 'пропущен|skipped') "DISM output conflicts with exit 0 $($pair[0]) $ru"
    }
    $two = Get-RecoverySummary $scan 'Error: 0x80070570' 21
    Assert-Check ($two -match '(?s)21 .*0x80070570.*(не читаются|unreadable)' -and (Get-RecoverySummary $scan '' 9999) -match 'журнал DISM|DISM log') "different process and output errors $ru"
    foreach ($plan in $modern) {
        if (!$plan.Steps.Count -or $plan.Id -in 'diagnose','repair') { continue }
        $success = switch ($plan.Id) {
            restore { 'The restore operation completed successfully.' }
            { $_ -in 'scan','quick' } { 'No component store corruption detected.' }
            { $_ -in 'verify','sfc' } { 'Windows Resource Protection did not find any integrity violations.' }
            disk { 'Windows has scanned the file system and found no problems.' }
            analyze { "Number of Reclaimable Packages : 0`nComponent Store Cleanup Recommended : No" }
            cleanup { 'The operation completed successfully.' }
            default { throw "Missing success sample for $($plan.Id)" }
        }
        $step = $plan.Steps[0]
        $expected = switch ($plan.Id) {
            restore { 'успешно завершил|repair successfully' }
            { $_ -in 'scan','quick' } { 'не выявил повреждений|no component store corruption' }
            { $_ -in 'verify','sfc' } { 'нарушений целостности|no integrity violations' }
            disk { 'не обнаружил проблем|no file system problems' }
            analyze { 'не рекомендует|does not recommend' }
            cleanup { 'завершил очистку|finished component store cleanup' }
        }
        Assert-Check ((Get-RecoverySummary $step $success 0) -match $expected -and
            (Get-RecoverySummary $step $success 87) -match '0x00000057') "command coverage $ru $($plan.Id) nonzero overrides success"
    }
}

function Test-StepOutcomes([bool]$ru) {
    function Start-RecoveryStep { $run.Second = $true }
    function Save-RecoveryLog { $run.Report = Get-ReportText; 'mock.txt' }
    $unknown = LocalText 'Не удалось определить' 'Could not determine'
    $skip = LocalText 'пропущен' 'skipped'
    $errorLine = LocalText 'Ошибка' 'Error'
    foreach ($plan in $modern) {
        if (!$plan.Steps.Count) { continue }
        foreach ($code in 0,87) {
            $run = @{ Operation=$plan.Id; Started=Get-Date; Steps=$plan.Steps; Index=0; Out=@{}; Err=@{} }
            $outputBox.Clear()
            $foreign = 'Fehler beim Lesen der Datei. 読み取りエラー'
            Set-SyntheticOutput $foreign $code
            $next = $plan.Steps.Count -gt 1 -and !$code
            Assert-Check ([bool]$run.Second -eq $next -and $run.Report.Contains($foreign) -and $run.Report -match "Exit $code " -and
                ($code -or $run.Report -match $unknown)) "unknown output $ru $($plan.Id) $code"
        }
    }
    foreach ($plan in $modern[0],$modern[1]) {
        $success = if ($plan.Id -eq 'repair') { 'The restore operation completed successfully.' } else { 'No component store corruption detected.' }
        foreach ($line in "${errorLine}: 87","${errorLine} : 87") {
            foreach ($code in 0,87) {
                $run = @{ Operation=$plan.Id; Started=Get-Date; Steps=$plan.Steps; Index=0; Out=@{}; Err=@{} }
                $outputBox.Clear()
                Set-SyntheticOutput "$success`n$line" $code
                Assert-Check (!$run.Second -and $status.Text -match $skip -and $run.Report -match $skip -and
                    $run.Report -match "Exit $code " -and ($code -or $status.Text -match 'противореч|conflict')) "DISM $ru $($plan.Id) $line exit $code"
            }
        }
    }
    $success = 'The restore operation completed successfully.'
    foreach ($broken in 'The component store cannot be repaired.','Хранилище компонентов восстановить невозможно.') {
        foreach ($lines in $broken,"$success`n$broken","$broken`n$success") {
            $run = @{ Operation='repair'; Started=Get-Date; Steps=$modern[1].Steps; Index=0 }
            $outputBox.Clear()
            Set-SyntheticOutput $lines 0
            Assert-Check (!$run.Second -and $status.Text -match $skip -and $run.Report -match $skip -and
                $run.Report.Contains($broken) -and $run.Report -match 'Exit 0 ') "unrepairable restore blocks SFC $ru $broken"
        }
        $run = @{ Operation='diagnose'; Started=Get-Date; Steps=$modern[0].Steps; Index=0 }
        $outputBox.Clear()
        Set-SyntheticOutput $broken 0
        Assert-Check ($run.Second -and $run.Report -match 'невозможно|cannot repair') "scan still allows read-only verification $ru"
    }
}

function Test-SkipButton([bool]$ru) {
    function Start-RecoveryStep { $run.Second = $true }
    function Save-RecoveryLog { $run.Report = Get-ReportText; 'mock.txt' }
    $skip = LocalText 'пропущен' 'skipped'
    $run = @{ Operation='repair'; Started=Get-Date; Steps=$modern[1].Steps; Index=0; Out=@{}; Err=@{} }
    $outputBox.Clear()
    $stop.Enabled = $true
    $stop.PerformClick()
    Set-SyntheticOutput 'The restore operation completed successfully.' 0
    Assert-Check (!$run.Second -and $run.Stop -and $run.Report -match $skip -and $status.Text -match $skip -and
        $status.Text -match (LocalText 'успешно' 'successfully')) "skip button retains first result $ru"
}

function Test-ReportProtection([bool]$ru) {
    $run = @{ Operation='diagnose'; Unsaved=$false }
    $admin = $false
    function Save-RecoveryLog { throw 'write failure' }
    function Start-ElevatedPlan { $run.Uac = $true; throw [ComponentModel.Win32Exception]::new(1223) }
    function Request-ReportChoice { $run.Prompted = $true; $answer }
    function Save-ReportAs { $run.SaveAsked = $true; $false }
    $outputBox.Text = 'previous report'
    $save.Enabled = $false
    Complete-Recovery 'done'
    $previous = Get-ReportText
    $choice.SelectedIndex = 1
    $source.Tag = "$fixture.missing.wim"
    foreach ($attempt in 1,2) {
        $status.Clear()
        $start.PerformClick()
        if ($status.Text -notmatch 'WIM' -or !$start.Enabled) { throw "Missing WIM attempt $attempt failed" }
    }
    Assert-Check ($save.Enabled -and $run.Unsaved -and (Get-ReportText) -ceq $previous -and !$run.Prompted -and !$run.Uac) "missing WIM leaves previous report intact $ru"
    $source.Tag = $null
    $choice.SelectedIndex = 0
    $answer = 'Cancel'
    Start-Selection
    Assert-Check ($run.Prompted -and !$run.Uac -and $run.Unsaved -and (Get-ReportText) -ceq $previous) "cancel before UAC $ru"
    $run.Prompted = $false
    $form.Close()
    Assert-Check (!$form.IsDisposed -and $run.Prompted -and (Get-ReportText) -ceq $previous) "cancel close $ru"
    $answer = 'Yes'
    Start-Selection
    Assert-Check ($run.SaveAsked -and !$run.Uac -and $run.Unsaved -and (Get-ReportText) -ceq $previous) "cancel or failed manual save $ru"
    $answer = 'No'
    Start-Selection
    Assert-Check ($run.Uac -and $run.Unsaved -and (Get-ReportText) -ceq $previous) "UAC declined preserves report $ru"
    $admin = $true
    function Start-RecoveryStep { $run.Launched = $true }
    $answer = 'Cancel'
    $run.Prompted = $false
    Start-Selection
    Assert-Check ($run.Prompted -and !$run.Launched -and (Get-ReportText) -ceq $previous) "cancel new run $ru"
    $answer = 'No'
    Start-Selection
    Assert-Check ($run.Launched -and !$run.Unsaved -and (Get-ReportText) -notmatch 'previous report') "explicit discard $ru"
    function Save-RecoveryLog { 'mock.txt' }
    Complete-Recovery 'saved'
    $run.Prompted = $false
    Assert-Check ((Confirm-ReportReplacement) -and !$run.Prompted -and !$run.Unsaved -and
        $outputBox.Text.Contains((LocalText 'Журнал   mock.txt' 'Log file   mock.txt'))) "no prompt after save $ru"
}

function Test-SystemInfoModule {
    $module = Import-Module (Join-Path $repoRoot 'src\SystemInfo.psm1') -Scope Local -PassThru -Force
    Assert-Check (($module.ExportedCommands.Keys -join ',') -eq 'Format-LWSystemInfo,Get-LWSystemInfo') 'only public inventory commands exported'
    $sample = & $module {
        $queries = [Collections.Generic.List[string]]::new()
        function Get-CimInstance($Query) {
            $queries.Add($Query)
            switch -Wildcard ($Query) {
                '*FROM Win32_Processor' { @{Name='Test CPU   '; NumberOfCores=6; L2CacheSize=6144; Architecture=9; SerialNumber='PRIVATE'} }
                '*FROM Win32_PhysicalMemory' { @{Capacity=8GB; ConfiguredVoltage=1200; PartNumber='PRIVATE\Path'} }
                '*FROM Win32_PhysicalMemoryArray*' { @{MemoryDevices=2; MaxCapacityEx=32MB} }
                '*FROM Win32_SoundDevice' { @{Name='Test audio'; PNPDeviceID='PRIVATE'} }
                '*FROM MSFT_NetAdapter*' { @{InterfaceDescription='Adapter'; PNPDeviceID='PRIVATE'; MacAddress='PRIVATE'} }
                '*FROM Win32_PnPSignedDriver*' { @{DeviceID='PRIVATE'; DriverVersion='1.2.3.4'} }
                '*FROM MSFT_Partition' { @{DriveLetter='C'; DiskNumber=0; PartitionNumber=2; AccessPaths='PRIVATE'} }
                '*FROM MSFT_PhysicalDisk' { @{DeviceId='PRIVATE'; Model='SSD'; FriendlyName='PRIVATE'} }
                '*FROM Win32_BaseBoard' { throw [UnauthorizedAccessException]::new('PRIVATE') }
            }
        }
        $basic = Get-LWSystemInfo -Section Processor,Memory
        $requested = $queries.ToArray()
        $more = Get-LWSystemInfo -Section Processor,Network,Storage,Motherboard -Detailed
        @{Basic=$basic; Queries=$requested; More=$more; Audio=(Get-LWSystemInfo -Section Sound)}
    }
    Assert-Check ($sample.Basic.Processor[0].Name -ceq 'Test CPU' -and !$sample.Basic.Processor[0].Architecture -and
        !$sample.Basic.Network -and !($sample.Queries -notmatch 'FROM Win32_(Processor|ComputerSystem|PhysicalMemory(Array)?)\b')) 'section filter skips unrelated providers'
    $ruText = $sample.Basic | Format-LWSystemInfo -Language ru
    $enText = $sample.Basic | Format-LWSystemInfo -Language en
    Assert-Check ($ruText -match 'Кэш L2' -and $ruText -match 'Максимум по данным BIOS' -and $enText -match '1[.,]2 V' -and
        $enText -match 'Firmware memory limit' -and $enText -notmatch 'Architecture:|Network adapters') 'standalone basic report in both languages'
    Assert-Check (($sample.Audio | Format-LWSystemInfo -Language en) -match 'Test audio') 'explicit sound selection without other detailed sections'
    $graphics = & $module {
        function Get-CimInstance($Query) {
            if ($Query -notlike '*PNPDeviceID*FROM Win32_VideoController') { throw 'Unexpected query' }
            foreach ($id in '0002','0001','0003','0004','0005','0005','0006') {
                @{Name='GPU'; PNPDeviceID="PCI\PRIVATE\$id"; AdapterRAM=4095MB; DriverVersion='1.2'}
            }
        }
        function Get-ItemPropertyValue($LiteralPath,$Name) {
            $id = $LiteralPath.Split('\')[-1]
            if ($Name -eq 'Driver') { return "{4d36e968-e325-11ce-bfc1-08002be10318}\$id" }
            if ($Name -ne 'HardwareInformation.qwMemorySize') { throw 'Unexpected value' }
            switch ($id) {
                '0001' { [long]512MB }
                '0002' { 10GB }
                '0003' { throw [UnauthorizedAccessException]::new('PRIVATE') }
                '0004' { [int]512MB }
                '0005' { 8GB }
                '0006' { [long]0 }
            }
        }
        Get-LWSystemInfo -Section Graphics
    }
    $cards = $graphics.Graphics
    Assert-Check ($cards.Count -eq 7 -and $cards[0].VideoMemoryBytes -eq 10GB -and $cards[1].VideoMemoryBytes -eq 512MB -and
        !($cards[2..6] | Where-Object { $_.VideoMemoryBytes -or $_.DriverVersion -ne '1.2' })) 'video memory by device, omit denied, wrong type, duplicate key and zero'
    $panels = & $module { ConvertTo-Inventory @{Monitors=@{Name='Panel';Width=1920;Height=1080;ScalePercent=125}} @('Monitors') $false $null $false }
    $json = @($graphics,$panels) | ConvertTo-Json -Depth 6
    Assert-Check ($panels.Monitors[0].ScalePercent -eq 125 -and $json -notmatch 'PRIVATE|PNPDeviceID|AdapterRAM|4d36e968|HKLM') 'ordinary JSON keeps display scale without device or registry identifiers'
    foreach ($language in 'ru','en') {
        $report = (@($graphics,$panels) | Format-LWSystemInfo -Language $language) -join ' '
        Assert-Check ($report -match '10 (ГиБ|GiB)' -and $report -match '512 (МиБ|MiB)' -and $report -match '1920 x 1080 \| 125%' -and
            $report -notmatch '4095|PRIVATE|8 (ГиБ|GiB)') "ordinary graphics and display report $language"
    }
    $json = @($sample.Basic,$sample.More,$sample.Audio) | ConvertTo-Json -Depth 6
    Assert-Check ($sample.More.Network[0].DriverVersion -eq '1.2.3.4' -and $sample.More.Processor[0].Architecture -eq 9 -and
        !$sample.More.Motherboard -and $sample.More.Storage.Drives[0].Model -eq 'SSD' -and
        $json -notmatch 'PRIVATE|SerialNumber|PNPDeviceID|AccessPaths|MACAddress|FriendlyName|CimInstance') 'JSON keeps joined data without provider identities or errors'
    $disk = @{
        DeviceId='PRIVATE'; Model='SSD'; MediaType='SSD'; BusType='SATA'; HealthStatus='Healthy'
        CimInstanceProperties=@{MediaType=@{Value=4}; BusType=@{Value=11}; HealthStatus=@{Value=0}}
    }
    $raw = @{
        DiskDrive=$disk
        Reliability=@{Disk=$disk; Stats=@{SerialNumber='PRIVATE'; Wear=0; Temperature=32; PowerOnHours=70; WriteErrorsUncorrected=0}}
        Encryption=@{Drive='C:'; Protection=1; Conversion=1; Key='PRIVATE'}
        Partitions=@{DiskNumber=0; PartitionNumber=1; MbrType=0xEF; AccessPaths='PRIVATE'}
        PageFiles=@{Name='C:\PRIVATE\pagefile.sys'; AllocatedBaseSize=1024}
        Sleep="The following sleep states are available on this system:`n  Standby (S3)`n  PRIVATE"
        Crash=@{DebugInfoType=3; AutoReboot=$false; Path='PRIVATE'}
        Battery=@{Charge=0.5; AC=1}
    }
    foreach ($privileged in $false,$true) {
        $info = & $module { param($source,$elevated) ConvertTo-Inventory $source $null $true $null $elevated } $raw $privileged
        $json = $info | ConvertTo-Json -Depth 6
        $report = $info | Format-LWSystemInfo -Language en
        Assert-Check ($report -match '(?s)Memory dump: small.*Sleep states: S3.*Size: 1024 MiB.*Charge: 50%.*SSD \| SSD \| SATA \| Healthy.*EFI' -and
            $json -notmatch 'PRIVATE|AccessPaths|SerialNumber|pagefile.sys') "standalone configuration without raw provider data admin=$privileged"
        Assert-Check (($report -match '32 °C \| Wear: 0% \| Power-on: 70 h') -eq $privileged -and
            ($report -match 'Uncorrected: 0') -eq $privileged -and ($report -match 'Encrypted \| Protection on') -eq $privileged -and
            ($json -match 'PowerOnHours|Protection|Wear|Temperature') -eq $privileged) "standalone privileged data admin=$privileged"
    }
}

function Test-InventoryMenu {
    $module = Import-Module (Join-Path $repoRoot 'src\SystemInfo.psm1') -Scope Local -PassThru -Force
    $folder = Join-Path ([IO.Path]::GetTempPath()) ("Report [1] " + [guid]::NewGuid())
    [void][IO.Directory]::CreateDirectory($folder)
    $original = [Console]::In
    try {
        $info = & $module {
            function Get-CimInstance($Query) {
                switch -Wildcard ($Query) {
                    '*FROM Win32_SystemEnclosure' { @{ChassisTypes=@(13)} }
                    '*FROM Win32_ComputerSystem' { @{Manufacturer='Example'; Model='Board   A'} }
                    '*FROM Win32_BaseBoard' { @{Manufacturer='Example'; Product='Board A'; Version='Default string'} }
                    '*FROM Win32_Processor' { @{Name='Example   CPU'; SocketDesignation='To Be Filled By O.E.M.'; SecondLevelAddressTranslationExtensions=$true} }
                    '*FROM Win32_PhysicalMemory' {
                        foreach ($bank in 'A2','B2') { @{DeviceLocator='DIMM 1'; BankLabel=$bank; DataWidth=64; Capacity=8GB} }
                    }
                    '*FROM Win32_PhysicalMemoryArray*' { @{MemoryDevices=4; MemoryErrorCorrection=5} }
                    '*FROM MSFT_PhysicalDisk' {
                        @{FriendlyName='Example SSD'; Size=64GB}
                        @{FriendlyName='PRIVATE\Disk'; Size=16GB}
                    }
                }
            }
            Get-LWSystemInfo -Detailed -Section Computer,Motherboard,Processor,Memory,Storage
        }
        $text = $info | Format-LWSystemInfo -Language ru
        $en = $info | Format-LWSystemInfo -Language en
        Assert-Check ($text -match 'Моноблок' -and $text -match 'Шина: 64 бит' -and $text -match 'SLAT поддерживается' -and
            $en -match 'All-in-one' -and $en -match 'Data width: 64 bits' -and $en -match 'ECC' -and $en -match 'SLAT supported') 'firmware details in both languages'
        Assert-Check ($text -match '(?s)Example Board A.*Example CPU.*A2.*B2.*Example SSD' -and
            $text -notmatch 'Материнская плата|DIMM 1|Default string|Сокет|PRIVATE') 'distinct banks, normalized names and safe disk fallback'
        $info.Detailed = $false
        $info.Memory.Modules[1].BankLabel = 'A2'
        $brief = $info | Format-LWSystemInfo -Language en
        Assert-Check ($brief -match '(?s)Module 1.*Module 2' -and $brief -notmatch 'ECC|SLAT|Data width|Sources') 'number ambiguous modules and omit routine query details'
        $info.Detailed = $true
        $text = $info | Format-LWSystemInfo -Language ru
        $probe = @{}
        [Console]::SetIn([IO.StringReader]::new("9`n1`n2`n1`n3`n0`n2`n"))
        & $module {
            param($info,$text,$folder,$probe)
            function Get-Date { [datetime]'2026-01-02T12:34:56' }
            function Set-Clipboard($Value) { $probe.Text = $Value }
            function Get-LWSystemInfo { throw 'Repeated inventory' }
            Show-InventoryMenu $info $text $folder
        } $info $text $folder $probe 6>&1 | ForEach-Object { if ("$_" -match 'Не удалось сохранить|Could not save') { $probe.Collision = $true } }
        Assert-Check ($probe.Collision -and [Console]::ReadLine() -eq '2') 'existing file refused, menu remains usable and zero exits'
        $files = [IO.Directory]::GetFiles($folder)
        $json = [IO.File]::ReadAllText(($files -like '*.json')[0])
        Assert-Check ($files.Count -eq 2 -and [IO.File]::ReadAllText(($files -like '*.txt')[0]) -ceq $text -and
            $probe.Text -ceq $text -and $json -notmatch 'PRIVATE|FriendlyName' -and ($json | ConvertFrom-Json).Computer.ChassisType -eq 13) 'one inventory for TXT, JSON and simulated clipboard'
    } finally {
        [Console]::SetIn($original)
        foreach ($file in [IO.Directory]::GetFiles($folder)) { [IO.File]::Delete($file) }
        [IO.Directory]::Delete($folder)
    }
}

function Test-SourceFiles {
    $name = 'Local\WR-Test-' + [guid]::NewGuid()
    $first = Open-WindowSignal $name $false
    try {
        $windowSignal = $first
        $form = [pscustomobject]@{WindowState='Minimized'; Calls=0}
        Add-Member -InputObject $form ScriptMethod Activate { $this.Calls++ }
        $run = @{LastResult='keep'; Operation='diagnose'}
        [void](Open-WindowSignal $name $false)
        Update-WindowSignal
        Update-WindowSignal
        Assert-Check ($form.WindowState -eq 'Normal' -and $form.Calls -eq 1 -and $run.LastResult -eq 'keep' -and $run.Operation -eq 'diagnose') 'single activation restores minimized window without restarting operation'
        $next = Open-WindowSignal $name 'diagnose'
        Assert-Check ($next -and !(Open-WindowSignal $name $false) -and $first.WaitOne(0)) 'duplicate opening while preparing elevation'
        $first.Dispose()
        Assert-Check (!(Open-WindowSignal $name $false) -and $next.WaitOne(0)) 'elevated window keeps session signal'
    } finally { $first.Dispose(); if ($next) { $next.Dispose() } }
    $again = Open-WindowSignal $name $false
    try { Assert-Check $again 'startup allowed after last window closes' } finally { $again.Dispose() }
    $folder = [IO.Path]::Combine([IO.Path]::GetTempPath(), ([guid]::NewGuid().ToString() + ' Исходники [1] & !'))
    $launcher = [IO.Path]::Combine($folder, 'Start.cmd')
    $infoLauncher = Join-Path $folder 'SystemInfo.cmd'
    $src = Join-Path $folder 'src'
    $scripts = Join-Path $folder 'scripts'
    $builder = Join-Path $scripts 'Build.ps1'
    $versionFile = Join-Path $folder 'VERSION'
    $scriptFile = Join-Path $src 'WindowsRecovery.ps1'
    $moduleFile = Join-Path $src 'SystemInfo.psm1'
    $standalone = Join-Path $folder 'SystemInfo.psm1'
    [void][IO.Directory]::CreateDirectory($folder)
    try {
        [void][IO.Directory]::CreateDirectory($src)
        [void][IO.Directory]::CreateDirectory($scripts)
        [IO.File]::Copy((Join-Path $repoRoot 'Start.cmd'), $launcher)
        [IO.File]::Copy((Join-Path $repoRoot 'SystemInfo.cmd'), $infoLauncher)
        Push-Location -LiteralPath $folder
        try {
            $message = & "$system\cmd.exe" /d /c '.\Start.cmd <nul'
            Assert-Check ($LASTEXITCODE -eq 1 -and $message -match 'WindowsRecovery\.ps1.*Extract') 'source ZIP extraction hint'
            $message = & "$system\cmd.exe" /d /c '.\SystemInfo.cmd <nul'
            Assert-Check ($LASTEXITCODE -eq 1 -and $message -match 'SystemInfo\.psm1.*Extract') 'standalone launcher needs its sibling module'
            [IO.File]::WriteAllText($moduleFile, @'
function Get-LWSystemInfo([switch]$Detailed) {
    $user = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    "$Detailed/$($user.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))"
}
function Format-LWSystemInfo { foreach ($value in $input) { "Report=$value" } }
'@, [Text.Encoding]::UTF8)
            $message = & "$system\cmd.exe" /d /c '.\SystemInfo.cmd <nul'
            Assert-Check ($LASTEXITCODE -eq 0 -and $message -contains "Report=True/$admin") 'project launcher finds the module in src'
            [IO.File]::Move($moduleFile, $standalone)
            $message = & "$system\cmd.exe" /d /c '.\SystemInfo.cmd <nul'
            Assert-Check ($LASTEXITCODE -eq 0 -and $message -contains "Report=True/$admin") 'standalone detailed report inherits current rights'
            [IO.File]::Move($standalone, $moduleFile)
        } finally { Pop-Location }
        [IO.File]::Copy((Join-Path $repoRoot 'scripts\Build.ps1'), $builder)
        [IO.File]::WriteAllText($scriptFile, "# test`r`nif (", [Text.Encoding]::UTF8)
        Push-Location -LiteralPath $folder
        try {
            $message = & "$system\cmd.exe" /d /c '.\Start.cmd <nul'
            Assert-Check ($LASTEXITCODE -eq 1 -and $message -match 'VERSION.*Extract') 'source launch needs VERSION'
        } finally { Pop-Location }
        # Under PowerShell 7 the line number comes from the child Windows PowerShell's error stream.
        $failure = & { try { & $builder } catch { $_.Exception.Message } } 2>&1 | Out-String
        Assert-Check ($failure -match 'WindowsRecovery\.ps1:2:') 'build rejects invalid PowerShell with line number'
        [IO.File]::WriteAllText($scriptFile, '# test', [Text.Encoding]::UTF8)
        [IO.File]::WriteAllText($moduleFile, "if (", [Text.Encoding]::UTF8)
        $failure = & { try { & $builder } catch { $_.Exception.Message } } 2>&1 | Out-String
        Assert-Check ($failure -match 'SystemInfo\.psm1:1:') 'build rejects invalid inventory module'
        [IO.File]::WriteAllText($moduleFile, '# test')
        foreach ($invalid in '1.2.3', '1.2.3.65534') {
            [IO.File]::WriteAllText($versionFile, $invalid)
            $failure = try { & $builder } catch { $_.Exception.Message }
            Assert-Check ($failure -cmatch 'in VERSION\.' -and [IO.File]::ReadAllText($versionFile) -ceq $invalid) "build preserves rejected VERSION $invalid"
        }
        $failure = try { & $builder -KeepVersion } catch { $_.Exception.Message }
        Assert-Check ($failure -eq '-KeepVersion requires -Release.') 'regular builds must advance VERSION'
        foreach ($invalid in '1.2.3.0', '1.2.3.65535') {
            [IO.File]::WriteAllText($versionFile, $invalid)
            $failure = try { & $builder -Release -KeepVersion } catch { $_.Exception.Message }
            Assert-Check ($failure -match 'released build number' -and [IO.File]::ReadAllText($versionFile) -ceq $invalid) "tag build rejects $invalid"
        }
    } finally {
        [IO.File]::Delete((Join-Path $folder '.build.lock'))
        [IO.File]::Delete($versionFile)
        [IO.File]::Delete($moduleFile)
        [IO.File]::Delete($standalone)
        [IO.File]::Delete($infoLauncher)
        [IO.File]::Delete($scriptFile)
        [IO.File]::Delete($builder)
        [IO.Directory]::Delete($scripts)
        [IO.Directory]::Delete($src)
        [IO.File]::Delete($launcher)
        [IO.Directory]::Delete($folder)
    }
}

function Read-SampleOutput($reader) {
    $decoded = ''
    while ($reader.Pending) {
        if (!$reader.Pending.AsyncWaitHandle.WaitOne(2000)) { throw 'Output read timed out' }
        $decoded += Read-OutputChunk $reader
    }
    $decoded
}

function Test-OutputEncodings {
    $mem = New-Object IO.MemoryStream(,[Text.Encoding]::Unicode.GetBytes('Проверка 62,3%'))
    try {
        $text = Read-SampleOutput (New-OutputReader $mem ([Text.Encoding]::Unicode))
    } finally { $mem.Dispose() }
    Assert-Check ($text -eq 'Проверка 62,3%') 'SFC UTF-16LE'

    foreach ($page in 866,1251,65001,1200,1201) {
        $encoding = [Text.Encoding]::GetEncoding($page)
        $sample = 'Ошибка 87'
        if ($page -eq 65001) { $sample = ('x' * 8191) + '日本語' }
        foreach ($bom in $false,$true) {
            if ($bom -and !$encoding.GetPreamble().Length) { continue }
            $stream = New-Object IO.MemoryStream
            try {
                $bytes = $encoding.GetBytes($sample)
                $default = $encoding
                if ($bom) {
                    $default = [Text.Encoding]::GetEncoding(866)
                    $prefix = $encoding.GetPreamble()
                    $stream.WriteByte($prefix[0])
                    $stream.Position = 0
                    $bytes = $prefix[1..($prefix.Length-1)] + $bytes
                    $reader = New-OutputReader $stream $default
                    if (!$reader.Pending.AsyncWaitHandle.WaitOne(2000)) { throw 'BOM read timed out' }
                }
                $stream.Write($bytes, 0, $bytes.Length)
                $stream.Position = [int]$bom
                if (!$bom) { $reader = New-OutputReader $stream $default }
                $decoded = Read-SampleOutput $reader
                Assert-Check ($decoded.Equals($sample)) "code page $page split BOM $bom"
            } finally { $stream.Dispose() }
        }
    }
    foreach ($page in 65001,1200,1201) {
        $encoding = [Text.Encoding]::GetEncoding($page)
        $bytes = $encoding.GetBytes('OK日')
        $stream = [IO.MemoryStream]::new($bytes, 0, $bytes.Length-1)
        try {
            $decoded = Read-SampleOutput (New-OutputReader $stream $encoding)
            Assert-Check ($decoded -ceq ('OK' + [char]0xFFFD)) "flush truncated character at EOF $page"
        } finally { $stream.Dispose() }
    }
    $oem = [Text.Encoding]::GetEncoding(866)
    foreach ($prefix in 'EF','EF-BB','FF','FE') {
        [byte[]]$bytes = $prefix.Split('-') | ForEach-Object { [Convert]::ToByte($_,16) }
        $stream = [IO.MemoryStream]::new($bytes)
        try {
            $decoded = Read-SampleOutput (New-OutputReader $stream $oem)
            Assert-Check ($decoded -ceq $oem.GetString($bytes)) "incomplete BOM keeps original bytes $prefix"
        } finally { $stream.Dispose() }
    }
}

function Test-RegionalProgress {
    $culture = [Threading.Thread]::CurrentThread.CurrentCulture
    try {
        [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('ar-EG')
        foreach ($number in '62,5 %', '62٫5%', '٦٢٫٥٪', '６２.５％') {
            $progress.Value = 0
            Add-RecoveryOutput "[== $number ==]`n" @{}
            Assert-Check ($progress.Value -eq 62 -and $outputBox.Text.Contains($number)) "regional progress $number"
        }
        $line = 'Progress: 99 of 100 done; Stage: 99%; Total: 28%; ETA: 0:00:14 Fehler 87'
        Add-RecoveryOutput "$line`n" @{}
        Assert-Check ($outputBox.Text.Contains($line)) 'keep trailing CHKDSK error'
    } finally { [Threading.Thread]::CurrentThread.CurrentCulture = $culture }
}

function Test-SfcWarnings([bool]$ru) {
    function Start-RecoveryStep { $run.Second = $true }
    $directory = Join-Path ([IO.Path]::GetTempPath()) ('WR-SFC-' + [guid]::NewGuid())
    $logFolders = @($directory)
    $warnings = @(
        @('Программа защиты ресурсов Windows обнаружила поврежденные файлы и успешно их восстановила.',
          'Изменения, сделанные при восстановлении системных файлов, вступят в силу только после перезагрузки.',
          'В очереди на восстановление находится максимально допустимое количество файлов.',
          'Восстановлено максимально допустимое количество файлов.'),
        @('Windows Resource Protection found corrupt files and successfully repaired them.',
          'The system file repair changes will take effect after the next reboot.',
          'The maximum number of files have been queued for repair. A reboot is required to complete the repair of these files.',
          'The maximum number of files have been repaired. To repair the remaining corrupted files run sfc again.')
    )
    $patterns = if ($ru) { 'после перезагрузки','очеред.*перезагруз','остались.*файл' } else { 'after.*restart','queue.*restart','files remain' }
    foreach ($messages in $warnings) {
        foreach ($i in 1..3) {
            $wrapped = $messages[$i] -replace ' ', "`r`n"
            Assert-Check ((Get-RecoverySummary 'sfc.exe /scannow' "$($messages[0])`n$wrapped") -match $patterns[$i-1]) "wrapped SFC warning $ru $i $($messages[0][0])"
            $run = @{ Operation='repair'; Started=Get-Date; Steps=$modern[1].Steps; Index=0; Out=@{}; Err=@{} }
            $path = $null
            $outputBox.Clear()
            try {
                Set-SyntheticOutput 'The restore operation completed successfully.' 0
                $path = $run.Writer.BaseStream.Name
                Set-SyntheticOutput "$($messages[0])`n$($messages[$i])" 0
                $report = [IO.File]::ReadAllText($path)
                Assert-Check ($run.Second -and $status.Text -match '(?s)DISM.*SFC' -and $status.Text -match $patterns[$i-1] -and
                    $report -match $patterns[$i-1] -and ([regex]::Matches($report,'Exit 0')).Count -eq 2 -and
                    ($i -eq 1 -or $status.Text -notmatch 'восстановил все|repaired all')) "SFC warning $ru $i $($messages[0][0])"
            } finally {
                if ($run.Writer) { $run.Writer.Dispose() }
                if ($path -and (Test-Path -LiteralPath $path)) { Remove-Item -LiteralPath $path }
                if (Test-Path -LiteralPath $directory) { [IO.Directory]::Delete($directory) }
            }
        }
    }
}

function Test-WriteFailures([bool]$ru) {
    function Save-RecoveryLog { throw $failure }
    foreach ($failure in [UnauthorizedAccessException]::new('PRIVATE'),[IO.IOException]::new('PRIVATE',0x80070070)) {
        $run = @{ Operation='diagnose' }
        $save.Enabled = $false
        $outputBox.Text = 'retained'
        Complete-Recovery 'done'
        $expected = if ($failure -is [UnauthorizedAccessException]) { 'прав на запись|access denied' } else { 'недостаточно места|disk space' }
        Assert-Check ($save.Enabled -and $run.Unsaved -and $outputBox.Text -match $expected -and $outputBox.Text -notmatch 'PRIVATE') "report write failure $ru $expected"
    }
}

function Test-ReportReplacement {
    $run = @{ Unsaved=$true }
    $outputBox.Text = "retained`ntext"
    $path = Join-Path ([IO.Path]::GetTempPath()) ('WR-' + [guid]::NewGuid() + '.txt')
    try {
        [IO.File]::WriteAllText($path,'previous')
        [IO.File]::SetAttributes($path, 'ReadOnly')
        $failed = $false
        try { Write-ReportFile $path } catch { $failed = $true } finally { [IO.File]::SetAttributes($path, 'Normal') }
        Assert-Check ($failed -and $run.Unsaved -and [IO.File]::ReadAllText($path) -ceq 'previous') "read-only destination preserves previous TXT"
        $lock = [IO.File]::Open($path,'Open','Read','None')
        $failed = $false
        try { Write-ReportFile $path } catch { $failed = $true } finally { $lock.Dispose() }
        Assert-Check ($failed -and $run.Unsaved -and [IO.File]::ReadAllText($path) -ceq 'previous') "locked report remains intact"
        Write-ReportFile $path
        Assert-Check (!$run.Unsaved -and [IO.File]::ReadAllText($path) -ceq (Get-ReportText)) "manual retry saves entire report"
    } finally { [IO.File]::Delete($path) }
}

function Test-CloseFailure([bool]$ru) {
    $folder = "$fixture.fallback"
    $writer = [pscustomobject]@{ BaseStream=$null }
    Add-Member -InputObject $writer ScriptMethod Write {}
    Add-Member -InputObject $writer ScriptMethod Flush {}
    Add-Member -InputObject $writer ScriptMethod Dispose { throw [IO.IOException]::new('Media removed') }
    try {
        foreach ($blocked in $true,$false) {
            $writer.BaseStream = [IO.MemoryStream]::new()
            $logFolders = @($fixture)
            if (!$blocked) { $logFolders += $folder }
            $run = @{ Operation='repair'; Started=Get-Date; SavedLength=0; Writer=$writer; LogPath='R:\logs\partial.txt' }
            $outputBox.Text = 'retained output'
            $start.Enabled = $save.Enabled = $false
            Complete-Recovery 'last line'
            Assert-Check (!$writer.BaseStream.CanWrite -and !$run.Writer -and !$run.Operation -and $start.Enabled -and $save.Enabled -and
                $run.Unsaved -eq $blocked -and $outputBox.Text -match '(?s)retained output.*last line') "close failure releases form $ru blocked=$blocked"
            if (!$blocked) {
                Assert-Check ([IO.File]::ReadAllText($run.LogPath) -match '(?s)retained output.*last line' -and
                    $outputBox.Text -match 'Полный отчёт|Full report') "close failure falls back to full copy $ru"
            }
        }
    } finally {
        if ($writer.BaseStream) { $writer.BaseStream.Dispose() }
        if ([IO.Directory]::Exists($folder)) {
            foreach ($path in [IO.Directory]::GetFiles($folder,'*.txt')) { [IO.File]::Delete($path) }
            [IO.Directory]::Delete($folder)
        }
    }
}

function Test-AppendFailure([bool]$ru, [bool]$blocked) {
    $run = @{ Operation='diagnose'; Started=Get-Date; Steps=$modern[0].Steps; Index=0; Out=@{}; Err=@{} }
    $logFolders = @("$fixture.first","$fixture.second")
    function Start-RecoveryStep { $run.Second = $true }
    $outputBox.Clear()
    try {
        Set-SyntheticOutput 'No component store corruption detected.' 0
        $first = $run.Writer.BaseStream.Name
        $interim = Get-Content -LiteralPath $first -Raw
        $run.Writer.BaseStream.Dispose()
        $second = Join-Path $logFolders[1] ([IO.Path]::GetFileName($first))
        if ($blocked) {
            [void][IO.Directory]::CreateDirectory($logFolders[1])
            [IO.File]::WriteAllText($second, 'existing file')
        }
        $save.Enabled = $false
        Set-SyntheticOutput 'Windows Resource Protection did not find any integrity violations.' 0
        Assert-Check ($run.Second -and !$run.Writer -and [IO.File]::ReadAllText($first) -ceq $interim -and
            $outputBox.Text -match 'Неполный файл|Incomplete file' -and $outputBox.Text.Contains($first)) "identify partial file $ru $blocked"
        if ($blocked) {
            Assert-Check ($run.Unsaved -and $save.Enabled -and [IO.File]::ReadAllText($second) -ceq 'existing file' -and
                (Get-ReportText) -match '(?s)Exit 0.*verifyonly.*Exit 0') "both steps retained without overwriting existing TXT $ru"
        } else {
            Assert-Check (!$run.Unsaved -and $outputBox.Text -match 'Полный отчёт|Full report' -and $outputBox.Text.Contains($second) -and
                [IO.File]::ReadAllText($second) -match '(?s)Exit 0.*verifyonly.*Exit 0') "full fallback after append failure $ru"
        }
    } finally {
        if ($run.Writer) { $run.Writer.Dispose() }
        foreach ($folder in $logFolders) {
            if (Test-Path -LiteralPath $folder) {
                foreach ($file in (Get-ChildItem -LiteralPath $folder -Filter '*.txt')) { Remove-Item -LiteralPath $file.FullName }
                [IO.Directory]::Delete($folder)
            }
        }
    }
}

function Test-StartFailure([bool]$ru) {
    $admin = $true
    $system = $fixture
    $run = @{}
    function Start-Process { throw 'Unexpected elevation' }
    function Start-RecoveryStep { throw "Simulated launch error for $($run.Operation)" }
    function Save-RecoveryLog { throw 'Simulated write error' }
    function Confirm-RecoverySteps { $true }
    function Request-ReportChoice { 'No' }
    foreach ($id in 'diagnose','repair','sfc','disk') {
        $choice.SelectedIndex = [array]::IndexOf($plans.Id, $id)
        $status.Clear()
        $outputBox.Clear()
        $run.Unsaved = $false
        $start.PerformClick()
        Assert-Check ($status.Text.Contains(" | $id | ") -and $status.Text -match (LocalText 'Сбой программы' 'Application error') -and !$timer.Enabled -and $choice.Enabled -and $start.Enabled -and
            $save.Enabled -and $outputBox.Text -notmatch 'Simulated' -and $outputBox.Text -match (LocalText 'запись отчёта' 'saving report') -and !$run.Operation -and $run.Unsaved) "launch and write failure $ru $id"
    }
    $choice.SelectedIndex = 0
}

function Test-SkipDuringOutput {
    function Save-RecoveryLog { throw 'Simulated write failure' }
    function Start-RecoveryStep { throw 'Unexpected next step' }
    foreach ($phase in 'silent','output','failed checkpoint') {
        $run = @{Operation='diagnose'; Index=0; Steps=$plans[0].Steps; Clock=[Diagnostics.Stopwatch]::StartNew()}
        $outputBox.Clear()
        $stop.Enabled = $true
        $click = $stop.BeginInvoke([Action]{ $stop.PerformClick() })
        if ($phase -ne 'silent') { Add-RecoveryOutput ("regular line`n" * 350) @{} }
        if ($phase -eq 'failed checkpoint') { Save-InterimReport -Checkpoint }
        [Windows.Forms.Application]::DoEvents()
        Assert-Check ($click.IsCompleted -and $run.Stop -and !$stop.Enabled) "skip accepted during $phase"
        $stop.PerformClick()
        Set-SyntheticOutput 'No component store corruption detected.' 0
        Assert-Check (!$run.Operation -and $run.Index -eq 1 -and $save.Enabled -and $run.Unsaved -and
            $outputBox.Text -match 'пропущены|Skipped the remaining') "skip leaves current output available during $phase"
    }
}

function Test-Queue([int]$exitCode, [bool]$skip, [int]$secondCode = 0) {
    function Save-RecoveryLog { 'mock.txt' }
    $run.Steps = @("cmd.exe /d /c echo first & echo errtest 1>&2 & exit /b $exitCode", "cmd.exe /d /c echo second & exit /b $secondCode")
    $run.Index = 0
    $run.Stop = $skip
    $run.Started = Get-Date
    $outputBox.Clear()
    Start-RecoveryStep
    $timer.Start()
    $wait = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.Enabled -and $wait.Elapsed.TotalSeconds -lt 10) {
        [Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 20
    }
    Assert-Check (!$timer.Enabled -and $outputBox.Text -match "(?m)^first *$" -and $outputBox.Text -match "(?m)^errtest *$" -and $outputBox.Text.Contains("[Exit $exitCode /")) "stdout, stderr, exit $exitCode skip=$skip second=$secondCode"
    Assert-Check (($outputBox.Text -match '(?m)^second') -eq (!$skip -and $exitCode -eq 0)) "queue exit=$exitCode skip=$skip second=$secondCode"
    if ($secondCode) {
        Assert-Check ($outputBox.Text.Contains("[Exit $secondCode /") -and $status.Text.Contains(('0x{0:X8}' -f $secondCode)) -and $start.Enabled -and $choice.Enabled -and !$stop.Enabled) 'second step failure and UI recovery'
    }
}

function Test-OutputBurst {
    $ru = $false
    $logFolders = @([IO.Path]::GetTempPath())
    $command = 'dism.exe /Online /Cleanup-Image /RestoreHealth /NoRestart'
    $early = 'The component store cannot be repaired.'
    $success = 'The restore operation completed successfully.'
    [void]$outputBox.Handle
    foreach ($count in 10,1000,10000) {
        $run = @{ Operation='repair'; Index=0; Started=Get-Date; Clock=[Diagnostics.Stopwatch]::StartNew(); SavedLength=0 }
        $outputBox.Clear()
        $pipe = @{Pending=$true}
        $data = "$early`n" + ("normal line`n" * $count) + "$success`n"
        $peak = $longest = 0
        $watch = [Diagnostics.Stopwatch]::StartNew()
        try {
            for ($i=0; $i -lt $data.Length; $i+=4096) {
                $tick = $watch.ElapsedMilliseconds
                Add-RecoveryOutput $data.Substring($i,[Math]::Min(4096,$data.Length-$i)) $pipe
                if (!$i) { Save-InterimReport -Checkpoint }
                $longest = [Math]::Max([long]$longest, $watch.ElapsedMilliseconds - $tick)
                $peak = [Math]::Max([long]$peak, [Environment]::WorkingSet)
            }
            $path = Save-RecoveryLog -Final
            "Output bench $count lines: $($watch.ElapsedMilliseconds) ms, max batch $longest ms, sampled working set $([Math]::Round($peak/1MB)) MiB"
            $txt = [IO.File]::ReadAllText($path)
            $outcome = @{}
            [void](Get-RecoverySummary $command $txt 0 'sfc.exe /scannow' $outcome)
            Assert-Check ($txt.Replace("`r",'') -ceq $data -and $pipe.Unrepairable -and $outcome.DismFailure) "early refusal and final TXT survive $count lines"
        } finally {
            if ($run.Writer) { $run.Writer.Dispose() }
            if ($run.LogPath) { [IO.File]::Delete($run.LogPath) }
        }
    }
}

function Test-LiveOutput {
    # Bound the isolated test, never a Windows servicing process.
    $probe = New-Object Diagnostics.Process
    try {
        $probe.StartInfo.FileName = (Get-Process -Id $PID).Path
        $probe.StartInfo.Arguments = '-NoProfile -NonInteractive -STA -ExecutionPolicy RemoteSigned -File "{0}" -PipeTest' -f $PSCommandPath
        $probe.StartInfo.UseShellExecute = $false
        $probe.StartInfo.CreateNoWindow = $true
        [void]$probe.Start()
        if (!$probe.WaitForExit(30000)) {
            $probe.Kill()
            if (!$probe.WaitForExit(5000)) { throw 'Live pipe test did not exit' }
            throw 'Live pipe test timed out'
        }
        Assert-Check ($probe.ExitCode -eq 0) 'live pipes before and after EndRead, simultaneous failure, pause and large output'
    } finally { $probe.Dispose() }
}

function Test-Dpi {
    Test-MonitorChange $true
    Test-MonitorChange $false
    foreach ($dpi in 96,120,144,192) {
        Test-LocalizedPlans $true $dpi
        Test-LocalizedPlans $false $dpi
        Test-CompactLayout $dpi
    }
}

function Test-Guide([bool]$ru) {
    foreach ($build in 19045,26300) {
        $guide = New-GuideDialog
        try {
            Assert-DialogLayout $guide "recovery guide $build $ru"
            $text = ($guide.Controls | Where-Object { $_ -is [Windows.Forms.RichTextBox] }).Text
            Assert-Check (($text -match 'Windows 11') -eq ($build -ge 22621) -and $text -match 'BitLocker' -and $text -match 'setup.exe' -and $text -match 'WinRE' -and !$guide.Controls['Result']) "recovery choices $build $ru"
        } finally { $guide.Dispose() }
    }
}

function Test-HelpAppearance($info) {
    Assert-Check ($appIcon -and $form.Icon -eq $appIcon -and $info.Icon -eq $appIcon) 'application icon on main and help windows'
    $body = $info.Controls['HelpBody']
    Assert-Check ($info.FormBorderStyle -eq 'FixedDialog' -and $info.AcceptButton.Text -eq 'OK' -and
        $body.ReadOnly -and $body.Text.Contains('/verifyonly')) 'scrollable step help'
    $second = [regex]::Match($body.Text, '(?m)^Step 2: .*')
    $body.Select($second.Index, $second.Length)
    Assert-Check ($second.Success -and $body.SelectionFont.Bold) 'whole second heading is bold'
    $body.Select($body.Text.IndexOf('SFC', $second.Index + $second.Length), 3)
    Assert-Check (!$body.SelectionFont.Bold) 'following paragraph is regular'
}

function Test-MainWindow {
    Test-MissingIcon
    Test-WindowsVersionLink
    Assert-Check ($form.Controls.Text -notcontains (LocalText 'История…' 'History…')) 'no history link on the main window'
    Assert-Check ($about.Visible -and $telegram.Visible -and $telegramUrl -eq 'https://t.me/lwgame') 'about and Telegram links'
    Assert-Check ($hint.Visible -and !$sourceInfo.Visible -and $hint.PreferredWidth -le $hint.Width) 'diagnostic hint unobstructed'
    Assert-Check ($osLabel.Text.Contains(' | ') -and (Get-PlanHelp) -match '1: dism.exe' -and (Get-PlanHelp) -match '2: sfc.exe') 'ASCII separators'
    $initialMode = $form.Tag
    Set-RecoveryTheme Dark
    Assert-Check ($form.BackColor.GetBrightness() -lt 0.3 -and $outputBox.ForeColor.GetBrightness() -gt 0.7) 'dark colors'
    $start.Enabled = $false
    Set-RecoveryTheme Light
    Assert-Check (!$start.Enabled -and !$start.CanSelect) 'Run stays disabled after theme change'
    $start.Enabled = $true
    [void]$form.SelectNextControl($choice,$true,$true,$false,$true)
    Assert-Check ($form.ActiveControl -eq $start) 'Tab to Run'
    [void]$form.SelectNextControl($start,$true,$true,$false,$true)
    Assert-Check ($form.ActiveControl -eq $explain) 'Tab to help'
    $start.Enabled = $false
    [void]$form.SelectNextControl($explain,$false,$true,$false,$true)
    Assert-Check ($form.ActiveControl -eq $choice) 'Shift+Tab skips disabled Run'
    $start.Enabled = $true
    Assert-Check ($form.BackColor.GetBrightness() -gt 0.8 -and $outputBox.ForeColor.GetBrightness() -lt 0.4) 'light colors'
    Update-RecoveryTheme
    Assert-Check ($form.Tag -eq $initialMode) 'restore system preference'
    Assert-Check ($preview.Text -match '/verifyonly' -and !$source.Enabled) 'GUI default'
    Assert-Check ((Get-PlanHelp) -match '(?s)ScanHealth.*verifyonly' -and $explain.Top -gt $start.Bottom) 'diagnostic steps and help button'
}

function Test-WimFiles {
    $reason = $null
    try { [void](Get-WimCatalog $fixture) } catch { $reason = $_.Exception.Message }
    Assert-Check ($reason -match 'accessible WIM|доступный файл WIM') 'reject missing WIM'
    $invalid = $false
    try { Get-WimCatalog ('R:\' + 'x'*253 + '.wim') } catch { $invalid = $_.Exception.Message -match 'слишком длинный|too long' }
    Assert-Check $invalid 'explain WIM path limit before opening'
    [IO.File]::WriteAllText($fixture, '')
    foreach ($case in 'empty','invalid','locked') {
        if ($case -eq 'invalid') { [IO.File]::WriteAllText($fixture,'not a WIM') }
        if ($case -eq 'locked') { $lock = [IO.File]::Open($fixture,'Open','ReadWrite','None') }
        $reason = $null
        try { [void](Get-WimCatalog $fixture) } catch { $reason = $_.Exception.Message }
        finally { if ($lock) { $lock.Dispose() } }
        Assert-Check ($reason -match 'Cannot read the WIM|Не удалось прочитать WIM') "reject $case WIM"
    }
    function Read-WimXml { '<WIM><IMAGE INDEX="1"><NAME>Pro</NAME></IMAGE></WIM>' }
    $before = Get-WimCatalog $fixture
    $time = [IO.File]::GetLastWriteTimeUtc($fixture)
    [IO.File]::Move($fixture, "$fixture.old")
    try {
        [IO.File]::WriteAllText($fixture,'new image')
        [IO.File]::SetLastWriteTimeUtc($fixture,$time)
        $after = Get-WimCatalog $fixture
        Assert-Check ($before.Stamp -ne $after.Stamp -and ($before.Stamp -split '-')[0] -eq ($after.Stamp -split '-')[0] -and [IO.File]::GetLastWriteTimeUtc($fixture) -eq $time) 'WIM replacement with the same size, time and catalog'
    } finally { [IO.File]::Delete("$fixture.old") }
}

function Test-WimControls {
    $choice.SelectedIndex = 1
    Assert-Check ($source.Enabled -and !$indexBox.Enabled -and $sourceInfo.Visible -and !$hint.Visible) 'GUI repair selection'
    [IO.File]::WriteAllText($fixture,'mock')
    Test-WimComparison $true
    Test-WimComparison $false
    Test-WimSource $true
    Test-WimSource $false
    $indexBox.Value = 4
    Assert-Check ($preview.Text -match 'WIM.*4.*LimitAccess' -and $preview.Text -match '/scannow' -and $preview.PreferredHeight -le $preview.Height) 'compact WIM preview'
    $indexBox.Value = 65535
    Assert-Check ($preview.Text -match '65535' -and (Get-PlanHelp).Contains(':65535" /LimitAccess')) 'live WIM index'
    $indexBox.Value = 4
    $source.PerformClick()
    Assert-Check ($indexBox.Value -eq 1 -and !$indexBox.Enabled -and $preview.Text -notmatch 'WIM|LimitAccess' -and (Get-PlanHelp) -notmatch 'LimitAccess') 'clear WIM and index'
    $source.Tag = $fixture
    $choice.SelectedIndex = 0
    Assert-Check ((@(Get-SelectedSteps) -join ' ') -notmatch 'Source:') 'WIM isolated to repair'
    $source.Tag = $null
}

function Test-ProgressOutput {
    $run.Clock = @{ Elapsed=[timespan]::Zero }
    Test-RegionalProgress
    foreach ($ru in $true,$false) {
        $run.Title = Get-StepTitle 'dism.exe /Online /Cleanup-Image /ScanHealth' 0 2
        Assert-Check ($run.Title -eq (LocalText 'Шаг 1 из 2. DISM проверяет хранилище компонентов Windows' 'Step 1 of 2. DISM scans the Windows component store')) "scan description $ru"
        foreach ($plan in Get-RecoveryPlans 19045 $true) {
            foreach ($command in $plan.Steps) {
                $title = Get-StepTitle $command 0 1
                Assert-Check ($title -match 'DISM |SFC |CHKDSK ' -and $title -notmatch '\.exe') "step description $($plan.Id) $ru"
            }
        }
        $pipe = @{Pending=$true}
        Add-RecoveryOutput "[= 99,9% =]`r" $pipe
        Assert-Check ($progress.Value -eq 99 -and $null -eq $run.AtHundred) "fraction below 100 $ru"
        Add-RecoveryOutput "[= 37% =]`r" $pipe
        foreach ($invalid in '100.1','100,0001','１００．９','101','1000') {
            Add-RecoveryOutput "[= $invalid% =]`r" $pipe
            Assert-Check ($progress.Value -eq 37 -and $null -eq $run.AtHundred) "reject $invalid% $ru"
        }
        Add-RecoveryOutput (LocalText 'Проверка 100%' 'Verification 100%') $pipe
        Add-RecoveryOutput " error`r" $pipe
        Assert-Check ($progress.Value -eq 37 -and $null -eq $run.AtHundred -and $outputBox.Text.Contains('100% error')) "split error is not completion $ru"
        Add-RecoveryOutput '[== 100.0% ==]' $pipe
        Assert-Check ($progress.Value -eq 37) "no premature 100 at chunk boundary $ru"
        $pipe.Pending = $false
        Add-RecoveryOutput '' $pipe
        Assert-Check ($progress.Value -eq 100 -and $null -ne $run.AtHundred) "valid 100 at EOF $ru"
        Add-RecoveryOutput "[== 1% ==]`r" $pipe
        Assert-Check ($progress.Value -eq 1 -and $null -eq $run.AtHundred) "second progress cycle $ru"
        $pipe.Pending = $true
        Add-RecoveryOutput (LocalText 'Проверка 100%' 'Verification 100%') $pipe
        Add-RecoveryOutput (LocalText " завершена.`r" " complete.`r") $pipe
        Assert-Check ($progress.Value -eq 100 -and $null -ne $run.AtHundred -and (Get-ReportText) -match '100% error') "valid continuation keeps earlier error in TXT $ru"
    }
    $text = "Проверка 62,3% завершена.`r"
    $pipe = @{ Pending = $true }
    Add-RecoveryOutput $text $pipe
    Assert-Check ($progress.Value -eq 62) 'decimal progress'
    Add-RecoveryOutput "`rПроверка 9" $pipe
    Add-RecoveryOutput "8.5% завершена.`r" $pipe
    Assert-Check ($progress.Value -eq 98) 'split progress'
    $outputBox.Clear()
    $pipe = @{ Pending = $true }
    Add-RecoveryOutput "DISM`r`n[== 4.9%   ] `r`r[==== 62" $pipe
    Add-RecoveryOutput ".1% ]`r" $pipe
    Assert-Check ($outputBox.Text -eq "DISM`n[==== 62.1% ]`n") 'DISM progress replaces previous line'
    Add-RecoveryOutput "`n[=====100.0%=====]`r`nOK`r`nПроверка 1% завершена.`r`nПроверка 1% завершена.`rПров" $pipe
    Add-RecoveryOutput "ерка 100% завершена.`r`nОшибка 50% файлов" $pipe
    $pipe.Pending = $null
    Add-RecoveryOutput '' $pipe
    Assert-Check ($outputBox.Text -eq "DISM`n[=====100.0%=====]`nOK`nПроверка 100% завершена.`nОшибка 50% файлов`n") 'SFC progress, final text and warnings'
    Add-RecoveryOutput "Verification 2% complete.`rVerification 100% complete." $pipe
    Assert-Check ($outputBox.Text -notmatch 'Verification 2%' -and $outputBox.Text -match 'Verification 100%') 'English SFC'
    $outputBox.Clear()
    $pipe.Pending = $true
    Add-RecoveryOutput "Этап 1.`r`nХод выполнения: готово 37 из 55; стадия: 67%; " $pipe
    Add-RecoveryOutput "всего: 15%; ETA: 0:00:22 ..`r" $pipe
    Assert-Check ($progress.Value -eq 15 -and $status.Text -match '0:00:22') 'CHKDSK total and ETA'
    Add-RecoveryOutput "Progress: 99 of 100 done; Stage: 99%; Total: 28%; ETA: 0:00:14`rПроверка файлов завершена.     `r`n" $pipe
    Assert-Check ($progress.Value -eq 28 -and $outputBox.Text -eq "Этап 1.`nПроверка файлов завершена.`n") 'CHKDSK milestones without ETA spam'
}

function Test-ReportPersistence {
    $fixture = Join-Path ([IO.Path]::GetTempPath()) ('WR-' + [guid]::NewGuid())
    $tempLogs = $fixture + ' Журналы [1]'
    # A regular file blocks directory creation and forces the fallback path.
    [IO.File]::WriteAllText($fixture, 'blocked')
    try {
        foreach ($language in $true,$false) {
            Test-LongReport $language
            Test-WriteFailures $language
            Test-CloseFailure $language
            Test-AppendFailure $language $false
            Test-AppendFailure $language $true
        }
        Test-ReportSaving
    } finally {
        [IO.File]::Delete($fixture)
        if ([IO.Directory]::Exists($tempLogs)) {
            foreach ($path in [IO.Directory]::GetFiles($tempLogs, '*.txt')) { [IO.File]::Delete($path) }
            [IO.Directory]::Delete($tempLogs)
        }
    }
}

function Test-ReportSaving {
    $logFolders = @($fixture, $tempLogs)
    function Test-ReportQueue([bool]$writeFails) {
        $ru = $false
        if ($writeFails) { $logFolders = @($fixture) }
        $run = @{ Operation = 'diagnose'; Started = Get-Date; Steps = $modern[0].Steps; Index = 0; Out = @{}; Err = @{} }
        function Start-RecoveryStep { $run.Second = $true }
        try {
            $save.Enabled = $false
            $status.Clear()
            $outputBox.Text = "Проверка 日本語`nWindows Resource Protection did not find any integrity violations.`n"
            Set-SyntheticOutput 'No component store corruption detected.' 0
            if (!$writeFails) {
                $path = $run.Writer.BaseStream.Name
                $interim = Get-Content -LiteralPath $path -Raw
                Assert-Check ($interim -match '(?s)\[Exit 0.*1/2.*DISM found no' -and $interim -notmatch 'verifyonly|Time taken') 'first step saved before SFC output'
            }
            Set-SyntheticOutput 'Windows Resource Protection could not perform the requested operation.' 1
            Assert-Check ($run.Second -and $status.Text -match '(?s)DISM found no.*SFC could not perform' -and !$run.FirstSummary -and $save.Enabled) 'both outcomes visible and reset after second step failure'
            if ($writeFails) {
                Assert-Check ($outputBox.Text -match '(?s)Could not save the interim.*save the log' -and (Get-ReportText) -match '(?s)Exit 0.*Exit 1') 'failed writes leave both steps for manual save'
                $run = @{ Steps=$modern[0].Steps; Index=0 }
                $outputBox.Clear()
                $status.Clear()
                Set-SyntheticOutput 'The operation completed successfully.' 3010
                Assert-Check (!$run.Second -and $status.Text -match 'skipped.*Restart.*Check system files' -and $outputBox.Text.Contains('[Exit 3010')) 'restart stops queue and directs manual verification'
            } else {
                $report = [IO.File]::ReadAllText($path)
                Assert-Check ($report.StartsWith($interim + '> sfc.exe') -and $report -match '(?s)Exit 1.*SFC could not perform.*Time taken' -and !$run.Writer) 'same report extended and closed'
            }
        } finally { if ($run.Writer) { $run.Writer.Dispose() } }
    }
    Test-ReportQueue $true
    Test-ReportQueue $false
    $saved = @(Get-ChildItem -LiteralPath $tempLogs -Filter '*.txt')
    Assert-Check ($saved.Count -eq 1 -and $outputBox.Text.IndexOf($saved[0].FullName, [StringComparison]::OrdinalIgnoreCase) -ge 0) 'completed run saved in fallback directory'
    $bytes = [IO.File]::ReadAllBytes($saved[0].FullName)
    Assert-Check ([BitConverter]::ToString($bytes,0,3) -eq 'EF-BB-BF' -and [Text.Encoding]::UTF8.GetString($bytes).Contains('Проверка 日本語')) 'UTF-8 BOM multilingual log'
}

# RichTextBox exposes LF text and replaces the selected range on a progress update.
function New-TestTextBuffer {
    $buffer = [pscustomobject]@{ Text=''; Offset=0; Length=0 }
    Add-Member -InputObject $buffer ScriptProperty TextLength { $this.Text.Length }
    Add-Member -InputObject $buffer ScriptMethod Clear { $this.Text = '' }
    Add-Member -InputObject $buffer ScriptMethod AppendText { param($value) $this.Text += $value.Replace("`r`n","`n") }
    Add-Member -InputObject $buffer ScriptMethod Select {
        param($offset,$length)
        $this.Offset = $offset
        $this.Length = $length
    }
    Add-Member -InputObject $buffer ScriptProperty SelectedText {
        $this.Text.Substring($this.Offset,$this.Length)
    } {
        param($value)
        $this.Text = $this.Text.Remove($this.Offset,$this.Length).Insert($this.Offset,$value.Replace("`r`n","`n"))
    }
    Add-Member -InputObject $buffer ScriptMethod ScrollToCaret {}
    $buffer
}

function Initialize-LogicOutput {
    $run = @{}
    $outputBox = New-TestTextBuffer
    $status = New-TestTextBuffer
    $progress = @{}
    $elapsed = @{}
    $timer = [pscustomobject]@{}
    Add-Member -InputObject $timer ScriptMethod Stop {}
    $choice = @{ SelectedIndex=0 }
    $start = @{}
    $stop = @{}
    $save = @{}
    $detailBox = @{}
}

if ($SessionTest) {
    $serviceLockName = "Local\WR-Test-$SessionTest"
    $ready = [Threading.EventWaitHandle]::OpenExisting("$serviceLockName-ready")
    $logFolders = @([IO.Path]::Combine([IO.Path]::GetTempPath(), "WR-$SessionTest"))
    . Initialize-LogicOutput
    if (!(Enter-Servicing)) { throw 'Test lock unavailable' }
    $run.Operation = 'diagnose'
    $run.Started = Get-Date
    $run.Process = @{ HasExited=$false }
    $run.Clock = @{ Elapsed=[timespan]::FromSeconds(6) }
    $outputBox.Text = "first line`n"
    Add-RecoveryOutput "[== 10% ==]`n" @{}
    Update-Recovery
    Add-RecoveryOutput "[== 20% ==]`nsecond line`n" @{}
    $run.Clock.Elapsed = [timespan]::FromSeconds(12)
    Update-Recovery
    [void]$ready.Set()
    Start-Sleep -Seconds 30
    return
}

function Invoke-GuiGroup($name, [scriptblock]$tests) {
    # These scenarios create and dispose their own localized forms.
    if ($name -in 'History','Dpi','Dialogs') { & $tests; return }
    . Initialize-RecoveryWindow -layoutDpi 96 -workArea (New-Object Drawing.Size 2560,1392)
    $fixture = Join-Path ([IO.Path]::GetTempPath()) ("Test Image " + [guid]::NewGuid() + '.wim')
    try {
        if ($name -in 'Appearance','WIM','Queue','Results','Reports','Hardware','Health','Collection') { $form.Show() }
        & $tests
    } finally {
        if ($run.Writer) { $run.Writer.Dispose() }
        $timer.Dispose()
        $form.Dispose()
        if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture }
    }
}

$aliases = @{}
if ($Gui) {
    $aliases.Layout = 'Appearance','Dpi','Dialogs'
    $aliases.SystemInfo = 'Hardware','Health','Collection'
    $suite = 'GUI'
    $groups = [ordered]@{
        History = { Test-HistoryWindow $true; Test-HistoryWindow $false }
        Appearance = { Test-MainWindow }
        Dpi = { Test-Dpi }
        Dialogs = { Test-LocalizedDialogs $true; Test-LocalizedDialogs $false }
        WIM = { Test-WimControls }
        Timer = { Test-TimerTick }
        Hardware = { Test-SystemInfo 2 }
        Health = { Test-SystemInfo 3 }
        Collection = {
            foreach ($language in $true,$false) {
                Test-CollectionStop $language
                Test-ReportCompletion $language
            }
        }
        Output = {
            Test-LiveOutput
            Test-OutputBurst
            foreach ($language in $true,$false) {
                Test-OutputLoss $language Out
                Test-OutputLoss $language Err
                Test-OutputLoss $language Out -LowMemory
            }
        }
        Queue = {
            foreach ($language in $true,$false) {
                Test-ElevationHandoff $language
                Test-ToolFailures $language
                Test-EmptySelection $language
                Test-StartFailure $language
            }
            Test-AdminSession
            Test-SkipDuringOutput
            Test-Queue 0 $false 7
            Test-Queue 0 $false
            Test-Queue 5 $false
            Test-Queue 0 $true
        }
        Results = {
            foreach ($language in $true,$false) {
                Test-GuidedResult $language
                Test-SkipButton $language
            }
        }
        Reports = {
            Test-ReportLinks
            foreach ($language in $true,$false) {
                Test-SupportCopy $language
                Test-ManualDestination $language
                Test-ReportProtection $language
            }
        }
    }
} elseif ($Integration) {
    $suite = 'Integration'
    $groups = [ordered]@{
        History = { Test-HistoryFiles }
        CBS = { Test-CbsDetails; Test-StepLogs $false; Test-StepLogs $true }
        Results = {
            . Initialize-LogicOutput
            foreach ($language in $true,$false) {
                Test-SfcWarnings $language
                Test-ConflictingOutput $language
            }
        }
        Reports = {
            . Initialize-LogicOutput
            Test-LogFallback
            Test-ReportReplacement
            Test-ReportPersistence
            Test-ReportFiles
            Test-SupportDestination $true
            Test-SupportDestination $false
            Test-ManualCancel $true
            Test-ManualCancel $false
            Test-InterruptedSession
        }
        WIM = {
            Test-NativeTools
            $fixture = Join-Path ([IO.Path]::GetTempPath()) ("Test Image " + [guid]::NewGuid() + '.wim')
            try {
                Test-WimFiles
                Test-WimSource $false
            } finally { [IO.File]::Delete($fixture) }
        }
        SystemInfo = { Test-SystemInfoModule; Test-InventoryMenu }
        Encoding = {
            $pages = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Nls\CodePage'
            Assert-Check ((Get-ToolEncoding 'chkdsk.exe').CodePage -eq [int]$pages.ACP -and (Get-ToolEncoding 'dism.exe').CodePage -eq [int]$pages.OEMCP) 'CHKDSK ANSI and DISM OEM'
        }
        Build = {
            . Initialize-RecoveryHost
            Assert-Check ($appVersion.Build -ge 0 -and $appVersion.Revision -eq -1) 'source version has no EXE build number'
            $appManifest = [xml](Get-Content -LiteralPath (Join-Path $repoRoot 'src\WindowsRecovery.manifest') -Raw)
            $controls = $appManifest.assembly.dependency.dependentAssembly.assemblyIdentity
            Assert-Check ($controls.name -eq 'Microsoft.Windows.Common-Controls' -and $controls.version -eq '6.0.0.0') 'native button styles in EXE'
            Test-SourceFiles
        }
    }
} else {
    $suite = 'Logic'
    $groups = [ordered]@{
        History = { Test-HistoryLogic }
        Plans = {
            Test-Plans
            Test-ServicingGuard
            Test-PlanBoundaries $true
            Test-PlanBoundaries $false
            Test-PlanHelp $true
            Test-PlanHelp $false
            Assert-Check ((Test-RussianUI @('ru-RU','en-US') 'en-US') -and (Test-RussianUI @() 'ru') -and
                !(Test-RussianUI @('rue-UA','ru-RU') 'ru-RU') -and !(Test-RussianUI @() 'de-DE')) 'unsupported UI languages fall back to English'
            Assert-Check ((Test-RussianUI @(' ') 'ru-RU') -and (Test-RussianUI $null 'RU-ru') -and
                !(Test-RussianUI @('ja-JP','ru-RU') 'ru-RU')) 'missing language uses system preference, explicit third locale uses English'
        }
        Results = {
            . Initialize-LogicOutput
            Test-Summaries
            foreach ($language in $true,$false) {
                Test-NextSteps $language
                Test-LocalizedResults $language
                Test-CommandResults $language
                Test-CompletionNotice $language
                Test-SplitOutput $language
                Test-ConflictingResults $language
                Test-StepOutcomes $language
                Test-DiskHistoryConflicts $language
            }
        }
        CBS = { Test-StoreSession $false }
        Reports = {
            . Initialize-LogicOutput
            Test-PortablePaths
            foreach ($language in $true,$false) { Test-WriteErrors $language }
        }
        WIM = {
            Test-StartupArguments
            Test-WimComparison $false
        }
        SystemInfo = {
            Test-HardwareFormatting
            Test-InfoQueries
        }
        Hardware = {
            . Initialize-LogicOutput
            Test-HardwareReport
            foreach ($language in $true,$false) {
                Test-InfoSources $language
                Test-HardwareLimits $language
            }
        }
        Health = {
            . Initialize-LogicOutput
            Test-HealthReport
            foreach ($language in $true,$false) {
                Test-StorageHistory $language
                Test-HealthHistory $language
            }
        }
        Collection = {
            . Initialize-LogicOutput
            Test-SystemInfo
            foreach ($language in $true,$false) { Test-PartialInfo $language }
        }
        Timer = {
            . Initialize-LogicOutput
            Test-ElapsedTime
            foreach ($language in $true,$false) { Test-ProgressPause $language }
            Test-Resume
        }
        Output = {
            . Initialize-LogicOutput
            Test-ProgressOutput
        }
        Encoding = { Test-OutputEncodings }
    }
}

$selected = if (!$Group) { $groups.Keys }
    elseif ($aliases.ContainsKey($Group)) { $aliases[$Group] }
    elseif ($groups.Contains($Group)) { $Group }
    else { throw "Unknown $suite group '$Group'. Available groups: $(@($groups.Keys) + @($aliases.Keys) -join ', ')" }
foreach ($name in $selected) {
    "Testing $suite group $name"
    if ($Gui) {
        $before = [RecoveryTests.BackgroundForm]::Activations
        Invoke-GuiGroup $name $groups[$name]
        Assert-Check ([RecoveryTests.BackgroundForm]::Activations -eq $before) "$name forms never activated"
    } else { & $groups[$name] }
}
if ($Group) { "$suite group $Group passed on PowerShell $($PSVersionTable.PSVersion)" }
else { "$suite tests passed on PowerShell $($PSVersionTable.PSVersion)" }
