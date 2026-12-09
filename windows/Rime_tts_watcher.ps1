# Rime committed-text TTS watcher  (low-latency version)
#
# SAPI adds ~0.45s of silence before/after every utterance and costs ~1s on the audio
# device; synthesis itself is ~20ms. So we synthesize SSML to a WAV file, trim the
# leading/trailing silence (optionally scale the volume), then play with SoundPlayer ->
# audio starts almost instantly.
#
# Watches %USERPROFILE%\Rime_tts_queue for *.txt written by rime.lua on each commit.
# Toggle: if %USERPROFILE%\Rime_tts_off exists, incoming text is drained silently.
# Config: %USERPROFILE%\Rime_tts_config.json (written by the GUI).
# ASCII-only source on purpose.

param(
  [string]$QueueDir   = (Join-Path $env:USERPROFILE 'Rime_tts_queue'),
  [string]$Voice      = 'Microsoft Huihui Desktop',
  [int]$Rate          = 0,      # lower = each character is pronounced longer/clearer
  [int]$IdleMs        = 60,     # group commits that arrive this close together
  [int]$MaxWaitMs     = 200,    # ...but never wait longer than this
  [int]$Threshold     = 180,
  [int]$PadMs         = 15,
  [int]$Volume        = 100,    # 0..200, applied to the rendered samples
  [bool]$CharByChar   = $false, # true = separate the characters with a comma pause (slower)
  [bool]$IncludeAscii = $true,  # legacy master switch: ASCII letters and digits
  [Nullable[bool]]$ReadDigits  = $null, # $null = fall back to -IncludeAscii
  [Nullable[bool]]$ReadEnglish = $null, # $null = fall back to -IncludeAscii
  [bool]$ReadPunctuation = $false,      # speak punctuation names (0xFF0C -> "dou hao")
  [bool]$BeepOnRawCode  = $true,        # empty code: tone instead of reading the code
  [string]$AppFilterMode = 'all', # 'all' | 'only' | 'except'
  [string[]]$AppFilterList = @(),
  [switch]$SelfTest             # print the text transformations and exit (CI / tuning)
)

# Effective switches used by ReadableChars. The macOS reader (and the config
# contract) separates "digits" from "letters"; IncludeAscii is only the legacy
# master switch, so a missing new key keeps the old meaning.
$script:EffReadDigits  = if ($null -ne $ReadDigits)  { [bool]$ReadDigits }  else { [bool]$IncludeAscii }
$script:EffReadEnglish = if ($null -ne $ReadEnglish) { [bool]$ReadEnglish } else { [bool]$IncludeAscii }
function Update-EffectiveSwitches {
  if ($null -ne $script:ReadDigits)  { $script:EffReadDigits  = [bool]$script:ReadDigits }
  else                               { $script:EffReadDigits  = [bool]$IncludeAscii }
  if ($null -ne $script:ReadEnglish) { $script:EffReadEnglish = [bool]$script:ReadEnglish }
  else                               { $script:EffReadEnglish = [bool]$IncludeAscii }
}

