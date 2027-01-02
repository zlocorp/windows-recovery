# Copyright (C) 2026 LWGAME TEAM
# SPDX-License-Identifier: GPL-3.0-only
# Keep this file UTF-8 with BOM for Windows PowerShell.
param([switch]$Launcher, [string]$Task, [string]$WimPath, [string]$WimIndex, [string]$WimStamp)

$ErrorActionPreference = 'Stop'
$entry = $MyInvocation.MyCommand.Path
$appName = 'LWGAME Windows Recovery'
$serviceLockName = 'Global\LWGAME.WindowsRecovery.Servicing'
$telegramUrl = 'https://t.me/lwgame'
function Test-RussianUI([string[]]$languages, $fallback) {
    $language = if ($languages -and ![string]::IsNullOrWhiteSpace($languages[0])) { $languages[0] } else { $fallback }
    $language -match '^ru(?:-|$)'
}
function Initialize-RecoveryHost {
    $uiLanguages = try { [Microsoft.Win32.Registry]::GetValue('HKEY_CURRENT_USER\Control Panel\Desktop', 'PreferredUILanguages', $null) } catch { $null }
    $ru = Test-RussianUI $uiLanguages $PSUICulture
    $drive = [IO.Path]::GetPathRoot([Environment]::SystemDirectory).TrimEnd('\')
    $windows = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $build = [int]$windows.CurrentBuildNumber
    $principal = New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
    $admin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
if ($MyInvocation.InvocationName -ne '.') { . Initialize-RecoveryHost }

$system = [Environment]::SystemDirectory
if (![Environment]::Is64BitProcess -and [Environment]::Is64BitOperatingSystem) {
    $system = Join-Path $env:windir Sysnative
}
if ($entry) {
    foreach ($required in '..\VERSION','SystemInfo.psm1') {
        if (![IO.File]::Exists((Join-Path $PSScriptRoot $required))) {
            if ($ru) { throw "Нет файла $required. Распакуйте архив исходников целиком и запустите Start.cmd." }
            throw "Missing $required. Extract the entire source ZIP and run Start.cmd."
        }
    }
    $projectVersion = [version][IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\VERSION')).Trim()
    if ($projectVersion.Revision -lt 0) { throw 'Expected X.Y.Z.B in VERSION.' }
    $appVersion = [version]$projectVersion.ToString(3)
    $windowType = 'Windows.Forms.Form'
    $hostPath = Join-Path $system 'WindowsPowerShell\v1.0\powershell.exe'
    $hostArgs = '-NoLogo -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "{0}"' -f $entry
    $hostStyle = 'Hidden'
} else {
    $entry = $hostPath = [Reflection.Assembly]::GetEntryAssembly().Location
    $appVersion = [Reflection.Assembly]::GetEntryAssembly().GetName().Version
    $windowType = 'RecoveryWindow'
    $hostArgs = ''
    $hostStyle = 'Normal'
}
function Get-LogFolders($path, $local) {
    # Do not resolve the drive here. Removable media can disappear before the first write.
    [IO.Path]::Combine([IO.Path]::GetDirectoryName($path), 'logs')
    if ($local) { [IO.Path]::Combine($local, 'LWGAME\WindowsRecovery\logs') }
}
if ($Launcher -and $MyInvocation.InvocationName -ne '.') {
    Start-Process -FilePath $hostPath -WindowStyle Hidden -WorkingDirectory $system -ArgumentList $hostArgs
    return
}
if ($MyInvocation.InvocationName -ne '.') {
    $logEntry = if ($MyInvocation.MyCommand.Path) { Join-Path (Split-Path -Parent $PSScriptRoot) 'Start.cmd' } else { $entry }
    $logFolders = @(Get-LogFolders $logEntry ([Environment]::GetFolderPath('LocalApplicationData')))
}

# Load the same helpers in the UI and in the isolated report runspace.
if ($MyInvocation.MyCommand.Path) {
    $infoSource = (Import-Module (Join-Path $PSScriptRoot 'SystemInfo.psm1') -Scope Local -PassThru -Force).Definition
} else {
    $reader = [IO.StreamReader]::new([Reflection.Assembly]::GetEntryAssembly().GetManifestResourceStream('SystemInfo.psm1'))
    try { $infoSource = $reader.ReadToEnd() } finally { $reader.Dispose() }
}
. ([scriptblock]::Create($infoSource))

function Get-RecoveryPlans([int]$osBuild, [bool]$ntfs) {
    $verify = 'sfc.exe /verifyonly'
    $scan = 'sfc.exe /scannow'
    $dism = 'dism.exe /Online /Cleanup-Image'
    $restore = "$dism /RestoreHealth /NoRestart"
    if ($osBuild -ge 9200) {
        @{ Id = 'diagnose'; Name = LocalText 'Диагностика без исправлений' 'Check Windows without making repairs'
           Steps = @("$dism /ScanHealth", $verify) }
        @{ Id = 'repair'; Name = LocalText 'Восстановление Windows' 'Repair Windows'
           Steps = @($restore, $scan) }
        @{ Id = 'info'; Name = LocalText 'Информация о системе' 'System information'; Steps = @() }
        @{ Id = 'health'; Name = LocalText 'Состояние и стабильность Windows' 'Windows health and stability'; Steps = @() }
    }
    @{ Id = 'verify'; Name = LocalText 'SFC: Проверить системные файлы' 'SFC: Check system files'
       Steps = @($verify) }
    @{ Id = 'sfc'; Name = LocalText 'SFC: Восстановить системные файлы' 'SFC: Repair system files'
       Steps = @($scan) }
    if ($osBuild -lt 9200) { return }
    @{ Id = 'quick'; Name = LocalText 'DISM: Быстрая проверка' 'DISM: Quick check'
       Steps = @("$dism /CheckHealth") }
    @{ Id = 'scan'; Name = LocalText 'DISM: Проверить хранилище' 'DISM: Scan the component store'
       Steps = @("$dism /ScanHealth") }
    @{ Id = 'restore'; Name = LocalText 'DISM: Восстановить хранилище' 'DISM: Repair the component store'
       Steps = @($restore) }
    if ($ntfs) {
        @{ Id = 'disk'; Name = LocalText 'CHKDSK: Проверить системный том' 'CHKDSK: Check the Windows drive'
           Steps = @("chkdsk.exe $drive /scan") }
    }
    if ($osBuild -ge 9600) {
        @{ Id = 'analyze'; Name = LocalText 'DISM: Анализ хранилища' 'DISM: Analyze the component store'
           Steps = @("$dism /AnalyzeComponentStore") }
        @{ Id = 'cleanup'; Name = LocalText 'DISM: Очистка хранилища' 'DISM: Clean up the component store'
           Steps = @("$dism /StartComponentCleanup /NoRestart") }
    }
}

function Get-SelectedPlan {
    # PowerShell treats the ComboBox's "no selection" index (-1) as the last plan.
    if ($choice.SelectedIndex -ge 0) { $plans[$choice.SelectedIndex] }
}

function Get-PlanHelp {
    $plan = Get-SelectedPlan
    if (!$plan) { return (LocalText 'Выберите операцию.' 'Select an operation.') }
    $logHint = LocalText 'Отчёт сохраняется в logs рядом с программой. Если запись недоступна, запасная папка — %LOCALAPPDATA%\LWGAME\WindowsRecovery\logs пользователя, от имени которого выполняется операция.' 'Reports go to logs next to the app. If writing fails, the fallback is %LOCALAPPDATA%\LWGAME\WindowsRecovery\logs for the account running this operation.'
    $logHint += LocalText ' Чтобы сохранить весь отчёт в другой папке, нажмите «Сохранить отчёт...». Перед тем как поделиться файлом, проверьте, нет ли в нём личных данных.' ' To save the full report in another folder, click "Save report...". Check the file for personal information before sharing it.'
    if ($plan.Id -in 'info','health') {
        $details = if ($plan.Id -eq 'info') {
            LocalText 'Windows, BIOS, устройства, состояние дисков и тома. Подробный отчёт добавляет прошивки, драйверы, параметры сна и запуска, дампа памяти и файла подкачки. С правами администратора доступны TPM, BitLocker, температура и износ SSD, а в подробном отчёте также наработка и ошибки накопителей.' 'Windows, BIOS, devices, drive health and volumes. The detailed report adds firmware, drivers, sleep, startup, crash dump and page file settings. Administrators can also see TPM, BitLocker, drive temperature and SSD wear, plus power-on hours and error counts in the detailed report.'
        } else {
            LocalText 'Сводка показывает проблемы с устройствами, дисками, свободным местом и обновлениями. Далее идут нагрузка, исправления Windows и коды ошибок. Подробный отчёт добавляет время загрузки и сбои обновлений. С правами администратора доступны WinRE, точки восстановления, события сбоев и результаты прошлых проверок.' 'The summary flags issues with devices, drives, free space and updates. It is followed by resource usage, Windows fixes and device error codes. The detailed report adds boot time and failed updates. Administrators can also see WinRE, restore points, crash events and previous checks.'
        }
        $access = LocalText 'Только чтение через CIM/WMI и другие средства Windows. Программа не запрашивает повышение прав и не запускает проверок. Прочерк означает, что значение недоступно. В TXT нет имени пользователя, имени компьютера, сетевых адресов и путей.' 'Read only, using CIM/WMI and other Windows tools. No elevation request or new scans. A dash means a value is unavailable. The TXT omits user and computer names, network addresses and paths.'
        $limit = LocalText 'Сбор можно остановить. Через 60 секунд программа завершит ожидание и сохранит доступную часть отчёта.' 'You can stop collection. After 60 seconds the app stops waiting and saves the available details.'
        $open = LocalText 'После сохранения нажмите «Открыть папку с отчётом» под итогом.' 'After saving, click “Open report folder” below the result.'
        return "$details`r`n`r`n$access`r`n`r`n$limit`r`n`r`n$logHint $open"
    }
    $steps = @(Get-SelectedSteps -ForHelp)
    $parts = @(for ($i = 0; $i -lt $steps.Count; $i++) {
        $command = $steps[$i]
        $description = switch -Wildcard (($command -split ' /Source:', 2)[0]) {
            '*/CheckHealth' {
                LocalText 'DISM смотрит, отмечала ли Windows раньше повреждения в хранилище компонентов. Файлы заново не проверяет и ничего не исправляет.' 'DISM checks whether Windows has already flagged a problem with the files it uses for updates and repairs. This quick check skips the file scan and makes no changes.'
                LocalText 'Если ошибок нет, но Windows по-прежнему работает со сбоями, выберите "Диагностика без исправлений". Она проверит и хранилище, и системные файлы.' 'If DISM reports no damage but Windows still has problems, choose "Check Windows without making repairs". This scans both the component store and your system files.'
            }
            '*/ScanHealth' {
                LocalText 'Windows хранит копии системных компонентов в папке WinSxS. Они нужны для установки обновлений и восстановления файлов. DISM проверит, нет ли повреждений в этом хранилище.' 'Windows keeps the files it needs for updates and repairs in the WinSxS folder. DISM scans this folder, known as the component store, for damage.'
                LocalText 'Этот шаг ничего не исправляет. Процент может долго не меняться. Дождитесь сообщения DISM о результате.' 'DISM reports any damage it finds without fixing it. The progress bar can stay at the same percentage for a while, even when the scan is still running. Wait for DISM to finish.'
            }
            '*/RestoreHealth*' {
                LocalText 'Сохраните работу. DISM проверит хранилище компонентов Windows и попробует восстановить повреждённые файлы. Исправные копии понадобятся SFC для восстановления системных файлов.' 'Save your work before you start. DISM checks the Windows component store and tries to repair any damage it finds. SFC can then use copies from this store to replace damaged system files.'
                if ($source.Tag) {
                    LocalText 'Программа повторно проверит файл и индекс WIM после запроса прав и перед запуском. Сверьте сборку, языки и обновления. DISM не будет обращаться к Центру обновления Windows.' 'The app rechecks the WIM file and index after elevation and before launch. Check the build, languages and updates. DISM will skip Windows Update for this repair.'
                } else {
                    LocalText 'Если нужных файлов нет на компьютере, DISM может скачать их через Центр обновления Windows. Если источник не найден, выберите подходящий файл install.wim и индекс своей редакции.' 'DISM may download missing files from Windows Update. If it can''t find the files, click "Choose WIM..." and select an install.wim file that matches your version of Windows. Enter the index for your edition.'
                }
                LocalText 'Если потребуется перезагрузка, программа сообщит об этом. Перезагрузить компьютер нужно будет самостоятельно.' 'If the report says you need to restart Windows, restart your PC when you''re ready. It won''t restart automatically.'
            }
            '*/verifyonly' {
                LocalText 'SFC проверит защищённые файлы, которыми Windows пользуется сейчас. Если файл повреждён или отсутствует, SFC сообщит об этом и оставит всё как есть.' 'SFC checks the system files that Windows protects. It reports missing or damaged files and leaves them as they are.'
                LocalText 'Личные документы в эту проверку не входят. Если SFC обнаружит нарушения целостности, сохраните отчёт и выберите восстановление Windows.' 'SFC skips your personal files. If SFC finds a problem with a system file, save the report and choose "Repair Windows".'
            }
            '*/scannow' {
                LocalText 'SFC проверит защищённые системные файлы. Если найдёт повреждения, попробует заменить файлы исправными копиями из хранилища Windows.' 'SFC checks protected system files. If it finds a damaged file, it tries to replace it with a working copy from the Windows component store.'
                LocalText 'Дождитесь итогового сообщения. Если часть файлов восстановить не удалось, сохраните отчёт. Подробности проверки Windows записывает в журнал CBS.log.' 'When the scan finishes, check the last message from SFC. If SFC couldn''t repair every file, save the report. You can find more details in the Windows log file CBS.log.'
            }
            '*/AnalyzeComponentStore' {
                LocalText 'DISM подсчитает, сколько места занимает хранилище WinSxS. Часть файлов Windows использует и в других папках, поэтому размер в Проводнике может отличаться.' 'DISM checks how much space the Windows component store (WinSxS) uses. File Explorer may show a different size because some files also appear in other Windows folders.'
                LocalText 'В конце отчёта вы увидите число устаревших пакетов и рекомендацию по очистке. По размеру резервных копий нельзя определить, сколько места освободится. Анализ ничего не удаляет.' 'At the end of the report, look for the number of old packages and the cleanup recommendation. The backup size alone can''t tell you how much space you could free up. This check leaves all files in place.'
            }
            '*/StartComponentCleanup*' {
                Get-CleanupNotice
                LocalText 'Сохраните работу и дождитесь завершения. Очистка может освободить место, но не устраняет повреждения. Программа не использует /ResetBase и не перезагружает компьютер.' 'Save your work and wait for cleanup to finish. Cleanup can free up disk space. It won''t repair damaged files, use the /ResetBase option or restart your PC.'
            }
            'chkdsk.exe *' {
                LocalText "CHKDSK проверит, как на диске $drive записаны сведения о файлах, папках и правах доступа. Диск останется доступен. Во время проверки компьютер может работать медленнее." "CHKDSK scans drive $drive for errors in file records, folders and access permissions. You can keep using the drive during the scan, though your PC may slow down."
                LocalText 'Windows может исправить часть ошибок сразу. Если понадобится проверка при перезагрузке, прочитайте указания в отчёте. Программа её не назначает. Полной проверки поверхности диска здесь нет.' 'Windows may fix some errors during the scan. If the drive needs another check at startup, follow the instructions in the report. You''ll need to schedule that check yourself. This scan doesn''t check every sector on the drive.'
            }
        }
        $label = LocalText 'Шаг' 'Step'
        "$label $($i+1): $command`r`n$($description -join "`r`n`r`n")"
    })
    if ($steps.Count -gt 1) {
        $parts += LocalText 'Для запуска SFC нужен код 0 от DISM. При явной ошибке, потере вывода или запросе перезагрузки программа остановится после первого шага.' 'SFC requires DISM exit code 0. An explicit error, lost output or a restart request stops the process after step 1.'
    }
    if ($steps -match '^(sfc|dism)\.exe ') {
        $parts += LocalText 'Проверяем путь службы TrustedInstaller. Перед изменениями показываем состояние службы и свободное место на диске Windows. На 100 % дождитесь выхода команды и чтения обоих потоков.' 'We check the TrustedInstaller path. Before making changes, we show the service status and free space on the Windows drive. At 100%, wait for exit and both output streams.'
    }
    if ($plan.Id -eq 'diagnose') {
        $parts += LocalText 'Если обе проверки чистые, откройте «Просмотр журнала надёжности системы» (perfmon /rel). Для поиска конфликта приложений см. инструкцию Microsoft «Выполнение чистой загрузки в Windows». Запишите исходные настройки служб и автозапуска, после проверки верните прежние настройки и перезагрузите Windows.' 'If both checks are clean, open Reliability Monitor (perfmon /rel). For app conflicts see Microsoft Support, “How to perform a clean boot in Windows”. Record the original service and startup settings, restore them after the test and restart Windows.'
    }
    if ($steps -match '^dism\.exe ') {
        $parts += LocalText 'При запуске программа попробует добавить /LogPath для отдельного журнала DISM. Точная команда и доступные журналы будут в отчёте. Записи журналов не меняют итог.' 'At launch the app will try to add /LogPath for a separate DISM log. See the report for the exact command and available logs. Log entries do not change the result.'
    }
    $notice = Get-SourceNotice $steps[0]
    if ($notice) { $parts += $notice }
    $parts += $logHint
    $parts += LocalText 'После первой записи нажмите «Открыть папку с отчётом». Пока идёт проверка, файл ещё пополняется.' 'Click “Open report folder” after the first save. The report is updated while the check runs.'
    $parts += LocalText 'Путь к журналу появится в конце отчёта. Чтобы начать, закройте справку и нажмите "Запустить".' 'To start, close this window and click "Run". When the last step finishes, you''ll find the log file location at the end of the report.'
    $parts -join "`r`n`r`n"
}

function Get-DismAdvice($command, $hex) {
    if ($command -match ' /LimitAccess\b' -and $hex -in '0x800F081F','0x800F0906') {
        return (LocalText 'Проверьте доступ к WIM, индекс и совместимость образа. Windows Update отключён для этой операции.' 'Check WIM access, index and compatibility. DISM cannot use Windows Update for this operation.')
    }
    # Match both Win32 errors and their HRESULT_FROM_WIN32 equivalents.
    switch ($hex -replace '^0x8007(?=[0-9a-f]{4}$)','0x0000') {
        '0x00000015' { LocalText 'Устройство не готово. Проверьте доступность источника и диска.' 'The device is not ready. Check that the source and drive are available.' }
        '0x00000032' { LocalText 'Операция не поддерживается. Сверьте команду с версией Windows.' 'This operation is not supported. Check the command against your Windows version.' }
        '0x000004C7' { LocalText 'Операция DISM отменена.' 'The DISM operation was cancelled.' }
        '0x00000570' { LocalText 'Файл или папка повреждены и не читаются. Подробности в журнале DISM.' 'A file or directory is corrupted and unreadable. See the DISM log for details.' }
        '0x000005B4' { LocalText 'Истекло время ожидания операции DISM.' 'The DISM operation timed out.' }
        '0x00000070' { LocalText 'Недостаточно места. Проверьте свободное место на дисках.' 'Not enough disk space. Check free space on your drives.' }
        '0x00000020' { LocalText 'Файл занят другим процессом. Повторите попытку позже.' 'A file is in use by another process. Try again later.' }
        '0x00000005' { LocalText 'DISM отказано в доступе. Проверьте права по журналу.' 'Access denied to DISM. Check the log for the affected resource.' }
        '0x00000002' { LocalText 'DISM не нашёл файл. Сверьте имя в журнале.' 'DISM could not find a file. Check its name in the log.' }
        '0x00000003' { LocalText 'DISM не нашёл путь. Проверьте доступность папки.' 'DISM could not find a path. Check that the folder is available.' }
        '0x00000057' { LocalText 'Недопустимый параметр. Сверьте команду в отчёте с версией Windows.' 'Invalid parameter. Check the reported command against this Windows version.' }
        '0x800F081F' {
            if ($command -match ' /RestoreHealth\b') { LocalText 'Не найдены файлы для восстановления. Проверьте источник или выберите подходящий WIM.' 'Repair files not found. Check the repair source or select a matching WIM.' }
            else { LocalText 'Не найден источник файлов для этой операции. Проверьте журнал DISM.' 'Source files for this operation were not found. Check the DISM log.' }
        }
        '0x800F0906' { LocalText 'Не удалось загрузить файлы. Проверьте источник и доступ к Windows Update.' 'Download failed. Check the source and whether Windows Update is allowed.' }
        '0x800F0831' { LocalText 'Ошибка хранилища компонентов. Проверьте в CBS.log, нет ли сведений об отсутствующем пакете.' 'Component store error. Check CBS.log for missing packages.' }
        '0x00003712' { LocalText 'Нарушена целостность хранилища компонентов. Проверьте CBS.log.' 'Component store inconsistency. Check CBS.log.' }
        '0x800F0922' { LocalText 'Возможны разные причины. Сверьте DISM.log и CBS.log за время операции.' 'Several causes are possible. Check DISM.log and CBS.log for this step.' }
    }
}

function Get-DismErrorCodes($text) {
    # Only explicit error lines from this step, never arbitrary numbers from earlier logs.
    $codes = @([regex]::Matches($text, '(?im)^[ \t]*(?:Ошибка|Error)[ \t]*:[ \t]*(0x[0-9a-f]{8}|[0-9]{1,10})[ \t]*\r?$') |
        ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
    $codes
}

function Get-DismOutputError($command, $text, $exitHex) {
    $codes = @(Get-DismErrorCodes $text)
    if (!$codes.Count) { return }
    $label = LocalText 'В выводе DISM' 'DISM output'
    if ($codes.Count -gt 1) { return " $label — $($codes -join ', ')." }
    $value = $codes[0]
    $hex = if ($value -like '0x*') { $value } else { '0x{0:X8}' -f [long]$value }
    if ($hex -eq $exitHex) { return }
    $hint = Get-DismAdvice $command $hex
    return (" $label — $value. $hint").TrimEnd()
}

function Get-StepResult($command, [int]$code, $nextStep) {
    $hex = '0x{0:X8}' -f $code
    if ($command -like 'dism.exe *') {
        if ($code -eq 3017) { return (LocalText 'DISM 3017. Операция не удалась. Для отката изменений выберите «Перезагрузка».' 'DISM 3017. Operation failed. Choose Restart to roll back the changes.') }
        if ($code -eq 3018) { return (LocalText 'DISM 3018. Операция не удалась. Перезагрузка для отката уже инициирована.' 'DISM 3018. Operation failed. A restart for rollback has already been initiated.') }
        if ($code -eq 3010) {
            if ($nextStep -eq 'sfc.exe /scannow') {
                return (LocalText 'SFC пропущен. Перезагрузите Windows и вручную выберите "SFC: Восстановить системные файлы".' 'SFC was skipped. Restart Windows, then manually select "SFC: Repair system files".')
            }
            if ($nextStep -eq 'sfc.exe /verifyonly') {
                return (LocalText 'SFC пропущен. Перезагрузите Windows и вручную выберите "SFC: Проверить системные файлы".' 'SFC was skipped. Restart Windows, then manually select "SFC: Check system files".')
            }
            return (LocalText 'Нужна перезагрузка. Сохраните работу и перезапустите Windows.' 'Save your work and restart Windows to finish.')
        }
        if ($code) {
            $hint = Get-DismAdvice $command $hex
            if (!$hint) { $hint = LocalText 'См. отчёт и журнал DISM за этот шаг.' 'See the report and the DISM log for this step.' }
            return (LocalText "DISM, код $code ($hex). $hint" "DISM exit code $code ($hex). $hint")
        }
    }
    if ($command -like 'chkdsk.exe *') {
        switch ($code) {
            1 { return (LocalText 'CHKDSK нашёл и исправил ошибки.' 'CHKDSK found and fixed errors.') }
            2 { return (LocalText 'CHKDSK выполнил или пропустил очистку диска. См. отчёт.' 'CHKDSK performed or skipped disk cleanup. See the report.') }
            3 { return (LocalText 'CHKDSK не смог проверить диск или исправить все ошибки.' 'CHKDSK could not check the disk or fix all errors.') }
        }
    }
    if ($code -ne 0) { return (LocalText "Код $code ($hex). См. отчёт." "Exit code $code ($hex). Check the report for details.") }
}

function New-OutputReader($stream, $encoding) {
    $reader = @{ Stream = $stream; Decoder = $encoding.GetDecoder(); Prefix = 0
        Buffer = New-Object byte[] 8192; Chars = New-Object char[] 8194 }
    $reader.Pending = $stream.BeginRead($reader.Buffer, 0, $reader.Buffer.Length, $null, $null)
    $reader
}

function Read-OutputChunk($reader) {
    if (!$reader.Pending -or !$reader.Pending.IsCompleted) { return }
    $pending = $reader.Pending
    $reader.Pending = $null
    $n = $reader.Stream.EndRead($pending)
    $offset = 0
    $count = $n
    if ($null -ne $reader.Prefix) {
        # A BOM can span multiple pipe reads. Without one keep the tool's code page.
        $count += $reader.Prefix
        $signature = [BitConverter]::ToString($reader.Buffer, 0, [Math]::Min(3, $count))
        if ($n -and $signature -in 'EF','EF-BB','FF','FE') {
            $reader.Prefix = $count
            $reader.Pending = $reader.Stream.BeginRead($reader.Buffer, $count, $reader.Buffer.Length - $count, $null, $null)
            return
        }
        $reader.Prefix = $null
        switch -Wildcard ($signature) {
            'EF-BB-BF' { $reader.Decoder = [Text.Encoding]::UTF8.GetDecoder(); $offset = 3 }
            'FF-FE*'   { $reader.Decoder = [Text.Encoding]::Unicode.GetDecoder(); $offset = 2 }
            'FE-FF*'   { $reader.Decoder = [Text.Encoding]::BigEndianUnicode.GetDecoder(); $offset = 2 }
        }
    }
    $length = $reader.Decoder.GetChars($reader.Buffer, $offset, ($count - $offset), $reader.Chars, 0, ($n -eq 0))
    if ($n) {
        $reader.Pending = $reader.Stream.BeginRead($reader.Buffer, 0, $reader.Buffer.Length, $null, $null)
    }
    if ($length) { New-Object string -ArgumentList $reader.Chars, 0, $length }
}

function Get-ToolEncoding($exe) {
    if ($exe -eq 'sfc.exe') { return [Text.Encoding]::Unicode }
    $pages = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Nls\CodePage'
    if ($exe -eq 'chkdsk.exe') { return [Text.Encoding]::GetEncoding([int]$pages.ACP) }
    return [Text.Encoding]::GetEncoding([int]$pages.OEMCP)
}

function New-DismStep($command, $folder) {
    $step = @{ Command=$command }
    if ($command -notlike 'dism.exe /Online *' -or $folder -notmatch '^[A-Za-z]:\\') { return $step }
    try {
        $dir = [IO.Directory]::CreateDirectory([IO.Path]::Combine($folder, 'DISM Logs'))
        if ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) { return $step }
        $path = [IO.Path]::Combine($dir.FullName, ([guid]::NewGuid().ToString('N') + '.log'))
        if ($path.Length -ge 256) { return $step }
        # Reserve a fresh file in the executing account. Never reuse an earlier log.
        $stream = [IO.File]::Open($path, 'CreateNew', 'Write', 'None')
        $stream.Dispose()
        $step.Path = $path
        $step.Command = $command.Insert('dism.exe /Online'.Length, (' /LogPath:"{0}"' -f $path))
    } catch { $step.Failure = Get-WriteFailure $_.Exception }
    $step
}

function Get-DismDetails($step) {
    if (!$step.Path) {
        (LocalText 'Отдельный журнал DISM недоступен. Использован стандартный путь Windows.' 'Separate DISM log unavailable. Windows default path used.') + " $($step.Failure)"
        return
    }
    $rotated = $step.Path + '.bak'
    if ([IO.File]::Exists($rotated)) {
        LocalText 'Журнал DISM сменился. В .bak остаётся только предыдущая часть, возможны пропуски.' 'DISM log rotated. Only the previous part is kept in .bak. Earlier entries may be missing.'
    }
    foreach ($path in $rotated,$step.Path) {
        if ($path -eq $rotated -and ![IO.File]::Exists($path)) { continue }
        try {
            if ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) { throw 'Unexpected link' }
            $file = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite, Delete')
            try {
                if (!$file.Length) { throw 'Empty' }
                if ($file.Length -gt 4MB) {
                    $file.Position = $file.Length - 4MB
                    LocalText 'Показаны данные из последних 4 МиБ.' 'Only the last 4 MiB were examined.'
                }
                $reader = [IO.StreamReader]::new($file)
                if ($file.Position) { [void]$reader.ReadLine() }
                $body = $reader.ReadToEnd()
            } finally { $file.Dispose() }
            "DISM   $path"
            $errors = [regex]::Matches($body, '(?im)^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d[ \t,]+(?:Error|Ошибка)\b[^\r\n]*')
            if (!$errors.Count) {
                LocalText 'Строк ошибок не найдено. Это не подтверждает исправность.' 'No error lines found. This does not establish health.'
            } else {
                for ($i=[Math]::Max(0,$errors.Count-5); $i -lt $errors.Count; $i++) {
                    $line = $errors[$i].Value
                    $line.Substring(0,[Math]::Min(400,$line.Length))
                }
            }
        } catch {
            (LocalText 'Журнал пуст или недоступен для чтения' 'Log empty or unreadable') + "   $path"
        }
    }
}

function Get-StoreSession($text, $start, $end) {
    $unknown = LocalText 'CBS.log: связь со сводкой не установлена. Возможны пропуски или параллельная работа.' 'CBS.log: summary not attributed. Entries may be missing or from concurrent work.'
    if (!$text -or !$text.EndsWith("`n") -or $text -match '(?i)\[SR\]|Scavenge|StartComponentCleanup') { return $unknown }
    $sessions = [regex]::Matches($text, '(?im)^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)[^\r\n]*?\bSession:\s*(\d+_\d+)\s+(initialized by client[^\r\n]*|finalized\b)')
    if ($sessions.Count -ne 2) { return $unknown }
    $open = $sessions[0]
    $close = $sessions[1]
    if ($open.Groups[3].Value -notmatch '^initialized by client DISM Package Manager Provider(?:,|$)' -or
        $close.Groups[3].Value -ne 'finalized' -or $open.Groups[2].Value -ne $close.Groups[2].Value -or
        $open.Groups[1].Value -le $start -or $close.Groups[1].Value -gt $end -or
        $open.Groups[1].Value -gt $close.Groups[1].Value) { return $unknown }
    $block = $text.Substring($open.Index, $close.Index-$open.Index)
    if ($block -notmatch '(?im)^[ \t]*Operation:[ \t]*Detect(?: and Repair)?[ \t]*\r?$' -or
        [regex]::Matches($block,'(?im)^\s*Summary\s*:?\s*$').Count -ne 1 -or
        $block -notmatch '(?ims)^\s*Summary\s*:?\s*$.*?^\s*Operation result:\s*0x[0-9a-f]+\s*$') { return $unknown }
    $block = ($block -split '(?im)^\s*Operation result:\s*0x[0-9a-f]+\s*$',2)[1]
    $counts = @{}
    foreach ($key in 'Detected','Repaired') {
        $hits = [regex]::Matches($block, "(?im)^\s*Total $key Corruption:\s*(\d{1,9})\s*$")
        if ($hits.Count -ne 1) { return $unknown }
        $counts[$key] = [int]$hits[0].Groups[1].Value
    }
    if ($counts.Repaired -gt $counts.Detected) { return $unknown }
    LocalText "CBS.log (DISM) — обнаружено: $($counts.Detected), исправлено: $($counts.Repaired)." "CBS.log (DISM) — detected: $($counts.Detected), repaired: $($counts.Repaired)."
}

function Get-StepTitle($command, $index, $count) {
    $action = switch -Wildcard (($command -split ' /Source:', 2)[0]) {
        '*/CheckHealth' { LocalText 'DISM ищет отметку о повреждении хранилища' 'DISM checks for a corruption flag' }
        '*/ScanHealth' { LocalText 'DISM проверяет хранилище компонентов Windows' 'DISM scans the Windows component store' }
        '*/RestoreHealth*' { LocalText 'DISM восстанавливает хранилище компонентов' 'DISM repairs the component store' }
        '*/AnalyzeComponentStore' { LocalText 'DISM оценивает размер хранилища компонентов' 'DISM analyzes component store size' }
        '*/StartComponentCleanup*' { LocalText 'DISM удаляет устаревшие компоненты' 'DISM removes superseded components' }
        '*/verifyonly' { LocalText 'SFC проверяет системные файлы' 'SFC checks system files' }
        '*/scannow' { LocalText 'SFC проверяет и восстанавливает файлы' 'SFC checks and repairs system files' }
        'chkdsk.exe *' { LocalText 'CHKDSK проверяет системный том' 'CHKDSK checks the Windows drive' }
        default { $command.Split(' ')[0] }
    }
    (LocalText 'Шаг {0} из {1}. {2}' 'Step {0} of {1}. {2}') -f ($index + 1), $count, $action
}

function Start-RecoveryStep {
    $command = $run.Steps[$run.Index]
    $blocked = Get-ServicingBlock $command
    if ($blocked) { Complete-Recovery $blocked; return }
    $stop.Enabled = !$run.Stop -and ($run.Index + 1 -lt $run.Steps.Count)
    $run.Dism = $null
    if ($command -like 'dism.exe *') {
        $run.Dism = New-DismStep $command $logFolders[1]
        $command = $run.Dism.Command
    }
    if ($command -match '/StartComponentCleanup\b') { $run.BeforeCleanup = Get-VolumeSample }
    $run.StepStart = [datetime]::Now
    $exe, $arguments = $command.Split([char[]]' ', 2)
    $progress.Value = 0
    $progress.Style = 'Marquee'
    $run.ProgressStart = $null
    $run.AtHundred = $null
    $run.WaitShown = $null
    $run.Title = Get-StepTitle $run.Steps[$run.Index] $run.Index $run.Steps.Count
    $run.LastOutput = $run.Clock.Elapsed.TotalSeconds
    $run.StepStatus = $run.Title
    $status.Text = $run.StepStatus
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo.FileName = Join-Path $system $exe
    $p.StartInfo.Arguments = $arguments
    $p.StartInfo.WorkingDirectory = $system
    $p.StartInfo.UseShellExecute = $false
    $p.StartInfo.CreateNoWindow = $true
    $p.StartInfo.RedirectStandardOutput = $true
    $p.StartInfo.RedirectStandardError = $true
    $encoding = Get-ToolEncoding $exe
    $errEncoding = $encoding
    if ($exe -eq 'sfc.exe') {
        $errEncoding = Get-ToolEncoding 'cmd.exe'
    }
    $run.Cbs = $null
    if ($exe -eq 'sfc.exe' -or $command -match '/(RestoreHealth|ScanHealth)\b') {
        $run.Cbs = Get-CbsBoundary (Join-Path $env:windir 'Logs\CBS\CBS.log')
    }
    try { [void]$p.Start() }
    catch {
        $p.Dispose()
        Complete-Recovery (Get-LaunchFailure $_.Exception $exe)
        return
    }
    $run.Process = $p
    $outputBox.AppendText(("> $command" + [Environment]::NewLine))
    $run.OutputStart = $outputBox.TextLength
    foreach ($pipe in 'Out','Err') {
        $run[$pipe] = $null
        $stream = $null
        try {
            if ($pipe -eq 'Out') { $stream = $p.StandardOutput.BaseStream }
            else { $stream = $p.StandardError.BaseStream; $encoding = $errEncoding }
            $run[$pipe] = New-OutputReader $stream $encoding
        } catch { Set-OutputLoss -stream $stream }
    }
}

function Get-CbsBoundary($path) {
    try {
        $file = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite, Delete')
        try {
            $end = $file.Length
            $size = [Math]::Min([long]512, $end)
            $file.Position = $end - $size
            $tail = New-Object byte[] $size
            if ($file.Read($tail, 0, $size) -ne $size) { return }
            @{ Path = $path; Offset = $end; Tail = $tail; Created = [IO.File]::GetCreationTimeUtc($path)
               Start = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture) }
        } finally { $file.Dispose() }
    } catch { return }
}

function Read-CbsAppend($boundary) {
    $unavailable = $null
    if (!$boundary) { return $unavailable }
    try {
        $file = [IO.File]::Open($boundary.Path, 'Open', 'Read', 'ReadWrite, Delete')
        try {
            # Reject rotation and truncation, including a log that grew past the old offset.
            $added = $file.Length - $boundary.Offset
            if ($added -le 0 -or $added -gt 16MB -or [IO.File]::GetCreationTimeUtc($boundary.Path) -ne $boundary.Created) { return $unavailable }
            $file.Position = $boundary.Offset - $boundary.Tail.Length
            $reader = New-Object IO.BinaryReader $file
            $tail = $reader.ReadBytes($boundary.Tail.Length)
            if ([Convert]::ToBase64String($tail) -cne [Convert]::ToBase64String($boundary.Tail)) { return $unavailable }
            $data = $reader.ReadBytes($added)
            if ($data.Length -ne $added) { return $unavailable }
        } finally { $file.Dispose() }
        $text = [Text.Encoding]::UTF8.GetString($data)
        if ($tail.Length -and $tail[-1] -ne 10) {
            $firstBreak = $text.IndexOf("`n")
            if ($firstBreak -lt 0) { return $unavailable }
            $text = $text.Substring($firstBreak + 1)
        }
        $text
    } catch { return }
}

function Get-CbsDetails($boundary) {
    $unavailable = LocalText 'CBS.log: сведения за этот шаг неполны или недоступны.' 'CBS.log: details for this step are incomplete or unavailable.'
    $text = Read-CbsAppend $boundary
    if (!$text) { return $unavailable }
    try {
        $names = @{}
        # Avoid allocating an array of every line in a multi-megabyte log.
        $lines = [IO.StringReader]::new($text)
        while ($null -ne ($line = $lines.ReadLine())) {
            if (!$line.Contains('[SR]')) { continue }
            # A buffered entry from an earlier check can arrive after the snapshot.
            if ($line -match '^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)' -and $Matches[1] -le $boundary.Start) { continue }
            if ($line -match '\[SR\]\s+Cannot repair member file\s+(?:\[(?:ml|l):[^\]]+\]\s*)?["'']([^"''\\]+)["'']') {
                $name = $Matches[1]
            } elseif ($line -match '\[SR\]\s+(?:Repairing (?:corrupted )?file|Repaired file|Could not reproject corrupted file):?\s+(.+?)(?:\s+from (?:the )?store\b|\s+by copying from backup\b|\s*;\s*source file in store\b)') {
                $path = $Matches[1] -replace '["'']\s*\[(?:ml|l):[^\]]+\]\s*["'']','\'
                $name = ($path -split '[\\/]')[-1] -replace '^\[(?:ml|l):[^\]]+\]\s*',''
                $name = $name.Trim('"',"'")
            } else { continue }
            if ($name -and $name -notmatch '[<>:"/\\|?*\x00-\x1f\uFFFD]') { $names[$name] = $true }
            if ($names.Count -gt 100) { break }
        }
        if ($names.Count) {
            $title = LocalText 'Файлы, упомянутые в CBS.log за время проверки SFC. Список может быть неполным или содержать записи другой проверки. Одинаковые имена объединены. По списку нельзя судить об исправлении каждого файла.' 'Files mentioned in CBS.log during the SFC check. The list may be incomplete or include entries from another check. Identical names are grouped. The list does not confirm individual repairs.'
            if ($names.Count -gt 100) {
                $names.Remove($name)
                $title += LocalText ' Показаны первые 100 имён.' ' Showing the first 100 names.'
            }
            return "$title`r`n  " + (($names.Keys | Sort-Object) -join "`r`n  ")
        }
        if ($text -match '\[SR\]') { return (LocalText 'В CBS.log есть записи SFC, но определить имена файлов за эту проверку не удалось.' 'CBS.log contains SFC entries, but no file names could be identified for this check.') }
        return (LocalText 'В прочитанной части CBS.log нет записей SFC.' 'No SFC entries were found in the part of CBS.log read for this check.')
    } catch { return $unavailable }
    $unavailable
}

function Add-RecoveryOutput([string]$chunk, $reader) {
    if (!$chunk -and (!$reader.Line -or $reader.Pending)) { return }
    # A pipe read can end in the middle of a line. Keep stdout and stderr separate.
    $restore = $run.Operation -in 'repair','restore' -and $run.Index -eq 0
    if ($restore) {
        if ($reader.LastCR -and $chunk.StartsWith("`n")) { $chunk = $chunk.Substring(1) }
        $reader.LastCR = $chunk.EndsWith("`r")
        $lines = ($reader.Line + $chunk) -split '\r\n|[\r\n]'
    } else { $lines = ($reader.Line + $chunk) -split '[\r\n]+' }
    $reader.Line = ''
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        $partial = ($i -eq $lines.Count - 1) -and $reader.Pending
        if ($partial) { $reader.Line = $line; continue }
        if ($restore -and !$reader.Unrepairable -and ($line -or $i -lt $lines.Count - 1)) {
            $reader.Unrepairable = Test-StoreRefusal $line $reader
        }
        if (!$line.Trim()) { continue }
        $diskProgress = $line -match '^\s*(?:Ход выполнения:\s*готово \d+ из \d+; стадия: \d+%; всего:|Progress:\s*\d+ of \d+ done; Stage: \d+%; Total:)\s*\d+%;\s*ETA:\s*(\d+:\d+:\d+)[. ]*$'
        if ($diskProgress) { $eta = $Matches[1] }
        $isProgress = $line -match '^\s*(?:\[[= ]*\d+(?:[.,٫．，]\d+)?\s*[%٪％][= ]*\]|Проверка\s+\d+(?:[.,٫．，]\d+)?\s*[%٪％]\s+завершена\.?|Verification\s+\d+(?:[.,٫．，]\d+)?\s*[%٪％]\s+complete\.?)\s*$'
        $run.LastOutput = $run.Clock.Elapsed.TotalSeconds
        if ($diskProgress -or $isProgress) {
            # Only the total, not the stage percentage, belongs on the CHKDSK bar.
            $percent = [regex]::Match($line, '(?<![\d.,٫．，])(\d{1,3})(?:[.,٫．，](\d+))?\s*[%٪％]', 'RightToLeft')
            if ($percent.Success) {
                $value = 0
                foreach ($digit in $percent.Groups[1].Value.ToCharArray()) {
                    $value = $value * 10 + [char]::GetNumericValue($digit)
                }
                if ($value -eq 100) {
                    foreach ($digit in $percent.Groups[2].Value.ToCharArray()) {
                        if ([char]::GetNumericValue($digit) -ne 0) { $value = 101; break }
                    }
                }
                if ($value -le 100) {
                    $progress.Style = 'Continuous'
                    if ($value -lt 100) { $run.AtHundred = $null }
                    elseif ($null -eq $run.AtHundred) { $run.AtHundred = $run.LastOutput }
                    $progress.Value = $value
                    $run.StepStatus = "$($run.Title)   $($percent.Value)"
                    if ($diskProgress) { $run.StepStatus += "   ETA $eta" }
                    $status.Text = $run.StepStatus
                }
            }
            if ($diskProgress) { continue }
        }
        if ($isProgress) {
            if ($null -eq $run.ProgressStart) { $run.ProgressStart = $outputBox.TextLength }
            $outputBox.Select($run.ProgressStart, ($outputBox.TextLength - $run.ProgressStart))
            $outputBox.SelectedText = $line.Trim() + [Environment]::NewLine
        } else {
            $run.ProgressStart = $null
            $outputBox.AppendText($line.TrimEnd() + [Environment]::NewLine)
        }
    }
    $outputBox.ScrollToCaret()
}

