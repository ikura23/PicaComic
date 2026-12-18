[CmdletBinding()]
param([string]$FlutterPath, [string]$SqliteDirectory, [string]$FlutterQjsDirectory, [switch]$SkipAnalyze, [switch]$SkipTest)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$sep = [string][System.IO.Path]::PathSeparator
function Write-Fail([string]$Message) { Write-Host "[verify] ERROR: $Message" -ForegroundColor Red }
function Find-Dll([string]$Directory, [string]$DllName, [string]$Label, [switch]$Optional) {
    if ([string]::IsNullOrWhiteSpace($Directory)) { return $null }
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) { if ($Optional) { return $null }; throw "指定的 $Label 目录不存在：$Directory" }
    if (Test-Path -LiteralPath (Join-Path $Directory $DllName) -PathType Leaf) { return (Resolve-Path -LiteralPath $Directory).Path }
    $hit = Get-ChildItem -LiteralPath $Directory -Filter $DllName -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $hit) { return $hit.DirectoryName }
    if ($Optional) { return $null }; throw "指定的 $Label 目录中未找到 ${DllName}：$Directory"
}
function Find-DllAuto([string]$DllName, [string[]]$Roots) {
    foreach ($root in $Roots) { $found = Find-Dll $root $DllName '' -Optional; if ($null -ne $found) { return $found } }
    return $null
}
function Test-OnPath([string]$FileName) {
    $value = [Environment]::GetEnvironmentVariable('Path'); if ([string]::IsNullOrWhiteSpace($value)) { return $false }
    foreach ($entry in ($value -split [regex]::Escape($sep))) { if (-not [string]::IsNullOrWhiteSpace($entry)) { try { if (Test-Path -LiteralPath (Join-Path $entry $FileName) -PathType Leaf) { return $true } } catch { } } }
    return $false
}
function Resolve-Flutter([string]$ExplicitPath) {
    if (-not [string]::IsNullOrWhiteSpace($ExplicitPath)) { if (-not (Test-Path -LiteralPath $ExplicitPath -PathType Leaf)) { throw "指定的 Flutter 可执行文件不存在：$ExplicitPath" }; return (Resolve-Path -LiteralPath $ExplicitPath).Path }
    # 正常 PATH 优先，仅当 PATH 中没有 flutter 时才尝试发现本机 G 盘工具。
    $command = Get-Command flutter -ErrorAction SilentlyContinue
    $source = if ($null -ne $command) { if ($command.Source) { $command.Source } elseif ($command.Path) { $command.Path } else { $null } } else { $null }
    if (-not [string]::IsNullOrWhiteSpace($source) -and (Test-Path -LiteralPath $source -PathType Leaf)) { return (Resolve-Path -LiteralPath $source).Path }
    foreach ($candidate in @('G:\Android\flutter\bin\flutter.bat', 'G:\Android\flutter\bin\flutter')) { if (Test-Path -LiteralPath $candidate -PathType Leaf) { return (Resolve-Path -LiteralPath $candidate).Path } }
    return $null
}
function Add-PathEntry([System.Collections.Generic.List[string]]$Entries, [string]$Directory) {
    if ([string]::IsNullOrWhiteSpace($Directory)) { return }
    $normalized = $Directory.TrimEnd('\', '/'); foreach ($entry in $Entries) { if ($entry.TrimEnd('\', '/') -ieq $normalized) { return } }
    $Entries.Add($Directory) | Out-Null
}
$repoRoot = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path -LiteralPath (Join-Path $repoRoot 'pubspec.yaml') -PathType Leaf)) { Write-Fail "无法定位仓库根目录（缺少 pubspec.yaml）：$repoRoot"; exit 2 }
try {
    $flutterExe = Resolve-Flutter $FlutterPath
    if ([string]::IsNullOrWhiteSpace($flutterExe)) { throw '未在 PATH 或本机 G 盘发现 Flutter。请将 Flutter 加入 PATH，或通过 -FlutterPath 指定。' }
    $sqliteDir = if (-not [string]::IsNullOrWhiteSpace($SqliteDirectory)) { Find-Dll $SqliteDirectory 'sqlite3.dll' 'SQLite' }
                 elseif (Test-OnPath 'sqlite3.dll') { $null }
                 else { Find-DllAuto 'sqlite3.dll' @('G:\PicaComic-Work\06-tools\sqlite') }
    $qjsDir = if (-not [string]::IsNullOrWhiteSpace($FlutterQjsDirectory)) { Find-Dll $FlutterQjsDirectory 'flutter_qjs_plugin.dll' 'Flutter QJS' }
              elseif (Test-OnPath 'flutter_qjs_plugin.dll') { $null }
              else { Find-DllAuto 'flutter_qjs_plugin.dll' @('G:\PicaComic-Work\06-tools\flutter_qjs') }
} catch { Write-Fail $_.Exception.Message; exit 2 }
$originalPath = $env:Path
$entries = New-Object System.Collections.Generic.List[string]
if (-not [string]::IsNullOrWhiteSpace($originalPath)) { foreach ($entry in ($originalPath -split [regex]::Escape($sep))) { if (-not [string]::IsNullOrWhiteSpace($entry)) { $entries.Add($entry) | Out-Null } } }
# 仅在当前进程内补充 PATH，不修改用户/系统环境变量；退出时恢复原值。
Add-PathEntry $entries (Split-Path -Parent $flutterExe)
foreach ($dir in @($sqliteDir, $qjsDir, (Join-Path $repoRoot 'build\windows\x64\runner\Debug'))) { if (-not [string]::IsNullOrWhiteSpace($dir) -and (Test-Path -LiteralPath $dir -PathType Container)) { Add-PathEntry $entries $dir } }
$env:Path = $entries -join $sep
Write-Host "[verify] 仓库目录: $repoRoot"
Write-Host "[verify] Flutter: $flutterExe"
if (-not [string]::IsNullOrWhiteSpace($sqliteDir)) { Write-Host "[verify] SQLite DLL 目录（仅本次进程 PATH）: $sqliteDir" } else { Write-Host '[verify] SQLite DLL: 使用现有 PATH（无需追加）' }
if (-not [string]::IsNullOrWhiteSpace($qjsDir)) { Write-Host "[verify] Flutter QJS DLL 目录（仅本次进程 PATH）: $qjsDir" }
$analyzeExit = 0; $testExit = 0; $warningCount = 0; $infoCount = 0; $finalExit = 0
Push-Location -LiteralPath $repoRoot
try {
    # 原生命令的 stderr 不应被 ErrorActionPreference=Stop 当成终止错误。
    $ErrorActionPreference = 'Continue'
    if (-not $SkipAnalyze) {
        Write-Host '==> flutter analyze --no-pub --no-fatal-infos --no-fatal-warnings'
        $analyzeOutput = @(& $flutterExe analyze --no-pub --no-fatal-infos --no-fatal-warnings 2>&1)
        $analyzeExit = if ($null -eq $LASTEXITCODE) { 0 } else { [int]$LASTEXITCODE }
        $lines = foreach ($item in $analyzeOutput) { if ($item -is [System.Management.Automation.ErrorRecord]) { $item.ToString() } else { [string]$item } }
        foreach ($line in $lines) { Write-Host $line; if ($line -match '^\s*warning\b') { $warningCount++ } elseif ($line -match '^\s*info\b') { $infoCount++ } }
        Write-Host "[verify] flutter analyze 退出码: $analyzeExit; warning: $warningCount; info: $infoCount"
    } else { Write-Host '[verify] 已跳过 flutter analyze' }
    if (-not $SkipTest) {
        Write-Host '==> flutter test --no-pub --exclude-tags live --reporter expanded'
        & $flutterExe test --no-pub --exclude-tags live --reporter expanded
        $testExit = if ($null -eq $LASTEXITCODE) { 0 } else { [int]$LASTEXITCODE }
        Write-Host "[verify] flutter test 退出码: $testExit"
    } else { Write-Host '[verify] 已跳过 flutter test' }
} finally { Pop-Location; $env:Path = $originalPath }
Write-Host "[verify] 汇总: analyze=$analyzeExit (warning=$warningCount, info=$infoCount), test=$testExit"
if ($analyzeExit -ne 0 -or $testExit -ne 0) { Write-Fail '验证失败（flutter analyze 或 flutter test 返回非零）。'; $finalExit = 1 } else { Write-Host '[verify] 验证通过。' }
exit $finalExit
