# WishTracker - Zenless Zone Zero signal search history export
# https://wishtracker.moe
#
# When you open Signal Search > Details > Search History in game, the game
# caches a link to that page. This script picks the link up, downloads your
# history from HoYoverse and copies it to your clipboard as UIGF v4. It talks
# to no other server and saves nothing, unless you ask for a file.
#
#   1. In game, open Signal Search > Details > Search History and let it load.
#   2. Right-click this file > Run with PowerShell.
#   3. In WishTracker, choose Import > Paste from clipboard.
#
# -OutFile <path> saves a file instead, -NoPause skips the final prompt.
# The cached link stops working after about a day; just open the records again.
param([string]$OutFile, [switch]$NoPause)

$ErrorActionPreference = 'Stop'
# PowerShell 5.1's progress bar garbles the console; we print our own counts.
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# "Run with PowerShell" closes the window right away, so we wait for Enter
# there. The command from the website runs in a terminal that stays open.
$fromFile = [bool]$PSCommandPath
function Wait-Close {
  if (-not $NoPause -and $fromFile -and [Environment]::UserInteractive) {
    Write-Host ""
    [void](Read-Host 'Press Enter to close')
  }
}

function Stop-Export([string]$Message) {
  Write-Host ""
  Write-Host $Message -ForegroundColor Red
  Wait-Close
  exit 1
}
# Anything unexpected ends the same way, with the window kept open.
trap {
  Write-Host ""
  Write-Host "The export stopped: $($_.Exception.Message)" -ForegroundColor Red
  Wait-Close
  exit 1
}

# The Chinese client's log folder (Jue Qu Ling), as code points so this file stays ASCII.
$cnFolder = "$([char]0x7EDD)$([char]0x533A)$([char]0x96F6)"
$logs = @(
  "$env:USERPROFILE\AppData\LocalLow\miHoYo\ZenlessZoneZero\Player.log",
  "$env:USERPROFILE\AppData\LocalLow\miHoYo\ZenlessZoneZero\Player-prev.log",
  "$env:USERPROFILE\AppData\LocalLow\miHoYo\$cnFolder\Player.log",
  "$env:USERPROFILE\AppData\LocalLow\miHoYo\$cnFolder\Player-prev.log"
) | Where-Object { Test-Path $_ }
if (-not $logs) {
  Stop-Export "No Zenless Zone Zero log found. Start the game once on this computer."
}

$dataDir = $null
foreach ($log in $logs) {
  $text = Get-Content -LiteralPath $log -Raw -ErrorAction SilentlyContinue
  $found = [regex]::Matches($text, '([A-Za-z]:[\\/][^\r\n:*?"<>|]*?ZenlessZoneZero_Data)')
  if ($found.Count) { $dataDir = $found[$found.Count - 1].Groups[1].Value; break }
}
if (-not $dataDir -or -not (Test-Path -LiteralPath $dataDir)) {
  Stop-Export "The game folder could not be found in the log. Start the game, then run this again."
}

$cache = Get-ChildItem -LiteralPath (Join-Path $dataDir 'webCaches') -Directory -ErrorAction SilentlyContinue |
  ForEach-Object { Join-Path $_.FullName 'Cache\Cache_Data\data_2' } |
  Where-Object { Test-Path -LiteralPath $_ } |
  Sort-Object { (Get-Item -LiteralPath $_).LastWriteTime } |
  Select-Object -Last 1
if (-not $cache) {
  Stop-Export "No search history in the game cache. Open Signal Search > Details > Search History in game, then run this again."
}

# The game keeps the cache file locked, so we read a copy.
$copy = Join-Path ([IO.Path]::GetTempPath()) "wishtracker-cache-$PID.tmp"
Copy-Item -LiteralPath $cache -Destination $copy -Force
try {
  $bytes = [IO.File]::ReadAllBytes($copy)
} finally {
  Remove-Item -LiteralPath $copy -Force -ErrorAction SilentlyContinue
}
$content = [Text.Encoding]::UTF8.GetString($bytes)
# The cache is binary; pick out just the URL of the records page or its API.
$urlChars = '[A-Za-z0-9\-._~:/?#\[\]@!$&''()*+,;=%]'
$links = @([regex]::Matches($content, "https://$urlChars+?authkey=$urlChars+") |
    Where-Object { $_.Value -match 'nap' -and $_.Value -match 'gacha' })
if (-not $links.Count) {
  Stop-Export "No search history link in the game cache. Open Signal Search > Details > Search History in game, then run this again."
}

$query = @{}
$link = $links[$links.Count - 1].Value
foreach ($pair in ($link -split '\?', 2)[1].Split('#')[0].Split('&')) {
  $key, $value = $pair -split '=', 2
  if ($key -and $null -ne $value) { $query[$key] = $value }
}
if (-not $query.ContainsKey('authkey')) {
  Stop-Export "The cached link has no access key. Open the search history in game again, then run this again."
}
$china = ($query['game_biz'] -like 'nap_cn*') -or ($link -match 'mihoyo\.com')
$api = if ($china) {
  'https://public-operation-nap.mihoyo.com/common/gacha_record/api/getGachaLog'
} else {
  'https://public-operation-nap-sg.hoyoverse.com/common/gacha_record/api/getGachaLog'
}
# English names, so they match WishTracker's catalog.
$query['lang'] = 'en-us'
$query['size'] = '20'
foreach ($key in 'gacha_type', 'real_gacha_type', 'page', 'end_id', 'gacha_id', 'timestamp', 'init_type', 'init_log_gacha_type', 'init_log_gacha_base_type') {
  $query.Remove($key)
}