function Get-ReportText([int]$startAt = 0, [int]$endAt = $outputBox.TextLength) {
    $outputBox.Text.Substring($startAt, $endAt - $startAt) -replace '\r?\n', "`r`n"
}

function Get-WriteFailure($exception) {
    $cause = $exception.GetBaseException()
    if (($cause.HResult -band 0xffff) -eq 19) {
        return (LocalText 'Носитель защищён от записи. Выберите другой диск.' 'The drive is write-protected. Choose another drive.')
    }
    if (($cause.HResult -band 0xffff) -in 39,112) {
        return (LocalText 'На диске недостаточно места. Выберите другой диск.' 'Not enough disk space. Choose another drive.')
    }
    if ($cause -is [UnauthorizedAccessException]) {
        return (LocalText 'Нет прав на запись. Выберите другую папку.' 'Write access denied. Choose another folder.')
    }
    LocalText 'Не удалось записать файл. Проверьте папку и носитель.' 'Could not write the file. Check the folder and drive.'
}

function Save-RecoveryLog([switch]$Checkpoint, [switch]$Final) {
    # A progress line may still be replaced by the next pipe read.
    $end = if ($Checkpoint -and $null -ne $run.ProgressStart) { $run.ProgressStart } else { $outputBox.TextLength }
    if ($Checkpoint -and $end -le $run.SavedLength) { return }
    # Keep the CreateNew handle between steps so the final write only appends.
    if ($run.Writer) {
        try {
            $run.Writer.Write((Get-ReportText $run.SavedLength $end))
            $run.Writer.Flush()
            $run.SavedLength = $end
            if ($Final) { $run.Writer.Dispose(); $run.Writer = $null }
            return $run.LogPath
        } catch {
            try { if ($run.Writer.BaseStream) { $run.Writer.BaseStream.Dispose() } } catch { }
            $run.Writer = $null
            $run.PartialFile = $run.LogPath
            $run.ProgressStart = $null
            $outputBox.AppendText((LocalText 'Неполный файл' 'Incomplete file') + "   $($run.PartialFile)`r`n")
            $end = $outputBox.TextLength
        }
    }
    $file = '{0:yyyyMMdd-HHmmss-fff}-{1}-{2}.txt' -f $run.Started, $run.Operation, $PID
    foreach ($folder in $logFolders) {
        try {
            [void][IO.Directory]::CreateDirectory($folder)
            $path = [IO.Path]::Combine($folder, $file)
            $stream = [IO.File]::Open($path, 'CreateNew', 'Write', 'Read')
            try {
                $writer = New-Object IO.StreamWriter $stream, ([Text.Encoding]::UTF8)
                $writer.Write((Get-ReportText 0 $end))
                $writer.Flush()
                if ($Final) { $writer.Dispose() } else { $run.Writer = $writer }
                $run.LogPath = $path
                $run.SavedLength = $end
            } catch { $stream.Dispose(); throw }
            return $path
        } catch { $lastError = $_.Exception }
    }
    throw $lastError
}

function Get-CleanupNotice {
    $notice = if ($build -ge 10240) {
        LocalText 'DISM сразу удалит устаревшие версии компонентов. Автоматическое обслуживание ждёт не менее 30 дней после установки обновлённого компонента. Часовой лимит задания планировщика на эту команду не распространяется.' 'DISM removes superseded component versions immediately. Automatic maintenance waits at least 30 days after installing an updated component. The one-hour limit of the scheduled task does not apply to this command.'
    } else { LocalText 'DISM удалит устаревшие версии компонентов.' 'DISM removes superseded component versions.' }
    $notice + (LocalText ' Без рекомендации сначала выберите «Анализ хранилища». Если ответ «Нет» или пакетов нет, отмените очистку.' ' Without a recommendation, analyze the component store first. Cancel cleanup if the answer is No or there are no reclaimable packages.')
}

function Get-VolumeSample {
    try {
        $volume = Get-CimInstance -ClassName Win32_Volume -Filter "DriveLetter='$drive'" -Property DeviceID,FreeSpace -OperationTimeoutSec 3 -ErrorAction Stop
        if ($volume.DeviceID -and $null -ne $volume.FreeSpace) {
            @{ Id=$volume.DeviceID; Bytes=[long]$volume.FreeSpace; Time=[datetime]::Now.ToString('s') }
        }
    } catch { }
}

function Get-SpaceChange($before,$after,$restart) {
    if (!$before -or !$after -or $before.Id -ne $after.Id) {
        LocalText 'Разница неизвестна. Нет замера или изменился том.' 'Change unknown. Missing sample or volume changed.'
        return
    }
    $delta = $after.Bytes - $before.Bytes
    LocalText "Свободно, байт: $($before.Time) $($before.Bytes) → $($after.Time) $($after.Bytes). Разница: $delta. На неё влияют и другие процессы." "Free bytes: $($before.Time) $($before.Bytes) → $($after.Time) $($after.Bytes). Change: $delta. Other processes also affect it."
    if ($restart -ne $false) { LocalText 'Предварительный замер. Проверьте необходимость перезагрузки.' 'Preliminary measurement. Check whether a restart is required.' }
}

function Get-StoreSizes($text) {
    $labels = @(
        'Размер хранилища компонентов по данным проводника|Windows Explorer Reported Size of Component Store'
        'Фактический размер хранилища компонентов|Actual Size of Component Store'
        'Совместно с Windows|Shared with Windows'
        'Дата последней очистки|Date of Last Cleanup'
    )
    $values = foreach ($label in $labels) {
        $hits = [regex]::Matches($text,"(?im)^[ \t]*(?:$label)[ \t]*:[ \t]*([^\r\n]+)")
        if ($hits.Count -eq 1) { $hits[0].Groups[1].Value.Trim() } else { '?' }
    }
    if ($values -ne '?') {
        LocalText "Проводник: $($values[0]). Фактически: $($values[1]). Общие с Windows: $($values[2]). Последняя очистка: $($values[3])." "Explorer: $($values[0]). Actual: $($values[1]). Shared with Windows: $($values[2]). Last cleanup: $($values[3])."
        LocalText 'Жёсткие ссылки влияют на сумму размеров. Общие файлы, резерв Windows и теневые копии не показывают, сколько освободит очистка.' 'Hard links affect folder totals. Shared files, reserved storage and shadow copies do not predict cleanup savings.'
    }
}

function Get-StoreAnalysis($text) {
    $counts = [regex]::Matches($text, '(?im)^[ \t]*(?:Число освобождаемых пакетов|Number of Reclaimable Packages)[ \t]*:[ \t]*(.*)$')
    $flags = [regex]::Matches($text, '(?im)^[ \t]*(?:Рекомендуется очистка хранилища компонентов|Component Store Cleanup Recommended)[ \t]*:[ \t]*(.*)$')
    if ($counts.Count -ne 1 -or $flags.Count -ne 1 -or $text -match '(?m)^\s*(Ошибка|Error)\s*:') { return }
    $count = $counts[0].Groups[1].Value.Trim()
    if ($count -notmatch '^[0-9]+$') { return }
    $advice = switch ($flags[0].Groups[1].Value.Trim()) {
        { 'Да','Yes' -contains $_ } { LocalText 'DISM рекомендует очистку.' 'DISM recommends cleanup.' }
        { 'Нет','No' -contains $_ } { LocalText 'DISM не рекомендует очистку.' 'DISM does not recommend cleanup.' }
    }
    if ($advice) {
        if ($count -match '^0+$' -and $flags[0].Groups[1].Value.Trim() -in 'Да','Yes') { $advice = LocalText 'Нет пакетов для очистки.' 'No packages to clean up.' }
        LocalText "$advice Устаревших пакетов для удаления: $count. Очистка не запускалась." "$advice Reclaimable packages: $count. Cleanup did not run."
    }
}

