# SmileYobu - asks Google whether the iPhone key for notifications works. It changes nothing and shows no keys.
param([string]$App = 'C:\GitHub\SmileYobu App')
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$file = Join-Path $App 'supabase.local.json'
if (-not (Test-Path -LiteralPath $file)) { Write-Host "PROBLEM: Not found: $file" -ForegroundColor Red; exit 1 }
$s = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
foreach ($name in 'FIREBASE_IOS_API_KEY', 'FIREBASE_IOS_APP_ID', 'FIREBASE_PROJECT_ID', 'FIREBASE_SENDER_ID') {
  if (-not "$($s.$name)".Trim()) { Write-Host "PROBLEM: $name is missing in supabase.local.json" -ForegroundColor Red; exit 1 }
}
$key = "$($s.FIREBASE_IOS_API_KEY)".Trim(); $id = "$($s.FIREBASE_IOS_APP_ID)".Trim()
if ($id -notmatch '^1:\d+:ios:[0-9a-f]+$') { Write-Host 'PROBLEM: FIREBASE_IOS_APP_ID is not the App ID of the iPhone app.' -ForegroundColor Red }
elseif ($id.Split(':')[1] -ne "$($s.FIREBASE_SENDER_ID)".Trim()) { Write-Host 'PROBLEM: the iPhone App ID belongs to another Firebase project.' -ForegroundColor Red }
if ($key -eq "$($s.GOOGLE_MAPS_IOS_KEY)".Trim()) { Write-Host 'PROBLEM: FIREBASE_IOS_API_KEY is the same as the key for the map. It must be the Firebase key.' -ForegroundColor Red }
# A new number for a test phone.
$b = New-Object byte[] 17; (New-Object Random).NextBytes($b); $b[0] = 0x70 -bor ($b[0] -band 0x0F)
$fid = [Convert]::ToBase64String($b).Replace('+', '-').Replace('/', '_').Substring(0, 22)
$body = @{ fid = $fid; appId = $id; authVersion = 'FIS_v2'; sdkVersion = 'i:12.19.0' } | ConvertTo-Json
$url = 'https://firebaseinstallations.googleapis.com/v1/projects/' + "$($s.FIREBASE_PROJECT_ID)".Trim() + '/installations'
try {
  $r = Invoke-RestMethod -Method Post -Uri $url -Body $body -ContentType 'application/json' -Headers @{ 'x-goog-api-key' = $key; 'X-Ios-Bundle-Identifier' = 'gm.smileyobu.app' }
  if ($r.authToken) { Write-Host 'OK: Google accepts the iPhone key.' -ForegroundColor Green } else { Write-Host 'PROBLEM: Google gave no answer that can be used.' -ForegroundColor Red }
} catch {
  $text = "$($_.ErrorDetails.Message)"
  if (-not $text -and $_.Exception.Response -and $_.Exception.Response.GetResponseStream) {
    $text = (New-Object IO.StreamReader($_.Exception.Response.GetResponseStream())).ReadToEnd()
  }
  if (-not $text) { $text = $_.Exception.Message }
  Write-Host 'PROBLEM: Google refuses the iPhone key. Send a picture of this:' -ForegroundColor Red
  Write-Host $text.Replace($key, '(key)') -ForegroundColor Yellow
}