# ---- punctuation names (-ReadPunctuation) ----
# This file is ASCII-only on purpose, so the table stores code points: the first
# number is the mark, the rest spell its spoken name. Full-width/Chinese marks
# are unqualified; ASCII marks that also have a full-width form say "ban jiao".
$script:PunctSpec = @(
  @(0xFF0C, 0x9017, 0x53F7),
  @(0x3002, 0x53E5, 0x53F7),
  @(0x3001, 0x987F, 0x53F7),
  @(0xFF1B, 0x5206, 0x53F7),
  @(0xFF1A, 0x5192, 0x53F7),
  @(0xFF1F, 0x95EE, 0x53F7),
  @(0xFF01, 0x53F9, 0x53F7),
  @(0x201C, 0x5DE6, 0x5F15, 0x53F7),
  @(0x201D, 0x53F3, 0x5F15, 0x53F7),
  @(0x2018, 0x5DE6, 0x5355, 0x5F15, 0x53F7),
  @(0x2019, 0x53F3, 0x5355, 0x5F15, 0x53F7),
  @(0xFF08, 0x5DE6, 0x62EC, 0x53F7),
  @(0xFF09, 0x53F3, 0x62EC, 0x53F7),
  @(0x300A, 0x5DE6, 0x4E66, 0x540D, 0x53F7),
  @(0x300B, 0x53F3, 0x4E66, 0x540D, 0x53F7),
  @(0x3010, 0x5DE6, 0x65B9, 0x62EC, 0x53F7),
  @(0x3011, 0x53F3, 0x65B9, 0x62EC, 0x53F7),
  @(0x3014, 0x5DE6, 0x516D, 0x89D2, 0x62EC, 0x53F7),
  @(0x3015, 0x53F3, 0x516D, 0x89D2, 0x62EC, 0x53F7),
  @(0x300C, 0x5DE6, 0x76F4, 0x89D2, 0x5F15, 0x53F7),
  @(0x300D, 0x53F3, 0x76F4, 0x89D2, 0x5F15, 0x53F7),
  @(0x300E, 0x5DE6, 0x53CC, 0x76F4, 0x89D2, 0x5F15, 0x53F7),
  @(0x300F, 0x53F3, 0x53CC, 0x76F4, 0x89D2, 0x5F15, 0x53F7),
  @(0x3008, 0x5DE6, 0x5C16, 0x62EC, 0x53F7),
  @(0x3009, 0x53F3, 0x5C16, 0x62EC, 0x53F7),
  @(0x2026, 0x7701, 0x7565, 0x53F7),
  @(0x2014, 0x7834, 0x6298, 0x53F7),
  @(0xFF5E, 0x6CE2, 0x6D6A, 0x53F7),
  @(0x00B7, 0x95F4, 0x9694, 0x53F7),
  @(0xFF05, 0x767E, 0x5206, 0x53F7),
  @(0xFF03, 0x4E95, 0x53F7),
  @(0xFF20, 0x0061, 0x0074, 0x0020, 0x7B26, 0x53F7),
  @(0xFF06, 0x548C, 0x53F7),
  @(0xFF0A, 0x661F, 0x53F7),
  @(0xFF0B, 0x52A0, 0x53F7),
  @(0xFF0D, 0x51CF, 0x53F7),
  @(0xFF1D, 0x7B49, 0x53F7),
  @(0xFF0F, 0x659C, 0x6760),
  @(0xFF3C, 0x53CD, 0x659C, 0x6760),
  @(0xFF5C, 0x7AD6, 0x7EBF),
  @(0xFF1C, 0x5C0F, 0x4E8E, 0x53F7),
  @(0xFF1E, 0x5927, 0x4E8E, 0x53F7),
  @(0xFF3F, 0x4E0B, 0x5212, 0x7EBF),
  @(0xFF3E, 0x5C16, 0x53F7),
  @(0xFFE5, 0x4EBA, 0x6C11, 0x5E01, 0x7B26, 0x53F7),
  @(0xFF04, 0x7F8E, 0x5143, 0x7B26, 0x53F7),
  @(0xFF02, 0x53CC, 0x5F15, 0x53F7),
  @(0xFF07, 0x5355, 0x5F15, 0x53F7),
  @(0x002C, 0x534A, 0x89D2, 0x9017, 0x53F7),
  @(0x002E, 0x534A, 0x89D2, 0x53E5, 0x53F7),
  @(0x003B, 0x534A, 0x89D2, 0x5206, 0x53F7),
  @(0x003A, 0x534A, 0x89D2, 0x5192, 0x53F7),
  @(0x003F, 0x534A, 0x89D2, 0x95EE, 0x53F7),
  @(0x0021, 0x534A, 0x89D2, 0x53F9, 0x53F7),
  @(0x0022, 0x534A, 0x89D2, 0x53CC, 0x5F15, 0x53F7),
  @(0x0027, 0x534A, 0x89D2, 0x5355, 0x5F15, 0x53F7),
  @(0x0028, 0x534A, 0x89D2, 0x5DE6, 0x62EC, 0x53F7),
  @(0x0029, 0x534A, 0x89D2, 0x53F3, 0x62EC, 0x53F7),
  @(0x005B, 0x534A, 0x89D2, 0x5DE6, 0x65B9, 0x62EC, 0x53F7),
  @(0x005D, 0x534A, 0x89D2, 0x53F3, 0x65B9, 0x62EC, 0x53F7),
  @(0x007B, 0x534A, 0x89D2, 0x5DE6, 0x82B1, 0x62EC, 0x53F7),
  @(0x007D, 0x534A, 0x89D2, 0x53F3, 0x82B1, 0x62EC, 0x53F7),
  @(0x003C, 0x534A, 0x89D2, 0x5C0F, 0x4E8E, 0x53F7),
  @(0x003E, 0x534A, 0x89D2, 0x5927, 0x4E8E, 0x53F7),
  @(0x002F, 0x534A, 0x89D2, 0x659C, 0x6760),
  @(0x005C, 0x534A, 0x89D2, 0x53CD, 0x659C, 0x6760),
  @(0x007C, 0x534A, 0x89D2, 0x7AD6, 0x7EBF),
  @(0x0040, 0x534A, 0x89D2, 0x0020, 0x0061, 0x0074, 0x0020, 0x7B26, 0x53F7),
  @(0x0023, 0x534A, 0x89D2, 0x4E95, 0x53F7),
  @(0x0024, 0x534A, 0x89D2, 0x7F8E, 0x5143, 0x7B26, 0x53F7),
  @(0x0025, 0x534A, 0x89D2, 0x767E, 0x5206, 0x53F7),
  @(0x005E, 0x534A, 0x89D2, 0x5C16, 0x53F7),
  @(0x0026, 0x534A, 0x89D2, 0x548C, 0x53F7),
  @(0x002A, 0x534A, 0x89D2, 0x661F, 0x53F7),
  @(0x002D, 0x534A, 0x89D2, 0x51CF, 0x53F7),
  @(0x005F, 0x534A, 0x89D2, 0x4E0B, 0x5212, 0x7EBF),
  @(0x003D, 0x534A, 0x89D2, 0x7B49, 0x53F7),
  @(0x002B, 0x534A, 0x89D2, 0x52A0, 0x53F7),
  @(0x007E, 0x534A, 0x89D2, 0x6CE2, 0x6D6A, 0x53F7),
  @(0x0060, 0x53CD, 0x5F15, 0x53F7),
  @(0x00A5, 0x65E5, 0x5143, 0x7B26, 0x53F7),
  @(0x20AC, 0x6B27, 0x5143, 0x7B26, 0x53F7),
  @(0x00A3, 0x82F1, 0x9551, 0x7B26, 0x53F7)
)
$script:Punct = @{}
foreach ($e in $script:PunctSpec) {
  $name = -join ($e[1..($e.Length - 1)] | ForEach-Object { [char]$_ })
  $script:Punct[[char]$e[0]] = $name
}
$script:MarkStart = [char]2
$script:MarkEnd   = [char]3
$script:RawCodeMark = [char]1