function Get-SfcSummary($command, $text, $code, $outcome = @{}) {
    # Some Windows resources wrap a sentence across two lines.
    $text = $text -replace 'ё','е'
    $patterns = @{
        clean = 'Защита ресурсов Windows не обнаружила нарушений целостности|Windows Resource Protection did not find any integrity violations'
        found = '(?:Программа защиты|Защита) ресурсов Windows обнаружила нарушения целостности(?:\. Подробные сведения.*)?|Windows Resource Protection found integrity violations'
        fixed = '(?:Программа защиты|Защита) ресурсов Windows обнаружила поврежденные файлы и успешно их восстановила|Windows Resource Protection found corrupt files and successfully repaired them'
        partial = '(?:Программа защиты|Защита) ресурсов Windows обнаружила поврежденные файлы, но не (?:может|смогла) восстановить некоторые из них|Windows Resource Protection found corrupt files but was unable to fix some of them'
        failed = 'Защита ресурсов Windows не может выполнить запрошенную операцию|Защите ресурсов Windows не удается запустить службу восстановления|Windows Resource Protection could not (?:perform the requested operation|start the repair service)'
    }
    $flat = $text -replace '\s+', ' '
    if ($flat -match 'Сейчас выполняется другая операция обслуживания или восстановления|Another servicing or repair operation is currently running') {
        $outcome.State = 'busy'
        return (LocalText 'SFC: уже выполняется другая операция обслуживания. Дождитесь её завершения и повторите SFC.' 'SFC: another servicing operation is running. Wait for it to finish and run SFC again.')
    }
    if ($flat -match 'Для завершения восстановления системы требуется перезагрузка|There is a system repair pending which requires reboot to complete') {
        $outcome.State = 'restart'
        return (LocalText 'SFC: предыдущее восстановление не завершено. Перезагрузите Windows и повторите SFC.' 'SFC: a previous repair is pending. Restart Windows and run SFC again.')
    }
    $states = @(
        foreach ($state in $patterns.Keys) {
            $pattern = $patterns[$state].Replace(' ', '\s+')
            if ($text -match "(?m)^\s*(?:$pattern)\.?\s*$") { $state }
        }
    )
    if ($flat -match 'метаданные компонентов повреждены|component metadata is corrupt') {
        $outcome.State = 'metadata'
        return (LocalText 'SFC: не удалось определить результат. Повреждены метаданные компонентов. Проверьте хранилище DISM.' 'SFC: Could not determine the result. Component metadata is corrupt. Scan the component store with DISM.')
    }
    $reboot = $flat -match 'Изменения, сделанные при восстановлении системных файлов, вступят в силу только после перезагрузки|The system file repair changes will take effect after the next reboot'
    $queued = $flat -match 'В очереди на восстановление находится максимально допустимое количество файлов|The maximum number of files have been queued for repair'
    $limit = $flat -match 'Восстановлено максимально допустимое количество файлов|The maximum number of files have been repaired'
    if ($reboot -or $queued -or $limit) {
        if ($command -ne 'sfc.exe /scannow') { return }
        $outcome.State = if ($reboot -or $queued) { 'restart' } else { 'partial' }
        if ($queued) { return (LocalText 'SFC: очередь восстановления заполнена. Перезагрузите Windows и повторите SFC.' 'SFC: repair queue full. Restart Windows and run SFC again.') }
        if ($limit) {
            $message = LocalText 'SFC: достигнут лимит исправлений. Остались повреждённые файлы. Повторите SFC.' 'SFC: repair limit reached. Damaged files remain. Run SFC again.'
            if (!$reboot) { return $message }
        } elseif ($states.Count -eq 1 -and $states[0] -eq 'fixed' -and !$code) {
            return (LocalText 'SFC: исправления вступят в силу после перезагрузки Windows.' 'SFC: repairs take effect after you restart Windows.')
        } else {
            $message = LocalText 'SFC: полное восстановление не подтверждено.' 'SFC: full repair is unconfirmed.'
        }
        return $message + (LocalText ' Требуется перезагрузка.' ' Restart Windows.')
    }
    if ($states.Count -ne 1) { return }
    switch ($states[0]) {
        clean { if (!$code) { $outcome.State = 'clean'; LocalText 'SFC не обнаружил нарушений целостности.' 'SFC found no integrity violations.' } }
        found { $outcome.State = 'found'; LocalText 'SFC обнаружил нарушения целостности.' 'SFC found integrity violations.' }
        failed { LocalText 'SFC не смог выполнить проверку.' 'SFC could not perform the check.' }
        fixed {
            if (!$code -and $command -eq 'sfc.exe /scannow') {
                $outcome.State = 'fixed'
                LocalText 'SFC восстановил все обнаруженные повреждённые файлы.' 'SFC repaired all corrupt files it found.'
            }
        }
        partial {
            if ($command -eq 'sfc.exe /scannow') {
                $outcome.State = 'partial'
                LocalText 'SFC не смог восстановить все повреждённые файлы.' 'SFC could not repair all corrupt files.'
            }
        }
    }
}

function Test-StoreRefusal($line, $reader) {
    # Keep only a matching prefix on this pipe, never join unrelated lines from the report.
    $part = $line.Trim() -replace '[ \t]+',' '
    $joined = "$($reader.RefusalPrefix) $part"
    $reader.RefusalPrefix = $null
    if (!$part) { return $false }
    foreach ($candidate in $part,$joined) {
        foreach ($phrase in 'Хранилище компонентов восстановить невозможно','The component store cannot be repaired') {
            if ($candidate -eq $phrase -or $candidate -eq "$phrase.") { return $true }
            if ($phrase.StartsWith("$candidate ", 'OrdinalIgnoreCase')) {
                $reader.RefusalPrefix = $candidate
                return $false
            }
        }
    }
    $false
}

function Test-DismFailure($command, $text, $unrepairable) {
    if ($command -like 'dism.exe */RestoreHealth *') {
        if ($unrepairable) { return $true }
        if ($null -eq $unrepairable) {
            $reader = @{}
            foreach ($line in $text -split '\r\n|[\r\n]') {
                if (Test-StoreRefusal $line $reader) { return $true }
            }
        }
    }
    $command -like 'dism.exe *' -and $text -match '(?im)^\s*(?:Сбой восстановления|The restore operation failed|(?:Ошибка|Error)\s*:)'
}

function Get-DiskResult($text) {
    # A failed online scan overrides even a clean or corrected line. Windows also spells it "occured".
    if ($text -match '(?im)^[ \t]*(?:A snapshot error occurr?ed while scanning this drive|Snapshot creation failed|Snapshot was deleted)(?:\.|\s*$)' -or
        $text -match '(?im)^[ \t]*(?:При сканировании этого диска произошла ошибка моментального снимка|Сбой создания моментального снимка|Моментальный снимок удал[её]н)(?:\.|\s*$)') {
        return 'snapshotFailed'
    }
    $cleanDisk = $text -match '(?m)^\s*Windows (?:проверила файловую систему и не обнаружила проблем|has (?:scanned|checked) the file system and found no problems)\.?\s*$'
    $problems = $text -match '(?m)^\s*(?:Система )?Windows [^\r\n]*(?:found problems|обнаружила (?:проблемы|ошибки)|обнаружены проблемы)'
    $corrected = $text -match '(?m)^\s*Windows (?:has made corrections to the file system|внесла исправления в файловую систему)\.?\s*$'
    if ($cleanDisk -and ($problems -or $corrected)) { return 'conflict' }
    if ($cleanDisk) { return 'clean' }
    if ($corrected) { return 'corrected' }
    if ($problems) { return 'problems' }
}

function Get-RecoverySummary($command, $text, [int]$code = 0, $nextStep, $outcome = @{}) {
    $outcome.State = 'unknown'
    $unknown = LocalText 'Не удалось определить результат. См. вывод в отчёте.' 'Could not determine the result. See the output in the report.'
    if ($command -like 'sfc.exe *') {
        $summary = Get-SfcSummary $command $text $code $outcome
        if ($summary) { return $summary }
        if ($code) { return ("SFC: $unknown (0x{0:X8})" -f $code) }
        return "SFC: $unknown"
    }
    $quick = $command -like '*/CheckHealth'
    if ($command -like 'dism.exe *') {
        if ($code -in 3010,3017,3018) { $outcome.State = 'restart' }
        elseif ($command -like '*/RestoreHealth *' -and (('0x{0:X8}' -f $code) -in '0x800F081F','0x800F0906' -or
            $text -match '(?im)^\s*(?:Ошибка|Error)\s*:\s*0x800F(?:081F|0906)\s*$')) { $outcome.State = 'source' }
    }
    $outcome.DismFailure = $code -in 0,3010 -and (Test-DismFailure $command $text $outcome.Unrepairable)
    if ($outcome.DismFailure) {
        $result = if ($code -eq 3010) {
            LocalText 'DISM сообщил об ошибке. Код 3010 требует перезагрузки, но противоречит выводу. Проверьте отчёт.' 'DISM reported an error. Exit code 3010 requires a restart but conflicts with the output. Check the report.'
        } else {
            LocalText 'DISM сообщил об ошибке. Вывод противоречит коду 0.' 'DISM reported an error. The output conflicts with exit code 0.'
        }
        $result += Get-DismOutputError $command $text ('0x{0:X8}' -f $code)
        if ($nextStep) { $result += LocalText ' SFC пропущен.' ' SFC was skipped.' }
        return $result
    }
    if ($command -like 'chkdsk.exe *') {
        $diskResult = Get-DiskResult $text
        if ($diskResult -eq 'snapshotFailed') {
            $reason = LocalText 'Ошибка снимка тома. Проверка не завершена.' 'Volume snapshot error. The scan did not finish.'
            return ("CHKDSK: $reason (0x{0:X8})" -f $code)
        }
        if ($diskResult -eq 'conflict') {
            $reason = LocalText 'Противоречивые сведения.' 'Conflicting results.'
            return ("CHKDSK: $reason $unknown (0x{0:X8})" -f $code)
        }
        if ($diskResult -eq 'clean' -and $code -eq 1) {
            return (LocalText 'CHKDSK: код 1 противоречит сообщению об отсутствии ошибок. Проверьте отчёт.' 'CHKDSK: exit code 1 conflicts with the report of no problems. Check the log.')
        }
        if ($diskResult -eq 'clean' -and !$code) {
            return (LocalText 'CHKDSK не обнаружил проблем с файловой системой.' 'CHKDSK found no file system problems.')
        }
    }
    if ($code) {
        $result = Get-StepResult $command $code $nextStep
        if ($command -like 'dism.exe *') { $result += Get-DismOutputError $command $text ('0x{0:X8}' -f $code) }
        if ($code -ne 3010 -and $nextStep -like 'sfc.exe *') {
            $result += LocalText ' SFC пропущен.' ' SFC was skipped.'
        }
        return $result
    }
    if ($command -like 'dism.exe *') {
        $summary = "DISM: $unknown"
        if ($command -like '*/AnalyzeComponentStore') {
            $analysis = Get-StoreAnalysis $text
            if ($analysis) { return $analysis }
        } else {
            $states = @(
                if ($text -match '(?m)^\s*(Повреждение хранилища компонентов не обнаружено|No component store corruption detected)\.?\s*$') { 'clean' }
                if ($text -match '(?m)^\s*(Хранилище компонентов подлежит восстановлению|The component store is repairable)\.?\s*$') { 'repairable' }
                if ($text -match '(?m)^\s*(Хранилище компонентов восстановить невозможно|The component store cannot be repaired)\.?\s*$') { 'broken' }
                if ($text -match '(?m)^\s*(Восстановление выполнено успешно|The restore operation completed successfully)\.?\s*$') { 'restored' }
            )
            if ($states.Count -eq 1 -and ($quick -or $command -like '*/ScanHealth')) {
                $outcome.State = $states[0]
                switch ($states[0]) {
                    clean { $summary = LocalText 'DISM не выявил повреждений хранилища.' 'DISM found no component store corruption.' }
                    repairable { $summary = LocalText 'DISM: хранилище повреждено, его можно восстановить.' 'DISM: the component store is damaged and can be repaired.' }
                    broken { $summary = LocalText 'DISM: повреждённое хранилище восстановить невозможно.' 'DISM cannot repair the damaged component store.' }
                }
            } elseif ($states.Count -eq 1 -and $states[0] -eq 'restored' -and $command -like '*/RestoreHealth *') {
                $outcome.State = 'restored'
                $summary = LocalText 'DISM успешно завершил восстановление хранилища.' 'DISM completed the component store repair successfully.'
            } elseif (!$states.Count -and $command -like '*/StartComponentCleanup *' -and $text -match '(?m)^\s*(Операция успешно завершена|The operation completed successfully)\.?\s*$') {
                $summary = LocalText 'DISM завершил очистку хранилища.' 'DISM finished component store cleanup.'
            }
        }
        if ($quick) { $summary += LocalText ' Сканирование не проводилось.' ' No scan was performed.' }
        return $summary
    }
    $unknown
}

# The same read-only functions run in the dialog worker and in the logic tests.
$historyTools = {
function Open-HistoryFile($path) {
    if ($path -notmatch '^[a-z]:\\[^:]+$' -or [IO.Path]::GetFullPath($path) -ne $path -or
        [IO.DriveInfo]::new($path.Substring(0,3)).DriveType -eq 'Network') { throw 'Local file required' }
    for ($item = $path; $item; $item = [IO.Path]::GetDirectoryName($item)) {
        if ([IO.File]::GetAttributes($item) -band [IO.FileAttributes]::ReparsePoint) { throw 'Redirected path' }
    }
    [IO.File]::Open($path, 'Open', 'Read', 'Read')
}

function Read-HistoryReport($path) {
    if ([IO.Path]::GetExtension($path) -ne '.txt') { throw 'Expected TXT' }
    $stream = Open-HistoryFile $path
    try {
        if ($stream.Length -gt 8MB) { throw 'Report too large' }
        $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8, $true)
        $text = $reader.ReadToEnd().TrimEnd() -replace '\r\n?', "`n"
    } finally { $stream.Dispose() }
    $lines = $text -split "`n"
    if ($lines.Count -lt 3 -or $lines[1] -notlike 'PowerShell *' -or
        $lines[2] -notmatch '^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)\s+(.+)$') { return }
    $time = $Matches[1]
    $title = $Matches[2]
    $end = $lines[-1]
    $summary = LocalText 'Незавершённая запись' 'Unfinished record'
    $finished = $false
    if ($end -match '^(Время работы|Time taken)\s+\d+:\d\d:\d\d$') {
        $finished = $true
        $summary = (($text -split '\n{2,}') | Where-Object { $_ -and $_ -notmatch '^(Рекомендация|Recommendation|Время работы|Time taken)\s+' } | Select-Object -Last 1) -split "`n" | Select-Object -First 1
    } elseif ($end -match '^(Сведения о (системе|состоянии Windows) собраны\.|Не удалось получить сведения о |Неполный отчёт\.|Incomplete report\.|Windows health information collected\.|System information collected\.|Could not read (system|Windows health) information\.)') {
        $finished = $true
        $summary = $end
    }
    if (!$summary) { $summary = LocalText 'Итог не распознан' 'Result not recognized' }
    $summary = $summary.Substring(0,[Math]::Min(240,$summary.Length))
    $access = if ($text -match '(?m)^(?:WR Access|Права WR): (Admin|User|Администратор|Пользователь)$') { $Matches[1] } else { '?' }
    $tools = [ordered]@{}
    foreach ($chunk in @([regex]::Split($text,'(?m)^> ') | Select-Object -Skip 1)) {
        if ($chunk -notmatch '^(?i)(dism|sfc|chkdsk)\.exe ([^\n]+)') { continue }
        $tool = $Matches[1].ToUpperInvariant()
        $argsLine = $Matches[2] -replace ' /LogPath:(?:"[^"]+"|\S+)',''
        $exit = if ($chunk -match '(?m)^\[Exit (-?\d+) / 0x[0-9a-f]+\]$') { $Matches[1] } else { '?' }
        $result = if ($chunk -match '(?m)^(?:Промежуточный итог|Interim result) \d+/\d+\s+([^\n]+)') { $Matches[1] } else { $summary }
        $tools[$tool] = "$argsLine | Exit $exit | $result"
    }
    [pscustomobject]@{ Path=$path; Time=$time; Title=$title; OS=$lines[0]; Access=$access; Finished=$finished
        Summary=$summary; Tools=$tools; Text=$text; Label="$time   $title — $summary" }
}

function Get-HistoryIndex($folders) {
    $items = @{}
    $notes = @()
    foreach ($folder in ($folders | Select-Object -Unique)) {
        try {
            if (![IO.Directory]::Exists($folder)) { $notes += "$folder — ?"; continue }
            if ([IO.File]::GetAttributes($folder) -band [IO.FileAttributes]::ReparsePoint) { throw 'Redirected folder' }
            $files = [IO.Directory]::GetFiles($folder,'*.txt')
        } catch { $notes += "$folder — ?"; continue }
        foreach ($path in $files) {
            try { $row = Read-HistoryReport $path }
            catch { $notes += "$path — ?"; continue }
            if (!$row) { continue }
            $key = [IO.Path]::GetFileName($path)
            $old = $items[$key]
            if ($old -and $old.Time -eq $row.Time -and $old.Title -eq $row.Title -and $old.Finished -ne $row.Finished) {
                if ($old.Finished) { $row,$old = $old,$row }
                $row.Label += LocalText ' (+ промежуточный)' ' (+ checkpoint)'
                $row | Add-Member NoteProperty Partial $old.Path
            } elseif ($old) { $key = $path }
            $row.Text = $null
            $items[$key] = $row
        }
    }
    [pscustomobject]@{ Rows=@($items.Values | Sort-Object Time -Descending); Notes=$notes }
}

function Open-IndexedReport($item,$folders) {
    if ([IO.Path]::GetDirectoryName($item.Path) -notin $folders) { throw 'Outside history' }
    $row = Read-HistoryReport $item.Path
    if (!$row -or $row.Time -ne $item.Time -or $row.Title -ne $item.Title) { throw 'Changed report' }
    $row
}

function Compare-HistoryReports($before,$after) {
    LocalText 'До → после. Проверьте, что это один компьютер. Пропуски не подтверждают исправление или удаление.' 'Before → after. Check that both reports are from the same PC. Gaps do not prove repair or removal.'
    "$($before.Time) → $($after.Time)"
    "$($before.OS) → $($after.OS)"
    "$($before.Title) → $($after.Title)"
    if ($before.Time -eq $after.Time) { LocalText 'Одинаковое время. Порядок не установлен.' 'Same timestamp. Order unknown.' }
    if ($before.OS -ne $after.OS) { LocalText 'Разные версии или сборки Windows.' 'Different Windows versions or builds.' }
    if ($before.Access -eq '?' -or $before.Access -ne $after.Access -or $before.Title -ne $after.Title -or
        !$before.Finished -or !$after.Finished -or ($before.Summary + $after.Summary) -match 'Incomplete|Неполный') {
        LocalText 'Часть полей несопоставима. Проверьте права, полноту, объект и подробность отчётов.' 'Some fields are not comparable. Check privileges, completeness, target and detail level.'
    }
    "$($before.Summary) → $($after.Summary)"
    foreach ($tool in @(@($before.Tools.Keys) + @($after.Tools.Keys) | Select-Object -Unique)) {
        $a = $before.Tools[$tool]
        $b = $after.Tools[$tool]
        if (!$a) { $a = '?' }
        if (!$b) { $b = '?' }
        if (($a -split ' \| ')[0] -ne ($b -split ' \| ')[0]) {
            LocalText "$tool — разные команды или объекты, либо нет данных." "$tool — different commands or targets, or missing data."
        }
        "$tool   $a → $b"
    }
    if (!$before.Tools.Count -or !$after.Tools.Count) {
        # Only compare observations. Never infer that a missing row was removed.
        $sets = foreach ($report in $before,$after) {
            $lines = [ordered]@{}
            $section = ''
            foreach ($line in ($report.Text -split "\n" | Select-Object -Skip 3)) {
                if ($line -match '^\[.+\]$') { $section = $line; continue }
                if ($line.Trim()) { $lines["$section $line"] = $true }
            }
            $lines
        }
        LocalText 'Строки, которые есть только в одном отчёте' 'Lines present in only one report'
        foreach ($i in 0,1) {
            "—— $(@($before,$after)[$i].Time) ——"
            foreach ($line in $sets[$i].Keys) { if (!$sets[1-$i].Contains($line)) { $line } }
        }
    }
}

function Find-HistoryLines($paths,[datetime]$from,[datetime]$until) {
    if ($until -le $from) { throw 'Invalid interval' }
    foreach ($path in $paths) {
        $found = $shown = 0
        $partial = $false
        $stream = $null
        $path
        try {
            $stream = Open-HistoryFile $path
            $reader = [IO.StreamReader]::new($stream,[Text.Encoding]::UTF8,$true)
            # Bound even a single unterminated line. Stop between complete records.
            $buf = [char[]]::new(65536)
            $tail = ''
            $remaining = 32MB
            while ($remaining -gt 0) {
                $read = $reader.Read($buf,0,$buf.Length)
                if (!$read) { break }
                $remaining -= $read
                $block = $tail + [string]::new($buf,0,$read)
                if ($reader.EndOfStream -and !$block.EndsWith("`n") -and $block.Length -le 65536) { $block += "`n" }
                $last = $block.LastIndexOf([char]10)
                $tail = $block.Substring($last+1)
                foreach ($match in [regex]::Matches($block.Substring(0,$last+1),'(?m)^(\d{4}-\d\d-\d\d[ T]\d\d:\d\d:\d\d)[^\n]*')) {
                    $when = [datetime]::MinValue
                    if (![datetime]::TryParseExact($match.Groups[1].Value.Replace('T',' '),'yyyy-MM-dd HH:mm:ss',[cultureinfo]::InvariantCulture,'None',[ref]$when)) { continue }
                    if ($when -lt $from -or $when -ge $until) { continue }
                    $found++
                    if ($shown -lt 200) {
                        $line = $match.Value.TrimEnd()
                        if ($line.Length -gt 512) { $line = $line.Substring(0,512) + '…' }
                        $line
                        $shown++
                    }
                }
                if ($tail.Length -gt 65536) { $partial = $true; break }
            }
            if ($tail -or (!$remaining -and !$reader.EndOfStream)) { $partial = $true }
        } catch {
            if (!$stream) { LocalText 'Файл недоступен.' 'File unavailable.'; continue }
            $partial = $true
        } finally { if ($stream) { $stream.Dispose() } }
        if ($partial) { LocalText 'Неполное чтение. Подсчёт только по прочитанным полным строкам.' 'Partial read. Counts cover complete lines read only.' }
        LocalText "Найдено: $found. Показано: $shown." "Found: $found. Shown: $shown."
    }
}

function Get-UpdateTimeline($searcher,$filter) {
    $filter = $filter.Trim()
    if ($filter -and $filter -notmatch '^(KB)?[0-9]+$') { LocalText 'Укажите номер KB или оставьте поле пустым.' 'Enter a KB number or leave the field blank.'; return }
    if ($filter -match '^\d+$') { $filter = "KB$filter" }
    try {
        if (!$searcher) { $searcher = (New-Object -ComObject Microsoft.Update.Session).CreateUpdateSearcher() }
        $total = $searcher.GetTotalHistoryCount()
        if (!$total) { LocalText 'Локальная история обновлений пуста.' 'Local update history is empty.'; return }
        # A single bounded snapshot avoids offset drift and duplicated pages.
        $count = [Math]::Min(1000,[int]$total)
        $rows = @($searcher.QueryHistory(0,$count))
        $changed = $searcher.GetTotalHistoryCount() -ne $total -or $rows.Count -ne $count
        $ids = @{}
        $events = @(
            foreach ($event in $rows) {
                $kb = @([regex]::Matches($event.Title,'(?i)\bKB[0-9]+\b') | ForEach-Object { $_.Value })
                if ($filter -and $filter -notin $kb) { continue }
                $name = if ($kb) { $kb -join ', ' } else { $event.Title -replace '[\r\n]',' ' }
                $identity = $event.UpdateIdentity
                $revision = '?'
                if ($identity.UpdateID -and $null -ne $identity.RevisionNumber) {
                    if (!$ids.ContainsKey($identity.UpdateID)) { $ids[$identity.UpdateID] = $ids.Count + 1 }
                    $revision = "#$($ids[$identity.UpdateID])/$($identity.RevisionNumber)"
                }
                $date = if ($event.Date -is [datetime]) { $event.Date.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss') } else { '?' }
                $operation = switch ($event.Operation) {
                    1 { LocalText 'установка' 'install' }
                    2 { LocalText 'удаление' 'uninstall' }
                    default { '?' }
                }
                $result = switch ($event.ResultCode) {
                    0 { LocalText 'не начато' 'not started' }
                    1 { LocalText 'в процессе' 'in progress' }
                    2 { LocalText 'успех' 'success' }
                    3 { LocalText 'с ошибками' 'success with errors' }
                    4 { LocalText 'сбой' 'failed' }
                    5 { LocalText 'отменено' 'aborted' }
                    default { '?' }
                }
                $code = if ($null -ne $event.HResult) { '0x{0:X8}' -f [int]$event.HResult } else { '?' }
                "$date | $name | $revision | $operation | $result | $code"
            }
        )
    } catch { LocalText 'Не удалось прочитать локальную историю Windows Update. Проверьте доступ.' 'Cannot read local Windows Update history. Check access.'; return }
    LocalText "Последние события: $($rows.Count) из $total. Новые сверху, время местное. Это история попыток, а не список установленных пакетов." "Latest events: $($rows.Count) of $total. Newest first, local time. Attempts do not establish installed state."
    LocalText 'Номер # в этом списке / ревизия. При «?» совпадения KB недостаточно для связи попыток.' 'List number # / revision. With ?, the same KB does not establish a match.'
    if ($changed -or $count -lt $total) { LocalText 'Выборка неполная или изменилась во время чтения.' 'History incomplete or changed while reading.' }
    if (!$events) { LocalText 'В выборке совпадений нет.' 'No matches in this sample.' }
    $events
}

function Read-SetupResult($path,$automatic) {
    $path
    if ($path -eq $automatic) { LocalText 'Штатный путь автоматического отчёта' 'Default automatic report location' }
    else { LocalText 'Выбранная копия или ручной запуск' 'Selected copy or manual run' }
    $stream = $null
    try {
        $stream = Open-HistoryFile $path
        if ($stream.Length -gt 2MB) { throw 'Too large' }
        $xml = [xml]::new()
        $xml.XmlResolver = $null
        $settings = [Xml.XmlReaderSettings]::new()
        $settings.DtdProcessing = 'Prohibit'
        $reader = [Xml.XmlReader]::Create($stream,$settings)
        try { $xml.Load($reader) } finally { $reader.Dispose() }
        $runs = $xml.SelectNodes("//*[local-name()='SetupDiag']")
        if (!$runs.Count) { throw 'Unknown format' }
        foreach ($attempt in $runs) {
            $start = $attempt.SelectSingleNode(".//*[local-name()='UpgradeStartTime' or local-name()='SetupStartTime']")
            $stamp = if ($start -and $start.InnerText -notmatch '^0001-') { $start.InnerText } else { '?' }
            $rollback = $attempt.SelectSingleNode(".//*[local-name()='RollbackStartTime']")
            if ($rollback -and $rollback.InnerText -match '^[12]\d{3}-') {
                LocalText "Начало отката: $($rollback.InnerText)" "Rollback began: $($rollback.InnerText)"
            }
            LocalText "Переход на новую версию Windows. Начало: $stamp" "Windows upgrade. Start: $stamp"
            $phases = @()
            foreach ($node in $attempt.SelectNodes(".//*[local-name()='FailureData' or local-name()='LogErrorLine' or local-name()='LastPhase' or local-name()='FailureDetails' or local-name()='Phase' or local-name()='LastSetupPhase' or local-name()='ErrorCode' or local-name()='ResultCode']")) {
                $line = $node.InnerText
                $phase = if ($node.LocalName -match 'Phase$') { $line.Trim() }
                if ($line -match '(?:Last (?:Setup )?Phase|Phase)\s*[:=]\s*([^\r\n,;]{1,60})') { $phase = $Matches[1] }
                if ($phase) { $phases += $phase }
                $when = if ($line -match '\d{4}-\d\d-\d\d[ T]\d\d:\d\d:\d\d') { $Matches[0] } else { '?' }
                $codes = @([regex]::Matches($line,'(?i)\b0x[0-9a-f]{4,8}\b') | ForEach-Object { $_.Value })
                if ($codes -or $when -ne '?') {
                    if (!$phase) { $phase = '?' }
                    "$when | $phase | $($codes -join ' / ')"
                }
            }
            $phase = if ($phases) { ($phases | Select-Object -Unique) -join ', ' } else { '?' }
            LocalText "Этап: $phase. Сверьте дату попытки. Порядок записей не устанавливает причину." "Phase: $phase. Verify the attempt date. Record order does not establish a cause."
        }
    } catch {
        if ($stream) { LocalText 'Неподдерживаемый, слишком большой или повреждённый XML.' 'Unsupported, oversized or damaged XML.' }
        else { LocalText 'Отчёт SetupDiag отсутствует или недоступен.' 'SetupDiag report missing or unavailable.' }
    } finally { if ($stream) { $stream.Dispose() } }
    LocalText 'Журналы установки и отката' 'Setup and rollback logs'
    '%SystemDrive%\$WINDOWS.~BT\Sources\Panther\setupact.log'
    '%SystemDrive%\$WINDOWS.~BT\Sources\Rollback\setupact.log'
    '%windir%\Panther\setupact.log'
}
}
. $historyTools

