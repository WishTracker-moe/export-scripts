# WishTracker - Honkai: Star Rail warp history export
# https://wishtracker.moe
#
# When you open Warp > Records in game, the game caches a link to that page.
# This script picks the link up, downloads your history from HoYoverse and
# copies it to your clipboard as UIGF v4. It talks to no other server and
# saves nothing, unless you ask for a file.
#
#   1. In game, open Warp > Records and let it load.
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

# The Chinese client's log folder (Beng Huai: Xing Qiong Tie Dao), as code
# points so this file stays ASCII.
$cnFolder = -join ([char[]](0x5D29, 0x574F, 0xFF1A, 0x661F, 0x7A79, 0x94C1, 0x9053))
$logs = @(
  "$env:USERPROFILE\AppData\LocalLow\Cognosphere\Star Rail\Player.log",
  "$env:USERPROFILE\AppData\LocalLow\Cognosphere\Star Rail\Player-prev.log",
  "$env:USERPROFILE\AppData\LocalLow\miHoYo\$cnFolder\Player.log",
  "$env:USERPROFILE\AppData\LocalLow\miHoYo\$cnFolder\Player-prev.log"
) | Where-Object { Test-Path -LiteralPath $_ }
if (-not $logs) {
  Stop-Export "No Honkai: Star Rail log found. Start the game once on this computer."
}

# The log's first line reads "Loading player data from <game>/StarRail_Data/data.unity3d".
$dataDir = $null
foreach ($log in $logs) {
  $text = Get-Content -LiteralPath $log -Raw -ErrorAction SilentlyContinue
  $found = [regex]::Matches($text, '([A-Za-z]:[\\/][^\r\n:*?"<>|]*?StarRail_Data)')
  if ($found.Count) { $dataDir = $found[0].Groups[1].Value; break }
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
  Stop-Export "No warp records in the game cache. Open Warp > Records in game, then run this again."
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
    Where-Object { $_.Value -match 'hkrpg' -and $_.Value -match 'gacha' })
if (-not $links.Count) {
  Stop-Export "No warp records link in the game cache. Open Warp > Records in game, then run this again."
}

$query = @{}
$link = $links[$links.Count - 1].Value
foreach ($pair in ($link -split '\?', 2)[1].Split('#')[0].Split('&')) {
  $key, $value = $pair -split '=', 2
  if ($key -and $null -ne $value) { $query[$key] = $value }
}
if (-not $query.ContainsKey('authkey')) {
  Stop-Export "The cached link has no access key. Open the warp records in game again, then run this again."
}
$china = ($query['game_biz'] -like 'hkrpg_cn*') -or ($link -match 'mihoyo\.com')
$base = if ($china) {
  'https://public-operation-hkrpg.mihoyo.com/common/hkrpg_gacha_record/api'
} else {
  'https://public-operation-hkrpg-sg.hoyoverse.com/common/hkrpg_gacha_record/api'
}
# English names, so they match WishTracker's catalog.
$query['lang'] = 'en-us'
$query['size'] = '20'
foreach ($key in 'gacha_type', 'page', 'end_id', 'gacha_id', 'timestamp') {
  $query.Remove($key)
}