# ---- config file (written by the GUI); hot-reloaded whenever it changes ----
$ConfigFile = Join-Path $env:USERPROFILE 'Rime_tts_config.json'

function Import-Config {
  if (-not (Test-Path -LiteralPath $ConfigFile)) { return $false }
  try {
    $cfg = Get-Content -LiteralPath $ConfigFile -Raw -Encoding UTF8 | ConvertFrom-Json
    # Reset the two optional keys every time so a removed key falls back to
    # IncludeAscii instead of keeping a stale value from the previous load.
    $script:ReadDigits  = $null
    $script:ReadEnglish = $null
    # Same idea for the new keys: fall back to the command-line/default value.
    $script:ReadPunctuation = $script:DefaultReadPunctuation
    $script:BeepOnRawCode   = $script:DefaultBeepOnRawCode
    foreach ($n in @('Voice','Rate','IdleMs','MaxWaitMs','Threshold','PadMs',
                     'Volume','CharByChar','IncludeAscii','ReadDigits','ReadEnglish',
                     'ReadPunctuation','BeepOnRawCode',
                     'AppFilterMode','AppFilterList')) {
      $v = $cfg.$n
      if ($null -ne $v) { Set-Variable -Name $n -Value $v -Scope script }
    }
    Update-EffectiveSwitches
    return $true
  } catch { return $false }
}
# Command-line defaults, restored when the config file drops one of the new keys.
$script:DefaultReadPunctuation = $ReadPunctuation
$script:DefaultBeepOnRawCode   = $BeepOnRawCode
$null = Import-Config
$script:CfgStamp = if (Test-Path -LiteralPath $ConfigFile) { (Get-Item -LiteralPath $ConfigFile).LastWriteTimeUtc } else { [DateTime]::MinValue }

# single instance: never run two readers at once
$script:WtrMutex = New-Object System.Threading.Mutex($false, 'Local\RimeTtsReadback.Watcher')
$wtrFirst = $false
try { $wtrFirst = $script:WtrMutex.WaitOne(0) } catch { $wtrFirst = $true }
if (-not $wtrFirst) { exit 0 }