function Get-HardwareData {
    param([bool]$isAdmin, $data = @{}, [bool]$isHealth, [bool]$detailed, $toolDirectory = $system, $moduleText)
    if ($moduleText) { . ([scriptblock]::Create($moduleText)) }
    Read-LWInventory $data $isAdmin $isHealth $detailed $null $toolDirectory
    if (!$isHealth) { return $data }

    try { $data.UpdateRestart = (New-Object -ComObject Microsoft.Update.SystemInfo -ErrorAction Stop).RebootRequired
        Set-SourceState $data 'WUA (RebootRequired)' $data.UpdateRestart
    } catch { Set-SourceState $data 'WUA (RebootRequired)' $null $_ }
    $history = $null
    $data.Hotfixes = Read-CimData 'SELECT HotFixID,InstalledOn FROM Win32_QuickFixEngineering'
    $data.DeviceProblems = Read-CimData 'SELECT PNPClass,ConfigManagerErrorCode FROM Win32_PnPEntity WHERE Present=TRUE AND ConfigManagerErrorCode<>0'
    try {
        $searcher = (New-Object -ComObject Microsoft.Update.Session -ErrorAction Stop).CreateUpdateSearcher()
        $count = [Math]::Min(100, $searcher.GetTotalHistoryCount())
        if ($count) {
            $history = @($searcher.QueryHistory(0, $count))
            $seen = @{}
            $foundSuccess = $false
            $data.UpdateFailures = @()
            foreach ($entry in $history) {
                try {
                    $operation = $entry.Operation
                    if ($null -eq $operation) { $data.UpdatePartial = $true; continue }
                    if ($operation -ne 1) { continue }
                    $key = $null
                    try {
                        $identity = $entry.UpdateIdentity
                        $id = $identity.UpdateID
                        $revision = $identity.RevisionNumber
                        if ($id -and $null -ne $revision) { $key = "$id/$revision" }
                    } catch { $data.UpdatePartial = $true }
                    $latest = !$key -or !$seen[$key]
                    if ($key) { $seen[$key] = $true }
                    $result = $entry.ResultCode
                    if ($null -eq $result) { $data.UpdatePartial = $true; continue }
                    if ($result -eq 2 -and !$foundSuccess) {
                        $foundSuccess = $true
                        $date = $entry.Date
                        if ($date -is [datetime]) { $data.LastUpdate = $date }
                        else { $data.UpdatePartial = $true }
                    }
                    if (!$detailed -or !$latest -or $result -ne 4 -or $data.UpdateFailures.Count -ge 5) { continue }
                    $failure = @{}
                    $data.UpdateFailures += $failure
                    try { $date = $entry.Date; if ($date -is [datetime]) { $failure.Date = $date } }
                    catch { $data.UpdatePartial = $true }
                    try {
                        $title = $entry.Title
                        if (!$title) { $data.UpdatePartial = $true }
                        elseif ($title -match '\bKB[0-9]+\b') { $failure.KB = $matches[0] }
                    }
                    catch { $data.UpdatePartial = $true }
                    $hr = $entry.HResult
                    if (![string]::IsNullOrWhiteSpace($hr)) { $failure.Code = '0x{0:X8}' -f [int]$hr }
                    if (!$failure.Date -or !$failure.Code -or !$key) { $data.UpdatePartial = $true }
                } catch { $data.UpdatePartial = $true }
            }
        }
        Set-SourceState $data 'WUA (History)' $history
    } catch { Set-SourceState $data 'WUA (History)' $null $_ }
    if ($detailed) {
        try {
            $event = Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-Diagnostics-Performance/Operational'; Id=100} -MaxEvents 1 -ErrorAction Stop
            if ($event) {
                $boot = @(([xml]$event.ToXml()).Event.EventData.Data | Where-Object { $_.Name -eq 'BootTime' })
                $ms = [uint32]0
                if ($boot.Count -eq 1 -and [uint32]::TryParse($boot[0].'#text', [ref]$ms) -and $ms -gt 0) {
                    $data.Boot = @{ Date=$event.TimeCreated; Milliseconds=$ms }
                }
            }
            Set-SourceState $data 'Diagnostics-Performance 100' $event
        } catch {
            Set-SourceState $data 'Diagnostics-Performance 100' $null $_
            if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound,*') { $data.BootUnavailable = $true }
        }
    }
    if (!$isAdmin) { return $data }

    # Only a successful query can establish that there are zero restore points.
    try {
        $data.RestorePoints = @(Get-CimInstance -Namespace root/default -Query 'SELECT CreationTime FROM SystemRestore' -OperationTimeoutSec 5 -ErrorAction Stop)
        Set-SourceState $data 'SystemRestore' $data.RestorePoints
    } catch { $data.Remove('RestorePoints'); Set-SourceState $data 'SystemRestore' $null $_ }
    $data.WinRE = Read-SystemTool 'reagentc.exe' '/info'
    Set-SourceState $data 'reagentc /info' $data.WinRE
    if (!$data.WinRE) { $data.Sources['reagentc /info'] = 'Unavailable' }
    $data.Dirty = Read-CimData 'SELECT DeviceID,VolumeDirty FROM Win32_LogicalDisk WHERE DriveType=3 OR DriveType=2'
    $data.Volumes = Read-CimData 'SELECT DeviceID,DriveLetter,FreeSpace FROM Win32_Volume'
    $since = (Get-Date).AddDays(-30)
    try {
        $filter = @{LogName='System'; ProviderName='Microsoft-Windows-WinREAgent'; Id=4502; StartTime=$since}
        $events = @(Get-WinEvent -FilterHashtable $filter -MaxEvents 20 -ErrorAction Stop)
        Set-SourceState $data 'WinREAgent 4502' $events
        foreach ($event in $events) {
            if ($event.Message -notmatch '(?i)Windows Recovery Environment servicing failed|Сбой обслуживания Windows RE') { continue }
            $phase = @(([xml]$event.ToXml()).Event.EventData.Data | Where-Object { $_.Name -eq 'ErrorPhase' })
            if ($phase.Count -eq 1 -and $phase[0].'#text' -eq '2') {
                $data.WinREFailure = $event.TimeCreated
                break
            }
        }
    } catch { Set-SourceState $data 'WinREAgent 4502' $null $_ }
    function Count-Events($provider, $id) {
        try {
            $filter = @{ LogName='System'; ProviderName=$provider; StartTime=$since }
            if ($id) { $filter.Id = $id }
            $total = (Get-WinEvent -FilterHashtable $filter -ErrorAction Stop | Measure-Object).Count
            Set-SourceState $data $provider ($total -gt 0)
            if (!$total) { $data.Sources[$provider] = 'Empty' }
            $total
        } catch {
            Set-SourceState $data $provider $null $_
            if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound,*') { return 0 }
            $data.EventsUnavailable = $true
        }
    }
    $data.UnexpectedShutdowns = Count-Events 'Microsoft-Windows-Kernel-Power' 41
    $data.BugChecks = Count-Events 'Microsoft-Windows-WER-SystemErrorReporting' 1001
    $data.Whea = Count-Events 'Microsoft-Windows-WHEA-Logger'
    if (!$detailed) { return $data }
    $data.Services = Read-CimData "SELECT Name,State,StartMode FROM Win32_Service WHERE Name='wuauserv' OR Name='BITS' OR Name='TrustedInstaller' OR Name='VSS'"
    $data.Shadows = Read-CimData 'SELECT Volume,DiffVolume,UsedSpace,MaxSpace FROM Win32_ShadowStorage'

    try {
        $filter = @{ LogName='System'; ProviderName='Microsoft-Windows-MemoryDiagnostics-Results'; Id=1101,1102,1103,1104,1201,1202,2001 }
        $data.MemoryTest = Get-WinEvent -FilterHashtable $filter -MaxEvents 1 -ErrorAction Stop | Select-Object Id,TimeCreated
        Set-SourceState $data 'MemoryDiagnostics' $data.MemoryTest
        if (!$data.MemoryTest) { $data.MemoryTestMissing = $true }
    } catch {
        Set-SourceState $data 'MemoryDiagnostics' $null $_
        if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound,*') { $data.MemoryTestMissing = $true }
        else { $data.MemoryTestUnavailable = $true }
    }
    try {
        $filter = "*[System[Provider[@Name='Chkdsk' or @Name='Microsoft-Windows-Chkdsk'] or (Provider[@Name='Wininit' or @Name='Microsoft-Windows-Wininit'] and EventID=1001)]]"
        $data.DiskTest = Get-WinEvent -LogName Application -FilterXPath $filter -MaxEvents 1 -ErrorAction Stop | Select-Object ProviderName,TimeCreated,Message
        Set-SourceState $data 'Chkdsk/Wininit' $data.DiskTest
    } catch {
        Set-SourceState $data 'Chkdsk/Wininit' $null $_
        if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound,*') { $data.DiskTestUnavailable = $true }
    }
    try {
        $event = Get-WinEvent -FilterHashtable @{ LogName='System'; ProviderName='Microsoft-Windows-WER-SystemErrorReporting'; Id=1001 } -MaxEvents 1 -ErrorAction Stop
        $data.LastCrash = $event.TimeCreated
        if ($event.Properties[0].Value -match '^\s*(0x[0-9a-f]{8})\b') { $data.StopCode = $matches[1] }
        Set-SourceState $data 'WER 1001 (latest)' $data.LastCrash
    } catch { Set-SourceState $data 'WER 1001 (latest)' $null $_ }
    $data
}

