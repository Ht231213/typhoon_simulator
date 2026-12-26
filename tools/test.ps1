param(
    [string]$Godot = $env:GODOT
)
# 1.3.1-beta.3 headless 测试一键运行：
#   pwsh -File tools/test.ps1
#   pwsh -File tools/test.ps1 -Godot "C:\path\to\godot.exe"
# 退出码：0 全过；非 0 有失败/脚本错误。
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
if (-not $Godot) { $Godot = 'G:\typhoon\godot.exe' }
if (-not (Test-Path -LiteralPath $Godot)) {
    Write-Host "Godot executable not found: $Godot"
    exit 2
}
$scene = Join-Path $root 'tests\headless\test_stage0.tscn'
$logDir = Join-Path (Split-Path -Parent $root) 'temp'
if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Path $logDir | Out-Null }
$log = Join-Path $logDir 'test_stage0.log'
& $Godot --headless --path $root --quit-after 600000 $scene 2>&1 | Out-File -Encoding utf8 $log
$code = $LASTEXITCODE
$text = Get-Content -LiteralPath $log -Encoding UTF8
$errors = @($text | Select-String -Pattern 'SCRIPT ERROR|Parse Error')
$summary = @($text | Select-String -Pattern '^STAGE0 SUMMARY')
$failed = @($text | Select-String -Pattern '^FAILED:|^FAIL:')
$text | Select-String -Pattern '^STAGE0|^TEST |^FAIL' | ForEach-Object { $_.Line } | Write-Host
if ($summary.Count -gt 0) { $summary | ForEach-Object { Write-Host $_.Line } }
if ($errors.Count -gt 0) {
    Write-Host "SCRIPT ERRORS ($($errors.Count)):"
    $errors | Select-Object -First 12 | ForEach-Object { Write-Host $_.Line }
    exit 3
}
if ($failed.Count -gt 0 -or $code -ne 0) { exit 1 }
if ($summary.Count -eq 0) { Write-Host 'No STAGE0 SUMMARY found (test did not complete).'; exit 4 }
exit 0