$OffFile = Join-Path $env:USERPROFILE 'Rime_tts_off'
$LogFile = Join-Path $env:USERPROFILE 'Rime_tts_watcher.log'
$RawWav  = Join-Path $env:TEMP 'rime_tts_raw.wav'
$OutWav  = Join-Path $env:TEMP 'rime_tts_out.wav'
$SampleRate = 22050
$MaxLogBytes = 1MB

# ---- log rotation (keep it from growing without bound) ----
try {
  if ((Test-Path -LiteralPath $LogFile) -and ((Get-Item -LiteralPath $LogFile).Length -gt $MaxLogBytes)) {
    Move-Item -LiteralPath $LogFile -Destination ($LogFile + '.1') -Force -ErrorAction SilentlyContinue
  }
} catch { }

function Log($m) {
  try { Add-Content -LiteralPath $LogFile -Value ((Get-Date).ToString('HH:mm:ss.fff') + ' ' + $m) -Encoding UTF8 } catch {}
}

Add-Type -AssemblyName System.Speech
Add-Type -Namespace RimeTTSCore -Name Win -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
'@ -ErrorAction SilentlyContinue

$synth = New-Object System.Speech.Synthesis.SpeechSynthesizer
function Apply-VoiceRate {
  try { $synth.SelectVoice($Voice) } catch { Log "SelectVoice failed: $($_.Exception.Message)" }
  try { $synth.Rate = $Rate } catch { }
}
Apply-VoiceRate

# rime.lua names each commit "<epoch>_<seq>.txt". Sort on those two numbers, not on the
# name: string order puts "..._10" before "..._2" and would scramble fast input.
# The fixed-width key keeps Sort-Object happy on PowerShell 5.1 (no custom comparer).
function Get-CommitOrder([System.IO.FileInfo]$f) {
  $p = @($f.BaseName -split '_')
  $t = [int64]::MaxValue
  $s = [int64]0
  if ($p.Count -ge 2) {
    if ($p[0] -match '^\d+$') { $t = [int64]$p[0] }
    if ($p[1] -match '^\d+$') { $s = [int64]$p[1] }
  }
  return ('{0:D19}_{1:D9}' -f $t, $s)
}

function Pending {
  @(Get-ChildItem -LiteralPath $QueueDir -Filter *.txt -File -ErrorAction SilentlyContinue |
    Sort-Object @{ Expression = { Get-CommitOrder $_ } }, Name)
}

function ReadableChars([string]$txt) {
  $out = ''
  $lastName = ''
  foreach ($ch in $txt.ToCharArray()) {
    if ([char]::IsWhiteSpace($ch)) {
      # keep one word break between ASCII letters ("hello world"), but not
      # around Chinese text where a space is meaningless
      if ($out.Length -gt 0) {
        $last = $out[$out.Length - 1]
        if ($last -ne ' ' -and [int]$last -lt 128 -and [char]::IsLetter($last)) {
          $out += ' '
        }
      }
      $lastName = ''
      continue
    }
    if ([char]::IsLetterOrDigit($ch)) {
      if ([int][char]$ch -lt 128) {
        if ([char]::IsLetter($ch) -and -not $script:EffReadEnglish) { continue }
        if ([char]::IsNumber($ch) -and -not $script:EffReadDigits)  { continue }
      }
      $out += $ch
      $lastName = ''
      continue
    }
    if ($ReadPunctuation -and $script:Punct.ContainsKey($ch)) {
      $name = $script:Punct[$ch]
      # A run of the same mark ("......"): say the name once, not twice.
      if ($name -ne $lastName) {
        $out += [string]$script:MarkStart + $name + [string]$script:MarkEnd
        $lastName = $name
      }
    }
  }
  return $out.Trim()
}

# Marked punctuation names travel as [char]2 + name + [char]3 so that
# character-by-character mode keeps "half-width left paren" in one piece.
function Split-Readable([string]$s) {
  $tokens = New-Object System.Collections.Generic.List[string]
  $i = 0
  while ($i -lt $s.Length) {
    $ch = $s[$i]
    if ($ch -eq $script:MarkStart) {
      $j = $s.IndexOf($script:MarkEnd, $i + 1)
      if ($j -lt 0) { $j = $s.Length }
      $tokens.Add($s.Substring($i + 1, $j - $i - 1))
      $i = $j + 1
    } else {
      $tokens.Add([string]$ch)
      $i++
    }
  }
  return ,$tokens
}