function Complete-SystemInfo($data) {
    $isHealth = $run.ReportKind -eq 'health'
    $detailed = $run.Detailed
    $unit = LocalText 'ГиБ' 'GiB'
    $sections = New-Object Collections.Specialized.OrderedDictionary
    $problems = @()
    $sections['Windows'] = @(Get-WindowsLines $data $isHealth $detailed)
    if (!$isHealth -and $detailed) { Add-WindowsSettings $sections (Get-InventorySettings $data) }
    if ($isHealth) {
        if ($data.UpdateRestart) { $problems += ,@('Windows Update', (LocalText 'Требуется перезагрузка' 'Restart required')) }
        $sections[(LocalText 'Обновления Windows' 'Windows updates')] = @(
            if ($null -ne $data.UpdateRestart) {
                if ($data.UpdateRestart) { LocalText 'Центр обновления Windows запрашивает перезагрузку.' 'Windows Update requires a restart.' }
                else { LocalText 'Центр обновления Windows не запрашивает перезагрузку.' 'Windows Update does not require a restart.' }
            }
            if ($data.LastUpdate -is [datetime]) {
                (LocalText 'Последняя успешная установка: ' 'Last successful installation: ') + $data.LastUpdate.ToLocalTime().ToString('g')
            }
            if ($data.UpdatePartial) {
                LocalText 'История обновлений неполная. В некоторых записях не удалось прочитать все данные.' 'Update history is incomplete. Some entries have missing or unreadable details.'
            }
            $updates = $data.Hotfixes | Where-Object { $_.HotFixID -match '^KB\d+$' -and $_.InstalledOn -is [datetime] } |
                Sort-Object InstalledOn -Descending | Select-Object -First 5
            Format-InfoTable @(
                foreach ($update in $updates) { ,@($update.HotFixID, $update.InstalledOn.ToString('d')) }
            )
        )
        if ($detailed) {
            $sections[(LocalText 'Неудачные попытки установки обновлений' 'Failed update installation attempts')] = @(
                LocalText 'До пяти отказов из последних 100 событий.' 'Up to five failures from the latest 100 events.'
                Format-InfoTable @(
                    foreach ($failure in $data.UpdateFailures) {
                        if ((!$failure.Date -or $failure.Date -is [datetime]) -and (!$failure.Code -or $failure.Code -match '^0x[0-9a-f]{8}$') -and (!$failure.KB -or $failure.KB -match '^KB[0-9]+$')) {
                            $code = $failure.Code
                            if ($code -eq '0x80073712') { $code += LocalText ' (ошибка хранилища компонентов при обновлении)' ' (component store error during update)' }
                            if ($code -eq '0x80070643') { $code += LocalText ' (причина не установлена, код не подтверждает нехватку места)' ' (cause unknown, this code alone does not establish low space)' }
                            $date = if ($failure.Date) { $failure.Date.ToLocalTime().ToString('g') } else { LocalText 'Дата неизвестна' 'Unknown date' }
                            ,@($date, $failure.KB, $code)
                        }
                    }
                )
            )
        }
    }
    Add-ComputerSections $sections $data $isHealth $detailed $admin
    if (!$isHealth) { Add-PeripheralSections $sections $data $detailed }
    if ($isHealth) {
        $errors = @($data.DeviceProblems | Where-Object { $_.ConfigManagerErrorCode -gt 0 -and $_.ConfigManagerErrorCode -ne 22 })
        $missing = @($errors | Where-Object { $_.ConfigManagerErrorCode -eq 28 }).Count
        if ($errors.Count) { $problems += ,@((LocalText 'Устройства' 'Devices'), ((LocalText 'С ошибками: ' 'With errors: ') + $errors.Count)) }
        if ($missing) { $problems += ,@((LocalText 'Драйверы' 'Drivers'), ((LocalText 'Устройств без драйвера: ' 'Devices without a driver: ') + $missing)) }
        $sections[(LocalText 'Устройства с ошибками' 'Device problems')] = @(Format-InfoTable @(
            foreach ($device in $data.DeviceProblems) {
                $code = $device.ConfigManagerErrorCode
                if (!$code) { continue }
                $reason = switch ($code) {
                    22 { LocalText 'Отключено' 'Disabled' }
                    28 { LocalText 'Драйвер не установлен' 'Driver not installed' }
                }
                ,@((Format-HardwareName $device.PNPClass), ((LocalText 'Код ' 'Code ') + $code), $reason)
            }
        ))
    }
    $storage = Get-InventoryStorage $data $detailed ($admin -and !$isHealth)
    $problems += (Add-StorageSections $sections $storage $isHealth $detailed)
    if ($isHealth -and $admin) {
        if ($detailed) {
            $sections[(LocalText 'Системные службы' 'System services')] = @(Format-InfoTable @(
                $services = @{ wuauserv='Windows Update'; BITS='BITS'; TrustedInstaller='TrustedInstaller'; VSS='VSS' }
                foreach ($service in ($data.Services | Sort-Object Name)) {
                    $state = switch ($service.State) {
                        'Running' { LocalText 'Работает' 'Running' }
                        'Stopped' { LocalText 'Остановлена' 'Stopped' }
                        'Paused' { LocalText 'Приостановлена' 'Paused' }
                        'Start Pending' { LocalText 'Запускается' 'Starting' }
                        'Stop Pending' { LocalText 'Останавливается' 'Stopping' }
                    }
                    $mode = switch ($service.StartMode) {
                        'Auto' { LocalText 'Автоматически' 'Automatic' }
                        'Manual' { LocalText 'Вручную' 'Manual' }
                        'Disabled' { LocalText 'Отключена' 'Disabled' }
                    }
                    if ($state -or $mode) { ,@($services[$service.Name], $state, $mode) }
                }
            ))
        }
        $sections[(LocalText 'Флаг проверки тома (Dirty Bit)' 'Volume dirty bit')] = @(Format-InfoTable @(
            foreach ($volume in $data.Dirty) {
                if ($null -eq $volume.VolumeDirty -or $volume.DeviceID -notmatch '^[A-Z]:$') { continue }
                if ($volume.VolumeDirty) {
                    $problems += ,@(((LocalText 'Том ' 'Volume ') + $volume.DeviceID), (LocalText 'Установлен Dirty Bit' 'Dirty bit set'))
                    ,@($volume.DeviceID, (LocalText 'Установлен' 'Set'))
                } else { ,@($volume.DeviceID, (LocalText 'Снят' 'Clear')) }
            }
        ))
        if ($detailed) {
            $sections[(LocalText 'Хранилище теневых копий' 'Shadow copy storage')] = @(Format-InfoTable @(
                foreach ($shadow in $data.Shadows) {
                    $letters = foreach ($key in 'Volume','DiffVolume') {
                        $volume = @($data.Volumes | Where-Object { $_.DeviceID -and $_.DeviceID -eq $shadow.$key.DeviceID })
                        if ($volume.Count -eq 1 -and $volume[0].DriveLetter -match '^[A-Z]:$') { $volume[0].DriveLetter }
                        else { '-' }
                    }
                    $used = if ($shadow.UsedSpace -ge 0) { (LocalText 'Занято: ' 'Used: ') + (Format-Space $shadow.UsedSpace) }
                    $limit = if ($shadow.MaxSpace -eq [uint64]::MaxValue) { LocalText 'Без ограничения' 'Unlimited' }
                             elseif ($shadow.MaxSpace -ge 0) { (LocalText 'Лимит: ' 'Limit: ') + (Format-Space $shadow.MaxSpace) }
                    if ($used -or $limit) {
                        ,@(((LocalText 'Источник: ' 'Source: ') + $letters[0]), ((LocalText 'Хранилище: ' 'Storage: ') + $letters[1]), $used, $limit)
                    }
                }
            ))
        }
        $sections[(LocalText 'Среда восстановления Windows' 'Windows Recovery Environment')] = @(
            $states = [regex]::Matches([string]$data.WinRE, '(?im)^[ \t]*(?:Windows RE status|Состояние (?:среды восстановления Windows|Windows RE)):[ \t]*([^\r\n]*)')
            $known = $states.Count -eq 1 -and $states[0].Groups[1].Value.Trim() -match '^(Enabled|Disabled|Включ[её]н[ао]?|Отключ[её]н[ао]?)$'
            if (!$data.WinRE) {
                LocalText 'WinRE: сведения недоступны. Проверьте права и доступность reagentc.' 'WinRE: information unavailable. Check permissions and reagentc availability.'
            } elseif ($states.Count -gt 1) {
                LocalText 'WinRE: конфликт статусов. Состояние неизвестно.' 'WinRE: conflicting statuses. State unknown.'
            } elseif (!$known) {
                LocalText 'WinRE: состояние неизвестно.' 'WinRE: state unknown.'
            } else {
                if ($states[0].Groups[1].Value -match '^(Enabled|Включ)') { LocalText 'WinRE: включена' 'WinRE: enabled' }
                else {
                    LocalText 'WinRE: отключена' 'WinRE: disabled'
                    $problems += ,@('WinRE', (LocalText 'Среда восстановления отключена' 'Recovery environment disabled'))
                }
            }
            $locations = [regex]::Matches([string]$data.WinRE, '(?im)^\s*(?:Windows RE location|Расположение (?:среды восстановления Windows|Windows RE)):\s*\\[^\r\n]*?\\harddisk(\d+)\\partition(\d+)(?:\\|[ \t]*\r?$)')
            if ($locations.Count -eq 1 -and $known) {
                $diskNo = $locations[0].Groups[1].Value
                $partNo = $locations[0].Groups[2].Value
                (LocalText 'Диск {0} | Раздел {1}' 'Disk {0} | Partition {1}') -f $diskNo, $partNo
                $parts = @($data.Partitions | Where-Object { $_.DiskNumber -eq $diskNo -and $_.PartitionNumber -eq $partNo })
                if ($parts.Count -eq 1) {
                    $part = $parts[0]
                    $volumes = @($data.Volumes | Where-Object { $_.DeviceID -and $part.AccessPaths -contains $_.DeviceID })
                    Format-InfoLine @(
                        if ($part.Size -gt 0) { (LocalText 'Размер раздела: ' 'Partition size: ') + (Format-Space $part.Size) }
                        if ($volumes.Count -eq 1 -and $part.Size -gt 0 -and $null -ne $volumes[0].FreeSpace -and $volumes[0].FreeSpace -ge 0 -and $volumes[0].FreeSpace -le $part.Size) {
                            (LocalText 'Свободно: ' 'Free: ') + (Format-Space $volumes[0].FreeSpace)
                        } else { LocalText 'Свободное место неизвестно' 'Free space unknown' }
                    )
                } else { LocalText 'Раздел не определён однозначно.' 'Partition match uncertain.' }
            } elseif ($locations.Count -gt 1) { LocalText 'Несколько путей WinRE. Раздел не определён.' 'Multiple WinRE locations. Partition unknown.' }
            if ($known) { LocalText 'Загрузка WinRE не проверялась.' 'WinRE boot has not been tested.' }
            if ($data.WinREFailure -is [datetime]) {
                $date = $data.WinREFailure.ToString('g')
                LocalText "$date — сбой обслуживания WinRE (System 4502, ErrorPhase 2). Возможно, тогда на разделе восстановления не хватало места. Сверьте дату с ошибкой обновления и проверьте свободное место." "$date — WinRE servicing failed (System 4502, ErrorPhase 2). The recovery partition may have been low on space. Compare dates with the update failure and check free space."
            }
        )
        if ($detailed) {
            $sections[(LocalText 'Последние проверки Windows' 'Last Windows checks')] = @(Format-InfoTable @(
                $test = $data.MemoryTest
                $result = switch ($test.Id) {
                    { $_ -in 1101,1201 } { LocalText 'Ошибок не обнаружено' 'No errors detected' }
                    { $_ -in 1102,1202 } { LocalText 'Обнаружены аппаратные ошибки' 'Hardware errors detected' }
                    1103 { LocalText 'Проверка отменена' 'Test canceled' }
                    1104 { LocalText 'Проверка не завершена' 'Test incomplete' }
                    2001 { LocalText 'В записи нет результата проверки' 'No test result in this event' }
                }
                $memoryLabel = LocalText 'Диагностика памяти Windows' 'Windows Memory Diagnostic'
                if ($result -and $test.TimeCreated -is [datetime]) {
                    ,@($memoryLabel, $test.TimeCreated.ToString('g'), $null, $result)
                } elseif ($data.MemoryTestUnavailable) {
                    ,@($memoryLabel, (LocalText 'Журнал System недоступен' 'System log unavailable'))
                } elseif ($data.MemoryTestMissing) {
                    ,@($memoryLabel, (LocalText 'Нет записей о проверке' 'No test events found'))
                }
                $test = $data.DiskTest
                if ($test.TimeCreated -is [datetime] -and $test.ProviderName -match '^(?:Microsoft-Windows-)?(Chkdsk|Wininit)$') {
                    $provider = $matches[1]
                    # Never copy event messages into the report: they can contain file names and volume labels.
                    $letters = @([regex]::Matches([string]$test.Message, '(?im)^[ \t]*(?:Checking file system on|Проверка файловой системы на|Chkdsk was executed .*? on)\s+([A-Z]:)') |
                        ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
                    $letter = if ($letters.Count -eq 1) { $letters[0] }
                    $result = switch (Get-DiskResult $test.Message) {
                        snapshotFailed { LocalText 'Ошибка снимка тома' 'Volume snapshot error' }
                        corrected { LocalText 'Ошибки исправлены' 'Errors corrected' }
                        clean { LocalText 'Проблем не обнаружено' 'No problems found' }
                        problems { LocalText 'Обнаружены проблемы' 'Problems found' }
                        conflict { LocalText 'Противоречивые сведения' 'Conflicting results' }
                    }
                    if ($letters.Count -gt 1) { $result = LocalText 'Несколько томов. Итог для отдельного тома неизвестен.' 'Multiple volumes. Individual results are unknown.' }
                    ,@("CHKDSK ($provider)", $test.TimeCreated.ToString('g'), $letter, $result)
                } elseif ($data.DiskTestUnavailable) {
                    ,@('CHKDSK', (LocalText 'Журнал Application недоступен' 'Application log unavailable'))
                }
            ))
        }
        $sections[(LocalText 'Журнал System за 30 дней · Kernel-Power 41, WER 1001, WHEA-Logger' 'System log, last 30 days · Kernel-Power 41, WER 1001, WHEA-Logger')] = @(
            if ($null -ne $data.UnexpectedShutdowns) { (LocalText 'Аварийные завершения работы: ' 'Unexpected shutdowns: ') + $data.UnexpectedShutdowns }
            if ($null -ne $data.BugChecks) { (LocalText 'Синие экраны (события BugCheck): ' 'Blue screens (bug checks): ') + $data.BugChecks }
            if ($null -ne $data.Whea) { (LocalText 'События WHEA-Logger: ' 'WHEA-Logger events: ') + $data.Whea }
        )
        if ($detailed) {
            $sections[(LocalText 'Последний синий экран' 'Last blue screen')] = @(
                if ($data.LastCrash -is [datetime]) {
                    Format-InfoLine @(
                        $data.LastCrash.ToString('g')
                        if ($data.StopCode -match '^0x[0-9a-f]{8}$') { (LocalText 'Код остановки: ' 'Stop code: ') + $data.StopCode }
                    )
                }
            )
        }
    }
    if ($isHealth -and $admin -and $null -ne $data.RestorePoints) {
        $sections[(LocalText 'Восстановление системы' 'System Restore')] = @(
            (LocalText 'Точек восстановления: ' 'Restore points: ') + $data.RestorePoints.Count
            $latest = $null
            foreach ($point in $data.RestorePoints) {
                try { $date = [Management.ManagementDateTimeConverter]::ToDateTime($point.CreationTime) }
                catch { $latest = $null; break }
                if ($date -gt $latest) { $latest = $date }
            }
            if ($latest) {
                (LocalText 'Последняя точка: ' 'Latest restore point: ') + $latest.ToString('g')
                $age = (Get-Date) - $latest
                if ($age.Ticks -ge 0) { (LocalText 'Дней с момента создания: ' 'Days since creation: ') + $age.Days }
            }
        )
    }
    if ($problems.Count) { $sections.Insert(0, (LocalText 'Обнаруженные проблемы' 'Detected issues'), @(Format-InfoTable $problems)) }
    $blocks = Format-InventorySections $sections
    $sourceLines = @(Get-SourceLines $data.Sources ($isHealth -or $detailed -or !$blocks))
    $progress.Value = 100
    if ($blocks) { $outputBox.AppendText(($blocks -join "`r`n`r`n") + "`r`n") }
    if ($sourceLines) {
        $title = LocalText 'Источники' 'Sources'
        $outputBox.AppendText("`r`n[$title]`r`n" + ($sourceLines -join "`r`n") + "`r`n")
    }
    $limitations = @(
        if ($data.Interrupted) { $data.Interrupted }
        if ($data.UpdatePartial) { LocalText 'Доступна только часть истории обновлений.' 'Only part of the update history is available.' }
        if ($data.Sources -and (!$blocks -or ($data.Sources.Values -match '^(Denied|Unavailable|Failed)$'))) {
            LocalText 'См. раздел «Источники».' 'See Sources for unavailable data.'
        }
        if ($data.CimDenied) { LocalText 'Нет доступа к части данных CIM/WMI.' 'Access to some CIM/WMI data was denied.' }
        if ($data.CimUnavailable) { LocalText 'Часть источников CIM/WMI недоступна.' 'Some CIM/WMI providers are unavailable.' }
        if ($data.CimFailed) { LocalText 'Часть запросов CIM/WMI не выполнена.' 'Some CIM/WMI queries failed.' }
        if ($data.EventsUnavailable) { LocalText 'Часть событий System недоступна.' 'Some System log events are unavailable.' }
        if (!$isHealth -and $blocks -and !$data.ComputerSystem -and !$data.Processor -and !$data.DiskDrive -and !$data.PhysicalMemory) {
            LocalText 'Нет основных сведений об оборудовании.' 'Core hardware details are missing.'
        }
    )
    if ($isHealth -and $data.UpdateRestart) { $run.Restart = $true }
    if ($run.Copy) {
        Set-SupportInventory $run.Copy $data
        $run.Copy.Incomplete = [bool]$limitations -or !$blocks
    }
    if ($limitations) {
        Complete-Recovery ((LocalText 'Неполный отчёт. ' 'Incomplete report. ') + ($limitations -join ' '))
    } elseif ($isHealth -and $blocks) {
        Complete-Recovery (LocalText 'Сведения о состоянии Windows собраны.' 'Windows health information collected.')
    } elseif ($isHealth) {
        Complete-Recovery (LocalText 'Не удалось получить сведения о состоянии Windows.' 'Could not read Windows health information.')
    } elseif ($blocks) {
        Complete-Recovery (LocalText 'Сведения о системе собраны.' 'System information collected.')
    } else {
        Complete-Recovery (LocalText 'Не удалось получить сведения о системе.' 'Could not read system information.')
    }
    $outputBox.Select(0,0)
    $outputBox.ScrollToCaret()
}

function Set-OutputLoss($stream) {
    if (!$run.OutputLost) {
        $run.OutputLost = $true
        $stop.Enabled = $false
        $run.ProgressStart = $null
        $outputBox.AppendText("`r`n$(Get-AppFailure (LocalText 'чтение вывода' 'reading output') $run.Operation)`r`n")
    }
    # Drain only after EndRead. A concurrent read can block the UI thread.
    if ($stream) { try { [void]$stream.CopyToAsync([IO.Stream]::Null) } catch {} }
    $status.Text = LocalText 'Потерян вывод. Ждём завершения команды.' 'Output lost. Waiting for the command to finish.'
}

function Set-ReportLink($path, $label, [switch]$Manual) {
    if (!$logLink) { return }
    $logLink.Tag = $path
    $logLink.TabStop = [bool]$path
    if ($path) {
        $folder = if ([IO.Path]::GetDirectoryName($path) -eq $logFolders[1]) { '%LOCALAPPDATA%\LWGAME\WindowsRecovery\logs' } else { 'logs' }
        $caption = if ($Manual) { [IO.Path]::GetFileName($path) } else { "$folder\$([IO.Path]::GetFileName($path))" }
        $startTip.SetToolTip($logLink, $path)
        $open = LocalText 'Открыть папку с отчётом' 'Open report folder'
        if ($caption.Length -gt 48) { $caption = $caption.Substring(0,20) + '...' + $caption.Substring($caption.Length-25) }
        $logLink.Text = "$open   $label   $caption"
        $logLink.LinkArea = [Windows.Forms.LinkArea]::new(0, $open.Length)
        $logLink.Links[0].LinkData = $logLink.Text
        $logLink.AccessibleName = "$open   $label   $([IO.Path]::GetFileName($path))"
    }
    $status.Design.H = if ($path) { 40 } else { 72 }
    $status.Height = [int]($status.Design.H * $form.Design.Dpi / 96)
    $logLink.Visible = [bool]$path
    if ($path) {
        $status.Select($status.TextLength, 0)
        $status.ScrollToCaret()
    }
}

function Get-NextAction($id, $first, $last, $restart, $control) {
    $target = $null
    $note = switch ($last) {
        source {
            $target = 'wim'
            LocalText 'Проверьте источник восстановления и выберите подходящий образ WIM.' 'Check the repair source and select a matching WIM image.'
        }
        metadata {
            $target = 'scan'
            LocalText 'Выберите «DISM: Проверить хранилище» для проверки без исправлений.' 'Select DISM: Scan the component store to check without repairs.'
        }
        partial {
            $target = 'details'
            LocalText 'Посмотрите подробности SFC в отчёте.' 'Review the SFC details in the report.'
        }
        restart {
            LocalText 'Отложите контрольную проверку до перезагрузки Windows. Повторный запуск программы её не заменяет.' 'Defer verification until Windows restarts. Reopening this app does not restart Windows.'
        }
        default {
            if ($id -eq 'verify' -and $control -and $last -eq 'clean') {
                LocalText 'Контроль SFC пройден. Проверьте, исчезла ли исходная проблема.' 'SFC verification passed. Check whether the original issue is resolved.'
            } elseif ($id -eq 'diagnose' -and $first -eq 'clean' -and $last -eq 'clean') {
                if ($control) {
                    LocalText 'Контроль пройден. Проверьте, исчезла ли исходная проблема.' 'Verification passed. Check whether the original issue is resolved.'
                }
                LocalText 'Проверены хранилище и защищённые файлы. Если сбой остался, откройте журнал стабильности (perfmon /rel). См. справку о чистой загрузке.' 'Only the store and protected files were checked. If the issue persists, open Reliability Monitor (perfmon /rel). See Help for clean boot guidance.'
            } elseif ($first -eq 'broken') {
                $target = 'details'
                LocalText 'Проверьте подробности DISM перед дальнейшими действиями.' 'Review DISM details before proceeding.'
            } elseif ($last -eq 'repairable' -or ($id -eq 'diagnose' -and $first -eq 'repairable' -and $last -in 'clean','found') -or
                      ($last -eq 'found' -and ($id -eq 'verify' -or $first -eq 'clean'))) {
                $target = 'repair'
                if ($build -lt 9200) { LocalText 'Выберите восстановление системных файлов SFC.' 'Select SFC to repair system files.' }
                else { LocalText 'Выберите «Восстановление Windows». Перед запуском проверьте источник.' 'Select Repair Windows. Check the source before running it.' }
            } elseif (($id -eq 'restore' -and $last -eq 'restored') -or
                      ($id -in 'repair','sfc' -and $last -in 'fixed','clean' -and ($id -eq 'sfc' -or $first -eq 'restored'))) {
                if ($restart) {
                    LocalText 'Отложите контрольную диагностику до перезагрузки Windows.' 'Wait until after restarting Windows to verify the repair.'
                } else {
                    $target = 'diagnose'
                    LocalText 'Запустите контрольную проверку без исправлений отдельно.' 'Run a separate verification without repairs.'
                }
            }
        }
    }
    if ($build -lt 9200 -and $target -in 'repair','diagnose','scan') {
        if ($target -eq 'scan') { return }
        $target = if ($target -eq 'repair') { 'sfc' } else { 'verify' }
    }
    if ($note) { @{ Target=$target; Text=($note -join ' ') } }
}

function Exit-Servicing {
    if ($run.ServiceLock) { $run.ServiceLock.Dispose(); $run.ServiceLock = $null }
    if ($run.WimFile) { $run.WimFile.Dispose(); $run.WimFile = $null }
}

function Show-CompletionNotice($text) {
    if (!$run.Notification) {
        $run.Notification = [Windows.Forms.NotifyIcon]::new()
        $run.Notification.Icon = $form.Icon
        $run.Notification.Add_BalloonTipClicked({ $form.WindowState = 'Normal'; $form.Activate() })
    }
    $run.Notification.Visible = $true
    $run.Notification.ShowBalloonTip(8000, $appName, $text, 'Info')
    $run.NotificationTime = [Diagnostics.Stopwatch]::StartNew()
}

function Complete-Recovery($message) {
    if ($run.Process) {
        Set-OutputLoss
        $timer.Start()
        return
    }
    $timer.Stop()
    Exit-Servicing
    if ($run.Worker) { $run.Worker.Dispose(); $run.Worker = $run.Pending = $null }
    if ($run.InfoData) {
        $run.InfoData = $null
        $stop.Text = LocalText 'Пропустить следующие шаги' 'Skip remaining steps'
    }
    $progress.Style = 'Continuous'
    $status.Text = $message
    if ($run.FirstSummary) {
        $status.Text = "$($run.FirstSummary)`r`n$message"
        $run.FirstSummary = $null
    }
    if ($run.Operation -and !$run.ReportKind -and $run.Outcome -and !$run.OutputLost -and
        (($run.Index -eq $run.Steps.Count -and !$run.Stop) -or $run.Outcome -in 'source','restart')) {
        if ($run.Operation -in 'repair','restore','sfc') {
            $restartInfo = Get-RestartInfo
            $run.Restart = if ($run.Outcome -eq 'restart') { $true } else { $restartInfo.Required }
            $notice = $restartInfo.Text
            $message += "`r`n$notice"
            if ($run.Outcome -ne 'restart') { $status.Text += "`r`n$notice" }
        }
        $run.Action = Get-NextAction $run.Operation $run.FirstState $run.Outcome $run.Restart $run.Control
        if ($run.Action) {
            $message += "`r`n`r`n" + (LocalText 'Рекомендация' 'Recommendation') + "   $($run.Action.Text)"
        }
    }
    $run.LastResult = $status.Text
    $status.Select($status.TextLength, 0)
    $status.ScrollToCaret()
    $outputBox.AppendText([Environment]::NewLine + $message + [Environment]::NewLine)
    if ($run.Operation) {
        if (!$run.ReportKind) {
            $outputBox.AppendText(("`r`n" + (LocalText 'Время работы' 'Time taken') + "   $($elapsed.Text)`r`n"))
        }
        try {
            $log = Save-RecoveryLog -Final
            $run.Unsaved = $false
            $label = if ($run.PartialFile) { LocalText 'Полный отчёт' 'Full report' } else { LocalText 'Журнал' 'Log file' }
            Set-ReportLink $log $label
            if (!$run.ReportKind) {
                $outputBox.AppendText("`r`n$label   $log`r`n")
            }
        } catch {
            Set-ReportLink $null
            $run.Unsaved = $true
            $outputBox.AppendText("`r`n$(Get-AppFailure (LocalText 'запись отчёта' 'saving report') $run.Operation)`r`n")
            if ($run.ReportKind) {
                $status.Text = LocalText 'Журнал не записан. Сохраните отчёт вручную.' 'Log not saved. Save the report manually.'
            } else {
                $outputBox.AppendText((LocalText 'Не удалось записать журнал. Сохраните отчёт вручную. ' 'Windows Recovery couldn''t save the log. Click "Save report..." to save a copy. ') + (Get-WriteFailure $_.Exception))
            }
        }
        if ($run.Copy) {
            if (!$run.ReportKind -and ($run.OutputLost -or $run.Index -lt $run.Steps.Count)) { $run.Copy.Incomplete = $true }
            $run.Copy.Ready = $true
        }
        $run.Operation = $null
        if ($form.WindowState -eq 'Minimized') {
            $text = LocalText 'Работа завершена. Откройте окно, чтобы посмотреть результат.' 'Finished. Open the window to see the result.'
            if ($run.Restart -or $run.Outcome -eq 'restart') {
                $text = LocalText 'Работа завершена. Windows запрашивает перезагрузку. Проверьте отчёт.' 'Finished. Windows requests a restart. Check the report.'
            }
            try { Show-CompletionNotice $text }
            catch { if ($run.Notification) { $run.Notification.Dispose(); $run.Notification = $null } }
        }
    }
    $start.Enabled = $choice.SelectedIndex -ge 0
    $detailBox.Enabled = $choice.Enabled = $true
    $save.Enabled = $true
    $stop.Enabled = $false
    if ($form.Visible -and (!$form.ActiveControl -or !$form.ActiveControl.Enabled)) {
        $form.ActiveControl = $save
    }
}

function Stop-SystemInfo($reason) {
    if (!$run.Worker) { return }
    if ($run.Pending.IsCompleted) { Update-Recovery; return }
    # A provider may still be returning. Keep its data separate from the next run.
    $worker = $run.Worker
    $run.Worker = $run.Pending = $null
    $run.Retired = $worker
    $run.Stopping = $worker.BeginStop($null, $null)
    $snapshot = $run.InfoData.Clone()
    if ($snapshot.Sources) { $snapshot.Sources = $snapshot.Sources.Clone() }
    $snapshot.Interrupted = $reason
    Complete-SystemInfo $snapshot
}

function Save-InterimReport([switch]$Checkpoint) {
    try {
        $path = Save-RecoveryLog -Checkpoint:$Checkpoint
        if ($path -and $path -ne $logLink.Tag) {
            Set-ReportLink $path (LocalText 'Идёт запись' 'Writing')
        }
    } catch {
        Set-ReportLink $null
        $run.NextSave = [double]::PositiveInfinity
        $run.ProgressStart = $null
        $outputBox.AppendText((LocalText "Не удалось сохранить промежуточный отчёт.`r`n" "Could not save the interim report.`r`n"))
    }
}

function Update-Recovery {
    if (($form -and $form.IsDisposed) -or (!$run.Process -and !$run.Worker)) { return }
    $duration = if ($run.Clock) { $run.Clock.Elapsed } else { [TimeSpan]::Zero }
    $elapsed.Text = '{0:00}:{1:00}:{2:00}' -f [Math]::Floor($duration.TotalHours), $duration.Minutes, $duration.Seconds
    if ($run.Worker) {
        if ($run.Pending.IsCompleted) {
            try { $result = $run.Worker.EndInvoke($run.Pending) }
            catch { $result = $null }
            if ($result.Count -and $result[0] -is [Collections.IDictionary]) {
                Complete-SystemInfo $result[0]
            } else {
                $run.InfoData.Interrupted = LocalText 'Ошибка сбора сведений.' 'System query failed.'
                Complete-SystemInfo $run.InfoData
            }
        } elseif ($duration.TotalSeconds -ge 60) {
            Stop-SystemInfo (LocalText 'Время ожидания истекло.' 'System query timed out.')
        }
        return
    }
    foreach ($pipe in 'Out','Err') {
        $reader = $run[$pipe]
        if (!$reader) { continue }
        if (!$reader.Failed) {
            try { Add-RecoveryOutput (Read-OutputChunk $reader) $reader; continue }
            catch {
                $reader.Failed = $true
                Set-OutputLoss
                if ($reader.Line) { $outputBox.AppendText($reader.Line + "`r`n") }
            }
        }
        if ($reader.Pending) {
            if (!$reader.Pending.IsCompleted) { continue }
            try { [void]$reader.Stream.EndRead($reader.Pending) } catch {}
        }
        $run[$pipe] = $null
        Set-OutputLoss -stream $reader.Stream
    }
    if ($run.OutputLost) { Set-OutputLoss }
    $exited = $run.Process.HasExited
    if ($run.Out.Pending -or $run.Err.Pending -or !$exited) {
        if ($run.StepStatus -and !$run.OutputLost) {
            $display = $run.StepStatus
            if ($exited) {
                $display += LocalText '   Команда завершилась, читаем вывод…' '   Process exited, reading output…'
            } elseif ($null -ne $run.AtHundred) {
                $wait = [Math]::Max(0.0, [Math]::Floor($duration.TotalSeconds - $run.AtHundred))
                $display += LocalText "   Ожидаем завершения: $wait с" "   Waiting for completion: $wait s"
            } elseif ($duration.TotalSeconds - $run.LastOutput -ge 30) {
                $display += LocalText '   Процесс ещё выполняется. Ждём обновления.' '   The process is still running. Waiting for an update.'
            }
            # Keep the waiting state readable without triggering a text change every second.
            $waiting = $display -ne $run.StepStatus -and !$exited
            if (!$waiting -or $null -eq $run.WaitShown -or $duration.TotalSeconds - $run.WaitShown -ge 15 -or $status.Text -eq $run.StepStatus) {
                if ($status.Text -cne $display) { $status.Text = $display }
                $run.WaitShown = if ($waiting) { $duration.TotalSeconds }
            }
        }
        if ($run.Operation -and $run.Clock -and $duration.TotalSeconds -ge $run.NextSave) {
            $run.NextSave = $duration.TotalSeconds + 5
            Save-InterimReport -Checkpoint
        }
        return
    }
    try { $code = $run.Process.ExitCode } catch { $code = $null }
    $run.Process.Dispose()
    $run.Process = $null
    if ($run.WimFile) { $run.WimFile.Dispose(); $run.WimFile = $null }
    $command = $run.Steps[$run.Index]
    $text = $outputBox.Text.Substring($run.OutputStart)
    if ($null -eq $code) {
        $outputBox.AppendText((LocalText "`r`n[Код завершения недоступен]`r`n" "`r`n[Exit code unavailable]`r`n"))
    } else {
        $outputBox.AppendText(("`r`n[Exit $code / 0x{0:X8}]`r`n" -f $code))
    }
    if ($run.Copy) {
        $step = @{ Tool=($command -split '\.')[0]; Code=$code }
        if ($command -like 'dism.exe *') { $step.ErrorCode = @(Get-DismErrorCodes $text) }
        $run.Copy.Steps += $step
    }
    $run.Index++
    if ($run.StepStart) {
        $end = [datetime]::Now.ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
        $outputBox.AppendText("$($run.StepStart.ToString('s')) — $end`r`n")
        if ($run.Dism) {
            try { $details = @(Get-DismDetails $run.Dism) }
            catch { $details = @(LocalText 'Журнал DISM недоступен.' 'DISM log unavailable.') }
            if ($command -match '/(RestoreHealth|ScanHealth)\b') {
                try { $details += Get-StoreSession (Read-CbsAppend $run.Cbs) $run.Cbs.Start $end }
                catch { $details += LocalText 'CBS.log: разбор недоступен.' 'CBS.log: analysis unavailable.' }
            }
            $outputBox.AppendText(($details -join "`r`n") + "`r`n")
        }
        $run.StepStart = $null
    }
    if ($command -match '/StartComponentCleanup\b') {
        $after = Get-VolumeSample
        $pending = if ($code -in 3010,3017,3018) { $true } else { (Get-RestartInfo).Required }
        $run.Restart = $pending
        $outputBox.AppendText(((Get-SpaceChange $run.BeforeCleanup $after $pending) -join "`r`n") + "`r`n")
    } elseif ($command -match '/AnalyzeComponentStore\b') {
        $sizes = Get-StoreSizes $text
        if ($sizes) { $outputBox.AppendText(($sizes -join "`r`n") + "`r`n") }
    }
    if ($run.OutputLost -or $null -eq $code) {
        $summary = LocalText 'Отчёт неполный. Результат неизвестен.' 'Incomplete report. Result unknown.'
        if ($run.Index -lt $run.Steps.Count) { $summary += LocalText ' SFC пропущен.' ' SFC was skipped.' }
        Complete-Recovery $summary
        return
    }
    $outcome = @{}
    if ($null -ne $run.Out.Unrepairable -or $null -ne $run.Err.Unrepairable) {
        $outcome.Unrepairable = $run.Out.Unrepairable -or $run.Err.Unrepairable
    }
    $summary = Get-RecoverySummary $command $text $code $run.Steps[$run.Index] $outcome
    if ($run.Operation) {
        if ($run.Index -eq 1) { $run.FirstState = $outcome.State }
        $run.Outcome = $outcome.State
        if ($run.Copy) {
            $step.State = $outcome.State
            $step.DismFailure = $outcome.DismFailure
        }
    }
    if ($command -like 'sfc.exe *') {
        $outputBox.AppendText((Get-CbsDetails $run.Cbs) + "`r`n")
    }
    if ($code -or $run.Index -eq $run.Steps.Count -or $outcome.DismFailure) {
        if (!$code) { $progress.Value = 100 }
        Complete-Recovery $summary
        return
    }
    $label = LocalText 'Промежуточный итог' 'Interim result'
    $run.FirstSummary = $summary
    $outputBox.AppendText("$label $($run.Index)/$($run.Steps.Count)   $summary`r`n`r`n")
    if ($run.Stop) {
        Complete-Recovery (LocalText 'Оставшиеся операции пропущены.' 'Skipped the remaining steps.')
    } else {
        if ($run.Operation) { Save-InterimReport }
        Start-RecoveryStep
    }
}

function Initialize-WimApi {
    if (!('LWGAME.Wim' -as [type])) {
        Add-Type -Namespace LWGAME -Name Wim -MemberDefinition @'
[DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
[DllImport("wimgapi.dll", ExactSpelling=true, CharSet=CharSet.Unicode)]
static extern IntPtr WIMCreateFile(string path, uint access, uint disposition, uint flags, uint compression, IntPtr result);
[DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
[DllImport("wimgapi.dll")]
static extern bool WIMGetImageInformation(IntPtr handle, out IntPtr info, out uint size);
[DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
[DllImport("wimgapi.dll")]
static extern bool WIMCloseHandle(IntPtr handle);
[DllImport("kernel32.dll")]
static extern IntPtr LocalFree(IntPtr memory);
struct FileInfo {
    public uint Attributes, CreatedLow, CreatedHigh, AccessLow, AccessHigh, WriteLow, WriteHigh;
    public uint Volume, SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
}
struct BasicInfo {
    public long Created, Access, Write, Changed;
    public uint Attributes;
}
[DllImport("kernel32.dll")]
static extern bool GetFileInformationByHandle(Microsoft.Win32.SafeHandles.SafeFileHandle file, out FileInfo info);
[DllImport("kernel32.dll")]
static extern bool GetFileInformationByHandleEx(Microsoft.Win32.SafeHandles.SafeFileHandle file, int kind, out BasicInfo info, int size);
public static string Identity(Microsoft.Win32.SafeHandles.SafeFileHandle file) {
    FileInfo id;
    if (!GetFileInformationByHandle(file, out id)) throw new System.IO.IOException();
    // FileBasicInfo also detects changes with restored write time on supporting file systems.
    BasicInfo basic;
    long changed = GetFileInformationByHandleEx(file, 0, out basic, Marshal.SizeOf(typeof(BasicInfo))) ? basic.Changed : 0;
    return String.Format(System.Globalization.CultureInfo.InvariantCulture, "{0:X8}{1:X8}{2:X8}{3:X16}", id.Volume, id.IndexHigh, id.IndexLow, changed);
}
public static string Read(string path) {
    // Query only, OPEN_EXISTING. Never create, mount or apply the image.
    IntPtr handle = WIMCreateFile(path, 0, 3, 0, 0, IntPtr.Zero);
    if (handle == IntPtr.Zero) throw new System.IO.IOException();
    try {
        IntPtr info;
        uint size;
        if (!WIMGetImageInformation(handle, out info, out size)) throw new System.IO.IOException();
        try {
            if (size > 16777216 || size % 2 != 0) throw new System.IO.InvalidDataException();
            return Marshal.PtrToStringUni(info, (int)size / 2).Trim('\uFEFF', '\0');
        } finally { LocalFree(info); }
    } finally { WIMCloseHandle(handle); }
}
'@
    }
}

function Read-WimXml($path) {
    [LWGAME.Wim]::Read($path)
}

function Test-WimPath([string]$path) {
    $path -match '\A[A-Za-z]:\\[^":*?<>|\x00-\x1f]+\.wim\z'
}

function Get-WimCatalog($path, $lease) {
    if ($path.Length -ge 260) {
        throw (LocalText 'Путь к WIM слишком длинный. Выберите более короткий путь.' 'The WIM path is too long. Select a shorter path.')
    }
    if (!(Test-WimPath $path) -or ![IO.File]::Exists($path)) {
        throw (LocalText 'Выберите доступный файл WIM на локальном диске.' 'Choose an accessible WIM file on this PC.')
    }
    try {
        $file = [IO.File]::Open($path, 'Open', 'Read', 'Read')
        try {
            if (!$file.Length) { throw 'Empty WIM' }
            Initialize-WimApi
            $identity = [LWGAME.Wim]::Identity($file.SafeFileHandle)
            $xml = Read-WimXml $path
            $doc = New-Object Xml.XmlDocument
            $doc.XmlResolver = $null
            $xmlReader = [Xml.XmlReader]::Create([IO.StringReader]::new($xml))
            try { $doc.Load($xmlReader) } finally { $xmlReader.Dispose() }
            $images = @{}
            foreach ($image in $doc.SelectNodes('/WIM/IMAGE')) {
                $rawIndex = $image.GetAttribute('INDEX')
                if ($rawIndex -notmatch '^[0-9]+$') { throw 'Invalid index' }
                $index = [int]$rawIndex
                if ($index -lt 1 -or $index -gt 65535 -or $images.ContainsKey($index)) { throw 'Invalid index' }
                # LANGUAGE is repeatable. Ambiguous compatibility fields cannot be used for selection.
                if ($image.SelectSingleNode('WINDOWS[2] | WINDOWS/ARCH[2] | WINDOWS/EDITIONID[2] | WINDOWS/INSTALLATIONTYPE[2] | WINDOWS/VERSION[2] | WINDOWS/LANGUAGES[2] | WINDOWS/VERSION/MAJOR[2] | WINDOWS/VERSION/BUILD[2] | WINDOWS/VERSION/SPBUILD[2]')) {
                    throw 'Ambiguous Windows metadata'
                }
                foreach ($field in $image.SelectNodes('WINDOWS/ARCH | WINDOWS/VERSION/MAJOR | WINDOWS/VERSION/BUILD | WINDOWS/VERSION/SPBUILD')) {
                    if ($field.InnerText -notmatch '^[0-9]{1,10}\z') { throw 'Invalid Windows version or architecture' }
                }
                # Get-WindowsImage uses the localized display name when present.
                $name = $image.SelectSingleNode('DISPLAYNAME[normalize-space()]').InnerText
                if (!$name) { $name = $image.SelectSingleNode('NAME').InnerText }
                $name = ([string]$name -replace '[\p{Cc}\p{Cf}]',' ').Trim()
                if (!$name) { $name = '—' }
                $images[$index] = @{ NAME=$name; WINDOWS=$image.WINDOWS }
            }
            if (!$images.Count) { throw 'No images' }
            $hash = [Security.Cryptography.SHA256]::Create()
            try { $digest = [BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::Unicode.GetBytes($identity + $xml))).Replace('-','') }
            finally { $hash.Dispose() }
            @{ Images=$images; Stamp="$($file.Length)-$([IO.File]::GetLastWriteTimeUtc($path).Ticks)-$digest" }
            # Keep writers out from the final catalog check until DISM exits.
            if ($lease) { $lease.WimFile = $file; $file = $null }
        } finally { if ($file) { $file.Dispose() } }
    } catch { throw (LocalText 'Не удалось прочитать WIM. Проверьте доступ и выберите образ заново.' 'Cannot read the WIM. Check access and select the image again.') }
}

function Get-WimTarget {
    $arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    $language = [Globalization.CultureInfo]::InstalledUICulture.Name
    $mui = @(Get-ChildItem -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\MUI\UILanguages' -Name -ErrorAction SilentlyContinue)
    $languages = @($language) + @($mui | Where-Object { $_ -ne $language })
    $label = LocalText 'Система' 'System'
    $version = "$build.$($windows.UBR)".TrimEnd('.')
    @{
        Arch = $arch
        Languages = $languages
        Incomplete = !$mui.Count -or !$arch -or !$language -or !$windows.InstallationType -or
            !$windows.CurrentMajorVersionNumber -or !$build -or $null -eq $windows.UBR -or
            [string]::IsNullOrWhiteSpace($windows.EditionID) -or $windows.EditionID -eq 'Unknown'
        Text = "$label   $($windows.EditionID) $arch $($windows.InstallationType) $version $($languages -join ', ')"
    }
}

function Compare-WimImage($os, $target) {
    $arch = @{'0'='x86';'5'='ARM';'6'='IA64';'9'='AMD64';'12'='ARM64'}[[string]$os.ARCH]
    $edition = ([string]$os.EDITIONID).Trim()
    $known = $edition -and $edition -ne 'Unknown'
    $version = if ($os.VERSION.BUILD) { "$($os.VERSION.BUILD).$($os.VERSION.SPBUILD)".TrimEnd('.') }
    $details = "$edition $arch $($os.INSTALLATIONTYPE) $version $($os.LANGUAGES.LANGUAGE -join ', ')" -replace '[\r\n\t]',' '
    $conflict = if (!$os) {
        LocalText 'Нет сведений Windows' 'No Windows data'
    } elseif ($arch -and $target.Arch -and $arch -ne $target.Arch) {
        LocalText 'Другая архитектура' 'Different architecture'
    } elseif ($known -and $windows.EditionID -and $windows.EditionID -notin 'Unknown',$edition) {
        LocalText 'Другая редакция' 'Different edition'
    } elseif ($os.INSTALLATIONTYPE -and $windows.InstallationType -and $os.INSTALLATIONTYPE -ne $windows.InstallationType) {
        LocalText 'Другой тип установки' 'Different installation type'
    } elseif ($os.VERSION.MAJOR -and $windows.CurrentMajorVersionNumber -and $os.VERSION.MAJOR -ne $windows.CurrentMajorVersionNumber) {
        LocalText 'Другая версия Windows' 'Different Windows version'
    }
    $notes = @(
        if ($target.Incomplete) { LocalText 'Данные ПК неполны.' 'PC details are incomplete.' }
        if (!$arch -or !$known -or !$os.INSTALLATIONTYPE -or !$os.VERSION.MAJOR -or !$version -or
            $null -eq $os.VERSION.SPBUILD -or !$os.LANGUAGES.LANGUAGE) {
            LocalText 'Данные WIM неполны.' 'WIM details are incomplete.'
        }
        if ($os.LANGUAGES.LANGUAGE) {
            if ($target.Languages[0] -notin $os.LANGUAGES.LANGUAGE) {
                LocalText 'В WIM не указан язык установки Windows.' 'The Windows installation language is not listed in this WIM.'
            } elseif ($target.Languages | Where-Object { $_ -notin $os.LANGUAGES.LANGUAGE }) {
                LocalText 'В WIM указаны не все языки ПК.' 'Some PC languages are missing from the WIM list.'
            }
        }
        if ($version -and $build -and $os.VERSION.BUILD -ne $build) {
            LocalText 'Сборки Windows различаются.' 'Windows builds differ.'
        } elseif ($version -and $build -and $null -ne $windows.UBR -and $os.VERSION.SPBUILD -match '^\d+$' -and
            [long]$os.VERSION.SPBUILD -lt $windows.UBR) {
            LocalText 'Уровень обновлений WIM ниже. Нужных файлов может не быть.' 'The WIM has an older update level. Required files may be missing.'
        }
    )
    $suggest = !$conflict -and !$notes.Count -and $edition -match '^(Core(SingleLanguage|CountrySpecific)?|Professional(Education|Workstation)?|Education|EnterpriseS?)N?$'
    @{ Details=$details; Conflict=$conflict; Notes=$notes; Edition=$edition; Suggest=$suggest }
}

function New-WimDialog($images) {
    $heading = LocalText 'Выберите индекс установленной редакции Windows' 'Select the index for your edition of Windows'
    $target = Get-WimTarget
    $dialog = New-RecoveryDialog 'WIM' $heading 650 360 -withCancel
    $systemLabel = New-UiControl Label $target.Text 24 58 602 28 -parent $dialog
    $systemLabel.AutoEllipsis = $true
    $list = New-UiControl ListBox '' 24 90 602 -70 -parent $dialog
    $list.TabIndex = 0
    $list.Name = 'Images'
    $list.AccessibleName = $heading
    $list.HorizontalScrollbar = $true
    $list.IntegralHeight = $false
    $list.BackColor = $outputBox.BackColor
    $list.ForeColor = $outputBox.ForeColor
    $list.DisplayMember = 'Text'
    $matching = @()
    foreach ($index in ($images.Keys | Sort-Object)) {
        $image = $images[$index]
        $check = Compare-WimImage $image.WINDOWS $target
        $warning = if ($check.Conflict) { $check.Conflict } elseif ($check.Notes.Count) { $check.Notes[0] }
        $text = "$index   $($image.NAME)   $warning   $($check.Details)"
        $i = $list.Items.Add([pscustomobject]@{ Index=$index; Text=$text; Allowed=!$check.Conflict; Suggest=$check.Suggest })
        if ($check.Edition -eq $windows.EditionID) { $matching += $i }
    }
    # A single matching edition still requires manual review when data is missing or inconsistent.
    $dialog.AcceptButton.Enabled = $false
    $list.Add_SelectedIndexChanged({ $this.Parent.AcceptButton.Enabled = [bool]$this.SelectedItem.Allowed })
    if ($matching.Count -eq 1 -and $list.Items[$matching[0]].Suggest) { $list.SelectedIndex = $matching[0] }
    $dialog.ActiveControl = $list
    Connect-WindowLayout $dialog $form.Design.Dpi $form.Design.Area
    $dialog
}

function Get-WimSelection($path, [int]$index, $stamp, $lease) {
    $catalog = Get-WimCatalog $path $lease
    if ($PSBoundParameters.ContainsKey('stamp') -and (!$stamp -or $stamp -ne $catalog.Stamp)) {
        throw (LocalText 'Файл WIM изменился. Выберите его заново.' 'The WIM has changed. Select it again.')
    }
    $image = $catalog.Images[$index]
    if (!$image) { throw (LocalText "В WIM нет индекса $index. Проверьте выбор." "Index $index is missing from this WIM. Check your selection.") }
    $target = Get-WimTarget
    $check = Compare-WimImage $image.WINDOWS $target
    if ($check.Conflict) { throw "WIM $index. $($check.Conflict)." }
    $notes = @($target.Text, "WIM $index   $($image.NAME)   $($check.Details)") + $check.Notes
    @{ Stamp=$catalog.Stamp; Description=($notes -join "`r`n") }
}

function Get-SelectedSteps([switch]$ForHelp) {
    foreach ($step in (Get-SelectedPlan).Steps) {
        if ($step -like '*/RestoreHealth*' -and $source.Tag) {
            $path = [string]$source.Tag
            if (!$ForHelp) {
                $sourceInfo.Tag = Get-WimSelection $path $indexBox.Value $sourceInfo.Tag.Stamp
            }
            $step += ' /Source:"WIM:{0}:{1}" /LimitAccess' -f $path, $indexBox.Value
        }
        $step
    }
}

function Test-NeedsConfirmation($steps) {
    ($steps -join ' ') -match '/RestoreHealth|/scannow|/StartComponentCleanup|chkdsk\.exe'
}

function Test-NeedsElevation($steps) {
    !$admin -and ($steps -match '^(dism|sfc|chkdsk)\.exe ')
}

function Update-RunShield {
    $required = Test-NeedsElevation (Get-SelectedPlan).Steps
    if ($start.IsHandleCreated) {
        # BCM_SETSHIELD lets Windows pick the icon, spacing and size.
        [void][LWGAME.NativeButton]::SendMessageW($start.Handle, 0x160C, [IntPtr]::Zero, [IntPtr][int]$required)
    }
    $message = if ($required) { LocalText 'Требуются права администратора.' 'Administrator rights are required.' } else { '' }
    $startTip.SetToolTip($start, $message)
    $start.AccessibleDescription = $message
}

function Update-Selection {
    $plan = Get-SelectedPlan
    $start.Enabled = $choice.Enabled -and $null -ne $plan
    Update-RunShield
    $selected = $plan.Steps
    $preview.Text = $selected -join [Environment]::NewLine
    $canRestore = ($selected -join ' ') -like '*/RestoreHealth*'
    $source.Visible = $indexBox.Visible = $indexLabel.Visible = $sourceInfo.Visible = $canRestore
    $report = $plan.Id -in 'info','health'
    $detailBox.Visible = $report
    $hint.Visible = !$canRestore -and !$report
    $hint.Text = if (!$plan) {
        Get-PlanHelp
    } elseif ($report) {
        $summary = if ($plan.Id -eq 'info') {
            if ($detailBox.Checked) { LocalText 'Настройки Windows, BIOS, устройства и показатели дисков' 'Windows settings, BIOS, devices and drive statistics' }
            else { LocalText 'Windows, BIOS, оборудование и состояние дисков' 'Windows, BIOS, hardware and drive health' }
        } else {
            if ($detailBox.Checked) { LocalText 'Проблемы, ресурсы, обновления и история сбоев' 'Issues, resources, updates and failure history' }
            else { LocalText 'Проблемы, нагрузка и обновления Windows' 'Issues, resource usage and Windows updates' }
        }
        $preview.Text = $summary + "`r`n" + (LocalText 'Только чтение, без запроса прав администратора.' 'Read only. No elevation request.')
    } elseif (Test-NeedsConfirmation $selected) {
        LocalText 'Возможны изменения системы. Перед запуском сохраните работу.' 'Save your work first. This step may make changes to Windows.'
    } else {
        LocalText 'Только проверка. Повреждённые файлы останутся без изменений.' 'This check leaves your files unchanged.'
    }
    $source.Enabled = $canRestore -and $choice.Enabled
    $warning = LocalText 'Возможны изменения Windows.' 'Windows may be modified.'
    $indexBox.Enabled = $source.Enabled -and [bool]$source.Tag
    $indexLabel.Enabled = $indexBox.Enabled
    if ($source.Tag) {
        $source.Text = LocalText 'Убрать WIM' 'Clear WIM'
        if ($canRestore) {
            $index = LocalText 'индекс' 'index'
            $preview.Text = "DISM /RestoreHealth | WIM, $index $($indexBox.Value) | /LimitAccess"
            if ($selected.Count -gt 1) { $preview.Text += [Environment]::NewLine + $selected[1] }
            $name = [IO.Path]::GetFileName($source.Tag)
            if ($name.Length -gt 20) { $name = $name.Substring(0,8) + '...' + $name.Substring($name.Length-9) }
            $sourceInfo.Text = "$warning $name`r`n" + (LocalText 'Без Windows Update' 'No Windows Update') + " | $($source.Tag)"
        }
    } else {
        $source.Text = LocalText 'Выбрать WIM...' 'Choose WIM...'
        $sourceInfo.Text = "$warning`r`n" + (LocalText 'Системный источник. Доступ зависит от политик.' 'System source. Access depends on Windows policies.')
    }
}

function Show-RunningNotice {
    [void][Windows.Forms.MessageBox]::Show($form, (LocalText 'Дождитесь завершения текущей команды.' 'Wait for the current command to finish.'), $form.Text)
}

# Build the copy from typed fields only. Raw tool output, paths and device strings never enter it.
function Get-SupportText($copy, $options) {
    $plan = $plans | Where-Object { $_.Id -eq $copy.Id }
    if (!$plan -or !$copy.Ready) { throw 'No completed report' }
    $version = if ($appVersion.Revision -ge 0) { $appVersion } else { $projectVersion }
    $lines = @(
        "Windows Recovery $version | Windows $build"
        $plan.Name
        if ($copy.Incomplete) { LocalText 'Неполный отчёт' 'Incomplete report' }
        foreach ($step in $copy.Steps) {
            $tool = switch ($step.Tool) { dism {'DISM'} sfc {'SFC'} chkdsk {'CHKDSK'} }
            if (!$tool) { continue }
            if ($step.Code -is [int]) { "$tool   0x{0:X8}" -f $step.Code }
            else { "$tool   ?" }
            foreach ($value in $step.ErrorCode) {
                if ($value -match '\A(?:0x[0-9a-f]{8}|[0-9]{1,10})\z') { "  Error $value" }
            }
            if ($step.DismFailure) {
                LocalText '  Вывод DISM противоречит коду завершения.' '  DISM output conflicts with the exit code.'
            }
            if ($step.State -in 'clean','repairable','broken','source','restored','found','fixed','metadata','restart','busy','partial','unknown') {
                "  $($step.State)"
            }
        }
        if ($copy.Sources) {
            $labels = LocalText 'Источники' 'Sources'
            "$labels   " + (@(foreach ($key in 'OK','Empty','Denied','Unavailable','Failed') {
                $count = @($copy.Sources.Values -eq $key).Count
                if ($count) { "$key=$count" }
            }) -join ', ')
        }
        foreach ($key in 'Hardware','Protection','History') {
            if (!$options[$key]) { continue }
            foreach ($value in $copy[$key]) { $value }
        }
    )
    $lines -join "`r`n"
}

function Set-SupportInventory($copy, $data) {
    if (!$copy) { return }
    $unit = LocalText 'ГиБ' 'GiB'
    $copy.Sources = $data.Sources
    $copy.Hardware = @(
        if ($data.Processor) { (LocalText 'Процессоры' 'Processors') + "   $(@($data.Processor).Count)" }
        if ($data.DiskDrive) { (LocalText 'Накопители' 'Drives') + "   $(@($data.DiskDrive).Count)" }
        if ($data.ComputerSystem.TotalPhysicalMemory -is [ValueType]) {
            (LocalText 'ОЗУ' 'RAM') + '   ' + (Format-Capacity $data.ComputerSystem.TotalPhysicalMemory)
        }
    )
    if ($admin -and $data.Encryption) {
        $copy.Protection = @(foreach ($volume in $data.Encryption) {
            $p = switch ($volume.Protection) { 0 {LocalText 'защита отключена' 'off'} 1 {LocalText 'защита включена' 'on'} default {'?'} }
            $c = switch ($volume.Conversion) { 0 {LocalText 'не зашифрован' 'decrypted'} 1 {LocalText 'зашифрован' 'encrypted'} default {'?'} }
            "BitLocker   $c | $p"
        })
    }
    $copy.History = @(
        if ($data.UpdateFailures) { (LocalText 'Ошибки обновления в отчёте' 'Update failures in report') + "   $(@($data.UpdateFailures).Count)" }
        if ($admin) {
            foreach ($key in 'UnexpectedShutdowns','BugChecks','Whea') {
                if ($data[$key] -is [int]) { "$key (30 d)   $($data[$key])" }
            }
        }
    )
}

function Update-SupportPreview($window) {
    $body = $window.Controls['SupportText']
    $window.AcceptButton.Enabled = $false
    $body.Clear()
    $options = @{}
    foreach ($field in $window.Controls) {
        if ($field -is [Windows.Forms.CheckBox]) { $options[$field.Name] = $field.Checked }
    }
    try { $body.Text = Get-SupportText $run.Copy $options }
    catch {
        $window.Text = LocalText 'Не удалось подготовить копию' 'Could not prepare copy'
        return
    }
    $window.AcceptButton.Enabled = $body.TextLength -gt 0
}

function New-SupportDialog {
    $title = LocalText 'Копия для передачи' 'Support copy'
    $window = New-RecoveryDialog $title (LocalText 'Проверьте текст копии перед сохранением' 'Review the copy before saving') 650 460 -withCancel
    $window.AcceptButton.Text = LocalText 'Сохранить' 'Save'
    $window.AcceptButton.TabIndex = 4
    $window.CancelButton.TabIndex = 5
    $captions = @(
        LocalText 'Оборудование' 'Hardware'
        LocalText 'Защита' 'Protection'
        LocalText 'История сбоев' 'Failure history'
    )
    $i = 0
    foreach ($key in 'Hardware','Protection','History') {
        $field = New-UiControl CheckBox $captions[$i] (24 + $i*200) 60 196 30 -parent $window
        $field.Name = $key
        $field.TabIndex = $i++
        $field.Enabled = [bool]$run.Copy[$key]
        $field.Add_CheckedChanged({ Update-SupportPreview $this.Parent })
    }
    $body = New-UiControl RichTextBox '' 24 98 602 -100 -parent $window
    $body.Name = 'SupportText'
    $body.AccessibleName = $title
    $body.TabIndex = 3
    $body.BackColor = $outputBox.BackColor
    $body.ForeColor = $outputBox.ForeColor
    [void](New-UiControl Label (LocalText 'Только новый TXT. Исходный журнал и соседние файлы не включены.' 'New TXT only. Original log and other files are excluded.') 24 -92 602 24 -parent $window)
    Connect-WindowLayout $window $form.Design.Dpi $form.Design.Area
    Update-SupportPreview $window
    $window
}

function Write-SupportCopy($path, $text) {
    if ([string]::IsNullOrWhiteSpace($text) -or [IO.Path]::GetExtension($path) -ne '.txt') { throw 'Invalid copy' }
    # Publish only a verified file, without replacing an original, even through an alias.
    $temp = [IO.Path]::Combine([IO.Path]::GetDirectoryName($path), [IO.Path]::GetRandomFileName())
    $file = [IO.File]::Open($temp, 'CreateNew', 'ReadWrite', 'None')
    try {
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes($text)
            $file.Write($bytes,0,$bytes.Length)
            $file.Flush()
            $file.Position = 0
            $reader = [IO.StreamReader]::new($file)
            if (!$reader.ReadToEnd().Equals($text)) { throw 'Copy mismatch' }
        } finally { $file.Dispose() }
        [IO.File]::Move($temp,$path)
    } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
}

function Show-SupportResult($message) {
    [void][Windows.Forms.MessageBox]::Show($form, $message, (LocalText 'Копия для передачи' 'Support copy'))
}

function Save-SupportCopy {
    $window = $dialog = $null
    try {
        $window = New-SupportDialog
        if ($window.ShowDialog($form) -ne 'OK') { return }
        $text = $window.Controls['SupportText'].Text
        if ([string]::IsNullOrWhiteSpace($text)) { throw 'Empty preview' }
        $dialog = New-ReportDialog
        $dialog.Title = LocalText 'Копия для передачи — выберите новое имя и проверьте папку' 'Support copy — choose a new name and check the folder'
        $dialog.FileName = 'WindowsRecovery-Support-{0:yyyyMMdd-HHmmss}.txt' -f (Get-Date)
        $dialog.OverwritePrompt = $false
        if ($dialog.ShowDialog($form) -ne 'OK') { return }
        Write-SupportCopy $dialog.FileName $text
        Show-SupportResult $dialog.FileName
    } catch {
        $message = LocalText 'Копия не сохранена. Проверьте папку и выберите новое имя TXT.' 'Copy not saved. Check the folder and choose a new TXT name.'
        Show-SupportResult $message
    } finally {
        if ($dialog) { $dialog.Dispose() }
        if ($window) { $window.Dispose() }
    }
}

function Write-ReportFile($path) {
    # A failed write must leave an existing report intact.
    $temp = [IO.Path]::Combine([IO.Path]::GetDirectoryName($path), [IO.Path]::GetRandomFileName())
    $stream = [IO.File]::Open($temp, 'CreateNew', 'Write', 'None')
    try {
        try {
            $writer = [IO.StreamWriter]::new($stream, [Text.Encoding]::UTF8)
            try { $writer.Write((Get-ReportText)) } finally { $writer.Dispose() }
        } finally { $stream.Dispose() }
        if ([IO.File]::Exists($path)) { [IO.File]::Replace($temp, $path, [NullString]::Value) }
        else { [IO.File]::Move($temp, $path) }
    } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
    $run.Unsaved = $false
}

function New-ReportDialog {
    $dialog = New-Object Windows.Forms.SaveFileDialog
    $dialog.FileName = switch ($run.ReportKind) {
        'info' { 'WindowsRecovery-SystemInfo.txt' }
        'health' { 'WindowsRecovery-SystemHealth.txt' }
        default { 'WindowsRecovery-{0:yyyyMMdd-HHmmss}.txt' -f (Get-Date) }
    }
    $dialog.Filter = 'Text (*.txt)|*.txt'
    $dialog.RestoreDirectory = $true
    # Prefer this account's local logs even when Documents is redirected or the app drive disappeared.
    foreach ($folder in $logFolders[1],$logFolders[0]) {
        if (!$folder) { continue }
        try {
            $dialog.InitialDirectory = [IO.Directory]::CreateDirectory($folder).FullName
            break
        } catch { continue }
    }
    $dialog.Title = LocalText 'Сохранить отчёт — проверьте папку назначения' 'Save report — check the destination folder'
    $dialog
}

function Show-ReportError($message) {
    [void][Windows.Forms.MessageBox]::Show($form, $message, $form.Text)
}

function Save-ReportAs {
    $dialog = $null
    try {
        $dialog = New-ReportDialog
        if ($dialog.ShowDialog($form) -ne 'OK') { return $false }
        Write-ReportFile $dialog.FileName
        Set-ReportLink $dialog.FileName (LocalText 'Сохранено' 'Saved') -Manual
        return $true
    } catch {
        $issue = Get-AppFailure (LocalText 'сохранение копии' 'saving copy') $run.LastId
        Show-ReportError "$(Get-WriteFailure $_.Exception)`r`n$issue"
        return $false
    } finally { if ($dialog) { $dialog.Dispose() } }
}

function Request-ReportChoice {
    $message = LocalText 'Сохранить предыдущий отчёт? Если выбрать «Нет», несохранённый текст будет потерян.' 'Save the previous report? Choosing No will discard the unsaved text.'
    [Windows.Forms.MessageBox]::Show($form, $message, $form.Text, 'YesNoCancel', 'Warning', 'Button3')
}

function Confirm-ReportReplacement {
    if (!$run.Unsaved) { return $true }
    switch (Request-ReportChoice) {
        'Yes' { return (Save-ReportAs) }
        'No' { return $true }
        default { return $false }
    }
}

function Get-ServicingInfo {
    $service = try {
        Get-CimInstance -ClassName Win32_Service -Filter "Name='TrustedInstaller'" -Property StartMode,State -OperationTimeoutSec 3 -ErrorAction Stop
    } catch { $null }
    $mode = if ($service.StartMode -eq 'Disabled') {
        LocalText 'служба отключена. Восстановление может не выполниться.' 'service disabled. Repair may fail.'
    } elseif ($service.State -eq 'Running') {
        LocalText 'служба работает.' 'service running.'
    } elseif ($service.State -eq 'Stopped' -and $service.StartMode -eq 'Manual') {
        LocalText 'служба остановлена, запускается по требованию.' 'service stopped, starts on demand.'
    } elseif ($service.State -eq 'Stopped') {
        LocalText 'служба остановлена.' 'service stopped.'
    } else { LocalText 'состояние службы неизвестно.' 'service status unknown.' }
    $unit = LocalText 'ГиБ' 'GiB'
    $volume = Get-VolumeSample
    $free = if ($volume -and $null -ne $volume.Bytes -and $volume.Bytes -ge 0) {
        (LocalText "На диске Windows ($drive) свободно " "Free on the Windows drive ($drive) ") + (Format-Space $volume.Bytes)
    } else { LocalText "Свободное место на $drive неизвестно." "Free space on $drive is unknown." }
    $pathCheck = LocalText 'Путь TrustedInstaller проверен' 'TrustedInstaller path verified'
    "$pathCheck | $mode`r`n$free"
}

function Confirm-RecoverySteps($steps, $serviceInfo) {
    $list = $steps -join "`r`n"
    $message = LocalText 'Операция может изменить систему. Продолжить?' 'This may make changes to Windows. Do you want to continue?'
    if ($serviceInfo) { $message += "`r`n`r`n$serviceInfo" }
    if ($list -match '/StartComponentCleanup') { $message = "$(Get-CleanupNotice)`r`n`r`n$message" }
    if ($list -match 'LimitAccess') {
        $message += "`r`n$($sourceInfo.Tag.Description)"
        $message += LocalText "`r`nСверьте индекс, сборку, языки и обновления. Совместимость не гарантирована. Windows Update отключён для этой операции." "`r`nCheck the index, build, languages and updates. Compatibility is not guaranteed. DISM will skip Windows Update."
    }
    elseif ($list -match '/RestoreHealth') { $message += "`r`n$(Get-SourceNotice $steps[0])" }
    [Windows.Forms.MessageBox]::Show($form, "$message`r`n`r`n$list", $choice.Text, 'YesNo', 'Question', 'Button2') -eq 'Yes'
}

function Get-InstallerState {
    # Never expand untrusted variables or execute the registered command.
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Services\TrustedInstaller')
        if (!$key) { return 'Missing' }
        try {
            $value = $key.GetValue('ImagePath', $null, 'DoNotExpandEnvironmentNames')
            if (!$value) { return 'Missing' }
            $kind = $key.GetValueKind('ImagePath')
        } finally { $key.Dispose() }
        $root = [Environment]::GetFolderPath('Windows')
        $path = Join-Path $root 'servicing\TrustedInstaller.exe'
        if (!(Test-InstallerPath $value $kind $root)) { return 'Mismatch' }
        $attrs = [IO.File]::GetAttributes($path)
        if ($attrs -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint)) { return 'Mismatch' }
        return 'Ready'
    } catch [IO.FileNotFoundException] { return 'Missing' }
      catch [IO.DirectoryNotFoundException] { return 'Missing' }
      catch { return 'Unknown' }
}

function Test-InstallerPath($value, $kind, $root) {
    if ($value -isnot [string] -or $kind -notin 'String','ExpandString' -or !$root) { return $false }
    if ($value -match '^"([^"]+)"\z') { $value = $Matches[1] }
    $leaf = '\servicing\TrustedInstaller.exe'
    if ($value.Equals(($root + $leaf), [StringComparison]::OrdinalIgnoreCase)) { return $true }
    $kind -eq 'ExpandString' -and ($value.Equals("%SystemRoot%$leaf", [StringComparison]::OrdinalIgnoreCase) -or
        $value.Equals("%windir%$leaf", [StringComparison]::OrdinalIgnoreCase))
}

function Get-ServicingBlock($command, [switch]$BeforeElevation) {
    if ($command -notmatch '^(sfc|dism|chkdsk)\.exe ') { return }
    if (Test-ExternalServicing) {
        return (LocalText 'Уже идёт обслуживание Windows. Дождитесь его завершения и повторите запуск.' 'Windows servicing is already in progress. Wait for it to finish and try again.')
    }
    if ($command -like 'chkdsk.exe *') { return }
    switch (Get-InstallerState) {
        Ready { return }
        Missing { LocalText 'Служба TrustedInstaller или её файл отсутствует. Шаг не запущен.' 'TrustedInstaller or its file is missing. Step not started.' }
        Mismatch { LocalText 'Путь службы TrustedInstaller отличается от штатного. Шаг не запущен. Проверьте конфигурацию службы.' 'Unexpected TrustedInstaller path. Step not started. Check the service configuration.' }
        default {
            if (!$BeforeElevation) {
                LocalText 'Не удалось проверить TrustedInstaller даже с текущими правами. Шаг не запущен.' 'Unable to verify TrustedInstaller with the current permissions. Step not started.'
            }
        }
    }
}

function Get-UpdateRestart {
    try { (New-Object -ComObject Microsoft.Update.SystemInfo -ErrorAction Stop).RebootRequired }
    catch { $null }
}

function Get-CbsRestart {
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')
        if (!$key) { return $false }
        $key.Dispose()
        $true
    } catch { $null }
}

