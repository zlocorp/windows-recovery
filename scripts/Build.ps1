# Copyright (C) 2026 LWGAME TEAM
# SPDX-License-Identifier: GPL-3.0-only
param(
    [switch]$Release,
    [ValidatePattern('\A[0-9a-fA-F]{40}\z')]
    [string]$SigningThumbprint
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
function ConvertTo-ReleaseText([string]$markdown) {
    $lines = foreach ($line in ($markdown.Trim() -split '\r?\n')) {
        if ($line -match '^## (\d+\.\d+\.\d+) - (\d{4})-(\d{2})-(\d{2})$') {
            $heading = "ВЕРСИЯ $($Matches[1]) ($($Matches[4]).$($Matches[3]).$($Matches[2]))"
            $heading
            '-' * $heading.Length
        } elseif ($line -match '^#{1,6} +(.+)$') {
            $Matches[1].ToUpperInvariant()
            if ($line.StartsWith('# ')) { '=' * $Matches[1].Length }
        } else {
            $line -replace '\*\*|`','' -replace '\[README\]\(README\.md\)','README.txt'
        }
    }
    return ($lines -join "`r`n") + "`r`n"
}

function Test-ReleaseArchive($path, $expected, $directory = $projectRoot) {
    $archive = [IO.Compression.ZipFile]::OpenRead($path)
    try {
        if (Compare-Object $expected $archive.Entries.FullName -CaseSensitive) {
            throw "Unexpected file list in $path"
        }
        foreach ($item in $archive.Entries) {
            $stream = $item.Open()
            try { $hash = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash }
            finally { $stream.Dispose() }
            $original = Join-Path $directory $item.FullName
            if ($hash -ne (Get-FileHash -LiteralPath $original -Algorithm SHA256).Hash) {
                throw "File mismatch in $path - $($item.FullName)"
            }
        }
    } finally { $archive.Dispose() }
    Write-Output "PASS: ZIP contents and hashes - $([IO.Path]::GetFileName($path))"
}

$sign = $PSBoundParameters.ContainsKey('SigningThumbprint')
if ($sign) {
    $cert = Get-ChildItem -LiteralPath Cert:\CurrentUser\My -CodeSigningCert |
        Where-Object { $_.Thumbprint -eq $SigningThumbprint }
    if (!$cert) { throw 'No matching code signing certificate with a private key in Cert:\CurrentUser\My.' }
}
$compiler = Join-Path $env:windir 'Microsoft.NET\Framework\v4.0.30319\csc.exe'
# Use the same Windows PowerShell for syntax checks and the compiler reference.
$checkScript = {
    param($path)
    foreach ($file in $path, (Join-Path ([IO.Path]::GetDirectoryName($path)) 'SystemInfo.psm1')) {
        if (![IO.File]::Exists($file)) { throw "Missing source file: $file" }
        $errors = $null
        [void][Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$errors)
        if ($errors) { throw "$([IO.Path]::GetFileName($file)):$($errors[0].Extent.StartLineNumber): $($errors[0].Message)" }
    }
    [Management.Automation.PowerShell].Assembly.Location
}
$scriptPath = Join-Path $projectRoot 'src\WindowsRecovery.ps1'
if ($PSVersionTable.PSEdition -eq 'Desktop') {
    $automation = & $checkScript $scriptPath
} else {
    $automation = & "$env:windir\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -Command $checkScript -Args $scriptPath
    if ($LASTEXITCODE -ne 0 -or !$automation) { throw 'Windows PowerShell script check failed.' }
}
Push-Location -LiteralPath $projectRoot
$buildLock = $null
try {
    $buildLock = [IO.File]::Open((Join-Path $projectRoot '.build.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    $versionPath = Join-Path $projectRoot 'VERSION'
    $saved = [IO.File]::ReadAllText($versionPath).Trim()
    if ($saved -notmatch '\A(?:[0-9]{1,5}\.){3}[0-9]{1,5}\z' -or ([version]$saved).ToString() -cne $saved) {
        throw 'Expected X.Y.Z.B in VERSION.'
    }
    $current = [version]$saved
    if ($current.Revision -ge 65534) { throw 'Build number exhausted in VERSION.' }
    $version = $current.ToString(3)
    $fullVersion = "$version.$($current.Revision + 1)"
    if ($Release) {
        # Only ship these files, even if the project folder contains logs or personal files.
        $files = 'WindowsRecovery.exe','README.txt','CHANGELOG.txt','LICENSE.txt'
        $sources = @(
            'README.md','CHANGELOG.md','LICENSE',
            'VERSION','src/WindowsRecovery.ico','SystemInfo.cmd',
            'src/WindowsRecovery.ps1','src/SystemInfo.psm1','src/WindowsRecovery.cs','src/WindowsRecovery.manifest','Start.cmd',
            'scripts/Build.ps1','Build.cmd','Release.cmd','Test.cmd','tests/Test-Recovery.ps1',
            'DEVELOPMENT.md','.gitignore','.gitattributes'
        )
        $repository = $sources + '.github/workflows/build.yml'
        $changelog = Get-Content -LiteralPath .\CHANGELOG.md -Encoding UTF8 -Raw
        $headings = @($changelog -split '\r?\n' -match '^##\s')
        if (!$headings.Count -or $headings[0] -notmatch ('^## ' + [regex]::Escape($version) + ' - [0-9]{4}-[0-9]{2}-[0-9]{2}$')) {
            throw "Expected a dated $version heading at the top of CHANGELOG.md."
        }
        foreach ($heading in ($headings | Select-Object -Skip 1)) {
            if ($heading -match '^## (\d+\.\d+\.\d+)\b' -and [version]$Matches[1] -ge [version]$version) {
                throw "The release version $version must be newer than previous entries."
            }
        }
        if (Test-Path -LiteralPath .git) {
            $tracked = @(git ls-tree -r --name-only HEAD)
            if ($LASTEXITCODE -ne 0 -or (Compare-Object $repository $tracked -CaseSensitive)) {
                throw 'The committed files must match the repository list.'
            }
            git diff --quiet HEAD --
            if ($LASTEXITCODE -ne 0) { throw 'Commit changes before packaging a release.' }
        }
        $licenseHash = (Get-FileHash -LiteralPath .\LICENSE -Algorithm SHA256).Hash
        # Unmodified https://www.gnu.org/licenses/gpl-3.0.txt with LF line endings.
        if ($licenseHash -ne '3972DC9744F6499F0F9B2DBF76696F2AE7AD8AF9B23DDE66D6AF86C9DFB36986') {
            throw 'LICENSE does not match the official GNU GPLv3 text. Check the file and line endings.'
        }
        $readme = Get-Content -LiteralPath .\README.md -Encoding UTF8 -Raw
        $title = "LWGAME Windows Recovery $fullVersion"
        $sections = foreach ($name in 'Возможности','Использование','Отчёты','Лицензия','Обратная связь') {
            $section = [regex]::Match($readme, "(?ms)^## $name\r?\n.*?(?=^## |\z)").Value.Trim()
            if (!$section) { throw "Missing section in README.md: $name" }
            $section
        }
        $intro = ($readme -split '\r?\n\r?\n', 3)[1]
        $guide = $title + "`n" + ('=' * $title.Length) + "`n`n$intro`n`n" + ($sections -join "`n`n")
        if (!$guide.Contains('WindowsRecovery.exe') -or !$guide.Contains('logs')) {
            throw 'Missing quick start or report location in README.md.'
        }
        $guide = ConvertTo-ReleaseText $guide
        $changelog = ConvertTo-ReleaseText "LWGAME Windows Recovery`n$changelog"
        if (!$guide.Contains('ИСПОЛЬЗОВАНИЕ') -or !$changelog.Contains("ВЕРСИЯ $version (") -or
            ($guide + $changelog) -match '(?m)^#|\]\(') {
            throw 'Check release TXT headings and Markdown formatting.'
        }
        & .\tests\Test-Recovery.ps1 -Logic
        & .\tests\Test-Recovery.ps1 -Integration
        & .\tests\Test-Recovery.ps1 -Gui
    }
    $prefix = Join-Path $projectRoot ([IO.Path]::GetRandomFileName())
    try {
        $appManifest = [xml](Get-Content -LiteralPath .\src\WindowsRecovery.manifest -Raw)
        $appManifest.assembly.assemblyIdentity.SetAttribute('version', $fullVersion)
        $appManifest.Save("$prefix.manifest")
        [IO.File]::WriteAllText("$prefix.cs", ('[assembly: System.Reflection.AssemblyVersion("{0}")]' -f $fullVersion))
        & $compiler /nologo /target:winexe /platform:anycpu /optimize+ /win32icon:src\WindowsRecovery.ico "/win32manifest:$prefix.manifest" /out:WindowsRecovery.exe "/reference:$automation" /reference:System.Windows.Forms.dll /resource:src\WindowsRecovery.ps1,WindowsRecovery.ps1 /resource:src\SystemInfo.psm1,SystemInfo.psm1 src\WindowsRecovery.cs "$prefix.cs"
        if ($LASTEXITCODE -ne 0) { throw 'WindowsRecovery build failed.' }
        $exe = Get-Item -LiteralPath .\WindowsRecovery.exe
        if ([Reflection.AssemblyName]::GetAssemblyName($exe.FullName).Version.ToString() -ne $fullVersion -or
            $exe.VersionInfo.FileVersion -ne $fullVersion) { throw "Expected EXE version $fullVersion." }
        if ([IO.File]::ReadAllText($versionPath).Trim() -cne $saved) { throw 'VERSION changed during the build.' }
        [IO.File]::WriteAllText("$prefix.tmp", "$fullVersion`n")
        [IO.File]::Replace("$prefix.tmp", $versionPath, [NullString]::Value)
    } finally {
        foreach ($suffix in '.cs','.manifest','.tmp') { [IO.File]::Delete($prefix + $suffix) }
    }
    Write-Output "Windows Recovery $fullVersion"
    if ($sign) {
        Set-AuthenticodeSignature -LiteralPath $exe.FullName -Certificate $cert -HashAlgorithm SHA256 | Out-Null
        $signature = Get-AuthenticodeSignature -LiteralPath $exe.FullName
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Thumbprint -ne $SigningThumbprint) {
            throw "EXE signature verification failed: $($signature.StatusMessage)"
        }
    }
    $exe
    if ($Release) {
        $testedHash = (Get-FileHash -LiteralPath $exe.FullName -Algorithm SHA256).Hash
        Write-Host 'Testing standalone EXE copies before packaging. Windows may show a publisher warning.'
        & .\Test.cmd -TestExe -NoPause
        if ($LASTEXITCODE -ne 0) {
            throw 'Standalone EXE tests failed. Packaging stopped. If security software blocked the file, check protection history.'
        }
        if ((Get-FileHash -LiteralPath $exe.FullName -Algorithm SHA256).Hash -ne $testedHash) {
            throw 'EXE changed during standalone tests. Packaging stopped.'
        }
        $name = "WindowsRecovery-$fullVersion"
        $folder = New-Item -ItemType Directory -Path ".\release\$name"
        $sourceZip = Join-Path $folder.FullName "$name-source.zip"
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $archive = [IO.Compression.ZipFile]::Open($sourceZip, 'Create')
        try {
            foreach ($file in $sources) {
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, (Join-Path $projectRoot $file), $file)
            }
        } finally { $archive.Dispose() }
        $releaseExe = Join-Path $folder.FullName $exe.Name
        $license = Join-Path $folder.FullName 'LICENSE.txt'
        Copy-Item -LiteralPath $exe.FullName -Destination $releaseExe
        Copy-Item -LiteralPath .\LICENSE -Destination $license
        if ((Get-FileHash -LiteralPath $license).Hash -ne $licenseHash -or
            (Get-FileHash -LiteralPath $releaseExe).Hash -ne $testedHash) {
            throw 'Release EXE or license differs from the original.'
        }
        [IO.File]::WriteAllText((Join-Path $folder.FullName 'README.txt'), $guide, [Text.Encoding]::UTF8)
        [IO.File]::WriteAllText((Join-Path $folder.FullName 'CHANGELOG.txt'), $changelog, [Text.Encoding]::UTF8)
        $zip = Join-Path $folder.FullName "$name.zip"
        $paths = foreach ($file in $files) { Join-Path $folder.FullName $file }
        Compress-Archive -LiteralPath $paths -DestinationPath $zip
        $sums = Join-Path $folder.FullName 'SHA256SUMS.txt'
        $lines = foreach ($path in $releaseExe, $zip, $sourceZip) {
            $hash = Get-FileHash -LiteralPath $path -Algorithm SHA256
            '{0}  {1}' -f $hash.Hash.ToLowerInvariant(), [IO.Path]::GetFileName($path)
        }
        # Git for Windows sha256sum treats a carriage return as part of the filename.
        [IO.File]::WriteAllText($sums, ($lines -join "`n") + "`n", [Text.Encoding]::ASCII)
        Test-ReleaseArchive $zip $files $folder.FullName
        Test-ReleaseArchive $sourceZip $sources
        $assembly = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($releaseExe))
        foreach ($file in 'WindowsRecovery.ps1','SystemInfo.psm1') {
            $scriptStream = $assembly.GetManifestResourceStream($file)
            if (!$scriptStream) { throw "Missing $file resource in EXE." }
            try { $embedded = Get-FileHash -InputStream $scriptStream -Algorithm SHA256 }
            finally { $scriptStream.Dispose() }
            if ($embedded.Hash -ne (Get-FileHash -LiteralPath "src/$file" -Algorithm SHA256).Hash) {
                throw "Embedded $file differs from the source. Build again."
            }
            Write-Output "PASS: EXE contains the current $file"
        }
        $manifest = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($sums))
        if ($manifest -cnotmatch '\A(?:[a-f0-9]{64}  [A-Za-z0-9_.-]+\n){3}\z') {
            throw 'Invalid SHA256SUMS.txt format. Expected three SHA-256 hashes and LF line endings.'
        }
        $expectedNames = @($exe.Name, "$name.zip", "$name-source.zip")
        $rows = $manifest.Split("`n")
        for ($i = 0; $i -lt $expectedNames.Count; $i++) {
            $fileName = $expectedNames[$i]
            $actual = Get-FileHash -LiteralPath (Join-Path $folder.FullName $fileName) -Algorithm SHA256
            if ($rows[$i].Substring(66) -cne $fileName -or $rows[$i].Substring(0,64) -ne $actual.Hash) {
                throw "Invalid SHA256SUMS.txt entry for $fileName"
            }
        }
        Write-Output 'PASS: SHA256SUMS.txt names, checksums and LF line endings'
        Write-Host "Folder: $($folder.FullName)"
        Write-Host "Archive: $zip"
        Write-Host "Source: $sourceZip"
        Write-Host "Checksums: $sums"
        Write-Host 'Optional GitHub draft command (run from the project root after tagging):'
        Write-Host "gh release create v$version --verify-tag --draft --title `"LWGAME Windows Recovery $version`" --generate-notes release/$name/$name.zip release/$name/$name-source.zip release/$name/SHA256SUMS.txt"
    }
} finally {
    if ($buildLock) { $buildLock.Dispose() }
    Pop-Location
}