function Remove-Marks([string]$s) {
  return $s.Replace([string]$script:MarkStart, '').Replace([string]$script:MarkEnd, '')
}

function Build-Ssml([string]$readable) {
  # NOTE: never use <break> here. SAPI's Chinese engine repeats the last syllable when a
  # <break> appears inside Chinese text, whatever the break time. A full-width comma
  # (U+FF0C) gives a real pause without the repetition.
  $comma = [char]0xFF0C
  if ($CharByChar) {
    $parts = @()
    foreach ($tok in (Split-Readable $readable)) {
      $parts += [System.Security.SecurityElement]::Escape($tok)
    }
    $body = $parts -join $comma
  } else {
    # Spell out ASCII letter/digit runs: "abc12" -> "a b c 1 2". This keeps the
    # voice from turning a run into a word or a number (same rule as macOS).
    $clean = Remove-Marks $readable
    $sb = New-Object System.Text.StringBuilder
    $prevAscii = $false
    foreach ($ch in $clean.ToCharArray()) {
      $ascii = ([int][char]$ch -lt 128) -and [char]::IsLetterOrDigit($ch)
      if ($ascii -and $prevAscii) { [void]$sb.Append(' ') }
      [void]$sb.Append($ch)
      $prevAscii = $ascii
    }
    $body = [System.Security.SecurityElement]::Escape($sb.ToString())
  }
  return "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='zh-CN'>$body</speak>"
}

# ASCII-only batches (letters/digits typed in ASCII mode) arrive one key at a
# time; they get a longer grouping window, like the macOS reader.
function Test-AsciiOnly([string]$s) {
  if ($s -eq '') { return $false }
  foreach ($ch in $s.ToCharArray()) {
    if ([int][char]$ch -ge 128) { return $false }
    if (-not ([char]::IsLetterOrDigit($ch) -or $ch -eq ' ')) { return $false }
  }
  return $true
}

function Get-ForegroundProcessName {
  try {
    $h = [RimeTTSCore.Win]::GetForegroundWindow()
    if ($h -eq [IntPtr]::Zero) { return '' }
    $procId = [uint32]0
    [void][RimeTTSCore.Win]::GetWindowThreadProcessId($h, [ref]$procId)
    if ($procId -le 0) { return '' }
    return (Get-Process -Id $procId -ErrorAction SilentlyContinue).ProcessName
  } catch { return '' }
}

function App-Allowed([string]$procName) {
  if ($AppFilterMode -eq 'all' -or -not $procName) { return $true }
  $list = @($AppFilterList | ForEach-Object { ($_ -replace '\.exe$', '').Trim() } | Where-Object { $_ })
  if ($list.Count -eq 0) { return $true }
  $hit = $false
  foreach ($n in $list) { if ($n -ieq $procName) { $hit = $true; break } }
  if ($AppFilterMode -eq 'only')   { return $hit }
  if ($AppFilterMode -eq 'except') { return -not $hit }
  return $true
}

function Get-DataChunk([byte[]]$bytes) {
  $i = 12
  while ($i -lt ($bytes.Length - 8)) {
    $id = [System.Text.Encoding]::ASCII.GetString($bytes, $i, 4)
    $size = [System.BitConverter]::ToInt32($bytes, $i + 4)
    if ($id -eq 'data') { return @{ Offset = $i + 8; Length = $size } }
    $i += 8 + $size + ($size % 2)
  }
  return @{ Offset = 44; Length = $bytes.Length - 44 }
}

