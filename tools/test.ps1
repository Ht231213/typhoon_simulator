param(
    [string]$Godot = $env:GODOT
)
# 1.3.1-beta.3 stage1：headless 回归一键运行。
#   powershell -ExecutionPolicy Bypass -File tools/test.ps1
#   pwsh -File tools/test.ps1
#   pwsh -File tools/test.ps1 -Godot "C:\path\to\godot.exe"
# 退出码：0 全过；非 0 有失败/脚本错误/测试未跑完。
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
if (-not $Godot) { $Godot = 'G:\typhoon\godot.exe' }
if (-not (Test-Path -LiteralPath $Godot)) {
    Write-Host "Godot executable not found: $Godot"
    exit 2
}
$logDir = Join-Path (Split-Path -Parent $root) 'temp'
if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Path $logDir | Out-Null }
$scenes = @('tests\headless\test_stage0.tscn', 'tests\headless\test_stage1.tscn', 'tests\headless\test_stage2a.tscn', 'tests\headless\test_stage2c.tscn', 'tests\headless\test_stage2b.tscn', 'tests\headless\test_bugfix.tscn', 'tests\headless\test_research25.tscn')
$allOk = $true
foreach ($rel in $scenes) {
    $scene = Join-Path $root $rel
    $name = [IO.Path]::GetFileNameWithoutExtension($rel)
    $log = Join-Path $logDir ($name + '.log')
    Write-Host ("===== " + $name + " =====")
    # PS 5.1 对 GUI 子系统的 exe 用 *> 会异步返回；用管道 redirect 会等待完成
    & $Godot --headless --path $root --quit-after 600000 $scene 2>&1 | Out-File -Encoding utf8 $log
    $code = $LASTEXITCODE
    $text = @(Get-Content -LiteralPath $log -Encoding UTF8)
    $errors = @($text | Select-String -Pattern 'SCRIPT ERROR|Parse Error')
    $summary = @($text | Select-String -Pattern '^(STAGE[0-9A-Z]+|BUGFIX|RESEARCH25) SUMMARY')
    $failed = @($text | Select-String -Pattern '^FAILED:|^FAIL:')
    $text | Select-String -Pattern '^(STAGE[0-9A-Z]+|BUGFIX|RESEARCH25) (START|SUMMARY)|^TEST |^FAIL' | ForEach-Object { Write-Host $_.Line }
    if ($errors.Count -gt 0) {
        Write-Host "SCRIPT ERRORS ($($errors.Count)):"
        $errors | Select-Object -First 12 | ForEach-Object { Write-Host $_.Line }
        $allOk = $false
    }
    if ($failed.Count -gt 0 -or $code -ne 0) { $allOk = $false }
    if ($summary.Count -eq 0) { Write-Host ("No summary for " + $name + " (test did not complete)."); $allOk = $false }
}
if ($allOk) { exit 0 }
exit 1
