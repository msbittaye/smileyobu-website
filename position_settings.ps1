# SmileYobu version 13 - lets the position of a rider run on while Google Maps is open.
# It adds three permissions to one file on this computer. A copy is kept as AndroidManifest.xml.before-position
param([string]$App = 'C:\GitHub\SmileYobu App')
$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$manifest = Join-Path $App 'android/app/src/main/AndroidManifest.xml'
if (-not (Test-Path -LiteralPath $manifest)) { Write-Host "PROBLEM: Not found: $manifest" -ForegroundColor Red; exit 1 }
$text = [System.IO.File]::ReadAllText($manifest)
$nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
$add = ''
foreach ($name in 'FOREGROUND_SERVICE', 'FOREGROUND_SERVICE_LOCATION', 'WAKE_LOCK') {
  if (-not $text.Contains("""android.permission.$name""")) { $add += "$nl    <uses-permission android:name=""android.permission.$name"" />" }
}
if ($add -eq '') { Write-Host 'OK: the settings are already there. Nothing was changed.' -ForegroundColor Green; exit 0 }
$start = $text.IndexOf('<manifest')
$end = if ($start -ge 0) { $text.IndexOf('>', $start) } else { -1 }
if ($end -lt 0) { Write-Host 'PROBLEM: the file looks different from what was expected. Nothing was changed.' -ForegroundColor Red; exit 1 }
Copy-Item -LiteralPath $manifest -Destination "$manifest.before-position" -Force
$text = $text.Insert($end + 1, $add)
[xml]$check = $text
[System.IO.File]::WriteAllText($manifest, $text, $utf8)
Write-Host 'OK: the settings were added.' -ForegroundColor Green