function Trim-Silence([byte[]]$bytes, [int]$volume) {
  $d = Get-DataChunk $bytes
  $off = $d.Offset
  $samples = [int]($d.Length / 2)
  if ($samples -le 0) { return $bytes }
  $shorts = New-Object 'int16[]' $samples
  [System.Buffer]::BlockCopy($bytes, $off, $shorts, 0, $samples * 2)
  $first = -1; $last = -1; $peak = 0
  for ($k = 0; $k -lt $samples; $k++) {
    $v = [int]$shorts[$k]
    $a = if ($v -lt 0) { -$v } else { $v }
    if ($a -gt $peak) { $peak = $a }
    if ($v -gt $Threshold -or $v -lt (-$Threshold)) {
      if ($first -lt 0) { $first = $k }
      $last = $k
    }
  }
  if ($first -lt 0) { return $bytes }
  $pad = [int]($SampleRate * $PadMs / 1000)
  $first = [Math]::Max(0, $first - $pad)
  $last  = [Math]::Min($samples - 1, $last + $pad)
  $n = $last - $first + 1
  $dataLen = $n * 2

  $ms = New-Object System.IO.MemoryStream
  $bw = New-Object System.IO.BinaryWriter($ms)
  [void]$bw.Write([System.Text.Encoding]::ASCII.GetBytes('RIFF'))
  $bw.Write([int](36 + $dataLen))
  [void]$bw.Write([System.Text.Encoding]::ASCII.GetBytes('WAVE'))
  [void]$bw.Write([System.Text.Encoding]::ASCII.GetBytes('fmt '))
  $bw.Write([int]16)
  $bw.Write([int16]1)
  $bw.Write([int16]1)
  $bw.Write([int]$SampleRate)
  $bw.Write([int]($SampleRate * 2))
  $bw.Write([int16]2)
  $bw.Write([int16]16)
  [void]$bw.Write([System.Text.Encoding]::ASCII.GetBytes('data'))
  $bw.Write([int]$dataLen)
  # loudness: normalise the peak (SAPI's output is quiet - only ~38% of full scale),
  # then apply the user volume on top. gain is capped so near-silence is not blown up.
  $gain = 1.0
  if ($peak -ge 200) {
    $gain = (0.90 * 32767.0) / $peak
    if ($gain -gt 4.0) { $gain = 4.0 }
    if ($gain -lt 1.0) { $gain = 1.0 }
  }
  $factor = $gain * ([double]$volume / 100.0)
  $script:LastGain = $factor

  if ([Math]::Abs($factor - 1.0) -lt 0.001) {
    $bw.Write($bytes, $off + $first * 2, $dataLen)
  } else {
    $out = New-Object 'int16[]' $n
    for ($k = 0; $k -lt $n; $k++) {
      $s = [int]([int]$shorts[$first + $k] * $factor)
      if ($s -gt 32767) { $s = 32767 } elseif ($s -lt -32768) { $s = -32768 }
      $out[$k] = [int16]$s
    }
    $buf = New-Object byte[] ($n * 2)
    [System.Buffer]::BlockCopy($out, 0, $buf, 0, $n * 2)
    $bw.Write($buf)
  }
  $bw.Flush()
  return ,([byte[]]$ms.ToArray())
}

# ---- raw-code beep -------------------------------------------------------
# "Empty code": rime.lua marks a commit that is just the input code. Play a
# short tone instead of spelling it out. The WAV is generated once per volume
# and played asynchronously so the readback loop is never blocked.
$script:BeepFile   = Join-Path $env:TEMP 'rime_tts_beep.wav'
$script:BeepVolume = -1
$script:BeepPlayer = $null

function Get-BeepFile([int]$vol) {
  if ($vol -eq $script:BeepVolume -and (Test-Path -LiteralPath $script:BeepFile)) {
    return $script:BeepFile
  }
  $rate = 22050
  $ms = 70
  $n = [int]($rate * $ms / 1000)
  $fade = [int]($rate * 0.005)
  if ($fade -lt 1) { $fade = 1 }
  $amp = 0.55 * 32767.0 * ([Math]::Min(100, $vol) / 100.0)
  $dataLen = $n * 2
  $stream = New-Object System.IO.MemoryStream
  $bw = New-Object System.IO.BinaryWriter($stream)
  [void]$bw.Write([System.Text.Encoding]::ASCII.GetBytes('RIFF'))
  $bw.Write([int](36 + $dataLen))
  [void]$bw.Write([System.Text.Encoding]::ASCII.GetBytes('WAVE'))
  [void]$bw.Write([System.Text.Encoding]::ASCII.GetBytes('fmt '))
  $bw.Write([int]16)
  $bw.Write([int16]1)
  $bw.Write([int16]1)
  $bw.Write([int]$rate)
  $bw.Write([int]($rate * 2))
  $bw.Write([int16]2)
  $bw.Write([int16]16)
  [void]$bw.Write([System.Text.Encoding]::ASCII.GetBytes('data'))
  $bw.Write([int]$dataLen)
  for ($i = 0; $i -lt $n; $i++) {
    $g = 1.0
    if ($i -lt $fade) { $g = $i / [double]$fade }
    elseif ($i -gt ($n - $fade)) { $g = [Math]::Max(0.0, ($n - $i) / [double]$fade) }
    $v = [int]($amp * $g * [Math]::Sin(2.0 * [Math]::PI * 880.0 * $i / $rate))
    if ($v -gt 32767) { $v = 32767 } elseif ($v -lt -32768) { $v = -32768 }
    $bw.Write([int16]$v)
  }
  $bw.Flush()
  [System.IO.File]::WriteAllBytes($script:BeepFile, $stream.ToArray())
  $script:BeepVolume = $vol
  $script:BeepPlayer = $null
  return $script:BeepFile
}