function Get-Page([string]$Type, [string]$EndId, [int]$Page) {
  # Collaboration warps have an endpoint of their own (Starward's StarRailGachaClient.cs).
  $endpoint = if ($Type -eq '21' -or $Type -eq '22') { 'getLdGachaLog' } else { 'getGachaLog' }
  $params = $query.Clone()
  $params['gacha_type'] = $Type
  $params['page'] = "$Page"
  $params['end_id'] = $EndId
  $url = "$base/${endpoint}?" + (($params.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join '&')
  for ($attempt = 1; $attempt -le 5; $attempt++) {
    $response = Invoke-RestMethod -Uri $url -UseBasicParsing -TimeoutSec 30
    if ($response.retcode -eq 0) { return $response.data }
    if ($response.retcode -eq -110) { Start-Sleep -Seconds (2 * $attempt); continue }
    if ($response.retcode -eq -101) {
      Stop-Export "The warp records link has expired. Open the warp records in game again, then run this again."
    }
    Stop-Export "HoYoverse answered: $($response.message) ($($response.retcode))."
  }
  Stop-Export "HoYoverse kept asking to slow down. Wait a minute, then run this again."
}

# Warp types as UIGF v4.2 lists them; names from Starward's StarRailGachaType.cs.
$types = [ordered]@{
  '1'  = 'Stellar Warp'
  '2'  = 'Departure Warp'
  '11' = 'Character Event Warp'
  '12' = 'Light Cone Event Warp'
  '21' = 'Character Collaboration'
  '22' = 'Light Cone Collaboration'
}
$list = New-Object System.Collections.ArrayList
$uid = $null
$region = $query['region']
$zone = $null
Write-Host ""
Write-Host "Reading warp records"
foreach ($type in $types.Keys) {
  $endId = '0'
  $page = 1
  $count = 0
  Write-Host -NoNewline ("`r  {0,-24} {1,6} warps" -f $types[$type], $count)
  while ($true) {
    $data = Get-Page $type $endId $page
    if ($data.region) { $region = $data.region }
    if ($null -ne $data.region_time_zone) { $zone = [int]$data.region_time_zone }
    $entries = @($data.list)
    # Responses also carry a `list_v2`, empty in every answer seen so far
    # (2026-12-01); records there would be in an unknown shape.
    if (-not $entries.Count -and @($data.list_v2).Count) {
      Stop-Export "HoYoverse sent the records in a new format this script does not read yet."
    }
    if (-not $entries.Count) { break }
    foreach ($entry in $entries) {
      if (-not $uid) { $uid = "$($entry.uid)" }
      [void]$list.Add([ordered]@{
          gacha_id   = "$($entry.gacha_id)"
          gacha_type = $type
          item_id    = "$($entry.item_id)"
          count      = "$($entry.count)"
          time       = "$($entry.time)"
          name       = "$($entry.name)"
          item_type  = "$($entry.item_type)"
          rank_type  = "$($entry.rank_type)"
          id         = "$($entry.id)"
        })
    }
    $count += $entries.Count
    $endId = "$($entries[$entries.Count - 1].id)"
    $page++
    Write-Host -NoNewline ("`r  {0,-24} {1,6} warps" -f $types[$type], $count)
    Start-Sleep -Milliseconds 350
  }
  Write-Host ""
}
if (-not $list.Count) {
  Stop-Export "The warp records are empty. HoYoverse keeps only the last months."
}

# The record times are the server's wall clock. As for Zenless Zone Zero,
# known servers take their fixed offset (genshin.py, approved 2026-11-30);
# only an unknown server keeps the response's region_time_zone. WishTracker
# warns when the result differs from the profile's region.
$servers = @{
  prod_official_usa  = -5
  prod_official_eur  = 1
  prod_official_asia = 8
  prod_official_cht  = 8
  prod_gf_cn         = 8
  prod_qd_cn         = 8
}
if ($servers.ContainsKey("$region")) { $zone = $servers["$region"] }
if ($null -eq $zone) { $zone = 8 }
Write-Host ("Server {0}, times in UTC{1:+0;-0}" -f $region, $zone)

$export = [ordered]@{
  info  = [ordered]@{
    export_timestamp   = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    export_app         = 'WishTracker export script'
    export_app_version = '1.0'
    version            = 'v4.2'
  }
  hkrpg = @(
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
  Write-Host "Saved $($list.Count) warps to $OutFile" -ForegroundColor Green
  Write-Host "Import it in WishTracker: Import history > Choose file."
  Wait-Close
  exit 0
}
try {
  Set-Clipboard -Value $json
} catch {
  Stop-Export "The clipboard could not be used. Run the script again with -OutFile <path> to save a file instead."
}
Write-Host "Copied $($list.Count) warps to the clipboard." -ForegroundColor Green
Write-Host "Back in WishTracker, choose Paste from clipboard. Nothing was saved on this computer."
Wait-Close
