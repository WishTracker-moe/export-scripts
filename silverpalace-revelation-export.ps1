# WishTracker - Silver Palace revelation records export
# https://wishtracker.moe
#
# Silver Palace's Revelation Records page cannot be read from outside the
# game: its link works only once. This script collects the pages you copy
# from it instead and puts them on your clipboard for WishTracker, with the
# time zone, region and UID that link names. It talks to no server and saves
# nothing, unless you ask for a file.
#
#   1. Open Revelation > Records in the game, in any game language.
#   2. Right-click this file > Run with PowerShell.
#   3. On every page of the records: press Ctrl+A, then Ctrl+C, then go to
#      the next page. Each banner type has its own records; switch to the
#      next type and copy its pages as well. The script counts the pages.
#   4. Press Enter in this window when you are done.
#   5. In WishTracker, choose Import > Paste from clipboard.
#
# -OutFile <path> saves a file instead, -NoPause skips the final prompt.
param([string]$OutFile, [switch]$NoPause)

$ErrorActionPreference = 'Stop'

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

Add-Type -AssemblyName System.Windows.Forms
# The clipboard's "HTML Format" holds UTF-8 bytes, but Windows PowerShell's
# Clipboard.GetText reads them in the system's ANSI code page, which garbles
# every name outside ASCII and, on Chinese, Japanese or Korean Windows, loses
# characters. So the bytes are read directly and decoded as UTF-8.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class WishTrackerClipboard {
  [DllImport("user32.dll")] static extern bool OpenClipboard(IntPtr owner);
  [DllImport("user32.dll")] static extern bool CloseClipboard();
  [DllImport("user32.dll")] static extern IntPtr GetClipboardData(uint format);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern uint RegisterClipboardFormat(string name);
  [DllImport("kernel32.dll")] static extern IntPtr GlobalLock(IntPtr handle);
  [DllImport("kernel32.dll")] static extern bool GlobalUnlock(IntPtr handle);
  [DllImport("kernel32.dll")] static extern UIntPtr GlobalSize(IntPtr handle);
  public static string Html() {
    uint format = RegisterClipboardFormat("HTML Format");
    if (format == 0 || !OpenClipboard(IntPtr.Zero)) return null;
    try {
      IntPtr handle = GetClipboardData(format);
      if (handle == IntPtr.Zero) return null;
      IntPtr data = GlobalLock(handle);
      if (data == IntPtr.Zero) return null;
      try {
        int size = (int)GlobalSize(handle);
        byte[] bytes = new byte[size];
        Marshal.Copy(data, bytes, 0, size);
        int end = Array.IndexOf(bytes, (byte)0);
        return Encoding.UTF8.GetString(bytes, 0, end < 0 ? size : end);
      } finally { GlobalUnlock(handle); }
    } finally { CloseClipboard(); }
  }
}
'@
# The clipboard answers only on a single-threaded apartment, which Windows
# PowerShell uses; PowerShell 7 does not.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
  Stop-Export "Please run this script with Windows PowerShell (powershell.exe), not PowerShell 7."
}

function Read-Shared([string]$Path) {
  # The game keeps its browser files open, so open them shared.
  $stream = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
  try {
    $bytes = New-Object byte[] $stream.Length
    $read = 0
    while ($read -lt $bytes.Length) {
      $n = $stream.Read($bytes, $read, $bytes.Length - $read)
      if ($n -le 0) { break }
      $read += $n
    }
    return , $bytes
  } finally { $stream.Dispose() }
}

function ConvertFrom-Html([string]$Html) {
  # Tags out, the few entities a name can hold back to characters.
  $text = [regex]::Replace($Html, '<[^>]*>', '')
  $text = [Net.WebUtility]::HtmlDecode($text)
  return ([regex]::Replace($text, '\s+', ' ')).Trim()
}

