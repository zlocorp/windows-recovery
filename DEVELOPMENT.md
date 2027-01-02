# Разработка LWGAME Windows Recovery

Для сборки на Windows 10 или 11 достаточно Windows PowerShell 5.1 и компилятора C# из .NET Framework 4.x. Visual Studio, PowerShell 7 и внешние пакеты не нужны.

## Запуск и сборка

Клонируйте репозиторий или скачайте **Source code (zip)** со страницы нужной версии в [Releases](https://github.com/zlocorp/windows-recovery/releases). Распакуйте архив целиком в папку с коротким путём. Откройте PowerShell в папке с `VERSION`. Команды можно выполнять отдельно.

| Команда | Результат |
| --- | --- |
| `.\Start.cmd` | Запускает программу из исходников без компиляции |
| `.\Build.cmd` | Собирает автономный `WindowsRecovery.exe` в корне проекта и обновляет [VERSION](VERSION) |
| `.\SystemInfo.cmd` | Выводит сведения о системе в консоль без запуска основного окна |

Перед сборкой закройте работающий EXE. Сборщик заменяет файл в корне проекта. Скрипт и модуль встраиваются в EXE при компиляции. После их изменения можно сразу проверить результат через `Start.cmd`. Чтобы увидеть изменения в EXE, соберите его заново.

## Где вносить изменения

| Файл | За что отвечает |
| --- | --- |
| [WindowsRecovery.ps1](src/WindowsRecovery.ps1) | Интерфейс WinForms, выбор операций, запуск команд, разбор вывода и отчёты |
| [SystemInfo.psm1](src/SystemInfo.psm1) | Сбор и форматирование сведений о Windows и оборудовании |
| [WindowsRecovery.cs](src/WindowsRecovery.cs) | Запуск встроенного скрипта через System.Management.Automation |
| [WindowsRecovery.manifest](src/WindowsRecovery.manifest) | Параметры запуска EXE |
| [Build.ps1](scripts/Build.ps1) | Проверка синтаксиса, компиляция, встраивание скриптов и упаковка |
| [Test-Recovery.ps1](tests/Test-Recovery.ps1) | Наборы тестов и доступные группы |

Сохраняйте файлы PS1 и PSM1 в UTF-8 с BOM для Windows PowerShell 5.1. При изменении операции проверьте её план в `Get-RecoveryPlans`, запуск в `Start-RecoveryStep` и результат в `Get-StepResult`. Сверьте предпросмотр, подтверждение и отчёт на русском и английском языках. Диагностика по умолчанию не должна вносить исправления.

### Модуль SystemInfo

Запустите `SystemInfo.cmd` из корня проекта или положите рядом с ним [SystemInfo.psm1](src/SystemInfo.psm1). Для отдельного запуска достаточно этих двух файлов. Скрипт показывает подробный отчёт с текущими правами.

Введите номер и нажмите Enter. Клавиши `1` и `2` сохраняют TXT и JSON рядом с CMD, `3` копирует текст в буфер обмена, `0` закрывает меню. Сведения собираются один раз. Файлы создаются только по запросу, существующие файлы сохраняются. При перенаправлении ввода или вывода меню не появляется. Перед передачей отчёта проверьте его содержимое.

Модуль можно использовать без интерфейса. `Get-LWSystemInfo` возвращает объект, а `Format-LWSystemInfo` выводит уже собранные данные на русском или английском языке.

```powershell
Import-Module .\src\SystemInfo.psm1
$info = Get-LWSystemInfo -Section Processor,Memory
$info | Format-LWSystemInfo -Language ru
```

## Проверки

Запускайте тесты без повышения прав. Они не выполняют реальные операции DISM, SFC и CHKDSK.

| Команда | Что проверяет |
| --- | --- |
| `.\Test.cmd -Logic -NoPause` | Выбор команд и разбор результатов на данных в памяти |
| `.\Test.cmd -Integration -NoPause` | Файлы, модуль, системные зависимости и запуск из исходников |
| `.\Test.cmd -Gui -NoPause` | Поведение форм и очереди в интерактивном сеансе Windows |
| `.\Test.cmd -TestExe -NoPause` | Запуск копий EXE после `.\Build.cmd`. Windows может показать предупреждение об издателе |

### Группы тестов

Для точечной проверки выберите один набор и одну группу. Например, после изменения разбора результатов выполните `.\Test.cmd -Logic -Group Results -NoPause`. Без `-Group` выполняется весь набор. Набор `-TestExe` всегда выполняется целиком.

| Набор | Группы |
| --- | --- |
| `Logic` | Plans, Results, CBS, History, Reports, WIM, SystemInfo, Hardware, Health, Collection, Timer, Output, Encoding |
| `Integration` | History, CBS, Results, Reports, WIM, SystemInfo, Encoding, Build |
| `Gui` | History, Appearance, Dpi, Dialogs, WIM, Timer, Hardware, Health, Collection, Output, Queue, Results, Reports |

В `Gui` группа `Layout` объединяет Appearance, Dpi и Dialogs, а `SystemInfo` — Hardware, Health и Collection.

## Версия и номер сборки

Формат [VERSION](VERSION) — `X.Y.Z.B`. Первые три числа задают версию. Сборщик увеличивает `B` после компиляции и проверки EXE. Если упаковка затем завершится ошибкой, номер уже занят. Запуск из исходников и тесты не меняют версию проекта.

При сборке по тегу GitHub Actions запускает `Release.cmd -KeepVersion`. Команда берёт все четыре числа из `VERSION` в отмеченном коммите и оставляет файл без изменений. Для повторной сборки с тем же номером используйте чистую копию проекта. Контрольные суммы повторной сборки могут отличаться.

## Подготовка выпуска

Запустите `.\Release.cmd` в интерактивном сеансе Windows. Предварительно запускать `Build.cmd` не нужно. Проверьте, что первый заголовок второго уровня в [CHANGELOG.md](CHANGELOG.md) имеет вид `## X.Y.Z - YYYY-MM-DD`, а версия совпадает с первыми тремя числами в `VERSION`. В рабочей копии Git сборщик проверяет состав коммита и отсутствие изменений в отслеживаемых файлах. В распакованном архиве исходников Git не требуется.

Команда выполняет все четыре набора тестов и оставляет в `release-local/WindowsRecovery-X.Y.Z.B/` два файла — `WindowsRecovery-X.Y.Z.B.zip` и `WindowsRecovery-X.Y.Z.B.zip.sha256`. В GitHub Actions эти файлы попадают в `release/WindowsRecovery-X.Y.Z.B/`. В ZIP входят программа, `WindowsRecovery.exe.sha256`, README.txt, CHANGELOG.txt и LICENSE.txt.

Если для сборки нужен новый файл, разрешите его в [.gitignore](.gitignore) правилом с `!` и добавьте в список `$repository` в [Build.ps1](scripts/Build.ps1).

<a name="verify-download"></a>

## Как проверить скачанный файл

Сохраните ZIP и одноимённый файл `.zip.sha256` в одной папке. Откройте в ней PowerShell и подставьте точное имя скачанного архива. Чтобы проверить саму программу, выполните те же команды в папке распакованного архива с `$file = 'WindowsRecovery.exe'`. Файл `WindowsRecovery.exe.sha256` уже лежит рядом с EXE.

```powershell
$file = 'WindowsRecovery-X.Y.Z.B.zip'
$hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256 -ErrorAction Stop).Hash
(Get-Content -LiteralPath "$file.sha256" -Raw -ErrorAction Stop).TrimEnd() -eq "$hash *$file"
```

`True` означает, что имя и сумма совпали. При `False` или ошибке проверьте имена и версию файлов. Если суммы различаются, не запускайте программу. Скачайте файлы заново из доверенного источника.