function Get-Page([string]$Type, [string]$EndId, [int]$Page) {
  $params = $query.Clone()
  $params['real_gacha_type'] = $Type
  $params['page'] = "$Page"
  $params['end_id'] = $EndId
  $url = $api + '?' + (($params.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join '&')
  for ($attempt = 1; $attempt -le 5; $attempt++) {
    $response = Invoke-RestMethod -Uri $url -UseBasicParsing -TimeoutSec 30
    if ($response.retcode -eq 0) { return $response.data }
    if ($response.retcode -eq -110) { Start-Sleep -Seconds (2 * $attempt); continue }
    if ($response.retcode -eq -101) {
      Stop-Export "The search history link has expired. Open the search history in game again, then run this again."
    }
    Stop-Export "HoYoverse answered: $($response.message) ($($response.retcode))."
  }
  Stop-Export "HoYoverse kept asking to slow down. Wait a minute, then run this again."
}

# Channels by the API's real_gacha_type. 102 and 103 are newer than UIGF v4.2,
# which lists 1, 2, 3 and 5; WishTracker reads them as well.
$types = [ordered]@{
  '1'   = 'Stable Channel'
  '2'   = 'Exclusive Channel'
  '3'   = 'W-Engine Channel'
  '5'   = 'Bangboo Channel'
  '102' = 'Exclusive Rescreening'
  '103' = 'W-Engine Reverberation'
}
$list = New-Object System.Collections.ArrayList
$uid = $null
$region = $null
$zone = $null
Write-Host ""
Write-Host "Reading search history"
foreach ($type in $types.Keys) {
  $endId = '0'
  $page = 1
  $count = 0
  Write-Host -NoNewline ("`r  {0,-24} {1,6} signals" -f $types[$type], $count)
  while ($true) {
    $data = Get-Page $type $endId $page
    if ($data.region) { $region = $data.region }
    if ($null -ne $data.region_time_zone) { $zone = [int]$data.region_time_zone }
    $entries = @($data.list)
    if (-not $entries.Count) { break }
    foreach ($entry in $entries) {
      if (-not $uid) { $uid = "$($entry.uid)" }
      # The channel we asked for, since the record's own gacha_type may name
      # a pool rather than the channel.
      [void]$list.Add([ordered]@{
          gacha_id  = "$($entry.gacha_id)"
          gacha_type = $type
          item_id   = "$($entry.item_id)"
          count     = "$($entry.count)"
          time      = "$($entry.time)"
          name      = "$($entry.name)"
          item_type = "$($entry.item_type)"
          rank_type = "$($entry.rank_type)"
          id        = "$($entry.id)"
        })
    }
    $count += $entries.Count
    $endId = "$($entries[$entries.Count - 1].id)"
    $page++
    Write-Host -NoNewline ("`r  {0,-24} {1,6} signals" -f $types[$type], $count)
    Start-Sleep -Milliseconds 350
  }
  Write-Host ""
}
if (-not $list.Count) {
  Stop-Export "The search history is empty. HoYoverse keeps only the last months."
}

# The record times are the server's wall clock, but the response's
# region_time_zone does not always say which: for prod_gf_eu it reads 0 while
# the times are UTC+1 (a pull at 23:46 CET read 23:46, checked 2026-11-29).
# Known servers therefore take their fixed offset (genshin.py and
# zzz-signal-search-export, approved 2026-11-30); only an unknown server keeps
# the response's value. WishTracker warns when the result differs from the
# profile's region.
$servers = @{
  prod_gf_us = -5
  prod_gf_eu = 1
  prod_gf_jp = 8
  prod_gf_sg = 8
  prod_gf_cn = 8
}
if ($servers.ContainsKey("$region")) { $zone = $servers["$region"] }
if ($null -eq $zone) { $zone = 8 }
Write-Host ("Server {0}, times in UTC{1:+0;-0}" -f $region, $zone)

$export = [ordered]@{
  info = [ordered]@{
    export_timestamp   = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    export_app         = 'WishTracker export script'
    export_app_version = '1.0'
    version            = 'v4.0'
  }
  nap  = @(
    [ordered]@{
      uid      = $uid
      timezone = $zone
      lang     = 'en-us'
      list     = $list.ToArray()
    }
  )
}
$json = ConvertTo-Json -InputObject $export -Depth 6 -Compress
Write-Host ""
if ($OutFile) {
  [IO.File]::WriteAllText($OutFile, $json, (New-Object Text.UTF8Encoding $false))
  Write-Host "Saved $($list.Count) signals to $OutFile" -ForegroundColor Green
  Write-Host "Import it in WishTracker: Import history > Choose file."
  Wait-Close
  exit 0
}
try {
  Set-Clipboard -Value $json
} catch {
  Stop-Export "The clipboard could not be used. Run the script again with -OutFile <path> to save a file instead."
}
Write-Host "Copied $($list.Count) signals to the clipboard." -ForegroundColor Green
Write-Host "Back in WishTracker, choose Paste from clipboard. Nothing was saved on this computer."
Wait-Close