# The HTML the game's page puts on the clipboard: one .table-row per record,
# the name inside a div whose class is its level (rarity, "-up" for the
# rate-up results), and the page number as "1 / 8".
$levels = 'normal|purple|purple-up|yellow|yellow-up'
function Read-Page([string]$Html) {
  $source = [regex]::Match($Html, '(?m)^SourceURL:(\S+)')
  if (-not $source.Success) { return $null }
  $page = [regex]::Match($source.Groups[1].Value, '^https://([a-z0-9-]+)\.silverpalacegame\.com/(c_[a-z]+)/gacha')
  if (-not $page.Success) { return $null }
  $info = [regex]::Match($Html, 'class="page-info"[^>]*>\s*(\d+)\s*/\s*(\d+)\s*<')
  if (-not $info.Success) { return @{ invalid = 'The copy holds no page number. Press Ctrl+A before Ctrl+C.' } }
  $rows = New-Object System.Collections.ArrayList
  $parts = [regex]::Split($Html, 'class="table-row"')
  for ($i = 1; $i -lt $parts.Length; $i++) {
    $part = $parts[$i]
    $type = [regex]::Match($part, 'class="col col-type"[^>]*>(.*?)</div>')
    $name = [regex]::Match($part, 'class="(' + $levels + ')"[^>]*>(.*?)</div>')
    $pool = [regex]::Match($part, 'class="col col-pool"[^>]*>(.*?)</div>')
    $date = [regex]::Match($part, 'class="col col-date"[^>]*>\s*(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})\s*</div>')
    if (-not ($type.Success -and $name.Success -and $pool.Success -and $date.Success)) {
      return @{ invalid = 'A record on this page could not be read.' }
    }
    [void]$rows.Add([ordered]@{
        type  = ConvertFrom-Html $type.Groups[1].Value
        name  = ConvertFrom-Html $name.Groups[2].Value
        level = $name.Groups[1].Value
        pool  = ConvertFrom-Html $pool.Groups[1].Value
        time  = $date.Groups[1].Value
      })
  }
  return @{
    host  = $page.Groups[1].Value
    lang  = $page.Groups[2].Value
    page  = [int]$info.Groups[1].Value
    total = [int]$info.Groups[2].Value
    rows  = $rows
  }
}

# The game opens the page through a one-time link and names the time offset
# the page shows its times in; only that offset, the server region and the
# player's UID (role_id) are taken from it.
function Get-LinkInfo {
  $folders = New-Object System.Collections.ArrayList
  $uninstall = @(
    'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
  )
  foreach ($entry in (Get-ItemProperty $uninstall -ErrorAction SilentlyContinue)) {
    if ("$($entry.DisplayName)" -eq 'Silver Palace') {
      foreach ($root in @("$($entry.InstallLocation)", "$($entry.InstallPath)")) {
        if ($root) { [void]$folders.Add((Join-Path $root 'Silver Palace\SilverPalace\Saved')) }
      }
    }
  }
  $newest = $null
  foreach ($folder in $folders) {
    if (-not (Test-Path -LiteralPath $folder)) { continue }
    foreach ($cache in (Get-ChildItem -LiteralPath $folder -Directory -Filter 'webcache_*' -ErrorAction SilentlyContinue)) {
      $history = Join-Path $cache.FullName 'Default\History'
      if (-not (Test-Path -LiteralPath $history)) { continue }
      try { $text = [Text.Encoding]::ASCII.GetString((Read-Shared $history)) } catch { continue }
      $pattern = 'https://[a-z0-9-]+\.silverpalacegame\.com/gacha/redirect\?[A-Za-z0-9._~%&=+-]+'
      foreach ($match in [regex]::Matches($text, $pattern)) {
        $stamp = [regex]::Match($match.Value, '[?&]timestamp=(\d+)')
        $offset = [regex]::Match($match.Value, '[?&]timeoffset=(-?\d+)')
        $region = [regex]::Match($match.Value, '[?&]region=([a-z]+)')
        $role = [regex]::Match($match.Value, '[?&]role_id=(\d{1,20})(?:&|$)')
        if (-not ($stamp.Success -and $offset.Success)) { continue }
        if (-not $newest -or [long]$stamp.Groups[1].Value -gt $newest.stamp) {
          $newest = @{
            stamp  = [long]$stamp.Groups[1].Value
            offset = [int]$offset.Groups[1].Value
            region = $(if ($region.Success) { $region.Groups[1].Value } else { '' })
            uid    = $(if ($role.Success) { $role.Groups[1].Value } else { '' })
          }
        }
      }
    }
  }
  return $newest
}

Write-Host ""
Write-Host "Collecting Silver Palace revelation records"
Write-Host ""
Write-Host "  In the game, on every page of Revelation > Records:"
Write-Host "  press Ctrl+A, then Ctrl+C, then go to the next page."
Write-Host "  Each banner type keeps its own records: switch to the next"
Write-Host "  type and copy its pages too. Press Enter here when you are done."
Write-Host ""

# The records page shows one banner type at a time, so pages are kept per
# type, under the type their rows name.
$types = [ordered]@{}
$first = $null
$last = ''
$canAsk = $true
try { [void][Console]::KeyAvailable } catch { $canAsk = $false }

function Get-Missing {
  $missing = New-Object System.Collections.ArrayList
  foreach ($name in $types.Keys) {
    $set = $types[$name]
    $gaps = @(1..$set.total | Where-Object { -not $set.pages.ContainsKey($_) })
    if ($gaps.Count) { [void]$missing.Add("$name (pages $($gaps -join ', '))") }
  }
  return , $missing
}