function Get-RestartInfo {
    $update = Get-UpdateRestart
    $cbs = Get-CbsRestart
    $required = if ($update -or $cbs) { $true } elseif ($null -ne $update -and $null -ne $cbs) { $false }
    $note = if ($null -eq $cbs) { LocalText 'CBS: статус неизвестен.' 'CBS: status unknown.' }
        elseif ($cbs) { LocalText 'CBS: ожидается перезагрузка.' 'CBS: restart pending.' }
        else { LocalText 'CBS: нет отметки о перезагрузке.' 'CBS: no pending restart flag.' }
    @{ Required=$required; Text="$(Get-RestartNotice $update) $note" }
}

function Get-RestartNotice($required) {
    if ($null -eq $required) { return (LocalText 'Windows Update: требование перезагрузки неизвестно.' 'Windows Update: restart requirement unknown.') }
    if ($required) { return (LocalText 'Windows Update ожидает перезагрузки. Выберите «Перезагрузка» в меню питания. Диагностика доступна.' 'Windows Update needs a restart. Choose Restart in the power menu. Diagnostics remain available.') }
    LocalText 'Windows Update не запрашивает перезагрузку.' 'Windows Update has not requested a restart.'
}

function Get-SourceNotice($command) {
    if ($command -notlike 'dism.exe */RestoreHealth *') { return }
    if ($command -match ' /LimitAccess\b') {
        return (LocalText 'WIM с /LimitAccess. Windows Update исключён из источников восстановления.' 'WIM with /LimitAccess. Windows Update is excluded as a repair source.')
    }
    LocalText 'Источник определяют настройки Windows и политики. Доступность не проверялась. Загрузка через Windows Update не подтверждена.' 'Windows settings and policies select the source. Availability is unknown. A download from Windows Update is not confirmed.'
}