function Play-Beep {
  $vol = [int]$Volume
  if ($vol -le 0) { return }
  try {
    $null = Get-BeepFile $vol
    if ($null -eq $script:BeepPlayer) {
      $script:BeepPlayer = New-Object System.Media.SoundPlayer $script:BeepFile
      $script:BeepPlayer.Load()
    }
    $script:BeepPlayer.Play()
  } catch { Log ("beep error: " + $_) }
}

function Speak-Now([string]$readable, [string]$proc) {
  $t0 = [DateTime]::UtcNow
  try {
    $synth.SetOutputToWaveFile($RawWav)
    $synth.SpeakSsml((Build-Ssml $readable))
    $synth.SetOutputToNull()
  } catch { Log ("synth error: " + $_); return }
  $bytes = [System.IO.File]::ReadAllBytes($RawWav)
  $trim = Trim-Silence $bytes $Volume
  [System.IO.File]::WriteAllBytes($OutWav, $trim)
  $t1 = [DateTime]::UtcNow
  $player = New-Object System.Media.SoundPlayer $OutWav
  try { $player.PlaySync() } catch { Log ("play error: " + $_) }
  $t2 = [DateTime]::UtcNow
  Log ("read [" + (Remove-Marks $readable) + "] proc=[" + $proc + "] gain=" + [math]::Round($script:LastGain, 2) +
       "x synth=" + [int](($t1-$t0).TotalMilliseconds) + "ms play=" + [int](($t2-$t1).TotalMilliseconds) + "ms")
}

# clear stale queue (including half-written .tmp files)
try {
  Get-ChildItem -LiteralPath $QueueDir -File -ErrorAction SilentlyContinue |
    Where-Object { $_.Extension -in '.txt', '.tmp' } | Remove-Item -Force -ErrorAction SilentlyContinue
} catch { }

if ($SelfTest) {
  # No audio: only the text pipeline. Kept dependency-free so CI can run it.
  # (ASCII-only source: build the Chinese samples from code points.)
  $zh1 = [string]([char]0x5BF9) + [char]0x4E8E                       # "dui yu"
  $zh2 = [string]([char]0x7B2C) + '12' + [char]0x7AE0                # "di 12 zhang"
  $zh3 = [string]([char]0x4F60) + [char]0x597D + ' abc 12'           # "ni hao abc 12"
  $samples = @($zh1, 'abc123', 'hello world', $zh2, $zh3)
  foreach ($s in $samples) {
    $r = ReadableChars $s
    "in   : [$s]"
    "read : [$r]"
    "ssml : $(Build-Ssml $r)"
    ''
  }
  "asciiOnly 'abc123' = $(Test-AsciiOnly 'abc123')"
  $zhMix = [string]([char]0x4E2D) + [char]0x6587
  "asciiOnly 'abc$zhMix' = $(Test-AsciiOnly ('abc' + $zhMix))"
  "switches digits=$script:EffReadDigits english=$script:EffReadEnglish"
  # punctuation: "ni, shi jie" with the full-width comma
  $zhPunct = [string]([char]0x4F60) + [char]0xFF0C + [char]0x4E16 + [char]0x754C
  $script:ReadPunctuation = $false
  "punct off : [$(ReadableChars $zhPunct)]"
  $script:ReadPunctuation = $true
  "punct on  : [$(ReadableChars $zhPunct)]"
  "punct ssml: $(Build-Ssml (ReadableChars $zhPunct))"
  $script:CharByChar = $true
  "punct char: $(Build-Ssml (ReadableChars $zhPunct))"
  $script:CharByChar = $false
  $script:ReadPunctuation = $false
  exit 0
}

Log "watcher started voice=$Voice rate=$Rate charByChar=$CharByChar digits=$script:EffReadDigits english=$script:EffReadEnglish punct=$ReadPunctuation beepRaw=$BeepOnRawCode vol=$Volume idle=${IdleMs}ms appFilter=$AppFilterMode [$($AppFilterList -join ',')]"