while ($true) {
  if ($canAsk -and [Console]::KeyAvailable) {
    $key = [Console]::ReadKey($true).Key
    if ($key -eq 'Enter' -or $key -eq 'Escape') {
      if (-not $types.Count) { Stop-Export 'Stopped. Nothing was copied.' }
      $missing = Get-Missing
      if (-not $missing.Count) { break }
      Write-Host ""
      Write-Host ("Pages missing: " + ($missing -join '; ')) -ForegroundColor Yellow
      $answer = Read-Host 'Export the pages you have anyway? (y/n)'
      if ($answer -match '^[yY]') { break }
      Write-Host "  Go on copying, then press Enter."
      continue
    }
  }
  # Without a console to ask, the first complete set of types ends the run.
  if (-not $canAsk -and $types.Count -and -not (Get-Missing).Count) { break }
  Start-Sleep -Milliseconds 250
  $html = ''
  try { $html = [WishTrackerClipboard]::Html() } catch { continue }
  if (-not $html -or $html -eq $last) { continue }
  $last = $html
  $read = Read-Page $html
  if (-not $read) { continue }
  if ($read.invalid) {
    Write-Host "  $($read.invalid)" -ForegroundColor Yellow
    continue
  }
  if ($first -and $read.host -ne $first.host) {
    Stop-Export 'These records come from another server than the first page. Please start again.'
  }
  # Types and names are written in the page language, so one export keeps
  # to one language.
  if ($first -and $read.lang -ne $first.lang) {
    Stop-Export 'These records are in another language than the first page. Please start again.'
  }
  $first = $read
  if (-not $read.rows.Count) {
    Write-Host "  This banner type has no records."
    continue
  }
  $name = $read.rows[0].pool
  if ($types.Contains($name) -and $types[$name].total -ne $read.total) {
    # New records moved every page of the type down by some rows.
    Write-Host "  $name changed (now $($read.total) pages). Starting it over from this page." -ForegroundColor Yellow
    $types.Remove($name)
  }
  if (-not $types.Contains($name)) { $types[$name] = @{ total = $read.total; pages = @{} } }
  $set = $types[$name]
  $set.pages[$read.page] = $read.rows
  Write-Host ("  {0}, page {1} / {2}: {3} records  ({4} of {2} pages)" -f $name, $read.page, $set.total, $read.rows.Count, $set.pages.Count)
  if ($set.pages.Count -ge $set.total) {
    Write-Host "  $name is complete. Copy the next banner type, or press Enter to finish." -ForegroundColor Green
  }
}

$records = New-Object System.Collections.ArrayList
$pools = New-Object System.Collections.ArrayList
foreach ($name in $types.Keys) {
  $set = $types[$name]
  foreach ($number in ($set.pages.Keys | Sort-Object)) {
    foreach ($row in $set.pages[$number]) { [void]$records.Add($row) }
  }
  [void]$pools.Add([ordered]@{ name = $name; pages = $set.total; complete = ($set.pages.Count -ge $set.total) })
}
$link = $null
try { $link = Get-LinkInfo } catch {}
$region = [regex]::Match($first.host, '-([a-z]+)-gacha$')
$export = [ordered]@{
  format     = 'wishtracker-silverpalace-revelation'
  version    = 1
  exportedAt = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
  lang       = $first.lang.Substring(2)
  region     = $(if ($link -and $link.region) { $link.region } elseif ($region.Success) { $region.Groups[1].Value } else { '' })
  timeOffset = $(if ($link) { $link.offset } else { $null })
  uid        = $(if ($link) { $link.uid } else { '' })
  pools      = $pools.ToArray()
  records    = $records.ToArray()
}
if (-not $link) {
  Write-Host ""
  Write-Host "The game's time zone was not found; WishTracker will use this computer's." -ForegroundColor Yellow
}
$json = ConvertTo-Json -InputObject $export -Depth 6 -Compress
$count = $records.Count
Write-Host ""
if ($OutFile) {
  [IO.File]::WriteAllText($OutFile, $json, (New-Object Text.UTF8Encoding $false))
  Write-Host "Saved $count records to $OutFile" -ForegroundColor Green
  Write-Host "Import it in WishTracker: Import history > Choose file."
  Wait-Close
  exit 0
}
try {
  Set-Clipboard -Value $json
} catch {
  Stop-Export "The clipboard could not be used. Run the script again with -OutFile <path> to save a file instead."
}
Write-Host "Copied $count records to the clipboard." -ForegroundColor Green
Write-Host "Back in WishTracker, choose Paste from clipboard. Nothing was saved on this computer."
Wait-Close