function Get-AppFailure($stage, $operation) {
    $version = if ($appVersion.Revision -ge 0) { $appVersion } else { "$projectVersion PS1" }
    $label = LocalText 'Сбой программы' 'Application error'
    "$label | $version | $operation | $stage | $((Get-Date).ToString('s'))"
}

function Get-LaunchFailure($exception, $tool) {
    $cause = $exception.GetBaseException()
    if ($cause -is [ComponentModel.Win32Exception]) {
        switch ($cause.NativeErrorCode) {
            1223 { return (LocalText 'Запрос UAC отменён.' 'UAC cancelled') }
            { $_ -in 2,3 } { return (LocalText "Не найдена системная утилита $tool." "System tool $tool was not found.") }
            5 { return (LocalText "Нет прав для запуска $tool." "Access denied when starting $tool.") }
            1260 { return (LocalText "Политика Windows запрещает запуск $tool." "Windows policy prevents starting $tool.") }
        }
    }
    if ($cause -is [UnauthorizedAccessException]) { return (LocalText 'Отказано в доступе.' 'Access denied.') }
    Get-AppFailure (LocalText "запуск $tool" "starting $tool") (Get-SelectedPlan).Id
}

function Start-ElevatedPlan($arguments) {
    $info = [Diagnostics.ProcessStartInfo]::new($hostPath, $arguments)
    $info.WorkingDirectory = $system
    $info.UseShellExecute = $true
    $info.Verb = 'runas'
    $info.WindowStyle = $hostStyle
    $child = [Diagnostics.Process]::Start($info)
    if (!$child) { throw [InvalidOperationException]::new() }
    $child
}

function Update-Elevation {
    $child = $run.Elevating
    if (!$child) { return }
    try {
        $child.Refresh()
        $exited = $child.HasExited
        $caption = if (!$exited) { $child.MainWindowTitle }
    } catch {
        # The child can exit between Refresh and the window lookup.
        if (!$child.HasExited) { return }
        $exited = $true
    }
    if (!$exited) {
        # Process.Start can return before the elevated form exists, or before an error dialog.
        if ($caption -notin "$appName [Администратор]", "$appName [Administrator]") {
            if ($run.ElevationTime.Elapsed.TotalSeconds -ge 15) {
                $status.Text = LocalText 'Окно администратора ещё не готово. Проверьте, нет ли сообщения Windows.' 'Still waiting for the administrator window. Check for a Windows message.'
            }
            return
        }
        $run.Unsaved = $false
        $form.Close()
    } else {
        $form.Enabled = $true
        $status.Text = LocalText 'Окно администратора закрылось. Проверьте отчёт перед повторным запуском.' 'The administrator window closed. Check the report before trying again.'
    }
    $child.Dispose()
    $run.Elevating = $null
}

function Test-ExternalServicing {
    [bool](Get-Process -Name dism,sfc,chkdsk -ErrorAction SilentlyContinue)
}

function Enter-Servicing {
    # Keep one named handle for the entire queue, including the gap between commands.
    $created = $false
    try { $gate = [Threading.Mutex]::new($false, $serviceLockName, [ref]$created) }
    catch [UnauthorizedAccessException] { return $false }
    try {
        if (!$created -or (Test-ExternalServicing)) { return $false }
        $run.ServiceLock = $gate
        return $true
    } finally { if (!$created -or !$run.ServiceLock) { $gate.Dispose() } }
}

function Start-Selection {
    $id = (Get-SelectedPlan).Id
    if (!$id -or $timer.Enabled -or $run.Process -or $run.Elevating) { return }
    try { $steps = @(Get-SelectedSteps) }
    catch { $status.Text = $_.Exception.Message; return }
    $useWim = $steps -match ' /Source:'
    if ($useWim) {
        $path = $source.Tag
        $index = $indexBox.Value
        $stamp = $sourceInfo.Tag.Stamp
    }
    $report = $id -in 'info','health'
    if ($report -and $run.Retired) {
        if (!$run.Stopping.IsCompleted) {
            $status.Text = LocalText 'Предыдущий запрос ещё останавливается. Повторите позже.' 'Previous query is stopping. Try again shortly.'
            return
        }
        $run.Retired.EndStop($run.Stopping)
        $run.Retired.Dispose()
        $run.Retired = $run.Stopping = $null
    }
    # Only a known plan ID crosses UAC. The elevated window rebuilds its own steps.
    if (Test-NeedsElevation $steps) {
        $blocked = Get-ServicingBlock $steps[0] -BeforeElevation
        if ($blocked) { $status.Text = $blocked; return }
        if (!(Confirm-ReportReplacement)) { return }
        $arguments = "$hostArgs -Task $id".TrimStart()
        if ($useWim) {
            $arguments += ' -WimPath "{0}" -WimIndex {1} -WimStamp {2}' -f $path, $index, $stamp
        }
        try {
            $status.Text = LocalText 'Открываем окно с правами администратора...' 'Opening the administrator window...'
            $status.Refresh()
            $run.Elevating = Start-ElevatedPlan $arguments
            $run.ElevationTime = [Diagnostics.Stopwatch]::StartNew()
            $form.Enabled = $false
        } catch {
            $status.Text = Get-LaunchFailure $_.Exception ([IO.Path]::GetFileName($hostPath))
            return
        }
        return
    }
    if ($steps.Count) {
        $blocked = Get-ServicingBlock $steps[0]
        if ($blocked) { $status.Text = $blocked; return }
    }
    $serviceInfo = $null
    if (Test-NeedsConfirmation $steps) {
        if ($steps[0] -match '^(dism|sfc)\.exe ') { $serviceInfo = Get-ServicingInfo }
        if (!(Confirm-RecoverySteps $steps $serviceInfo)) { return }
    }
    if (!(Confirm-ReportReplacement)) { return }
    if ($steps.Count -and !(Enter-Servicing)) {
        $status.Text = LocalText 'Уже идёт обслуживание Windows. Дождитесь его завершения и повторите запуск.' 'Windows servicing is already in progress. Wait for it to finish and try again.'
        return
    }
    if ($useWim) {
        try {
            if ($source.Tag -cne $path -or $indexBox.Value -ne $index -or $sourceInfo.Tag.Stamp -ne $stamp) {
                throw (LocalText 'Выбор WIM изменился. Выберите образ заново.' 'The WIM selection changed. Select the image again.')
            }
            [void](Get-WimSelection $path $index $stamp $run)
        } catch {
            Exit-Servicing
            $status.Text = $_.Exception.Message
            return
        }
    }
    $restartInfo = if ($steps[0] -match '^(sfc|dism)\.exe ') { Get-RestartInfo }
    $run.Restart = $restartInfo.Required
    $run.Control = $id -eq $run.Action.Target -and $id -in 'diagnose','verify' -and !$run.Restart
    $previous = $run.LastResult
    $run.Copy = @{ Id=$id; Steps=@() }
    if ($run.Notification) { $run.Notification.Dispose(); $run.Notification = $null }
    $run.LastId = $id
    $run.LastTitle = $choice.Text
    $run.Outcome = $run.FirstState = $run.Action = $null
    $run.Unsaved = $false
    $run.LogPath = $null
    Set-ReportLink $null
    $run.PartialFile = $null
    $run.Operation = $id
    $run.ReportKind = if ($report) { $id }
    $run.Detailed = $report -and $detailBox.Checked
    $run.Steps = $steps
    $run.Index = 0
    $run.Started = Get-Date
    $run.Clock = [Diagnostics.Stopwatch]::StartNew()
    $run.SavedLength = 0
    $run.NextSave = 0
    $run.Stop = $false
    $run.OutputLost = $false
    $outputBox.WordWrap = !$report
    $outputBox.ScrollBars = if ($report) { 'Both' } else { 'Vertical' }
    $title = $choice.Text
    if ($run.Detailed) { $title += " | $($detailBox.Text)" }
    $accessLabel = if ($admin) { LocalText 'Права WR: Администратор' 'WR Access: Admin' } else { LocalText 'Права WR: Пользователь' 'WR Access: User' }
    $outputBox.Text = "$($osLabel.Text)`r`n$($run.Started.ToString('s'))   $title`r`n$accessLabel`r`n`r`n"
    if (!$report) {
        if ($run.Control) {
            $outputBox.AppendText((LocalText 'Предыдущее восстановление' 'Previous repair') + "`r`n$previous`r`n`r`n" + (LocalText 'Контроль без исправлений' 'Verification without repairs') + "`r`n")
        }
        if ($steps[0] -match '^(sfc|dism)\.exe ') {
            if ($serviceInfo) { $outputBox.AppendText("$serviceInfo`r`n") }
            $outputBox.AppendText($restartInfo.Text + "`r`n")
        }
        $notice = Get-SourceNotice $steps[0]
        if ($notice) { $outputBox.AppendText("$notice`r`n") }
    }
    $elapsed.Text = '00:00:00'
    $detailBox.Enabled = $choice.Enabled = $false
    $start.Enabled = $false
    $save.Enabled = $false
    Update-Selection
    if ($report) {
        $progress.Value = 0
        $progress.Style = 'Marquee'
        $status.Text = $title + '...'
        $stop.Text = LocalText 'Остановить сбор' 'Stop collecting'
        $stop.Enabled = $true
        $run.InfoData = [hashtable]::Synchronized(@{})
        $run.Worker = [PowerShell]::Create()
        [void]$run.Worker.AddScript(${function:Get-HardwareData}.ToString()).AddArgument($admin).AddArgument($run.InfoData)
        [void]$run.Worker.AddArgument($id -eq 'health').AddArgument($run.Detailed).AddArgument($system).AddArgument($infoSource)
        $run.Pending = $run.Worker.BeginInvoke()
    } else {
        Start-RecoveryStep
        if (!$run.Operation) { return }
    }
    $timer.Start()
}

function New-RecoveryWindow($width, $height, $minHeight) {
    $window = New-Object $windowType
    $window.AutoScaleMode = 'None'
    Add-Member -InputObject $window -NotePropertyName Design -NotePropertyValue @{
        Width=$width; Height=$height; Minimum=$minHeight; Dpi=0; Area=$workArea
    }
    $window
}

function Set-WindowSize($window, $width, $height, $minHeight) {
    # Keep a usable report area on short displays. Scroll only below the minimum layout.
    $window.AutoScrollPosition = [Drawing.Point]::Empty
    $window.AutoScrollMinSize = [Drawing.Size]::Empty
    $window.AutoScroll = $false
    $frameWidth = $window.Width - $window.ClientSize.Width
    $frameHeight = $window.Height - $window.ClientSize.Height
    $availableHeight = $workArea.Height - $frameHeight
    $height = [Math]::Max($minHeight, [Math]::Min($height, [int][Math]::Floor($availableHeight / $uiScale)))
    $widthPx = [int]($width * $uiScale)
    $heightPx = [int]($height * $uiScale)
    # Bound the outer frame. Setting ClientSize would add the scrollbars outside it.
    $window.Width = [Math]::Min($widthPx + $frameWidth, $workArea.Width)
    $window.Height = [Math]::Min($heightPx + $frameHeight, $workArea.Height)
    if ($widthPx -gt $window.ClientSize.Width -or $heightPx -gt $window.ClientSize.Height) {
        $window.AutoScroll = $true
        $window.AutoScrollMinSize = New-Object Drawing.Size $widthPx,$heightPx
    }
    $height
}

function Set-WindowLayout($window, $dpi, $workArea) {
    $design = $window.Design
    if ($design.Dpi -eq $dpi -and $design.Area -eq $workArea) { return }
    $uiScale = $dpi / 96.0
    $fontScale = $dpi / $deviceDpi
    $window.SuspendLayout()
    try {
        $window.Font = New-Object Drawing.Font 'Segoe UI', (10 * $fontScale)
        $height = Set-WindowSize $window $design.Width $design.Height $design.Minimum
        foreach ($control in $window.Controls) {
            $r = $control.Design
            if ($r.Font) {
                $control.Font = New-Object Drawing.Font $r.Font, ($r.Size * $fontScale), $r.Style
            }
            # Negative Y or height specifies an edge relative to the bottom.
            $y = if ($r.Y -lt 0) { $height + $r.Y } else { $r.Y }
            $h = if ($r.H -lt 0) { $height + $r.H - $y } else { $r.H }
            # Round shared edges once at fractional DPI. Always start at 96 DPI.
            $left = [int]($r.X * $uiScale)
            $top = [int]($y * $uiScale)
            $control.SetBounds($left, $top, ([int](($r.X+$r.W) * $uiScale) - $left), ([int](($y+$h) * $uiScale) - $top))
            if ($control.Name -eq 'HelpBody') { Set-HelpHeadings $control }
        }
        $design.Dpi = $dpi
        $design.Area = $workArea
        if ($window -eq $form -and $start.IsHandleCreated) { Update-RunShield }
    } finally { $window.ResumeLayout() }
}

function Connect-WindowLayout($window, $dpi, $area) {
    Set-WindowLayout $window $dpi $area
    if ($windowType -eq 'RecoveryWindow') {
        $window.Add_MonitorChanged({
            param($sender, $eventArgs)
            $screen = [Windows.Forms.Screen]::FromControl($sender).WorkingArea
            Set-WindowLayout $sender $sender.MonitorDpi $screen.Size
            $sender.Left = [Math]::Max($screen.Left, [Math]::Min($sender.Left, $screen.Right - $sender.Width))
            $sender.Top = [Math]::Max($screen.Top, [Math]::Min($sender.Top, $screen.Bottom - $sender.Height))
        })
    }
}

function New-UiControl($type, $caption, [int]$x, [int]$y, [int]$w, [int]$h, $parent = $form, $fontName, $points = 10, [switch]$bold) {
    $control = New-Object "System.Windows.Forms.$type"
    Add-Member -InputObject $control -NotePropertyName Design -NotePropertyValue @{
        X=$x; Y=$y; W=$w; H=$h; Font=$fontName; Size=$points; Style=[Drawing.FontStyle][int]$bold.IsPresent
    }
    $control.Text = $caption
    if ($type -eq 'Button') { $control.FlatStyle = 'System' }
    if ($control -is [Windows.Forms.Label] -or $type -eq 'CheckBox') { $control.UseCompatibleTextRendering = $false }
    if ($type -eq 'RichTextBox') {
        $control.DetectUrls = $false
        $control.ReadOnly = $true
        $control.BorderStyle = 'None'
        $control.ScrollBars = 'Vertical'
    }
    $parent.Controls.Add($control)
    $control
}

function Open-Telegram {
    try { Start-Process -FilePath $telegramUrl }
    catch { $status.Text = Get-AppFailure (LocalText 'открытие ссылки' 'opening link') 'Telegram' }
}

function New-RecoveryDialog($caption, $headingText, $width, $height, [switch]$withCancel) {
    $dialog = New-RecoveryWindow $width $height 260
    $dialog.Text = $caption
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.Icon = $form.Icon
    $dialog.MaximizeBox = $dialog.MinimizeBox = $dialog.ShowInTaskbar = $false
    $dialog.StartPosition = 'CenterParent'
    $dialog.BackColor = $form.BackColor
    $dialog.ForeColor = $form.ForeColor
    [void](New-UiControl Label $headingText 24 24 ($width - 48) 28 -parent $dialog -fontName 'Segoe UI' -points 12 -bold)
    $right = $width - 24 - 100
    $left = if ($withCancel) { $right - 110 } else { $right }
    $ok = New-UiControl Button 'OK' $left -60 100 36 -parent $dialog
    $ok.TabIndex = 1
    $ok.DialogResult = 'OK'
    $dialog.AcceptButton = $ok
    if ($withCancel) {
        $cancel = New-UiControl Button (LocalText 'Отмена' 'Cancel') $right -60 100 36 -parent $dialog
        $cancel.TabIndex = 2
        $cancel.DialogResult = 'Cancel'
        $dialog.CancelButton = $cancel
    } else {
        $dialog.CancelButton = $ok
    }
    $dialog
}

function Get-HistoryView($request) {
    $ErrorActionPreference = 'Stop'
    $ru = $request.Russian
    . ([scriptblock]::Create($request.Functions))
    switch ($request.Mode) {
        'index' { Get-HistoryIndex $request.Folders }
        'open' {
            $item = $request.First
            $item.Label
            $item.Path
            if ($item.Partial) { LocalText "Промежуточный файл: $($item.Partial)" "Checkpoint: $($item.Partial)" }
            try { (Open-IndexedReport $item $request.Folders).Text }
            catch { LocalText 'Файл недоступен или изменился. Обновите список.' 'File unavailable or changed. Refresh the list.' }
        }
        'compare' {
            $a = Open-IndexedReport $request.First $request.Folders
            $b = Open-IndexedReport $request.Second $request.Folders
            if ($a.Time -gt $b.Time) { $a,$b = $b,$a }
            Compare-HistoryReports $a $b
        }
        'logs' { Find-HistoryLines $request.Paths $request.From $request.Until }
        'updates' { Get-UpdateTimeline $null $request.Filter }
        'setup' { foreach ($path in $request.Paths) { Read-SetupResult $path $request.Automatic } }
    }
}

function Start-HistoryView($window,$mode,$paths) {
    $ui = $window.Tag
    if ($ui.Worker) { return }
    $first = $ui.Rows[$ui.First.SelectedIndex]
    $second = $ui.Rows[$ui.Second.SelectedIndex]
    if ($mode -eq 'compare' -and (!$second -or $first.Path -eq $second.Path)) {
        $ui.Body.Text = LocalText 'Выберите два разных отчёта.' 'Select two different reports.'
        return
    }
    if ($mode -eq 'logs' -and $ui.From.Value -ge $ui.Until.Value) {
        $ui.Body.Text = LocalText 'Конец интервала должен быть позже начала.' 'End must be after start.'
        return
    }
    $request = @{
        Mode=$mode; Paths=$paths; Automatic=$ui.Automatic; Russian=$ru; Folders=$logFolders
        First=$first; Second=$second; Filter=$ui.KB.Text
        From=$ui.From.Value; Until=$ui.Until.Value
        Functions="function LocalText { " + ${function:LocalText}.ToString() + " }" + [Environment]::NewLine + $historyTools.ToString()
    }
    $ui.Body.Text = LocalText 'Чтение…' 'Reading…'
    [void]$ui.Body.Select()
    foreach ($control in $ui.Inputs) { $control.Enabled = $false }
    $ui.Mode = $mode
    try {
        $ui.Worker = [PowerShell]::Create()
        [void]$ui.Worker.AddScript(${function:Get-HistoryView}.ToString()).AddArgument($request)
        $ui.Pending = $ui.Worker.BeginInvoke()
        $ui.Timer.Start()
    } catch { Complete-HistoryView $window }
}

function Complete-HistoryView($window) {
    $ui = $window.Tag
    $ui.Timer.Stop()
    try {
        $values = $ui.Worker.EndInvoke($ui.Pending)
        if ($ui.Mode -eq 'index') {
            $ui.Rows = $values[0].Rows
            foreach ($list in $ui.First,$ui.Second) {
                $list.Items.Clear()
                foreach ($row in $ui.Rows) { [void]$list.Items.Add($row.Label) }
                if ($list.Items.Count) { $list.SelectedIndex = 0 }
            }
            if ($ui.Rows.Count -gt 1) { $ui.Second.SelectedIndex = 1 }
            $ui.Body.Text = (LocalText 'Отчётов найдено: ' 'Reports found: ') + $ui.Rows.Count
            if ($values[0].Notes) {
                $ui.Body.AppendText([Environment]::NewLine + (LocalText 'Недоступны или превышен лимит 8 МиБ' 'Unavailable or over 8 MiB') + [Environment]::NewLine + ($values[0].Notes -join [Environment]::NewLine))
            }
        } else { $ui.Body.Text = $values -join [Environment]::NewLine }
    } catch { $ui.Body.Text = LocalText 'Данные недоступны. Проверьте файлы и обновите список.' 'Data unavailable. Check files and refresh the list.' }
    finally {
        if ($ui.Worker) { $ui.Worker.Dispose() }
        $ui.Worker = $ui.Pending = $null
        foreach ($control in $ui.Inputs) { $control.Enabled = $true }
        $ui.Open.Enabled = $ui.First.Enabled = $ui.Rows.Count -gt 0
        $ui.Compare.Enabled = $ui.Second.Enabled = $ui.Rows.Count -gt 1
        $ui.Body.Select(0,0)
        $ui.Body.ScrollToCaret()
    }
}

function Select-HistoryFiles($window,$mode) {
    $picker = [Windows.Forms.OpenFileDialog]::new()
    $picker.Multiselect = $picker.RestoreDirectory = $true
    $picker.Filter = if ($mode -eq 'setup') { 'SetupDiag XML|*.xml' } else { 'CBS, DISM|*.log;*.bak;*.txt|*.*|*.*' }
    try {
        if ($picker.ShowDialog($window) -eq 'OK') { Start-HistoryView $window $mode $picker.FileNames }
    } finally { $picker.Dispose() }
}

function New-HistoryDialog {
    $title = LocalText 'История и диагностика' 'History and diagnostics'
    $window = New-RecoveryDialog $appName $title 810 620
    $window.Design.Minimum = 390
    $ui = $window.Tag = @{ Rows=@(); Automatic=[IO.Path]::Combine($env:windir,'Logs\SetupDiag\SetupDiagResults.xml') }
    $ui.Refresh = New-UiControl Button (LocalText 'Обновить список' 'Refresh list') 580 24 206 36 $window
    $window.Controls[0].Design.W = 540
    $ui.First = New-UiControl ComboBox '' 24 72 546 28 $window
    $ui.First.AccessibleName = LocalText 'Первый отчёт' 'First report'
    $ui.Open = New-UiControl Button (LocalText 'Открыть отчёт' 'Open report') 580 68 206 36 $window
    $ui.Second = New-UiControl ComboBox '' 24 114 546 28 $window
    $ui.Second.AccessibleName = LocalText 'Второй отчёт' 'Second report'
    $ui.Compare = New-UiControl Button (LocalText 'Сравнить по дате' 'Compare by date') 580 108 206 36 $window
    foreach ($list in $ui.First,$ui.Second) { $list.DropDownStyle = 'DropDownList' }
    [void](New-UiControl Label (LocalText 'С' 'From') 24 157 52 26 $window)
    [void](New-UiControl Label (LocalText 'До (искл.)' 'Until (excl.)') 288 157 96 26 $window)
    $ui.From = New-UiControl DateTimePicker '' 78 154 200 30 $window
    $ui.Until = New-UiControl DateTimePicker '' 386 154 184 30 $window
    foreach ($field in $ui.From,$ui.Until) { $field.Format = 'Custom'; $field.CustomFormat = 'yyyy-MM-dd HH:mm:ss' }
    $ui.From.AccessibleName = LocalText 'Начало интервала' 'Interval start'
    $ui.Until.AccessibleName = LocalText 'Конец, не включая' 'End, exclusive'
    $ui.From.Value = [datetime]::Today
    $ui.Until.Value = [datetime]::Today.AddDays(1)
    $ui.Logs = New-UiControl Button (LocalText 'Выбрать CBS / DISM…' 'Select CBS / DISM…') 580 152 206 36 $window
    [void](New-UiControl Label (LocalText 'KB (необязательно)' 'KB (optional)') 24 201 164 26 $window)
    $ui.KB = New-UiControl TextBox '' 190 198 127 26 $window
    $ui.KB.MaxLength = 16
    $ui.KB.AccessibleName = LocalText 'Фильтр по KB' 'Filter by KB'
    $ui.Updates = New-UiControl Button 'Windows Update' 327 192 172 36 $window
    $ui.Setup = New-UiControl Button 'SetupDiag' 509 192 128 36 $window
    $ui.Pick = New-UiControl Button (LocalText 'Другой XML…' 'Other XML…') 647 192 139 36 $window
    $ui.Body = New-UiControl RichTextBox '' 24 242 762 -72 $window -fontName 'Consolas'
    $ui.Updates.AccessibleName = LocalText 'Показать локальную историю Windows Update' 'Show local Windows Update history'
    $ui.Setup.AccessibleName = LocalText 'Прочитать штатный отчёт SetupDiag' 'Read the default SetupDiag report'
    $ui.Body.AccessibleName = $title
    $ui.Inputs = @($ui.First,$ui.Open,$ui.Second,$ui.Compare,$ui.Refresh,$ui.From,$ui.Until,$ui.Logs,$ui.KB,$ui.Updates,$ui.Setup,$ui.Pick)
    $tab = 0
    foreach ($control in $ui.Inputs + @($ui.Body,$window.AcceptButton)) {
        $control.TabIndex = $tab++
        if ($control -isnot [Windows.Forms.Button]) {
            $control.ForeColor = $outputBox.ForeColor
            $control.BackColor = $outputBox.BackColor
        }
    }
    $window.AcceptButton.Text = LocalText 'Закрыть' 'Close'
    $ui.Refresh.Add_Click({ Start-HistoryView $this.Parent index })
    $ui.Open.Add_Click({ Start-HistoryView $this.Parent open })
    $ui.Compare.Add_Click({ Start-HistoryView $this.Parent compare })
    $ui.Logs.Add_Click({ Select-HistoryFiles $this.Parent logs })
    $ui.Setup.Add_Click({ Start-HistoryView $this.Parent setup @($this.Parent.Tag.Automatic) })
    $ui.Pick.Add_Click({ Select-HistoryFiles $this.Parent setup })
    $ui.Updates.Add_Click({ Start-HistoryView $this.Parent updates })
    $ui.Timer = [Windows.Forms.Timer]::new()
    $ui.Timer.Tag = $window
    $ui.Timer.Add_Tick({
        if (!$this.Tag.Tag.Pending.IsCompleted) { return }
        if ($this.Tag.IsDisposed) {
            $this.Tag.Tag.Worker.Dispose()
            $this.Dispose()
        } else { Complete-HistoryView $this.Tag }
    })
    $window.Add_Shown({ Start-HistoryView $this index })
    $window.Add_Disposed({
        if ($this.Tag.Worker) {
            # A synchronous WUA call can finish after the dialog closes.
            [void]$this.Tag.Worker.BeginStop($null,$null)
        } else { $this.Tag.Timer.Dispose() }
    })
    Connect-WindowLayout $window $form.Design.Dpi $form.Design.Area
    $window
}