$buffer = ''; $since = $null; $lastAdd = $null; $fgProc = ''
$lastSweep = [DateTime]::UtcNow
$lastCfgCheck = [DateTime]::UtcNow

while ($true) {
  # hot-reload the config (the GUI writes it) - takes effect within ~1s, no restart needed
  if ((([DateTime]::UtcNow) - $lastCfgCheck).TotalSeconds -ge 1) {
    $lastCfgCheck = [DateTime]::UtcNow
    if (Test-Path -LiteralPath $ConfigFile) {
      $stamp = (Get-Item -LiteralPath $ConfigFile).LastWriteTimeUtc
      if ($stamp -ne $script:CfgStamp) {
        $script:CfgStamp = $stamp
        if (Import-Config) {
          Apply-VoiceRate
          Log "config reloaded: voice=$Voice rate=$Rate charByChar=$CharByChar digits=$script:EffReadDigits english=$script:EffReadEnglish punct=$ReadPunctuation beepRaw=$BeepOnRawCode vol=$Volume idle=${IdleMs}ms appFilter=$AppFilterMode [$($AppFilterList -join ',')]"
        }
      }
    }
  }

  if (Test-Path -LiteralPath $OffFile) {
    Pending | Remove-Item -Force -ErrorAction SilentlyContinue
    $buffer = ''; $since = $null; $lastAdd = $null
    Start-Sleep -Milliseconds 150
    continue
  }

  # periodic sweep: drop orphaned .tmp files older than 5 minutes
  if ((([DateTime]::UtcNow) - $lastSweep).TotalSeconds -gt 60) {
    $lastSweep = [DateTime]::UtcNow
    try {
      Get-ChildItem -LiteralPath $QueueDir -Filter *.tmp -File -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt (Get-Date).AddMinutes(-5) } | Remove-Item -Force -ErrorAction SilentlyContinue
    } catch { }
  }

  $files = Pending
  if ($files.Count -gt 0) {
    if (-not $since) { $since = [DateTime]::UtcNow; $fgProc = Get-ForegroundProcessName }
    foreach ($f in $files) {
      $t = ''
      try { $t = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 } catch {}
      Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
      if ($t -and $t[0] -eq $script:RawCodeMark) {
        $code = if ($t.Length -gt 1) { $t.Substring(1) } else { '' }
        $beepProc = Get-ForegroundProcessName
        if (-not $BeepOnRawCode) {
          Log ("silent (raw code) [" + $code + "]")
        } elseif (-not (App-Allowed $beepProc)) {
          Log ("skip beep (app filter '" + $AppFilterMode + "') proc=[" + $beepProc + "] code=[" + $code + "]")
        } else {
          Log ("beep (raw code) [" + $code + "]")
          Play-Beep
        }
        continue
      }
      if ($t) { $buffer += $t }
    }
    $lastAdd = [DateTime]::UtcNow
    if ($buffer -eq '') { $since = $null; $fgProc = '' }
  }

  if ($buffer -eq '') { Start-Sleep -Milliseconds 40; continue }

  $now = [DateTime]::UtcNow
  $quiet  = if ($lastAdd) { ($now - $lastAdd).TotalMilliseconds } else { 9999 }
  $waited = if ($since)   { ($now - $since).TotalMilliseconds }   else { 0 }

  # ASCII batches arrive one keypress at a time; widen the window so "abc123"
  # becomes one utterance instead of one SAPI call per character.
  $asciiOnly = Test-AsciiOnly $buffer
  $idle = $IdleMs
  $maxWait = $MaxWaitMs
  if ($asciiOnly) {
    $idle += 200
    if ($maxWait -lt 1200) { $maxWait = 1200 }
  }

  if ($quiet -ge $idle -or $waited -ge $maxWait) {
    $rawNow = $buffer
    $procNow = $fgProc
    $buffer = ''; $since = $null; $lastAdd = $null; $fgProc = ''
    $readable = ReadableChars $rawNow
    if (-not $readable) { continue }
    if (-not (App-Allowed $procNow)) {
      Log ("skip (app filter '$AppFilterMode') proc=[" + $procNow + "] text=[" + $readable + "]")
      continue
    }
    Speak-Now $readable $procNow
  } else {
    Start-Sleep -Milliseconds 20
  }
}