function New-AboutDialog {
    $dialog = New-RecoveryDialog $about.Text $appName 500 260
    $number = $appVersion.ToString(3)
    $version = LocalText "Версия $number" "Version $number"
    if ($appVersion.Revision -ge 0) {
        $version += LocalText " (сборка $($appVersion.Revision))" " (build $($appVersion.Revision))"
    }
    $description = LocalText "Программа помогает проверить и восстановить Windows.`r`nDISM проверяет хранилище компонентов, SFC проверяет`r`nсистемные файлы, а CHKDSK ищет ошибки на диске." "Check and repair Windows with built-in tools.`r`nDISM checks the component store, SFC checks system files,`r`nand CHKDSK looks for errors on the drive."
    [void](New-UiControl Label $version 24 60 452 22 -parent $dialog)
    [void](New-UiControl Label $description 24 90 452 66 -parent $dialog)
    [void](New-UiControl Label '(C) 2026 LWGAME TEAM | GNU GPLv3' 24 164 452 26 -parent $dialog)
    Connect-WindowLayout $dialog $form.Design.Dpi $form.Design.Area
    $dialog
}

function Get-GuideText {
    $lines = @(
        LocalText 'Сначала сохраните отчёт и резервную копию важных файлов. При шифровании проверьте доступ к ключу восстановления BitLocker. Не вводите его в программу.' 'Save the report and back up important files first. If encrypted, make sure you can access your BitLocker recovery key. Do not enter it here.'
        LocalText 'Если сбой появился после обновления, проверьте возможность удалить последнее исправление. После перехода на новую версию Windows проверьте, доступен ли возврат к предыдущей. Возможность отката ограничена.' 'If the issue began after an update, check whether you can uninstall the latest patch. After a version upgrade, check whether Go back is available. Rollback options are limited.'
        if ($build -ge 22621) {
            LocalText 'Windows 11 запускается. В разделе «Система → Восстановление» проверьте возможность переустановить текущую версию через Центр обновления с сохранением файлов, приложений и параметров. Нужны сеть и питание. На управляемых ПК и некоторых сборках пункта может не быть.' 'Windows 11 starts. Check System → Recovery for an option to reinstall the current version through Windows Update while keeping files, apps and settings. Stay online and connected to power. Some builds and managed PCs may lack this option.'
        }
        LocalText 'Чтобы сохранить программы, запустите setup.exe с подходящего носителя из работающей Windows. Продолжайте только при выборе сохранения личных файлов и приложений. Если этого варианта нет, остановитесь.' 'To keep apps, start setup.exe from matching media inside running Windows. Proceed only with Keep personal files and apps selected. Stop if that option is missing.'
        LocalText 'Сброс с сохранением файлов удаляет приложения и настройки. Облачная загрузка получает новую копию через интернет. Локальная переустановка использует файлы ПК. Windows Backup может восстановить только часть данных и настроек.' 'Reset with Keep my files removes apps and settings. Cloud download gets a fresh copy online. Local reinstall uses files on this PC. Windows Backup may restore only some data and settings.'
        LocalText 'Windows не загружается. См. справку Microsoft о восстановлении запуска из WinRE и установочном носителе. Чистая установка может удалить все данные.' 'Windows will not start. See Microsoft help for Startup Repair in WinRE and installation media. A clean install can erase all data.'
    )
    $lines -join "`r`n`r`n"
}

function New-GuideDialog {
    $title = LocalText 'Варианты восстановления' 'Recovery options'
    $window = New-RecoveryDialog $appName $title 670 552
    $body = New-UiControl RichTextBox '' 24 62 622 -72 -parent $window
    $body.AccessibleName = $title
    $body.BackColor = $window.BackColor
    $body.ForeColor = $window.ForeColor
    $body.Text = Get-GuideText
    $window.ActiveControl = $body
    $help = New-UiControl Button (LocalText 'Справка Microsoft' 'Microsoft help') 24 -60 200 36 -parent $window
    $help.TabIndex = 1
    $help.Tag = 'https://support.microsoft.com/en-us/windows/recovery-options-in-windows-31ce2444-7de3-818c-d626-e3b5a3024da5'
    $help.Add_Click({
        try { Start-Process -FilePath $this.Tag }
        catch { $this.Text = LocalText 'Ссылка недоступна' 'Link unavailable' }
    })
    $window.AcceptButton.TabIndex = 2
    Connect-WindowLayout $window $form.Design.Dpi $form.Design.Area
    $window
}

function New-HelpDialog {
    $dialog = New-RecoveryDialog $explain.Text $choice.Text 610 485
    $body = New-UiControl RichTextBox '' 24 62 562 -70 -parent $dialog
    $body.Name = 'HelpBody'
    $body.AccessibleName = $choice.Text
    $body.BackColor = $dialog.BackColor
    $body.ForeColor = $dialog.ForeColor
    # RichEdit counts each line break as one character when selecting text.
    $body.Text = (Get-PlanHelp).Replace("`r`n", "`n")
    $options = New-UiControl Button (LocalText 'Восстановление…' 'Recovery options…') 24 -60 210 36 -parent $dialog
    $options.Name = 'RecoveryGuide'
    $options.TabIndex = 1
    $options.Add_Click({
        $guide = New-GuideDialog
        try { [void]$guide.ShowDialog($this.Parent) }
        finally { $guide.Dispose() }
    })
    $dialog.AcceptButton.TabIndex = 2
    Connect-WindowLayout $dialog $form.Design.Dpi $form.Design.Area
    $dialog
}

function Set-HelpHeadings($body) {
    $bold = New-Object Drawing.Font $body.Font, ([Drawing.FontStyle]::Bold)
    foreach ($match in [regex]::Matches($body.Text, '(?m)^(Шаг|Step) \d+: .*')) {
        $body.Select($match.Index, $match.Length)
        $body.SelectionFont = $bold
    }
    $bold.Dispose()
    $body.Select(0,0)
    $body.ScrollToCaret()
}

function Update-RecoveryTheme {
    $light = [Microsoft.Win32.Registry]::GetValue('HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize', 'AppsUseLightTheme', 1)
    $mode = 'Light'
    if ($null -ne $light -and $light -eq 0) { $mode = 'Dark' }
    if ([Windows.Forms.SystemInformation]::HighContrast) { $mode = 'Contrast' }
    if ($form.Tag -ne $mode) { Set-RecoveryTheme $mode }
}

function Set-RecoveryTheme($mode) {
    $form.Tag = $mode
    $dark = $mode -eq 'Dark'
    $contrast = $mode -eq 'Contrast'
    $form.BackColor = [Drawing.SystemColors]::Control
    $form.ForeColor = $osLabel.ForeColor = [Drawing.SystemColors]::ControlText
    $outputBox.BackColor = [Drawing.SystemColors]::Window
    if ($dark) {
        $form.BackColor = [Drawing.Color]::FromArgb(29,32,37)
        $form.ForeColor = [Drawing.Color]::WhiteSmoke
        $osLabel.ForeColor = [Drawing.Color]::LightSteelBlue
        $outputBox.BackColor = [Drawing.Color]::FromArgb(18,21,25)
    } elseif ($contrast) {
        $form.BackColor = $outputBox.BackColor = [Drawing.SystemColors]::Window
        $form.ForeColor = $osLabel.ForeColor = [Drawing.SystemColors]::WindowText
    }
    $outputBox.ForeColor = if ($dark) { $form.ForeColor } else { [Drawing.SystemColors]::WindowText }
    foreach ($field in $sourceInfo,$status) {
        $field.ForeColor = $form.ForeColor
        $field.BackColor = $form.BackColor
    }
    foreach ($link in $about,$telegram,$osLabel,$logLink) {
        $link.LinkColor = if ($dark) { [Drawing.Color]::LightSkyBlue } else { [Drawing.SystemColors]::HotTrack }
        $link.ActiveLinkColor = $link.LinkColor
    }
    $choice.ForeColor = $indexBox.ForeColor = $outputBox.ForeColor
    $choice.BackColor = $indexBox.BackColor = $outputBox.BackColor
}
function Test-SystemDriveNtfs {
    (New-Object IO.DriveInfo $drive).DriveFormat -eq 'NTFS'
}


function Initialize-RecoveryWindow([int]$layoutDpi = 0, $workArea = $null) {
    Add-Type -AssemblyName System.Windows.Forms
    [Windows.Forms.Application]::EnableVisualStyles()
    if (!('LWGAME.NativeButton' -as [type])) {
        Add-Type -Namespace LWGAME -Name NativeButton -MemberDefinition @'
[DllImport("user32.dll", ExactSpelling=true)]
public static extern IntPtr SendMessageW(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);
'@
    }
    $graphics = [Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
    try { $deviceDpi = $graphics.DpiX } finally { $graphics.Dispose() }
    if (!$layoutDpi) { $layoutDpi = $deviceDpi }
    if (!$workArea) { $workArea = [Windows.Forms.Screen]::FromPoint([Windows.Forms.Cursor]::Position).WorkingArea.Size }
    $form = New-RecoveryWindow 780 595 440
    $form.Text = $appName
    if ($admin) { $form.Text += LocalText ' [Администратор]' ' [Administrator]' }
    $form.FormBorderStyle = 'FixedSingle'
    $iconPath = [IO.Path]::ChangeExtension($entry, 'ico')
    $appIcon = try {
        if ($entry -eq $hostPath) {
            if (!$entry.StartsWith('\\')) { [Drawing.Icon]::ExtractAssociatedIcon($entry) }
        } elseif ([IO.File]::Exists($iconPath)) {
            [Drawing.Icon]::new($iconPath)
        }
    } catch { $null } # An unavailable icon must not prevent startup.
    if ($appIcon) {
        $form.Icon = $appIcon
        $form.Add_Disposed({ $this.Icon.Dispose() })
    }
    $form.MaximizeBox = $false
    $footer = -60
    $form.StartPosition = 'CenterScreen'
    $form.SuspendLayout()
    $run = @{}
    $timer = New-Object Windows.Forms.Timer
    $timer.Interval = 100
    $heading = New-UiControl Label 'Windows Recovery' 24 24 260 44 -fontName 'Segoe UI Semibold' -points 16
    $heading.TextAlign = 'MiddleLeft'
    $windowsLabel = Get-WindowsLabel $windows
    $osLabel = New-UiControl LinkLabel "$windowsLabel`r`nPowerShell $($PSVersionTable.PSVersion)" 400 24 356 44
    $osLabel.LinkArea = New-Object Windows.Forms.LinkArea 0,$windowsLabel.Length
    $osLabel.AccessibleName = LocalText "Сведения о Windows (winver). $windowsLabel" "About Windows (winver). $windowsLabel"
    $osLabel.Add_LinkClicked({
        try { Start-Process -FilePath (Join-Path $system 'winver.exe') }
        catch { $status.Text = Get-LaunchFailure $_.Exception 'winver.exe' }
    })
    $osLabel.TextAlign = 'MiddleRight'
    $ntfs = Test-SystemDriveNtfs
    $plans = @(Get-RecoveryPlans $build $ntfs)
    $choice = New-UiControl ComboBox '' 24 82 556 26
    $choice.AccessibleName = LocalText 'Операция' 'Operation'
    $choice.DropDownStyle = 'DropDownList'
    foreach ($plan in $plans) { [void]$choice.Items.Add($plan.Name) }
    $start = New-UiControl Button (LocalText 'Запустить' 'Run') 592 76 164 36
    $startTip = New-Object Windows.Forms.ToolTip
    $start.Add_HandleCreated({ Update-RunShield })
    $start.Add_Disposed({ $startTip.Dispose() })
    $explain = New-UiControl Button (LocalText 'Что будет сделано?' 'What will happen?') 592 120 164 36
    $explain.Add_Click({
        $dialog = New-HelpDialog
        try { [void]$dialog.ShowDialog($form) }
        finally { $dialog.Dispose() }
    })
    $preview = New-UiControl Label '' 24 120 556 36 -fontName 'Consolas'
    $source = New-UiControl Button '' 24 164 142 36
    $indexLabel = New-UiControl Label (LocalText 'Индекс' 'Index') 178 171 56 24
    $indexBox = New-UiControl NumericUpDown '' 244 169 76 26
    $indexBox.AccessibleName = $indexLabel.Text
    $indexBox.Minimum = 1
    $indexBox.Maximum = 65535
    $sourceInfo = New-UiControl RichTextBox '' 332 164 424 40
    $sourceInfo.AccessibleName = LocalText 'Источник восстановления' 'Repair source'
    $hint = New-UiControl Label '' 24 170 732 30
    $detailBox = New-UiControl CheckBox (LocalText 'Подробный отчёт' 'Detailed report') 24 164 250 36
    $status = New-UiControl RichTextBox (LocalText 'Готово к запуску.' 'Ready to run.') 24 212 612 72
    $status.AccessibleName = LocalText 'Состояние операции' 'Operation status'
    $logLink = New-UiControl LinkLabel '' 24 260 732 24
    $logLink.Visible = $false
    $logLink.UseMnemonic = $false
    $logLink.Add_LinkClicked({
        $path = $this.Tag
        if (!$path) { return }
        $this.Text = $this.Links[0].LinkData
        $folder = [IO.Path]::GetDirectoryName($path)
        if (![IO.Directory]::Exists($folder)) {
            $this.Text = LocalText 'Открыть папку с отчётом   Папка недоступна.' 'Open report folder   Folder unavailable.'
            return
        }
        $arguments = if ([IO.File]::Exists($path)) { '/select,"{0}"' -f $path } else {
            $this.Text = LocalText 'Открыть папку с отчётом   Файл недоступен. Открываем папку.' 'Open report folder   File unavailable. Opening the folder.'
            '"{0}"' -f $folder
        }
        try { Start-Process -FilePath (Join-Path $env:windir 'explorer.exe') -ArgumentList $arguments -ErrorAction Stop }
        catch { $this.Text = LocalText 'Открыть папку с отчётом   Проводник не открыл папку.' 'Open report folder   Explorer could not open the folder.' }
    })
    if ($build -lt 9200) {
        $status.Text = LocalText 'В Windows 7 доступна только проверка и восстановление через SFC.' 'On Windows 7, you can only check and repair system files with SFC.'
    }
    $elapsed = New-UiControl Label '' 648 212 108 24
    $elapsed.Add_TextChanged({ $this.AccessibleName = (LocalText 'Время работы' 'Time taken') + ' ' + $this.Text })
    $elapsed.Text = '00:00:00'
    $elapsed.TextAlign = 'TopRight'
    $progress = New-UiControl ProgressBar '' 24 292 732 10
    $progress.AccessibleName = LocalText 'Ход текущей операции' 'Progress for this step'
    $outputBox = New-UiControl RichTextBox '' 24 312 732 ($footer - 10) -fontName 'Consolas'
    $outputBox.AccessibleName = LocalText 'Отчёт' 'Report'
    $stop = New-UiControl Button (LocalText 'Пропустить следующие шаги' 'Skip remaining steps') 24 $footer 246 36
    $stop.Enabled = $false
    $about = New-UiControl LinkLabel (LocalText 'О программе' 'About') 280 $footer 108 36
    $about.TextAlign = 'MiddleRight'
    $separator = New-UiControl Label '|' 396 $footer 16 36
    $separator.TextAlign = 'MiddleCenter'
    $telegram = New-UiControl LinkLabel 'Telegram LWGAME' 420 $footer 130 36
    $telegram.TextAlign = 'MiddleLeft'
    $about.Add_LinkClicked({
        $dialog = New-AboutDialog
        try { [void]$dialog.ShowDialog($form) }
        finally { $dialog.Dispose() }
    })
    $telegram.Add_LinkClicked({ Open-Telegram })
    $save = New-UiControl Button (LocalText 'Сохранить отчёт...' 'Save report...') 560 $footer 196 36
    $save.Enabled = $false
    $tabIndex = 0
    foreach ($control in $choice,$detailBox,$start,$explain,$source,$indexBox,$sourceInfo,$status,$logLink,$outputBox,$stop,$save,$about,$telegram,$osLabel) {
        $control.TabIndex = $tabIndex++
    }

    Connect-WindowLayout $form $layoutDpi $workArea
    Update-RecoveryTheme
    $form.Add_Activated({ Update-RecoveryTheme })
    $form.Add_SystemColorsChanged({ Update-RecoveryTheme })
    $choice.Add_SelectedIndexChanged({
        Update-Selection
        # RichTextBox normalizes CRLF when its handle is created.
        if (!$run.LastId -and $outputBox.Text.Replace("`r",'') -ceq [string]$outputBox.Tag) {
            $outputBox.Text = if ((Get-SelectedPlan).Id -in 'info','health') {
                LocalText 'Здесь появится отчёт о выбранной операции.' 'The report for the selected operation will appear here.'
            } else {
                LocalText "Здесь появится вывод системных утилит.`r`nКоманды выбранной операции показаны выше." "You can see the commands above.`r`nClick Run to see the results here."
            }
            $outputBox.Tag = $outputBox.Text.Replace("`r",'')
        }
        if (!$run.Operation -and $run.LastTitle -and $run.LastResult) {
            $status.Text = (LocalText 'Итог и отчёт' 'Result and report') + " — $($run.LastTitle)`r`n$($run.LastResult)"
        }
    })
    $detailBox.Add_CheckedChanged({ Update-Selection })
    $indexBox.Add_ValueChanged({ Update-Selection })
    $choice.SelectedIndex = 0
    $form.ActiveControl = $choice
    $source.Add_Click({
        if ($source.Tag) {
            $source.Tag = $null
            $sourceInfo.Tag = $null
            $indexBox.Value = 1
        } else {
            $dialog = New-Object Windows.Forms.OpenFileDialog
            $dialog.Filter = 'Windows image (*.wim)|*.wim'
            $dialog.RestoreDirectory = $true
            try {
                if ($dialog.ShowDialog($form) -eq 'OK') {
                    $catalog = Get-WimCatalog $dialog.FileName
                    $picker = New-WimDialog $catalog.Images
                    try {
                        if ($picker.ShowDialog($form) -eq 'OK') {
                            $source.Tag = $dialog.FileName
                            $sourceInfo.Tag = @{ Stamp=$catalog.Stamp }
                            $indexBox.Value = $picker.Controls['Images'].SelectedItem.Index
                        }
                    } finally { $picker.Dispose() }
                }
            } catch {
                if ($dialog.FileName) {
                    $source.Tag = $dialog.FileName
                    $sourceInfo.Tag = @{ Stamp='reselect' }
                }
                $status.Text = $_.Exception.Message
            }
            finally { $dialog.Dispose() }
        }
        Update-Selection
    })
    $start.Add_Click({
        try { Start-Selection }
        catch {
            $failure = Get-AppFailure (LocalText 'запуск' 'launch') (Get-SelectedPlan).Id
            if ($run.Operation) { Complete-Recovery $failure } else { Exit-Servicing; $status.Text = $failure }
            Update-Selection
        }
    })
    $stop.Add_Click({
        if ($run.Worker) {
            Stop-SystemInfo (LocalText 'Сбор остановлен.' 'Collection stopped.')
            Update-Selection
        } else { $run.Stop = $true; $stop.Enabled = $false }
    })
    $timer.Add_Tick({
        if (!$timer.Enabled) { return }
        try { Update-Recovery }
        catch { Complete-Recovery (Get-AppFailure (LocalText 'обновление окна' 'window update') $run.Operation) }
        if (!$timer.Enabled) { Update-Selection }
    })
    $save.Add_Click({
        [void](Save-ReportAs)
        if ($save.Enabled) { $form.ActiveControl = $save }
    })
    $form.Add_FormClosing({
        if ($_.CloseReason -ne 'UserClosing') { return }
        if ($run.Worker) {
            Stop-SystemInfo (LocalText 'Сбор остановлен.' 'Collection stopped.')
            Update-Selection
        }
        if ($timer.Enabled -or $run.Process) {
            $_.Cancel = $true
            Show-RunningNotice
        } elseif (!(Confirm-ReportReplacement)) {
            $_.Cancel = $true
        }
    })
    $form.ResumeLayout()
}

function Get-StartupPlan($options) {
    $selected = @($plans | Where-Object { $_.Id -eq $options.Task -and $_.Steps.Count })
    if ($selected.Count -ne 1) { throw (LocalText 'Операция недоступна.' 'This operation is unavailable on this PC.') }
    if ($options.ContainsKey('WimPath') -or $options.ContainsKey('WimIndex') -or $options.ContainsKey('WimStamp')) {
        if ($options.Task -notin 'repair','restore' -or !(Test-WimPath $options.WimPath) -or
            $options.WimIndex -notmatch '^[1-9][0-9]{0,4}\z' -or [int]$options.WimIndex -gt 65535 -or
            $options.WimStamp -notmatch '^[0-9]+-[0-9]+-[0-9A-F]{64}\z') {
            throw (LocalText 'Неверные или неполные параметры WIM.' 'Invalid or missing WIM arguments.')
        }
    }
    $selected[0]
}

function Update-WindowSignal {
    if ($run.Notification -and ($form.WindowState -ne 'Minimized' -or $run.NotificationTime.Elapsed.TotalSeconds -ge 30)) {
        $run.Notification.Dispose()
        $run.Notification = $null
    }
    if ($run.Elevating) { Update-Elevation }
    elseif ($windowSignal.WaitOne(0)) {
        if ($form.WindowState -eq 'Minimized') { $form.WindowState = 'Normal' }
        $form.Activate()
    }
}

function Open-WindowSignal($name, $handoff) {
    # The elevated process keeps the session signal alive when the first form closes.
    $created = $false
    # A different administrator account may only signal or wait, never submit a command.
    $security = [Security.AccessControl.EventWaitHandleSecurity]::new()
    $owner = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $interactive = [Security.Principal.SecurityIdentifier]::new([Security.Principal.WellKnownSidType]::InteractiveSid, $null)
    $security.AddAccessRule([Security.AccessControl.EventWaitHandleAccessRule]::new($owner, 'FullControl', 'Allow'))
    $security.AddAccessRule([Security.AccessControl.EventWaitHandleAccessRule]::new($interactive, 'Modify, Synchronize', 'Allow'))
    try {
        $signal = [Threading.EventWaitHandle]::new($false, 'AutoReset', $name, [ref]$created, $security)
    } catch [UnauthorizedAccessException] {
        $signal = [Threading.EventWaitHandle]::OpenExisting($name, 'Modify, Synchronize')
    }
    if ($created -or $handoff) { return $signal }
    try { [void]$signal.Set() } finally { $signal.Dispose() }
}

if ($MyInvocation.InvocationName -eq '.') { return }
if ($build -lt 7600) { throw 'Windows 7 or later is required.' }
try {
    $windowSignal = Open-WindowSignal 'Local\LWGAME.WindowsRecovery.Window' $Task
    if (!$windowSignal) { return }
    . Initialize-RecoveryWindow
    $windowTimer = [Windows.Forms.Timer]::new()
    $windowTimer.Interval = 200
    $windowTimer.Add_Tick({ Update-WindowSignal })
    $windowTimer.Start()
    if ($PSBoundParameters.Count -or $args.Count) {
        if ($args.Count) { throw 'Unexpected arguments.' }
        $selectedPlan = Get-StartupPlan $PSBoundParameters
        if (!$admin) { throw 'You need administrator rights to run this operation.' }
        $choice.SelectedIndex = [Array]::IndexOf($plans, $selectedPlan)
        if ($WimPath) {
            if (!$source.Enabled) { throw 'You can only select a WIM file for a DISM repair.' }
            $source.Tag = $WimPath
            $sourceInfo.Tag = @{ Stamp=$WimStamp }
            $indexBox.Value = [int]$WimIndex
        }
        Update-Selection
        $form.Add_Shown({ $start.PerformClick() })
    }
    [Windows.Forms.Application]::Run($form)
} catch {
    if ($entry -eq $hostPath) { throw } # The EXE shows the error and returns 1.
    $issue = Get-AppFailure (LocalText 'открытие окна' 'window initialization') 'PS1'
    [void][Windows.Forms.MessageBox]::Show($issue, 'LWGAME Windows Recovery', 'OK', 'Error')
} finally {
    if ($windowTimer) { $windowTimer.Dispose() }
    if ($run.Notification) { $run.Notification.Dispose() }
    if ($run.Elevating) { $run.Elevating.Dispose() }
    if ($windowSignal) { $windowSignal.Dispose() }
    if ($timer) { $timer.Dispose() }
    if ($form) { $form.Dispose() }
}
