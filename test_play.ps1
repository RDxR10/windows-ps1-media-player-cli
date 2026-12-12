[CmdletBinding()]
param(
    [switch]$Integration
)

$ErrorActionPreference = 'Stop'

$here = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($here)) { $here = (Get-Location).Path }
$ScriptPath = Join-Path $here 'play.ps1'

$script:Passed  = 0
$script:Failed  = 0
$script:Skipped = 0

function Say {
    param([string]$Text, [string]$Color = 'Gray')
    Microsoft.PowerShell.Utility\Write-Host $Text -ForegroundColor $Color
}

if (-not (Test-Path -LiteralPath $ScriptPath -PathType Leaf)) {
    Say "FAIL: target script not found: $ScriptPath" 'Red'
    exit 2
}
# ---------------------------------------------------------------------------
# Parse the target
# ---------------------------------------------------------------------------
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($ScriptPath, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count -gt 0) {
    Say "FAIL: PowerShell parser reported errors in play.ps1:" 'Red'
    foreach ($e in $parseErrors) { Say ("  Line {0}: {1}" -f $e.Extent.StartLineNumber, $e.Message) 'Red' }
    exit 2
}
$scriptText = [System.IO.File]::ReadAllText($ScriptPath)

$onWindows = ($PSVersionTable.PSEdition -eq 'Desktop') -or ($IsWindows -eq $true)

$functionAsts = @($ast.FindAll({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst]
}, $true))
$functionNames = @($functionAsts | ForEach-Object { $_.Name })

function Get-FunctionAst { param([string]$Name) $functionAsts | Where-Object { $_.Name -eq $Name } | Select-Object -First 1 }

$requiredFunctions = @(
    'Show-Notification', 'Remove-NotifyIcon', 'Get-MediaFiles', 'Test-NameMatch', 'Get-MediaKind',
    'Resolve-MediaPath', 'Start-VideoMode', 'Start-AudioMode', 'Invoke-DirectPlay',
    'Get-PlayablePath', 'Remove-TempAudio', 'Shuffle-Queue', 'Show-Queue', 'Open-Navigator',
    'Get-TrackDuration', 'Get-TrackPosition', 'Format-Time', 'Show-Progress', 'Set-PlayerVolume',
    'Play-Current', 'Stop-Current', 'Toggle-Pause', 'Update-KeyBuffer', 'Get-PriorityKey',
    'Seek-Relative', 'Toggle-Loop', 'Toggle-Repeat', 'Next-Track', 'Prev-Track',
    'Resume-IfWasPlaying', 'Search-And-Play', 'Exit-SearchMode', 'Start-EndOfQueueCountdown'
)
$missing = @($requiredFunctions | Where-Object { $functionNames -notcontains $_ })
if ($missing.Count -gt 0) {
    Say "FAIL: missing required functions: $($missing -join ', ')" 'Red'
    exit 2
}

# Embedded C# source ($mfSource here-string)
$csSource = $null
$mfAssign = $ast.FindAll({
    param($node)
    $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
    $node.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
    $node.Left.VariablePath.UserPath -eq 'mfSource'
}, $true) | Select-Object -First 1
if ($mfAssign -and $mfAssign.Right.Expression) { $csSource = [string]$mfAssign.Right.Expression.Value }
if ([string]::IsNullOrWhiteSpace($csSource)) {
    Say 'FAIL: could not extract the embedded C# source ($mfSource) from play.ps1' 'Red'
    exit 2
}

# Extension lists come straight from the script so the tests never drift from it.
foreach ($stmt in $ast.EndBlock.Statements) {
    if ($stmt -is [System.Management.Automation.Language.AssignmentStatementAst] -and
        $stmt.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
        @('AudioExt', 'VideoExt', 'AllExt') -contains $stmt.Left.VariablePath.UserPath) {
        . ([scriptblock]::Create($stmt.Extent.Text))
    }
}
if (-not $AudioExt -or -not $VideoExt -or -not $AllExt) {
    Say 'FAIL: $AudioExt / $VideoExt / $AllExt were not found in play.ps1' 'Red'
    exit 2
}

# Lift every function (including the ones nested inside Start-AudioMode).
foreach ($functionAst in $functionAsts) {
    . ([scriptblock]::Create($functionAst.Extent.Text))
}

# ---------------------------------------------------------------------------
# Test doubles
# ---------------------------------------------------------------------------
if ($onWindows) {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
}
else {
    Add-Type -TypeDefinition 'namespace System.Windows.Forms { public static class Application { public static void DoEvents() { } } }' -Language CSharp
}

$stubSource = @'
using System;
using System.Collections.Generic;

public static class NativeMfAudioEngine
{
    public static List<string> Calls = new List<string>();
    public static string OpenedPath = null;
    public static long DurationMs = 0;
    public static long PositionMs = 0;
    public static long LastSeekMs = -1;
    public static int State = 0;
    public static int Volume = 100;
    public static int FailNextOpens = 0;
    public static bool ThrowOnPause = false;

    public static void Reset()
    {
        Calls.Clear(); OpenedPath = null; DurationMs = 0; PositionMs = 0; LastSeekMs = -1;
        State = 0; Volume = 100; FailNextOpens = 0; ThrowOnPause = false;
    }
    public static void Open(string path)
    {
        Calls.Add("Open");
        if (FailNextOpens > 0) { FailNextOpens--; throw new InvalidOperationException("stub open failure"); }
        OpenedPath = path; State = 2;
    }
    public static void Play()  { Calls.Add("Play");  State = 2; }
    public static void Pause()
    {
        Calls.Add("Pause");
        if (ThrowOnPause) throw new InvalidOperationException("stub pause failure");
        State = 3;
    }
    public static void Stop()  { Calls.Add("Stop");  State = 1; }
    public static void Close() { Calls.Add("Close"); State = 0; }
    public static long GetDurationMilliseconds() { return DurationMs; }
    public static long GetPositionMilliseconds() { return PositionMs; }
    public static void SetPositionMilliseconds(long milliseconds) { Calls.Add("Seek"); LastSeekMs = milliseconds; PositionMs = milliseconds; }
    public static bool SetVolume(int percent) { Calls.Add("SetVolume"); Volume = Math.Max(0, Math.Min(100, percent)); return true; }
    public static int GetState() { return State; }
}

public class NativeMfPlayer
{
    public static List<string> Started = new List<string>();
    public static bool ThrowOnStart = false;
    public static void Start(string path)
    {
        if (ThrowOnStart) throw new InvalidOperationException("stub video failure");
        Started.Add(path);
    }
}
'@
$stubOk = $true
try { Add-Type -TypeDefinition $stubSource -Language CSharp }
catch { $stubOk = $false; $stubError = $_.Exception.Message }

# The REAL WavFloatConverter (pure C#, runs on any OS) lifted out of play.ps1.
$converterOk = $true
$converterError = ''
try {
    $idx = $csSource.IndexOf('public static class WavFloatConverter')
    if ($idx -lt 0) { throw 'WavFloatConverter class not found in the embedded C#' }
    $converterSrc = $converterSrc = "using System;`nusing System.Collections.Generic;`nusing System.IO;`nusing System.Text;`nusing System.Runtime.InteropServices;`n" + $csSource.Substring($idx)
    Add-Type -TypeDefinition $converterSrc -Language CSharp
}
catch { $converterOk = $false; $converterError = $_.Exception.Message }

# Mock host interaction ------------------------------------------------------
$script:HostLog = New-Object 'System.Collections.Generic.List[string]'
$script:ReadHostQueue = New-Object 'System.Collections.Generic.Queue[string]'
$script:Notifications = New-Object 'System.Collections.Generic.List[string]'
$script:AudioCalls = New-Object 'System.Collections.Generic.List[string]'

function Write-Host {
    [CmdletBinding()]
    param(
        [Parameter(Position = 0, ValueFromRemainingArguments = $true)][object[]]$Object,
        [object]$ForegroundColor, [object]$BackgroundColor, [switch]$NoNewline, [object]$Separator
    )
    [void]$script:HostLog.Add((($Object | ForEach-Object { "$_" }) -join ' '))
}

function Read-Host {
    param([string]$Prompt)
    if ($script:ReadHostQueue.Count -eq 0) { throw "Unexpected Read-Host call ('$Prompt'); no mocked response remains." }
    return $script:ReadHostQueue.Dequeue()
}

function Set-Responses { param([string[]]$Values) foreach ($v in $Values) { $script:ReadHostQueue.Enqueue($v) } }
function Test-Logged { param([string]$Pattern) return (@($script:HostLog | Where-Object { $_ -match $Pattern }).Count -gt 0) }

# Swappable implementations: wrappers are what the lifted functions call.
$script:Real = @{}
foreach ($n in 'Play-Current', 'Stop-Current', 'Update-KeyBuffer', 'Show-Notification', 'Start-AudioMode') {
    $script:Real[$n] = (Get-Item "Function:\$n").ScriptBlock
}
$script:Impl = @{}
function Play-Current       { & $script:Impl['Play-Current'] @args }
function Stop-Current       { & $script:Impl['Stop-Current'] @args }
function Update-KeyBuffer   { & $script:Impl['Update-KeyBuffer'] @args }
function Show-Notification  { & $script:Impl['Show-Notification'] @args }
function Start-AudioMode    { & $script:Impl['Start-AudioMode'] @args }
function Use-Real { param([string]$Name) $script:Impl[$Name] = $script:Real[$Name] }

function Reset-State {
    $global:Songs = @(); $global:Queue = @(); $global:Index = 0; $global:CursorIndex = 0
    $global:LastPlayedIndex = 0; $global:LoopMode = $false; $global:RepeatOne = $false
    $global:SearchMode = $false; $global:Paused = $false; $global:Alias = $null; $global:Volume = 100
    $global:SeekEnabled = $false; $global:ArrowSteps = 0; $global:PendingSeekMs = 0
    $global:LetterQueue = New-Object System.Collections.Queue
    $global:PreSearchQueue = $null; $global:PreSearchIndex = 0; $global:PreSearchFile = $null
    $global:TempAudioDir = Join-Path $script:Tmp 'tempaudio'; $global:TempAudioFile = $null
    $global:AudioHasPlayed = $false; $global:WaitingForLoop = $false; $global:Running = $true
    $global:QueueOpen = $false; $global:AudioDirectFile = $null; $global:AudioSearchArg = $null
    $global:NotifyIcon = $null
    $global:MockLastStartedFile = $null; $global:MockStopCalled = $false
    $script:MediaDir = $script:Tmp
    $script:HostLog.Clear(); $script:ReadHostQueue.Clear(); $script:Notifications.Clear(); $script:AudioCalls.Clear()
    if ($stubOk) { [NativeMfAudioEngine]::Reset(); [NativeMfPlayer]::Started.Clear(); [NativeMfPlayer]::ThrowOnStart = $false }

    $script:Impl['Play-Current']      = { $global:MockLastStartedFile = $global:Queue[$global:Index] }
    $script:Impl['Stop-Current']      = { $global:MockStopCalled = $true }
    $script:Impl['Update-KeyBuffer']  = { }
    $script:Impl['Show-Notification'] = { param($t, $x) [void]$script:Notifications.Add("$t|$x") }
    $script:Impl['Start-AudioMode']   = $script:Real['Start-AudioMode']
}

# ---------------------------------------------------------------------------
# Harness
# ---------------------------------------------------------------------------
$script:Tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("test_play_" + [guid]::NewGuid().ToString('N'))
[void][System.IO.Directory]::CreateDirectory($script:Tmp)

function Register-Result {
    param([string]$Status, [string]$Name, [string]$Message = '')
    switch ($Status) {
        'PASS' { $script:Passed++;  Say "PASS: $Name" 'Green' }
        'SKIP' { $script:Skipped++; Say "SKIP: $Name  ($Message)" 'Yellow' }
        default {
            $script:Failed++
            Say "FAIL: $Name" 'Red'
            if ($Message) { Say ("      " + $Message) 'DarkRed' }
        }
    }
}

function Test-Case {
    param([string]$Name, [scriptblock]$Test)
    try {
        Reset-State
        & $Test
        Register-Result 'PASS' $Name
    }
    catch { Register-Result 'FAIL' $Name $_.Exception.Message }
}

function Skip-Case { param([string]$Name, [string]$Reason) Register-Result 'SKIP' $Name $Reason }

function Assert-True  { param($Condition, [string]$Message = 'Expected true')  if (-not $Condition) { throw $Message } }
function Assert-False { param($Condition, [string]$Message = 'Expected false') if ($Condition)      { throw $Message } }
function Assert-Equal {
    param($Expected, $Actual, [string]$Message = 'Values differ')
    if ($Expected -ne $Actual) { throw ("{0}. Expected [{1}], actual [{2}]" -f $Message, $Expected, $Actual) }
}
function Assert-SequenceEqual {
    param([object[]]$Expected, [object[]]$Actual, [string]$Message = 'Sequences differ')
    if (@($Expected).Count -ne @($Actual).Count) {
        throw ("{0}. Expected count {1}, actual {2}" -f $Message, @($Expected).Count, @($Actual).Count)
    }
    for ($i = 0; $i -lt @($Expected).Count; $i++) {
        if ($Expected[$i] -ne $Actual[$i]) {
            throw ("{0} at index {1}: expected [{2}], actual [{3}]" -f $Message, $i, $Expected[$i], $Actual[$i])
        }
    }
}
function Assert-Logged    { param([string]$Pattern) if (-not (Test-Logged $Pattern)) { throw "Expected output matching '$Pattern'. Output was: $($script:HostLog -join ' | ')" } }
function Assert-NotLogged { param([string]$Pattern) if (Test-Logged $Pattern)      { throw "Unexpected output matching '$Pattern'" } }
function Assert-Bytes {
    param([byte[]]$Expected, [byte[]]$Actual, [string]$Message = 'Byte content differs')
    if ([Convert]::ToBase64String($Expected) -ne [Convert]::ToBase64String($Actual)) { throw $Message }
}

# File builders --------------------------------------------------------------
function Add-Le16 { param($List, [int]$Value)  $List.AddRange([System.BitConverter]::GetBytes([uint16]$Value)) }
function Add-Le32 { param($List, [long]$Value) $List.AddRange([System.BitConverter]::GetBytes([uint32]$Value)) }
function Add-Ascii { param($List, [string]$Text) $List.AddRange([System.Text.Encoding]::ASCII.GetBytes($Text)) }
function New-Junk { param($List, [int]$Count) for ($i = 0; $i -lt $Count; $i++) { $List.Add([byte](0x20 + ($i % 40))) } }

function New-WavFile {
    param(
        [string]$Path,
        [ValidateSet('pcm16', 'float32', 'float64', 'float32ext')][string]$Kind = 'pcm16',
        [double[]]$Samples = @(0.0, 0.5, -0.5, 1.0),
        [int]$Rate = 8000, [int]$Channels = 1, [int]$JunkPrefix = 0, [int]$RiffSizeDelta = 0
    )
    $bits = switch ($Kind) { 'pcm16' { 16 } 'float64' { 64 } default { 32 } }
    $bytesPer = $bits / 8
    $data = New-Object 'System.Collections.Generic.List[byte]'
    foreach ($s in $Samples) {
        switch ($Kind) {
            'pcm16'   { $data.AddRange([System.BitConverter]::GetBytes([int16][Math]::Round($s * 32767))) }
            'float64' { $data.AddRange([System.BitConverter]::GetBytes([double]$s)) }
            default   { $data.AddRange([System.BitConverter]::GetBytes([single]$s)) }
        }
    }
    $fmtSize = if ($Kind -eq 'float32ext') { 40 } else { 16 }
    $tag = switch ($Kind) { 'pcm16' { 1 } 'float32ext' { 0xFFFE } default { 3 } }

    $f = New-Object 'System.Collections.Generic.List[byte]'
    New-Junk $f $JunkPrefix
    Add-Ascii $f 'RIFF'
    Add-Le32 $f (4 + 8 + $fmtSize + 8 + $data.Count + $RiffSizeDelta)
    Add-Ascii $f 'WAVE'
    Add-Ascii $f 'fmt '
    Add-Le32 $f $fmtSize
    Add-Le16 $f $tag
    Add-Le16 $f $Channels
    Add-Le32 $f $Rate
    Add-Le32 $f ($Rate * $Channels * $bytesPer)
    Add-Le16 $f ($Channels * $bytesPer)
    Add-Le16 $f $bits
    if ($Kind -eq 'float32ext') {
        Add-Le16 $f 22
        Add-Le16 $f $bits
        Add-Le32 $f 4
        $f.AddRange([byte[]](0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71))
    }
    Add-Ascii $f 'data'
    Add-Le32 $f $data.Count
    $f.AddRange($data.ToArray())
    [System.IO.File]::WriteAllBytes($Path, $f.ToArray())
}

# MPEG-1 Layer III, 128 kbps, 44.1 kHz -> every frame is exactly 417 bytes.
function New-Mp3File {
    param([string]$Path, [int]$Frames = 5, [int]$JunkPrefix = 0, [int]$Id3Size = -1, [switch]$FakeSyncInJunk)
    $f = New-Object 'System.Collections.Generic.List[byte]'
    if ($Id3Size -ge 0) {
        Add-Ascii $f 'ID3'
        $f.AddRange([byte[]](3, 0, 0))
        #$f.AddRange([byte[]](($Id3Size -shr 21) -band 0x7F, ($Id3Size -shr 14) -band 0x7F, ($Id3Size -shr 7) -band 0x7F, $Id3Size -band 0x7F))
		$b1 = [byte](($Id3Size -shr 21) -band 0x7F)
		$b2 = [byte](($Id3Size -shr 14) -band 0x7F)
		$b3 = [byte](($Id3Size -shr  7) -band 0x7F)
		$b4 = [byte]( $Id3Size          -band 0x7F)
		$f.AddRange([byte[]]@($b1, $b2, $b3, $b4))
        for ($i = 0; $i -lt $Id3Size; $i++) { $f.Add(0) }
    }
    if ($FakeSyncInJunk) {
        New-Junk $f 20
        $f.AddRange([byte[]](0xFF, 0xFB, 0x90, 0x00))
        for ($i = 0; $i -lt 30; $i++) { $f.Add(0) }
    }
    New-Junk $f $JunkPrefix
    for ($n = 0; $n -lt $Frames; $n++) {
        $frame = New-Object byte[] 417
        $frame[0] = 0xFF; $frame[1] = 0xFB; $frame[2] = 0x90; $frame[3] = 0x00
        $f.AddRange($frame)
    }
    [System.IO.File]::WriteAllBytes($Path, $f.ToArray())
}

function Read-All { param([string]$Path) return , [System.IO.File]::ReadAllBytes($Path) }
function New-Fixture {
    param([string]$Name)
    $dir = Join-Path $script:Tmp $Name
    if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
    [void][System.IO.Directory]::CreateDirectory($dir)
    return $dir
}
function Touch { param([string]$Path) [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $Path)); [System.IO.File]::WriteAllBytes($Path, [byte[]](0)) }

try {

# ===========================================================================
# 1. Structure and source hygiene
# ===========================================================================
Say ''
Say '== Structure ==' 'Cyan'

Test-Case 'Target script parses without syntax errors' {
    Assert-Equal 0 $parseErrors.Count
}
Test-Case 'Required functions are present' {
    foreach ($n in $requiredFunctions) { Assert-True ($functionNames -contains $n) "Missing function: $n" }
}
Test-Case 'Test doubles compiled (stub engine/player)' {
    Assert-True $stubOk "Stub compile failed: $stubError"
}
Test-Case 'Param block accepts the media name as remaining arguments' {
    $p = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'MediaArgs' }
    Assert-True ($null -ne $p) 'No $MediaArgs parameter'
    $attr = $p.Attributes | Where-Object { $_.TypeName.Name -eq 'Parameter' } | Select-Object -First 1
    $named = $attr.NamedArguments | Where-Object { $_.ArgumentName -eq 'ValueFromRemainingArguments' }
    Assert-True ($null -ne $named) 'ValueFromRemainingArguments missing (unquoted names with spaces would break)'
}
# ===========================================================================
# 2. Pure helpers: matching, classification, discovery, path resolution
# ===========================================================================
Say ''
Say '== Matching, discovery and path resolution ==' 'Cyan'

Test-Case 'Test-NameMatch: case-insensitive partial match on the file name' {
    Assert-True (Test-NameMatch 'C:\Media\Blue Sky.mp3' 'blue')
    Assert-True (Test-NameMatch 'C:\Media\Blue Sky.mp3' 'SKY.MP')
    Assert-False (Test-NameMatch 'C:\Media\Blue Sky.mp3' 'night')
}
Test-Case 'Test-NameMatch: [ ] * ? are matched literally, not as wildcards' {
    Assert-True (Test-NameMatch 'C:\Media\Clip [live].mp4' '[live]')
    Assert-False (Test-NameMatch 'C:\Media\Clip live.mp4' '[live]') 'bracket text matched as a character class'
    Assert-False (Test-NameMatch 'C:\Media\Blue Sky.mp3' '*') '* must not match everything'
    Assert-False (Test-NameMatch 'C:\Media\Blue Sky.mp3' '?')
    Assert-True (Test-NameMatch 'C:\Media\what?.mp3' 'what?')
}
Test-Case 'Test-NameMatch: only the file name is searched, not the folder' {
    Assert-False (Test-NameMatch 'C:\Rock Hits\Song.mp3' 'rock')
}
Test-Case 'Get-MediaKind: audio, video, uppercase and unknown extensions' {
    foreach ($e in '.mp3', '.wav', '.flac', '.m4a', '.aac', '.wma') { Assert-Equal 'audio' (Get-MediaKind "x$e") $e }
    foreach ($e in '.mp4', '.mkv', '.avi', '.mov', '.wmv', '.m4v') { Assert-Equal 'video' (Get-MediaKind "x$e") $e }
    Assert-Equal 'audio' (Get-MediaKind 'LOUD.MP3')
    Assert-Equal 'video' (Get-MediaKind 'clip.MKV')
    Assert-Equal 'video' (Get-MediaKind 'mystery.xyz') 'unknown types go to the GUI player'
    Assert-Equal 'video' (Get-MediaKind 'noextension')
}
Test-Case 'Extension lists are disjoint and AllExt is their union' {
    foreach ($e in $AudioExt) { Assert-False ($VideoExt -contains $e) "$e is in both lists" }
    Assert-Equal ($AudioExt.Count + $VideoExt.Count) $AllExt.Count
    foreach ($e in ($AudioExt + $VideoExt)) { Assert-True ($e.StartsWith('.') -and $e -ceq $e.ToLowerInvariant()) "bad extension entry: $e" }
}
Test-Case 'AIFC: .aifc is included in audio discovery' {
    Assert-True ($AudioExt -contains '.aifc') '.aifc is missing from $AudioExt'
}
Test-Case 'AIFC: Play-Current routes .aifc to DirectPCM OpenAiff' {
    $playCurrentAst = Get-FunctionAst 'Play-Current'
    Assert-True ($null -ne $playCurrentAst) 'Play-Current function not found'
    $playCurrentText = $playCurrentAst.Extent.Text
    Assert-True ($playCurrentText -match '(?i)\.aifc') '.aifc extension is not checked in Play-Current'
    Assert-True ($playCurrentText -match '(?i)\[DirectPcmAudioEngine\]::OpenAiff\s*\(') 'Play-Current does not call DirectPcmAudioEngine.OpenAiff'
    Assert-True ($playCurrentText -match '(?i)\.aifc') 'AIFC extension check missing'
    Assert-True ($playCurrentText -match '(?i)\.aiff?c?') 'AIFF/AIFC extension routing is missing'
}
Test-Case 'Opus: .opus is classified as audio' {
    Assert-Equal 'audio' (Get-MediaKind 'sample.opus') '.opus'
}
Test-Case 'Opus: .opus is included in audio discovery' {
    Assert-True ($AudioExt -contains '.opus') '.opus is missing from $AudioExt'
}
Test-Case 'Opus: Play-Current routes .opus through OpenOpus' {
    $playCurrentAst = Get-FunctionAst 'Play-Current'
    Assert-True ($null -ne $playCurrentAst) 'Play-Current function not found'
    $playCurrentText = $playCurrentAst.Extent.Text
    Assert-True ($playCurrentText -match '(?is)if\s*\(\s*\$ext\s*-eq\s*''\.opus''\s*\).*?\[DirectPcmAudioEngine\]::OpenOpus\s*\(\s*\$file\s*\)') '.opus is not routed to DirectPcmAudioEngine.OpenOpus'
}
Test-Case 'Opus: .ogg detects OpusHead and uses the Opus decoder' {
    $playCurrentAst = Get-FunctionAst 'Play-Current'
    $playCurrentText = $playCurrentAst.Extent.Text
    Assert-True ($playCurrentText -match '(?is)IsOggOpus\s*\(\s*\$file\s*\).*?OpenOpus\s*\(\s*\$file\s*\)') '.ogg Opus detection/routing is missing'
}
Test-Case 'Opus: decoder includes channel mapping and supported 1–8 channel handling' {
    Assert-True ($csSource -match 'only 1 to 8 Opus (?:surround )?channels') '1–8 channel validation is missing'
    Assert-True ($csSource -match 'VorbisToWave\(ch\)') 'Vorbis-to-WAVE channel reordering is missing'
    Assert-True ($csSource -match 'WaveMask\(ch\)') 'WAVE channel mask assignment is missing'
}

Test-Case 'Opus: embedded decoder implements Ambisonics mapping families 2 and 3 (RFC 8486)' {
    Assert-True ($csSource -match 'AmbisonicsLayout\(') 'AmbisonicsLayout helper is missing'
    Assert-True ($csSource -match 'DownmixAmbisonicsToStereo\(') 'DownmixAmbisonicsToStereo helper is missing'
    Assert-True ($csSource -match 'family\s*==\s*2') 'mapping family 2 handling is missing'
    Assert-True ($csSource -match 'family\s*==\s*3') 'mapping family 3 (demixing matrix) handling is missing'
}
Test-Case 'Opus: Ambisonics channel counts are validated against the RFC 8486 list (order 0-14, optional stereo)' {
    Assert-True ($csSource -match 'n\s*<=\s*14') 'Ambisonic order loop (0..14) is missing'
    Assert-True ($csSource -match 'count\s*\+\s*2') 'non-diegetic stereo (+2 channels) handling is missing'
    Assert-True ($csSource -match 'invalid Opus Ambisonics channel count') 'explicit Ambisonics channel-count error is missing'
}
Test-Case 'Opus: Ambisonic stereo downmix uses the RFC 8486 coefficients' {
    $m = [regex]::Match($csSource, 'private static byte\[\] DownmixAmbisonicsToStereo\([^)]*\)\s*\{[\s\S]*?\n    \}')
    Assert-True $m.Success 'DownmixAmbisonicsToStereo was not found'
    Assert-True ($m.Value -match '0\.25f') 'the 0.25 coefficient (Figure 6) is missing'
    Assert-True ($m.Value -match '0\.5f') 'the 0.5 coefficient (Figures 5 and 6) is missing'
}
Test-Case 'Opus: unsupported mapping families are rejected explicitly instead of being guessed' {
    Assert-True ($csSource -match 'family\s*==\s*255') 'family 255 (discrete channels, no speaker layout) is not handled explicitly'
    Assert-True ($csSource -match 'unsupported Opus channel mapping family') 'unknown-family error is missing'
}
Test-Case 'Opus: the stereo fallback downmix assumes WAVE order when no channel mask is given' {
    Assert-True ($csSource -match 'else\s+if\s*\(mask\s*==\s*0\)\s*\{\s*mask\s*=\s*WaveMask\(ch\)') 'the mask == 0 fallback to WAVE order is missing from the configurable DownmixToStereo'
}
Test-Case 'Opus: only the streams that feed the stereo downmix are decoded for Ambisonics' {
    Assert-True ($csSource -match 'need\[') 'per-stream "needed" selection is missing'
    Assert-True ($csSource -match 'if \(!need\[i\]\) continue;') 'unneeded streams are not skipped'
}

# ---- Opus downmix gain parameters (-OpusCenterGain, -OpusSurroundGain, -OpusBackCenterGain, -OpusLfeGain, -OpusDownmixGain) ----
$opusGainParams = @(
    @{ Param = 'OpusCenterGain';     Field = 'DownmixCenterGain';     Default = 0.707; Min = 0.0; Max = 2.0 },
    @{ Param = 'OpusSurroundGain';   Field = 'DownmixSurroundGain';   Default = 0.707; Min = 0.0; Max = 2.0 },
    @{ Param = 'OpusBackCenterGain'; Field = 'DownmixBackCenterGain'; Default = 0.5;   Min = 0.0; Max = 2.0 },
    @{ Param = 'OpusLfeGain';        Field = 'DownmixLfeGain';        Default = 0.0;   Min = 0.0; Max = 2.0 },
    @{ Param = 'OpusDownmixGain';    Field = 'DownmixOutputGain';     Default = 0.45;  Min = 0.0; Max = 1.0 }
)
foreach ($gainCase in $opusGainParams) {
    $gc = $gainCase
    Test-Case "Opus gain: -$($gc.Param) is a [double] parameter, default $($gc.Default), range $($gc.Min) to $($gc.Max)" {
        Assert-True ($null -ne $ast.ParamBlock) 'the script has no param block'
        $p = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq $gc.Param } | Select-Object -First 1
        Assert-True ($null -ne $p) "-$($gc.Param) is missing from the param block"
        Assert-True ($p.StaticType -eq [double]) "-$($gc.Param) is typed $($p.StaticType), expected [double]"
        Assert-True ($null -ne $p.DefaultValue) "-$($gc.Param) has no default value"
        $default = [double]$p.DefaultValue.Value
        Assert-True ([Math]::Abs($default - $gc.Default) -lt 1e-9) "-$($gc.Param) defaults to $default, expected $($gc.Default)"
        $vr = $p.Attributes | Where-Object { $_.TypeName.Name -eq 'ValidateRange' } | Select-Object -First 1
        Assert-True ($null -ne $vr) "-$($gc.Param) has no [ValidateRange]"
        $min = [double]$vr.PositionalArguments[0].Value; $max = [double]$vr.PositionalArguments[1].Value
        Assert-True ($min -eq $gc.Min -and $max -eq $gc.Max) "-$($gc.Param) allows $min to $max, expected $($gc.Min) to $($gc.Max)"
    }
    Test-Case "Opus gain: -$($gc.Param) is copied into $($gc.Field) and nothing else" {
        $own = '\[OpusMftDecoder\]::' + $gc.Field + '\s*=\s*\[single\]\$' + $gc.Param + '\b'
        Assert-True ($scriptText -match $own) "-$($gc.Param) is not assigned to [OpusMftDecoder]::$($gc.Field)"
        # no other field may receive this parameter, and this field may not receive another parameter
        $count = [regex]::Matches($scriptText, '\[OpusMftDecoder\]::Downmix\w+\s*=\s*\[single\]\$' + $gc.Param + '\b').Count
        Assert-True ($count -eq 1) "-$($gc.Param) is assigned $count times (expected once)"
        $fieldCount = [regex]::Matches($scriptText, '\[OpusMftDecoder\]::' + $gc.Field + '\s*=').Count
        Assert-True ($fieldCount -eq 1) "$($gc.Field) is assigned $fieldCount times (expected once)"
    }
    Test-Case "Opus gain: $($gc.Field) starts at the same default as -$($gc.Param) in the C#" {
        $m = [regex]::Match($csSource, 'public static float ' + $gc.Field + '\s*=\s*([0-9.]+)f\s*;')
        Assert-True $m.Success "public static float $($gc.Field) was not found"
        $cs = [double]::Parse($m.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture)
        Assert-True ([Math]::Abs($cs - $gc.Default) -lt 1e-6) "$($gc.Field) starts at $cs but -$($gc.Param) defaults to $($gc.Default)"
    }
}
# OggPCM: container routing, channel-map interpretation and WAVE output layout.
Test-Case 'Vorbis: multichannel mapping type 0 is reordered into WAVE speaker order' {
    Assert-True ($csSource -match 'Decode\(string inPath, out byte\[\] pcm, out int outputChannels, out int outputRate, out int outputMask\)') 'Vorbis Decode does not return a speaker mask'
    Assert-True ($csSource -match 'TryGetWaveOrder\(int ch, out int\[\] outputToInput, out int mask\)') 'Vorbis 1-8 channel mapping helper is missing'
    Assert-True ($csSource -match 'channels < 1 \|\| channels > 8') 'Vorbis channel-count validation does not allow 1-8 channels'
    Assert-True ($csSource -match 'int c = outputToInput\[outCh\]') 'Vorbis PCM interleaving does not reorder decoded channels'
    Assert-True ($csSource -match 'OpenPcm\(data, ch, hz, 16, mask\)') 'Vorbis speaker mask is not passed to DirectPCM'
    foreach ($mask in '0x0007', '0x0033', '0x0037', '0x003F', '0x070F', '0x063F') {
        Assert-True ($csSource.Contains($mask)) "Vorbis WAVE speaker mask $mask is missing"
    }
}

Test-Case 'OggPCM: .ogg and .oga are audio extensions' {
    foreach ($e in '.ogg', '.oga') {
        Assert-True ($AudioExt -contains $e) "$e is missing from `$AudioExt"
        Assert-Equal 'audio' (Get-MediaKind "sample$e") "$e must be classified as audio"
    }
}
Test-Case 'OggPCM: .ogg and .oga are probed before generic Ogg handling' {
    $playCurrentAst = Get-FunctionAst 'Play-Current'
    Assert-True ($null -ne $playCurrentAst) 'Play-Current function not found'
    $playCurrentText = $playCurrentAst.Extent.Text
    Assert-True ($playCurrentText -match '(?is)\(\s*\$ext\s*-eq\s*''\.ogg''\s*-or\s*\$ext\s*-eq\s*''\.oga''\s*\).*?IsOggPcm\s*\(\s*\$file\s*\).*?OpenOggPcm\s*\(\s*\$file\s*\)') 'OggPCM detection/OpenOggPcm routing is missing'
}
Test-Case 'OggPCM: decoder builds speaker output from mapping and conversion headers' {
    Assert-True ($csSource -match 'Decode\(string path, out byte\[\] pcm, out int channels, out int rate, out int channelMask\)') 'Decode does not return channelMask'
    Assert-True ($csSource -match 'TryBuildOutputMatrix\(extra, ch, out channelMatrix, out outputChannels, out channelMask, out mappingError\)') 'decoder does not resolve mapping alternatives into an output matrix'
    Assert-True ($csSource -match 'mixed\s*\+=\s*inputFrame\[inputChannel\]\s*\*\s*channelMatrix\[outputChannel, inputChannel\]') 'decoded frames are not routed/mixed through the selected channel matrix'
    Assert-True ($csSource -match 'OpenPcm\(data, ch, hz, 16, channelMask\)') 'speaker mask is not passed to DirectPCM'
}
Test-Case 'OggPCM: logical channel types map to the expected WAVE speaker bits' {
    $expected = @{
        '0x00000000' = '0x0001' # front left
        '0x00000001' = '0x0002' # front right
        '0x00000100' = '0x0004' # center
        '0x00000200' = '0x0008' # LFE
        '0x00000300' = '0x0010' # back left
        '0x00000301' = '0x0020' # back right
        '0x00000500' = '0x0100' # back center
        '0x00000600' = '0x0200' # side left
        '0x00000601' = '0x0400' # side right
        '0x0000030A' = '0x0010' # back stereo left
        '0x0000030B' = '0x0020' # back stereo right
    }
    foreach ($entry in $expected.GetEnumerator()) {
        $pattern = 'case\s+' + [regex]::Escape($entry.Key) + ':\s*bit\s*=\s*' + [regex]::Escape($entry.Value)
        Assert-True ($csSource -match $pattern) "logical channel $($entry.Key) does not map to WAVE bit $($entry.Value)"
    }
}
Test-Case 'OggPCM: default 5.1, 6.1 and 7.1 layouts use correct speaker masks' {
    $speakerHelper = [regex]::Match($csSource, '(?s)private static bool TryBuildDefaultSpeakerOrder\(.*?\n    }').Value
    Assert-True ($speakerHelper) 'TryBuildDefaultSpeakerOrder helper is missing'
    foreach ($token in 'case 6:', 'case 7:', 'case 8:', '0x0000030A', '0x0000030B', '0x00000600', '0x00000601', '0x00000500') {
        Assert-True ($speakerHelper.Contains($token)) "default channel layout is missing $token"
    }
    $orderHelper = [regex]::Match($csSource, '(?s)private static bool BuildSpeakerOrder\(.*?\n    }').Value
    foreach ($mask in '0x0010', '0x0020', '0x0100', '0x0200', '0x0400') {
        Assert-True ($orderHelper.Contains($mask)) "WAVE speaker ordering is missing mask bit $mask"
    }
}
Test-Case 'OggPCM: default Ambisonics layouts render to stereo and undefined layouts are not played blindly' {
    Assert-True ($csSource -match 'inputChannels == 3 \|\| inputChannels == 4') 'default 3/4-channel Ambisonics layouts are not recognized'
    Assert-True ($csSource -match 'matrix\[0, 0\] = 1\.0; matrix\[1, 0\] = 1\.0') 'Ambisonics W component is not routed to both stereo channels'
    Assert-True ($csSource -match 'matrix\[0, 2\] = q;\s*matrix\[1, 2\] = -q') 'Ambisonics Y component is not decoded with opposite stereo polarity'
    Assert-True ($csSource -match 'no supported default speaker layout for') 'undefined default channel counts are not rejected'
}

Test-Case 'OggPCM: conversion headers apply signed 16.16 many-to-many mixing coefficients' {
    Assert-True ($csSource -match 'id == 0 \? 8 : \(id == 1 \? 12 : 0\)') 'mapping/conversion entry sizes are not distinguished'
    Assert-True ($csSource -match 'unchecked\(\(int\)BinaryRead\.BE32\(h, o \+ 8\)\) / 65536\.0') 'signed 16.16 conversion coefficients are not decoded'
    Assert-True ($csSource -match 'row\[\(int\)physical\] \+= coefficient') 'many-to-one channel contributions are not accumulated'
    Assert-True ($csSource -match 'TryBuildOutputMatrix\(') 'conversion-header selection is missing'
    Assert-True ($csSource -match 'none of its mapping alternatives can be rendered') 'unsupported mapping alternatives are not rejected explicitly'
}
Test-Case 'OggPCM: WAVE channel mask is passed into the DirectPCM engine' {
    Assert-True ($csSource -match 'Decode\(path, out data, out ch, out hz, out channelMask\)') 'OpenOggPcm does not receive the decoder channel mask'
    Assert-True ($csSource -match 'OpenPcm\(data, ch, hz, 16, channelMask\)') 'OpenOggPcm does not pass the mask to OpenPcm'
}

Test-Case 'Opus gain: the parameters are applied after the C# is compiled and before any playback' {
    $compile = $scriptText.IndexOf('Add-Type -TypeDefinition $mfSource')
    $first = $scriptText.IndexOf('[OpusMftDecoder]::DownmixCenterGain')
    Assert-True ($compile -ge 0) 'the embedded C# compile call was not found'
    Assert-True ($first -gt $compile) 'the gain assignments come before the C# is compiled'
}
Test-Case 'Opus gain: the stereo fallback passes center, surround, back-centre, LFE and output gain in that order' {
    $pattern = 'DownmixToStereo\(\s*data\s*,\s*ch\s*,\s*mask\s*,\s*OpusMftDecoder\.DownmixCenterGain\s*,\s*OpusMftDecoder\.DownmixSurroundGain\s*,\s*OpusMftDecoder\.DownmixBackCenterGain\s*,\s*OpusMftDecoder\.DownmixLfeGain\s*,\s*OpusMftDecoder\.DownmixOutputGain\s*\)'
    Assert-True ($csSource -match $pattern) 'OpenOpus does not pass the five configurable gains to DownmixToStereo in the order (center, surround, back-centre, LFE, output)'
}
Test-Case 'Opus gain: the three-argument DownmixToStereo keeps the documented default mix' {
    Assert-True ($csSource -match 'DownmixToStereo\(pcm,\s*ch,\s*mask,\s*0\.707f,\s*0\.707f,\s*0\.5f,\s*0\.0f,\s*0\.45f\)') 'the three-argument overload no longer maps to the default gains (0.707, 0.707, 0.5, 0, 0.45)'
}
Test-Case 'Opus gain: the C# rejects NaN, infinity and out-of-range gains' {
    Assert-True ($csSource -match 'float\.IsNaN\(centerGain\)') 'center gain is not checked for NaN'
    foreach ($n in 'centerGain', 'surroundGain', 'backCenterGain', 'lfeGain', 'outputGain') {
        Assert-True ($csSource -match "float\.IsInfinity\($n\)") "$n is not checked for infinity"
    }
    Assert-True ($csSource -match 'outputGain\s*>\s*1') 'output gain is not limited to 1.0'
    Assert-True ($csSource -match 'lfeGain\s*>\s*2') 'LFE gain is not limited to 2.0'
}
Test-Case 'Opus gain: invalid values are rejected before playback' {
    $hostExe = (Get-Process -Id $PID).Path

    $bad = @(
        '-OpusCenterGain:2.5'
        '-OpusCenterGain:-0.1'
        '-OpusSurroundGain:2.01'
        '-OpusBackCenterGain:3'
        '-OpusLfeGain:-1'
        '-OpusDownmixGain:1.5'
        '-OpusDownmixGain:-0.2'
        '-OpusCenterGain:loud'
    )

    foreach ($arg in $bad) {
        $name = ($arg -split ':', 2)[0].TrimStart('-')
        $stdoutFile = [IO.Path]::GetTempFileName()
        $stderrFile = [IO.Path]::GetTempFileName()

        try {
            $process = Start-Process -FilePath $hostExe `
                -ArgumentList @(
                    '-NoProfile',
                    '-File',
                    "`"$ScriptPath`"",
                    $arg
                ) `
                -Wait -PassThru -NoNewWindow `
                -RedirectStandardOutput $stdoutFile `
                -RedirectStandardError $stderrFile `
                -ErrorAction Stop

            $out = (Get-Content $stdoutFile -Raw -ErrorAction SilentlyContinue) +
                   (Get-Content $stderrFile -Raw -ErrorAction SilentlyContinue)

            Assert-True ($process.ExitCode -ne 0) `
                "$arg was accepted (exit code 0)"

            Assert-True ($out -match [regex]::Escape($name)) `
                "$arg was rejected, but the message does not name -${name}: $out"
        }
        finally {
            Remove-Item $stdoutFile, $stderrFile -Force -ErrorAction SilentlyContinue
        }
    }
}
Test-Case 'AIFC: embedded decoder contains the supported compression identifiers' {
    foreach ($code in 'NONE', 'twos', 'sowt', 'raw ', 'in24', 'in32', 'fl32', 'FL32', 'fl64', 'FL64', 'ulaw', 'ULAW', 'alaw', 'ALAW', 'ima4') {
        Assert-True ($csSource.Contains($code)) "missing compression identifier: '$code'"
    }
}
Test-Case 'AIFC: decoder validates FORM, COMM and SSND chunks' {
    foreach ($token in 'FORM', 'COMM', 'SSND', 'FVER') {
        Assert-True ($csSource.Contains($token)) "missing container handling token: $token"
    }
}
Test-Case 'Get-MediaFiles: finds files by extension, recursively and case-insensitively' {
    $d = New-Fixture 'media1'
    foreach ($f in 'a.mp3', 'B.WAV', 'c.flac', 'd.mp4', 'e.txt', 'sub\f.m4a', 'sub\deeper\g.MKV') { Touch (Join-Path $d $f) }
    $script:MediaDir = $d
    $audio = @(Get-MediaFiles $AudioExt | ForEach-Object { Split-Path $_ -Leaf } | Sort-Object)
    Assert-SequenceEqual @('a.mp3', 'B.WAV', 'c.flac', 'f.m4a') @($audio | Sort-Object)
    Assert-Equal 4 $audio.Count 'audio count'
    Assert-Equal 2 @(Get-MediaFiles $VideoExt).Count 'video count'
    Assert-Equal 6 @(Get-MediaFiles $AllExt).Count 'all count'
}
Test-Case 'Get-MediaFiles: directories named like media files are excluded' {
    $d = New-Fixture 'media2'
    [void][System.IO.Directory]::CreateDirectory((Join-Path $d 'folder.mp3'))
    Touch (Join-Path $d 'real.mp3')
    $script:MediaDir = $d
    $r = @(Get-MediaFiles $AudioExt)
    Assert-Equal 1 $r.Count
    Assert-Equal 'real.mp3' (Split-Path $r[0] -Leaf)
}
Test-Case 'Get-MediaFiles: works in folders whose names contain wildcard characters' {
    $d = New-Fixture 'media [wild] (x)'
    Touch (Join-Path $d 'song.mp3')
    Touch (Join-Path $d 'sub [1]\other.flac')
    $script:MediaDir = $d
    Assert-Equal 2 @(Get-MediaFiles $AudioExt).Count
}
Test-Case 'Get-MediaFiles: empty folder gives an empty array' {
    $d = New-Fixture 'media4'
    $script:MediaDir = $d
    Assert-Equal 0 @(Get-MediaFiles $AllExt).Count
}

$rf = New-Fixture 'resolve'
foreach ($f in 'Blue Sky.mp3', 'Night Drive.mp3', 'Night Moves.flac', 'Clip [live].mp4', 'Clip live.mp4', 'notes.txt', 'sub\Rain.wav') { Touch (Join-Path $rf $f) }

Test-Case 'Resolve-MediaPath: full path is returned as-is' {
    $script:MediaDir = $rf
    $p = Join-Path $rf 'Blue Sky.mp3'
    Assert-Equal (Get-Item -LiteralPath $p).FullName (Resolve-MediaPath $p $AllExt)
}
Test-Case 'Resolve-MediaPath: file name relative to the media folder' {
    $script:MediaDir = $rf
    Assert-Equal (Join-Path $rf 'Blue Sky.mp3') (Resolve-MediaPath 'Blue Sky.mp3' $AllExt)
}
Test-Case 'Resolve-MediaPath: partial name (single match, incl. sub-folders)' {
    $script:MediaDir = $rf
    Assert-Equal (Join-Path $rf 'Blue Sky.mp3') (Resolve-MediaPath 'blue' $AllExt)
    Assert-Equal (Join-Path (Join-Path $rf 'sub') 'Rain.wav') (Resolve-MediaPath 'rain' $AllExt)
}
Test-Case 'Resolve-MediaPath: surrounding quotes and spaces are trimmed' {
    $script:MediaDir = $rf
    Assert-Equal (Join-Path $rf 'Blue Sky.mp3') (Resolve-MediaPath '  "Blue Sky.mp3"  ' $AllExt)
}
Test-Case 'Resolve-MediaPath: blank input returns null' {
    $script:MediaDir = $rf
    Assert-Equal $null (Resolve-MediaPath '   ' $AllExt)
}
Test-Case 'Resolve-MediaPath: no match throws a clear error' {
    $script:MediaDir = $rf
    $threw = $false
    try { [void](Resolve-MediaPath 'zzz-not-here' $AllExt) } catch { $threw = $true; Assert-True ($_.Exception.Message -match 'No media found') }
    Assert-True $threw 'Expected an exception'
}
Test-Case 'Resolve-MediaPath: several matches -> picker returns the chosen entry' {
    $script:MediaDir = $rf
    Set-Responses '2'
    Assert-Equal (Join-Path $rf 'Night Moves.flac') (Resolve-MediaPath 'Night' $AllExt)
    Set-Responses '1'
    Assert-Equal (Join-Path $rf 'Night Drive.mp3') (Resolve-MediaPath 'Night' $AllExt)
    Assert-Logged 'did you mean'
}
Test-Case 'Resolve-MediaPath: picker cancel (0), out-of-range and non-numeric return null' {
    $script:MediaDir = $rf
    foreach ($answer in '0', '9', 'abc', '') {
        Set-Responses $answer
        Assert-Equal $null (Resolve-MediaPath 'Night' $AllExt) "answer '$answer'"
    }
}
Test-Case 'Resolve-MediaPath: [brackets] in the typed name are literal' {
    $script:MediaDir = $rf
    Assert-Equal (Join-Path $rf 'Clip [live].mp4') (Resolve-MediaPath '[live]' $AllExt)
}
Test-Case 'Resolve-MediaPath: the extension filter limits the name search' {
    $script:MediaDir = $rf
    $threw = $false
    try { [void](Resolve-MediaPath 'clip' $AudioExt) } catch { $threw = $true }
    Assert-True $threw 'video files must not match an audio-only search'
}
Test-Case 'Resolve-MediaPath: an existing file with any extension is accepted by path' {
    $script:MediaDir = $rf
    $p = Join-Path $rf 'notes.txt'
    Assert-Equal (Get-Item -LiteralPath $p).FullName (Resolve-MediaPath $p $AllExt)
}

# ===========================================================================
# 3. Direct play / video launcher (video part, unit level)
# ===========================================================================
Say ''
Say '== Direct play and video launcher ==' 'Cyan'

Test-Case 'Invoke-DirectPlay: audio file -> audio mode with that file; GUI not used' {
    $script:MediaDir = $rf
    $script:Impl['Start-AudioMode'] = { [void]$script:AudioCalls.Add("$($global:AudioDirectFile)") }
    Invoke-DirectPlay 'Blue Sky.mp3'
    Assert-Equal 1 $script:AudioCalls.Count
    Assert-Equal (Join-Path $rf 'Blue Sky.mp3') $script:AudioCalls[0]
    Assert-Equal 0 ([NativeMfPlayer]::Started.Count)
    Assert-Equal $null $global:AudioSearchArg
}
Test-Case 'Invoke-DirectPlay: video file -> GUI player with the resolved path' {
    $script:MediaDir = $rf
    $script:Impl['Start-AudioMode'] = { [void]$script:AudioCalls.Add('called') }
    Invoke-DirectPlay 'live]'
    Assert-Equal 0 $script:AudioCalls.Count
    Assert-Equal 1 ([NativeMfPlayer]::Started.Count)
    Assert-Equal (Join-Path $rf 'Clip [live].mp4') ([NativeMfPlayer]::Started[0])
}
Test-Case 'Invoke-DirectPlay: every audio extension routes to audio, every video extension to the GUI' {
    $d = New-Fixture 'direct'
    $script:MediaDir = $d
    $script:Impl['Start-AudioMode'] = { [void]$script:AudioCalls.Add("$($global:AudioDirectFile)") }
    foreach ($e in $AudioExt) { Touch (Join-Path $d "a$e"); Invoke-DirectPlay (Join-Path $d "a$e") }
    foreach ($e in $VideoExt) { Touch (Join-Path $d "v$e"); Invoke-DirectPlay (Join-Path $d "v$e") }
    Assert-Equal $AudioExt.Count $script:AudioCalls.Count 'audio calls'
    Assert-Equal $VideoExt.Count ([NativeMfPlayer]::Started.Count) 'video calls'
}
Test-Case 'Invoke-DirectPlay: unknown extension that exists goes to the GUI player' {
    $script:MediaDir = $rf
    $script:Impl['Start-AudioMode'] = { [void]$script:AudioCalls.Add('called') }
    Invoke-DirectPlay (Join-Path $rf 'notes.txt')
    Assert-Equal 0 $script:AudioCalls.Count
    Assert-Equal 1 ([NativeMfPlayer]::Started.Count)
}
Test-Case 'Invoke-DirectPlay: unknown name prints an error and starts nothing' {
    $script:MediaDir = $rf
    $script:Impl['Start-AudioMode'] = { [void]$script:AudioCalls.Add('called') }
    Invoke-DirectPlay 'zzz-not-here'
    Assert-Logged '\[ERROR\].*No media found'
    Assert-Equal 0 $script:AudioCalls.Count
    Assert-Equal 0 ([NativeMfPlayer]::Started.Count)
}
Test-Case 'Invoke-DirectPlay: cancelled picker starts nothing' {
    $script:MediaDir = $rf
    $script:Impl['Start-AudioMode'] = { [void]$script:AudioCalls.Add('called') }
    Set-Responses '0'
    Invoke-DirectPlay 'Night'
    Assert-Logged 'Cancelled'
    Assert-Equal 0 $script:AudioCalls.Count
    Assert-Equal 0 ([NativeMfPlayer]::Started.Count)
}
Test-Case 'Invoke-DirectPlay: a failing GUI player is reported, not thrown' {
    $script:MediaDir = $rf
    [NativeMfPlayer]::ThrowOnStart = $true
    Invoke-DirectPlay (Join-Path $rf 'Clip live.mp4')
    Assert-Logged '\[ERROR\].*stub video failure'
}
Test-Case 'Start-VideoMode: path typed at the prompt opens the GUI player' {
    $script:MediaDir = $rf
    Set-Responses (Join-Path $rf 'Clip live.mp4')
    Start-VideoMode
    Assert-Equal 1 ([NativeMfPlayer]::Started.Count)
    Assert-Equal (Join-Path $rf 'Clip live.mp4') ([NativeMfPlayer]::Started[0])
}
Test-Case 'Start-VideoMode: a partial name also finds audio files (GUI plays audio too)' {
    $script:MediaDir = $rf
    Set-Responses 'rain'
    Start-VideoMode
    Assert-Equal (Join-Path (Join-Path $rf 'sub') 'Rain.wav') ([NativeMfPlayer]::Started[0])
}
Test-Case 'Start-VideoMode: blank input does nothing' {
    $script:MediaDir = $rf
    Set-Responses ''
    Start-VideoMode
    Assert-Equal 0 ([NativeMfPlayer]::Started.Count)
}
Test-Case 'Start-VideoMode: unknown name shows [VIDEO ERROR]' {
    $script:MediaDir = $rf
    Set-Responses 'zzz-not-here'
    Start-VideoMode
    Assert-Logged '\[VIDEO ERROR\]'
    Assert-Equal 0 ([NativeMfPlayer]::Started.Count)
}

# ===========================================================================
# 4. Start-AudioMode early exits (the playback loop itself is not run)
# ===========================================================================
Say ''
Say '== Start-AudioMode (startup paths) ==' 'Cyan'

Test-Case 'Start-AudioMode: empty library reports "No audio files" and returns' {
    $script:MediaDir = New-Fixture 'empty'
    Start-AudioMode
    Assert-Logged 'No audio files found'
}
Test-Case 'Start-AudioMode: video-only library counts as empty for audio' {
    $d = New-Fixture 'videoonly'
    Touch (Join-Path $d 'clip.mp4')
    $script:MediaDir = $d
    Start-AudioMode
    Assert-Logged 'No audio files found'
}
Test-Case 'Start-AudioMode: track-name search with no match returns' {
    $d = New-Fixture 'lib1'
    Touch (Join-Path $d 'Blue Sky.mp3')
    $script:MediaDir = $d
    $global:AudioSearchArg = 'zzz'
    Start-AudioMode
    Assert-Logged "No tracks found matching 'zzz'"
}
Test-Case 'Start-AudioMode: ambiguous search -> cancel / invalid choice return cleanly' {
    $d = New-Fixture 'lib2'
    Touch (Join-Path $d 'Night Drive.mp3'); Touch (Join-Path $d 'Night Moves.flac')
    $script:MediaDir = $d
    $global:AudioSearchArg = 'night'
    Set-Responses '0'
    Start-AudioMode
    Assert-Logged 'did you mean'
    Assert-Logged 'Cancelled'
    $script:HostLog.Clear()
    Set-Responses '7'
    Start-AudioMode
    Assert-Logged 'Invalid selection'
}

# ===========================================================================
# 5. Queue logic
# ===========================================================================
Say ''
Say '== Queue, shuffle, loop and search ==' 'Cyan'

Test-Case 'Format-Time formats zero, sub-second, minutes and hours' {
    Assert-Equal '0:00' (Format-Time 0)
    Assert-Equal '0:00' (Format-Time 999)
    Assert-Equal '1:00' (Format-Time 60000)
    Assert-Equal '2:05' (Format-Time 125000)
    Assert-Equal '60:00' (Format-Time 3600000)
}
Test-Case 'Shuffle-Queue keeps every track exactly once and resets the cursor' {
    $global:Tracks = @('a.mp3', 'b.mp3', 'c.mp3', 'd.mp3')
    Shuffle-Queue
    Assert-Equal 4 $global:Queue.Count
    foreach ($s in $global:Tracks) { Assert-Equal 1 (@($global:Queue | Where-Object { $_ -eq $s }).Count) "track $s" }
    Assert-Equal 0 $global:Index
    Assert-Equal 0 $global:CursorIndex
}
Test-Case 'Shuffle-Queue: the previously playing track becomes the highlighted one' {
    $global:Tracks = @('a.mp3', 'b.mp3', 'c.mp3', 'd.mp3')
    $global:Queue = @('a.mp3', 'b.mp3', 'c.mp3', 'd.mp3'); $global:Index = 2
    Shuffle-Queue
    Assert-Equal 'c.mp3' $global:Queue[$global:LastPlayedIndex]
}
Test-Case 'Shuffle-Queue: PreSearchFile wins and is consumed' {
    $global:Tracks = @('a.mp3', 'b.mp3', 'c.mp3', 'd.mp3')
    $global:Queue = @('a.mp3', 'b.mp3'); $global:Index = 1; $global:PreSearchFile = 'd.mp3'
    Shuffle-Queue
    Assert-Equal 'd.mp3' $global:Queue[$global:LastPlayedIndex]
    Assert-Equal $null $global:PreSearchFile
}
Test-Case 'Shuffle-Queue: a one-track library stays an array' {
    $global:Tracks = @('only.mp3')
    Shuffle-Queue
    Assert-True ($global:Queue -is [array]) 'Queue was unwrapped into a string'
    Assert-Equal 1 $global:Queue.Count
}
Test-Case 'Shuffle-Queue: a current song outside the library falls back to index 0' {
    $global:Songs = @('a.mp3', 'b.mp3')
    $global:Queue = @('elsewhere.mp3'); $global:Index = 0
    Shuffle-Queue
    Assert-Equal 0 $global:LastPlayedIndex
}
Test-Case 'Toggle-Loop and Toggle-Repeat flip their flags' {
    Toggle-Loop; Assert-True $global:LoopMode; Toggle-Loop; Assert-False $global:LoopMode
    Toggle-Repeat; Assert-True $global:RepeatOne; Toggle-Repeat; Assert-False $global:RepeatOne
    Assert-Logged 'Loop mode'
}
Test-Case 'Next-Track advances and wraps to the start' {
    $global:Queue = @('a', 'b', 'c'); $global:Index = 1
    Next-Track
    Assert-Equal 2 $global:Index; Assert-Equal 1 $global:LastPlayedIndex; Assert-Equal 'c' $global:MockLastStartedFile
    Next-Track
    Assert-Equal 0 $global:Index; Assert-Equal 'a' $global:MockLastStartedFile
    Assert-True $global:MockStopCalled
}
Test-Case 'Prev-Track goes back and wraps to the end' {
    $global:Queue = @('a', 'b', 'c'); $global:Index = 1
    Prev-Track
    Assert-Equal 0 $global:Index
    Prev-Track
    Assert-Equal 2 $global:Index; Assert-Equal 'c' $global:MockLastStartedFile
}
Test-Case 'Show-Queue marks current (>>), last played (*) and shows the status line' {
    $global:Queue = @('C:\m\a.mp3', 'C:\m\b.mp3', 'C:\m\c.mp3'); $global:Index = 1; $global:LastPlayedIndex = 0
    $global:LoopMode = $true; $global:Volume = 70; $global:SearchMode = $true
    Show-Queue
    Assert-Logged '^  \*  a\.mp3$'
    Assert-Logged '^>>   b\.mp3$'
    Assert-Logged '^     c\.mp3$'
    Assert-Logged 'Loop: ON.*Repeat: OFF.*Vol: 70%.*SEARCH MODE'
}
Test-Case 'Show-Queue: current song that was also the last played shows >> *' {
    $global:Queue = @('x.mp3'); $global:Index = 0; $global:LastPlayedIndex = 0
    Show-Queue
    Assert-Logged '^>> \* x\.mp3$'
}

$lib = @('C:\Media\Blue Sky.mp3', 'C:\Media\Night Drive.mp3', 'C:\Media\Rain.wav')

Test-Case 'Search-And-Play plays the chosen track as a single-track queue' {
    $global:Tracks = $lib; $global:Queue = @($lib[0], $lib[2]); $global:Index = 1
    $global:LoopMode = $true; $global:RepeatOne = $true; $global:Alias = 'x'
    Set-Responses 'Night', '1'
    Search-And-Play
    Assert-True $global:SearchMode
    Assert-SequenceEqual @($lib[1]) $global:Queue
    Assert-Equal 0 $global:Index
    Assert-False $global:LoopMode; Assert-False $global:RepeatOne
    Assert-True $global:MockStopCalled
    Assert-Equal $lib[1] $global:MockLastStartedFile
    Assert-Equal $lib[2] $global:PreSearchQueue[1]
    Assert-Equal 1 $global:PreSearchIndex
}
Test-Case 'Search-And-Play: partial name is literal (brackets / wildcard characters)' {
    $global:Tracks = @('C:\M\Clip [live].mp3', 'C:\M\Clip live.mp3'); $global:Queue = @('C:\M\Clip live.mp3'); $global:Alias = 'x'
    Set-Responses '[live]', '1'
    Search-And-Play
    Assert-SequenceEqual @('C:\M\Clip [live].mp3') $global:Queue
}
Test-Case 'Search-And-Play: no match leaves the queue alone and resumes playback' {
    $global:Songs = $lib; $global:Queue = @($lib[0]); $global:Alias = 'x'
    Set-Responses 'not-found'
    Search-And-Play
    Assert-False $global:Paused
    Assert-Equal 1 $global:Queue.Count
    Assert-False $global:SearchMode
    Assert-Logged 'No matches'
    Assert-True (@([NativeMfAudioEngine]::Calls) -contains 'Pause')
    Assert-Equal 'Play' ([NativeMfAudioEngine]::Calls[[NativeMfAudioEngine]::Calls.Count - 1])
}
Test-Case 'Search-And-Play: empty query is a cancel and resumes' {
    $global:Songs = $lib; $global:Queue = @($lib[0]); $global:Alias = 'x'
    Set-Responses ''
    Search-And-Play
    Assert-False $global:Paused
    Assert-Logged 'Search cancelled'
}
Test-Case 'Search-And-Play: choosing 0 cancels and resumes' {
    $global:Tracks = $lib; $global:Queue = @($lib[0]); $global:Alias = 'x'
    Set-Responses 'Blue', '0'
    Search-And-Play
    Assert-False $global:Paused
    Assert-False $global:SearchMode
    Assert-Logged 'Cancelled'
}
Test-Case 'Search-And-Play: out-of-range / junk selection is rejected and playback resumes' {
    foreach ($bad in '2', 'x', '-1') {
        Reset-State
        $global:Tracks = $lib; $global:Queue = @($lib[0]); $global:Alias = 'x'
        Set-Responses 'Blue', $bad
        Search-And-Play
        Assert-Equal 1 $global:Queue.Count "answer '$bad'"
        Assert-False $global:SearchMode "answer '$bad'"
        Assert-False $global:Paused "answer '$bad'"
        Assert-Logged 'Invalid selection'
    }
}
Test-Case 'Search-And-Play: "1a" appends to the queue without interrupting playback' {
    $global:Tracks = $lib; $global:Queue = @($lib[0], $lib[2]); $global:Index = 0; $global:Alias = 'x'
    Set-Responses 'Night', '1a'
    Search-And-Play
    Assert-SequenceEqual @($lib[0], $lib[2], $lib[1]) $global:Queue
    Assert-Equal 0 $global:Index
    Assert-False $global:SearchMode
    Assert-False $global:MockStopCalled 'playback must not be stopped'
    Assert-Equal $null $global:MockLastStartedFile
    Assert-False $global:Paused
    Assert-Logged 'Added to queue'
}
Test-Case 'Search-And-Play: upper-case "1A" works and a duplicate is not added twice' {
    $global:Songs = $lib; $global:Queue = @($lib[0]); $global:Alias = 'x'
    Set-Responses 'Night', '1A'
    Search-And-Play
    Assert-Equal 2 $global:Queue.Count
    Set-Responses 'Night', '1a'
    Search-And-Play
    Assert-Equal 2 $global:Queue.Count 'duplicate was added'
    Assert-Logged 'already in queue'
}
Test-Case 'Search-And-Play: a second search keeps the ORIGINAL queue for Exit-SearchMode' {
    $global:Tracks = $lib
    $global:SearchMode = $true; $global:PreSearchQueue = @($lib[0], $lib[1], $lib[2]); $global:PreSearchIndex = 2
    $global:Queue = @($lib[0]); $global:Alias = 'x'
    Set-Responses 'Night', '1'
    Search-And-Play
    Assert-Equal 3 $global:PreSearchQueue.Count 'original queue was overwritten'
    Assert-Equal 2 $global:PreSearchIndex
    Assert-SequenceEqual @($lib[1]) $global:Queue
}
Test-Case 'Resume-IfWasPlaying resumes only when it was playing' {
    $global:Paused = $true
    Resume-IfWasPlaying $false
    Assert-True $global:Paused
    Assert-Equal 0 ([NativeMfAudioEngine]::Calls.Count)
    Resume-IfWasPlaying $true
    Assert-False $global:Paused
    Assert-Equal 'Play' ([NativeMfAudioEngine]::Calls[0])
}
Test-Case 'Exit-SearchMode restores the original queue and index' {
    $global:Queue = @($lib[1]); $global:Index = 0
    $global:PreSearchQueue = @($lib[0], $lib[2]); $global:PreSearchIndex = 1
    $global:LoopMode = $true; $global:RepeatOne = $true; $global:SearchMode = $true
    Exit-SearchMode
    Assert-SequenceEqual @($lib[0], $lib[2]) $global:Queue
    Assert-Equal 1 $global:Index
    Assert-Equal $lib[1] $global:PreSearchFile
    Assert-False $global:LoopMode; Assert-False $global:RepeatOne; Assert-False $global:SearchMode
}
Test-Case 'Exit-SearchMode keeps a one-item queue an array' {
    $global:Queue = @('x'); $global:PreSearchQueue = @('only.mp3'); $global:PreSearchIndex = 0
    Exit-SearchMode
    Assert-True ($global:Queue -is [array])
}

# ===========================================================================
# 6. Playback control against the stub engine
# ===========================================================================
Say ''
Say '== Playback control (stub engine) ==' 'Cyan'

Test-Case 'Get-TrackDuration / Get-TrackPosition return the engine values as long' {
    [NativeMfAudioEngine]::DurationMs = 180000; [NativeMfAudioEngine]::PositionMs = 60000
    Assert-Equal 180000 (Get-TrackDuration)
    Assert-Equal 60000 (Get-TrackPosition)
    Assert-True ((Get-TrackDuration) -is [long])
}
Test-Case 'Set-PlayerVolume clamps to 0..100 and talks to the engine' {
    Set-PlayerVolume 150; Assert-Equal 100 $global:Volume; Assert-Equal 100 ([NativeMfAudioEngine]::Volume)
    Set-PlayerVolume -20; Assert-Equal 0 $global:Volume;   Assert-Equal 0 ([NativeMfAudioEngine]::Volume)
    Set-PlayerVolume 35;  Assert-Equal 35 $global:Volume;  Assert-Equal 35 ([NativeMfAudioEngine]::Volume)
}
Test-Case 'Set-PlayerVolume: quiet mode prints nothing, normal mode prints the level' {
    Set-PlayerVolume 60 $true
    Assert-NotLogged 'Volume'
    Set-PlayerVolume 60
    Assert-Logged 'Volume: 60%'
}
Test-Case 'Show-Progress renders state, bar and times' {
    $global:Alias = 'x'; [NativeMfAudioEngine]::DurationMs = 100000; [NativeMfAudioEngine]::PositionMs = 50000
    Show-Progress
    Assert-Logged 'PLAYING\s+\[#{15}-{15}\]\s+0:50 / 1:40'
    $script:HostLog.Clear(); $global:Paused = $true
    Show-Progress
    Assert-Logged 'PAUSED'
}
Test-Case 'Show-Progress prints nothing without a track or before the duration is known' {
    $global:ProgressLastDuration = 0L
    $global:ProgressLastPosition = 0L
    Show-Progress
    $global:Alias = 'x'; [NativeMfAudioEngine]::DurationMs = 0
    Show-Progress
    Assert-Equal 0 $script:HostLog.Count
}
Test-Case 'Show-Progress: position past the end never overflows the bar' {
    $global:Alias = 'x'; [NativeMfAudioEngine]::DurationMs = 1000; [NativeMfAudioEngine]::PositionMs = 5000
    Show-Progress
    Assert-Logged '\[#{30}\]'
}
Test-Case 'Toggle-Pause: no track -> no engine calls' {
    Toggle-Pause
    Assert-Equal 0 ([NativeMfAudioEngine]::Calls.Count)
    Assert-False $global:Paused
}
Test-Case 'Toggle-Pause pauses, then resumes' {
    $global:Alias = 'x'
    Toggle-Pause
    Assert-True $global:Paused; Assert-Equal 'Pause' ([NativeMfAudioEngine]::Calls[0])
    Toggle-Pause
    Assert-False $global:Paused; Assert-Equal 'Play' ([NativeMfAudioEngine]::Calls[1])
}
Test-Case 'Toggle-Pause: an engine failure is reported, not thrown' {
    $global:Alias = 'x'; [NativeMfAudioEngine]::ThrowOnPause = $true
    Toggle-Pause
    Assert-Logged 'Playback control error'
}
Test-Case 'Seek-Relative: +5 s and -5 s from the current position' {
    $global:Alias = 'x'; $global:SeekEnabled = $true
    [NativeMfAudioEngine]::DurationMs = 180000; [NativeMfAudioEngine]::PositionMs = 60000
    Seek-Relative 5000;  Assert-Equal 65000 ([NativeMfAudioEngine]::LastSeekMs)
    Seek-Relative -5000; Assert-Equal 60000 ([NativeMfAudioEngine]::LastSeekMs)
}
Test-Case 'Seek-Relative: clamps at the start and at the end' {
    $global:Alias = 'x'; $global:SeekEnabled = $true
    [NativeMfAudioEngine]::DurationMs = 180000; [NativeMfAudioEngine]::PositionMs = 2000
    Seek-Relative -15000; Assert-Equal 0 ([NativeMfAudioEngine]::LastSeekMs)
    [NativeMfAudioEngine]::PositionMs = 178000
    Seek-Relative 15000; Assert-Equal 180000 ([NativeMfAudioEngine]::LastSeekMs)
}
Test-Case 'Seek-Relative works while paused' {
    $global:Alias = 'x'; $global:SeekEnabled = $true; $global:Paused = $true
    [NativeMfAudioEngine]::DurationMs = 180000; [NativeMfAudioEngine]::PositionMs = 30000
    Seek-Relative 5000
    Assert-Equal 35000 ([NativeMfAudioEngine]::LastSeekMs)
}
Test-Case 'Seek-Relative does nothing when seeking is disabled, no track, or duration unknown' {
    [NativeMfAudioEngine]::DurationMs = 180000; [NativeMfAudioEngine]::PositionMs = 1000
    $global:Alias = 'x'; $global:SeekEnabled = $false; Seek-Relative 5000
    $global:Alias = $null; $global:SeekEnabled = $true; Seek-Relative 5000
    $global:Alias = 'x'; [NativeMfAudioEngine]::DurationMs = 0; Seek-Relative 5000
    Assert-Equal -1 ([NativeMfAudioEngine]::LastSeekMs)
}
Test-Case 'Get-PriorityKey: letters take priority over pending seeks' {
    $global:LetterQueue.Enqueue('N'); $global:ArrowSteps = 2; $global:SeekEnabled = $true
    Assert-Equal 'N' (Get-PriorityKey)
    Assert-Equal 0 $global:ArrowSteps
}
Test-Case 'Get-PriorityKey: arrow steps become 5-second seeks, capped at 3 steps' {
    $global:SeekEnabled = $true
    $global:ArrowSteps = 2;  Assert-Equal 'Seek' (Get-PriorityKey); Assert-Equal 10000 $global:PendingSeekMs
    $global:ArrowSteps = -1; Assert-Equal 'Seek' (Get-PriorityKey); Assert-Equal -5000 $global:PendingSeekMs
    $global:ArrowSteps = 9;  Assert-Equal 'Seek' (Get-PriorityKey); Assert-Equal 15000 $global:PendingSeekMs
    $global:ArrowSteps = -9; Assert-Equal 'Seek' (Get-PriorityKey); Assert-Equal -15000 $global:PendingSeekMs
}
Test-Case 'Get-PriorityKey: no key and seeking disabled -> null and steps are discarded' {
    $global:SeekEnabled = $false; $global:ArrowSteps = 3
    Assert-Equal $null (Get-PriorityKey)
    Assert-Equal 0 $global:ArrowSteps
    $global:SeekEnabled = $true
    Assert-Equal $null (Get-PriorityKey)
}
Test-Case 'Get-PriorityKey: queued letters come out in order' {
    $global:LetterQueue.Enqueue('P'); $global:LetterQueue.Enqueue('S')
    Assert-Equal 'P' (Get-PriorityKey); Assert-Equal 'S' (Get-PriorityKey)
}
Test-Case 'Remove-NotifyIcon disposes the tray icon and clears it' {
    $fake = New-Object psobject -Property @{ Visible = $true; Disposed = $false }
    $fake | Add-Member -MemberType ScriptMethod -Name Dispose -Value { $this.Disposed = $true }
    $global:NotifyIcon = $fake
    Remove-NotifyIcon
    Assert-True $fake.Disposed; Assert-False $fake.Visible; Assert-Equal $null $global:NotifyIcon
    Remove-NotifyIcon   # second call with nothing to remove must not throw
}

# Real Play-Current / Stop-Current against the stub engine ---------------------
$pf = New-Fixture 'play'
Test-Case 'Play-Current (real): opens the file, applies volume, sets state' {
    Use-Real 'Play-Current'; Use-Real 'Stop-Current'
    $song = Join-Path $pf 'track.flac'; Touch $song
    $global:Queue = @($song); $global:Index = 0; $global:Volume = 40
    Play-Current
    Assert-Equal $song ([NativeMfAudioEngine]::OpenedPath)
    Assert-Equal 'MFPlayAudio' $global:Alias
    Assert-Equal 40 ([NativeMfAudioEngine]::Volume)
    Assert-False $global:Paused; Assert-False $global:AudioHasPlayed
    Assert-True $global:SeekEnabled
    Assert-Logged 'Now playing: track.flac'
    Assert-Equal 1 $script:Notifications.Count
}
Test-Case 'Play-Current (real): starting a track stops the previous one first' {
    Use-Real 'Play-Current'; Use-Real 'Stop-Current'
    $song = Join-Path $pf 'track2.flac'; Touch $song
    $global:Queue = @($song); $global:Alias = 'old'
    Play-Current
    $calls = @([NativeMfAudioEngine]::Calls)
    Assert-True ($calls.IndexOf('Close') -lt $calls.IndexOf('Open')) 'previous player was not closed before opening'
}
Test-Case 'Play-Current (real): open failure is reported and leaves no active track' {
    Use-Real 'Play-Current'; Use-Real 'Stop-Current'
    $song = Join-Path $pf 'bad.flac'; Touch $song
    $global:Queue = @($song)
    [NativeMfAudioEngine]::FailNextOpens = 1
    Play-Current
    Assert-Logged 'Could not open audio'
    Assert-Equal $null $global:Alias
}
Test-Case 'Stop-Current (real): stops and closes the engine, clears state, deletes the temp file' {
    Use-Real 'Stop-Current'
    [void][System.IO.Directory]::CreateDirectory($global:TempAudioDir)
    $tmp = Join-Path $global:TempAudioDir 'x.wav'; Touch $tmp
    $global:TempAudioFile = $tmp; $global:Alias = 'x'; $global:SeekEnabled = $true
    Stop-Current
    Assert-Equal $null $global:Alias; Assert-False $global:SeekEnabled
    Assert-False (Test-Path -LiteralPath $tmp) 'temp file was not removed'
    Assert-Equal $null $global:TempAudioFile
    Assert-True (@([NativeMfAudioEngine]::Calls) -contains 'Stop'); Assert-True (@([NativeMfAudioEngine]::Calls) -contains 'Close')
}
Test-Case 'Stop-Current (real): safe when nothing is playing' {
    Use-Real 'Stop-Current'
    Stop-Current
    Assert-Equal 0 ([NativeMfAudioEngine]::Calls.Count)
}

# ===========================================================================
# 7. Audio preparation: IEEE-float WAV and leading junk (real C# converter)
# ===========================================================================
Say ''
Say '== Audio preparation (real C# code) ==' 'Cyan'

if (-not $converterOk) {
    Test-Case 'WavFloatConverter compiles' { throw $converterError }
}
else {
    $af = New-Fixture 'audioprep'
    function P { param([string]$n) return (Join-Path $af $n) }

    function Read-Pcm16Bytes {
        param([byte[]]$Bytes)
        $r = @()
        for ($i = 0; $i + 1 -lt $Bytes.Length; $i += 2) {
            $r += [System.BitConverter]::ToInt16($Bytes, $i)
        }
        return $r
    }

    function Read-Pcm16 {
        param([string]$Path)
        $b = [System.IO.File]::ReadAllBytes($Path)
        $r = @()
        for ($i = 44; $i + 1 -lt $b.Length; $i += 2) {
            $r += [System.BitConverter]::ToInt16($b, $i)
        }
        return $r
    }	
	Test-Case 'Float32 WAV decodes to PCM16 with correct sample values' {
		$in = P 'f32.wav'
		New-WavFile -Path $in -Kind float32 -Samples 0.0, 0.5, -0.5, 1.0, -1.0, 2.5

		$before = Read-All $in
		$pcm = $null; $channels = 0; $rate = 0

		Assert-True ([WavFloatConverter]::TryDecodeToPcm($in, [ref]$pcm, [ref]$channels, [ref]$rate))
		Assert-SequenceEqual @(0, 16384, -16384, 32767, -32768, 32767) (Read-Pcm16Bytes $pcm)
		Assert-Equal 1 $channels
		Assert-Equal 8000 $rate
		Assert-Bytes $before (Read-All $in) 'original file was modified'
	}
	Test-Case 'Float64 WAV decodes to PCM16' {
		$in = P 'f64.wav'
		New-WavFile -Path $in -Kind float64 -Samples 0.0, 0.25

		$pcm = $null; $channels = 0; $rate = 0
		Assert-True ([WavFloatConverter]::TryDecodeToPcm($in, [ref]$pcm, [ref]$channels, [ref]$rate))
		Assert-SequenceEqual @(0, 8192) (Read-Pcm16Bytes $pcm)
	}
	Test-Case 'WAVE_FORMAT_EXTENSIBLE float WAV decodes' {
		$in = P 'ext.wav'
		New-WavFile -Path $in -Kind float32ext -Samples 0.0, -0.5

		$pcm = $null; $channels = 0; $rate = 0
		Assert-True ([WavFloatConverter]::TryDecodeToPcm($in, [ref]$pcm, [ref]$channels, [ref]$rate))
		Assert-SequenceEqual @(0, -16384) (Read-Pcm16Bytes $pcm)
	}
	Test-Case 'Float WAV: NaN becomes silence and stereo layout is preserved' {
		$in = P 'nan.wav'
		New-WavFile -Path $in -Kind float32 -Channels 2 -Rate 44100 -Samples ([double]::NaN), 0.5, -0.5, 0.0

		$pcm = $null; $channels = 0; $rate = 0
		Assert-True ([WavFloatConverter]::TryDecodeToPcm($in, [ref]$pcm, [ref]$channels, [ref]$rate))
		Assert-Equal 2 $channels
		Assert-Equal 44100 $rate
		Assert-SequenceEqual @(0, 16384, -16384, 0) (Read-Pcm16Bytes $pcm)
	}
	Test-Case 'Float WAV behind junk bytes decodes directly' {
		$in = P 'fjunk.wav'
		New-WavFile -Path $in -Kind float32 -Samples 0.0, 0.5 -JunkPrefix 100

		$pcm = $null; $channels = 0; $rate = 0
		Assert-True ([WavFloatConverter]::TryDecodeToPcm($in, [ref]$pcm, [ref]$channels, [ref]$rate))
		Assert-SequenceEqual @(0, 16384) (Read-Pcm16Bytes $pcm)
	}
	Test-Case 'PCM WAV is not decoded as float' {
		$in = P 'pcm.wav'
		New-WavFile -Path $in -Kind pcm16

		$pcm = $null; $channels = 0; $rate = 0
		Assert-False ([WavFloatConverter]::TryDecodeToPcm($in, [ref]$pcm, [ref]$channels, [ref]$rate))
	}
	Test-Case 'Truncated or invalid float WAV is rejected' {
		$in = P 'trunc.wav'
		New-WavFile -Path $in -Kind float32 -Samples 0.0, 0.5, 0.25, 0.1

		$bytes = [System.IO.File]::ReadAllBytes($in)
		[System.IO.File]::WriteAllBytes($in, $bytes[0..($bytes.Length - 6)])

		$pcm = $null; $channels = 0; $rate = 0
		Assert-False ([WavFloatConverter]::TryDecodeToPcm($in, [ref]$pcm, [ref]$channels, [ref]$rate))
	}
	Test-Case 'Float WAV with inconsistent byte rate is rejected' {
		$in = P 'badrate.wav'
		New-WavFile -Path $in -Kind float32 -Samples 0.0, 0.5

		$b = [System.IO.File]::ReadAllBytes($in)
		$b[28] = 1; $b[29] = 0; $b[30] = 0; $b[31] = 0
		[System.IO.File]::WriteAllBytes($in, $b)

		$pcm = $null; $channels = 0; $rate = 0
		Assert-False ([WavFloatConverter]::TryDecodeToPcm($in, [ref]$pcm, [ref]$channels, [ref]$rate))
	}

    # TryPrepare: junk handling ------------------------------------------------
    Test-Case 'TryPrepare(WAV): clean PCM WAV needs no copy' {
        $in = P 'clean.wav'; $out = P 'clean.prep.wav'
        New-WavFile -Path $in -Kind pcm16
        Assert-False ([WavFloatConverter]::TryPrepare($in, $out, $true))
        Assert-False (Test-Path -LiteralPath $out)
    }
    Test-Case 'TryPrepare(WAV): junk before RIFF is stripped into a copy; original untouched' {
        $in = P 'junk.wav'; $out = P 'junk.prep.wav'; $clean = P 'junk.clean.wav'
        New-WavFile -Path $in -Kind pcm16 -JunkPrefix 77
        New-WavFile -Path $clean -Kind pcm16
        $before = Read-All $in
        Assert-True ([WavFloatConverter]::TryPrepare($in, $out, $true))
        Assert-Bytes (Read-All $clean) (Read-All $out) 'stripped copy differs from the clean WAV'
        Assert-Bytes $before (Read-All $in) 'the original file was modified'
    }
    Test-Case 'TryPrepare(WAV): a damaged container behind junk is left alone (known limit)' {
        $in = P 'dmg.wav'; $out = P 'dmg.prep.wav'
        New-WavFile -Path $in -Kind pcm16 -JunkPrefix 40 -RiffSizeDelta 5000
        Assert-False ([WavFloatConverter]::TryPrepare($in, $out, $true))
        Assert-False (Test-Path -LiteralPath $out)
    }
    Test-Case 'TryPrepare(MP3): clean frames need no copy' {
        $in = P 'clean.mp3'; $out = P 'clean.prep.mp3'
        New-Mp3File -Path $in -Frames 5
        Assert-False ([WavFloatConverter]::TryPrepare($in, $out, $false))
        Assert-False (Test-Path -LiteralPath $out)
    }
    Test-Case 'TryPrepare(MP3): an ID3v2 tag alone is left to MFPlay (no copy)' {
        $in = P 'id3.mp3'; $out = P 'id3.prep.mp3'
        New-Mp3File -Path $in -Frames 5 -Id3Size 300
        Assert-False ([WavFloatConverter]::TryPrepare($in, $out, $false))
        Assert-False (Test-Path -LiteralPath $out)
    }
    Test-Case 'TryPrepare(MP3): junk before the first frame is stripped; original untouched' {
        $in = P 'junk.mp3'; $out = P 'junk.prep.mp3'
        New-Mp3File -Path $in -Frames 5 -JunkPrefix 53
        $before = Read-All $in
        Assert-True ([WavFloatConverter]::TryPrepare($in, $out, $false))
        $o = Read-All $out
        Assert-Equal (5 * 417) $o.Length 'only the audio frames should remain'
        Assert-Equal 0xFF $o[0]; Assert-Equal 0xFB $o[1]
        Assert-Bytes $before (Read-All $in) 'the original file was modified'
    }
    Test-Case 'TryPrepare(MP3): ID3 tag followed by junk -> copy starts at the first frame' {
        $in = P 'id3junk.mp3'; $out = P 'id3junk.prep.mp3'
        New-Mp3File -Path $in -Frames 5 -Id3Size 200 -JunkPrefix 31
        Assert-True ([WavFloatConverter]::TryPrepare($in, $out, $false))
        Assert-Equal (5 * 417) (Read-All $out).Length
    }
    Test-Case 'TryPrepare(MP3): a false sync pattern inside the junk is skipped' {
        $in = P 'fake.mp3'; $out = P 'fake.prep.mp3'
        New-Mp3File -Path $in -Frames 5 -FakeSyncInJunk -JunkPrefix 4
        Assert-True ([WavFloatConverter]::TryPrepare($in, $out, $false))
        Assert-Equal (5 * 417) (Read-All $out).Length 'decoder would have started in the middle of the junk'
    }
    Test-Case 'TryPrepare(MP3): fewer than three frames is not trusted (original kept)' {
        $in = P 'short.mp3'; $out = P 'short.prep.mp3'
        New-Mp3File -Path $in -Frames 2 -JunkPrefix 20
        Assert-False ([WavFloatConverter]::TryPrepare($in, $out, $false))
    }
    Test-Case 'TryPrepare(MP3): a file with no audio at all is left alone' {
        $in = P 'noise.mp3'; $out = P 'noise.prep.mp3'
        [System.IO.File]::WriteAllBytes($in, (New-Object byte[] 5000))
        Assert-False ([WavFloatConverter]::TryPrepare($in, $out, $false))
    }

    # Get-PlayablePath (PowerShell wrapper) --------------------------------------
    Test-Case 'Get-PlayablePath: only .wav and .mp3 are ever preprocessed' {
        foreach ($e in '.flac', '.m4a', '.aac', '.wma', '.mp4') {
            $p = P "x$e"; Touch $p
            Assert-Equal $p (Get-PlayablePath $p) $e
        }
    }
    Test-Case 'Get-PlayablePath: clean files are returned unchanged' {
        $w = P 'gp.clean.wav'; $m = P 'gp.clean.mp3'
        New-WavFile -Path $w -Kind pcm16; New-Mp3File -Path $m -Frames 4 -Id3Size 64
        Assert-Equal $w (Get-PlayablePath $w)
        Assert-Equal $m (Get-PlayablePath $m)
        Assert-Equal $null $global:TempAudioFile
    }
    Test-Case 'Get-PlayablePath: WAV and MP3 with junk -> temporary stripped copies' {
        $w = P 'gp.junk.wav'; $m = P 'gp.junk.mp3'
        New-WavFile -Path $w -Kind pcm16 -JunkPrefix 30; New-Mp3File -Path $m -Frames 5 -JunkPrefix 30
        $rw = Get-PlayablePath $w
        Assert-True ($rw -ne $w); Assert-Equal 'RIFF' ([System.Text.Encoding]::ASCII.GetString((Read-All $rw), 0, 4))
        $rm = Get-PlayablePath $m
        Assert-True ($rm -ne $m); Assert-True ($rm.EndsWith('.mp3'))
        Assert-Equal 0xFF (Read-All $rm)[0]
    }
    Test-Case 'Get-PlayablePath: an unreadable / missing file falls back to the original path' {
        $missing = P 'gp.missing.wav'
        Assert-Equal $missing (Get-PlayablePath $missing)
    }
    Test-Case 'Play-Current (real): float WAV plays through DirectPCM without a temporary copy' {
        Use-Real 'Play-Current'; Use-Real 'Stop-Current'
        $w = P 'pc.float.wav'
        New-WavFile -Path $w -Kind float32 -Samples 0.0, 0.5
        $global:Queue = @($w)
        Play-Current
		Assert-Equal 'DirectPCM' $global:Alias 'float WAV should use DirectPCM'
		Assert-Equal $null $global:TempAudioFile 'no temporary WAV should be created'
        Stop-Current
    }
	Test-Case 'Play-Current (real): DirectPCM success does not open MFPlay' {
		Use-Real 'Play-Current'; Use-Real 'Stop-Current'
		$w = P 'pc.directpcm.wav'
		New-WavFile -Path $w -Kind float32 -Samples 0.0, 0.5
		$global:Queue = @($w)

		Play-Current

		Assert-Equal 'DirectPCM' $global:Alias
		Assert-Equal $null $global:TempAudioFile
		Assert-False ([NativeMfAudioEngine]::OpenedPath -eq $w) 'MFPlay should not receive the float WAV'
		Stop-Current
	}
	Test-Case 'Stop-Current (real): closes DirectPCM and resets playback state' {
		Use-Real 'Play-Current'; Use-Real 'Stop-Current'
		$w = P 'pc.directpcm-stop.wav'
		New-WavFile -Path $w -Kind float32 -Samples 0.0, 0.5
		$global:Queue = @($w)

		Play-Current
		Assert-Equal 'DirectPCM' $global:Alias

		Stop-Current

		Assert-Equal $null $global:Alias
		Assert-False $global:Paused
	}
	Test-Case 'Play-Current (real): DirectPCM decode failure falls back to MFPlay for OGG' {
		Use-Real 'Play-Current'; Use-Real 'Stop-Current'
		$fakeOgg = Join-Path $script:Tmp 'fallback_test.ogg'
		[System.IO.File]::WriteAllBytes($fakeOgg, [byte[]](0,0,0,0))
		$global:Queue = @($fakeOgg)
		$global:Index = 0
 	
		Play-Current
		Assert-Equal $fakeOgg ([NativeMfAudioEngine]::OpenedPath) 'MFPlay did not receive the original OGG'
		Assert-Equal 'MFPlayAudio' $global:Alias 'MFPlay fallback was not activated'
		Stop-Current
	}	
    Test-Case 'Play-Current (real): unsupported float WAV falls back to the original' {
        Use-Real 'Play-Current'; Use-Real 'Stop-Current'
        $w = P 'pc.unsupported-float.wav'
        New-WavFile -Path $w -Kind float32 -Samples 0.0, 0.5
		$bytes = [System.IO.File]::ReadAllBytes($w)
		[System.BitConverter]::GetBytes([uint16]24).CopyTo($bytes, 34)
		[System.IO.File]::WriteAllBytes($w, $bytes)
        $global:Queue = @($w)
        Play-Current
        Assert-Equal $w ([NativeMfAudioEngine]::OpenedPath) 'MFPlay should receive the original WAV'
        Assert-Equal 'MFPlayAudio' $global:Alias 'unsupported float WAV should fall back to MFPlay'
		Assert-Equal $null $global:TempAudioFile 'no temporary WAV should be created'
        Stop-Current
    }
    Test-Case 'Play-Current (real): a junk-prefixed MP3 is opened from a stripped copy' {
        Use-Real 'Play-Current'; Use-Real 'Stop-Current'
        $m = P 'pc.junk.mp3'
        New-Mp3File -Path $m -Frames 5 -JunkPrefix 25
        $global:Queue = @($m)
        Play-Current
        $played = [NativeMfAudioEngine]::OpenedPath
        Assert-True ($played -ne $m)
        Assert-Equal (5 * 417) (Read-All $played).Length
        Stop-Current
        Assert-False (Test-Path -LiteralPath $played) 'temporary copy was not deleted by Stop-Current'
    }
}

# ===========================================================================
# 8. Real C# (child process, Windows only): compile + COM layout + video player
# ===========================================================================
Say ''
Say '== Embedded C# and video player (child process) ==' 'Cyan'

$childScript = @'
param([string]$CsPath, [string]$TargetPath, [switch]$Integration)
$ErrorActionPreference = 'Stop'

function Report {
    param([string]$Status, [string]$Name, [string]$Msg = '')
    $m = ([string]$Msg) -replace '[\r\n|]+', ' '
    [Console]::Out.WriteLine("RESULT|$Status|$Name|$m")
}
function T {
    param([string]$Name, [scriptblock]$Body)
    try { & $Body; Report 'PASS' $Name } catch { Report 'FAIL' $Name $_.Exception.Message }
}
function Need { param($Cond, [string]$Msg) if (-not $Cond) { throw $Msg } }

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$src = [System.IO.File]::ReadAllText($CsPath)
try {
    Add-Type -TypeDefinition $src -Language CSharp -ReferencedAssemblies @('System.dll', 'System.Drawing.dll', 'System.Windows.Forms.dll')
    Report 'PASS' 'Embedded C# compiles as a whole'
}
catch { Report 'FAIL' 'Embedded C# compiles as a whole' $_.Exception.Message; exit 0 }

$NP_I = [System.Reflection.BindingFlags]'NonPublic,Instance'
$NP_S = [System.Reflection.BindingFlags]'NonPublic,Static'

# ---- COM interface layout ---------------------------------------------------
$expectedOrder = 'Play,Pause,Stop,FrameStep,SetPosition,GetPosition,GetDuration,SetRate,GetRate,GetSupportedRates,GetState,CreateMediaItemFromURL,CreateMediaItemFromObject,SetMediaItem,ClearMediaItem,GetMediaItem,GetVolume,SetVolume,GetBalance,SetBalance,GetMute,SetMute,GetNativeVideoSize,GetIdealVideoSize,SetVideoSourceRect,GetVideoSourceRect,SetAspectRatioMode,GetAspectRatioMode,GetVideoWindow,UpdateVideo,SetBorderColor,GetBorderColor,InsertEffect,RemoveEffect,RemoveAllEffects,Shutdown'
T 'IMFPMediaPlayer: ComImport with the documented IID and IUnknown base' {
    $t = [IMFPMediaPlayer]
    Need $t.IsInterface 'not an interface'
    Need $t.IsImport 'not marked ComImport'
    Need ($t.GUID -eq [guid]'A714590A-58AF-430A-85BF-44F5EC838D85') "IID is $($t.GUID)"
    $it = $t.GetCustomAttributes([System.Runtime.InteropServices.InterfaceTypeAttribute], $false)[0]
    Need ($it.Value -eq [System.Runtime.InteropServices.ComInterfaceType]::InterfaceIsIUnknown) 'wrong InterfaceType'
}
T 'IMFPMediaPlayer: 36 methods declared in the exact MFPlay vtable order' {
    $actual = ([System.Linq.Enumerable]::ToArray([System.Linq.Enumerable]::OrderBy([System.Reflection.MethodInfo[]][IMFPMediaPlayer].GetMethods(), [Func[System.Reflection.MethodInfo, int]] { param($m) $m.MetadataToken }))) | ForEach-Object { $_.Name }
    Need ($actual.Count -eq 36) "method count is $($actual.Count)"
    Need (($actual -join ',') -eq $expectedOrder) "order differs: $($actual -join ',')"
}
T 'IMFPMediaPlayer: every method is PreserveSig (HRESULTs are returned, not thrown)' {
    foreach ($m in [IMFPMediaPlayer].GetMethods()) {
        Need (($m.GetMethodImplementationFlags() -band [System.Reflection.MethodImplAttributes]::PreserveSig) -ne 0) "$($m.Name) is not PreserveSig"
    }
}

# ---- Audio engine (no player open) -------------------------------------------
T 'NativeMfAudioEngine exposes the API the script uses' {
    $names = [NativeMfAudioEngine].GetMethods('Public,Static') | ForEach-Object Name
    foreach ($n in 'Open', 'Play', 'Pause', 'Stop', 'Close', 'GetDurationMilliseconds', 'GetPositionMilliseconds', 'SetPositionMilliseconds', 'SetVolume', 'GetState') {
        Need ($names -contains $n) "missing $n"
    }
}
T 'NativeMfAudioEngine without a player is a safe no-op' {
    [NativeMfAudioEngine]::Play(); [NativeMfAudioEngine]::Pause(); [NativeMfAudioEngine]::Stop(); [NativeMfAudioEngine]::Close()
    [NativeMfAudioEngine]::SetPositionMilliseconds(5000)
    Need ([NativeMfAudioEngine]::GetState() -eq 0) 'state should be EMPTY (0)'
    Need ([NativeMfAudioEngine]::GetDurationMilliseconds() -eq 0) 'duration'
    Need ([NativeMfAudioEngine]::GetPositionMilliseconds() -eq 0) 'position'
}
# ---- Video player internals (no window needed) ---------------------------------
$player = New-Object NativeMfPlayer
function Invoke-Private { param([string]$Name, [object[]]$Args2 = @()) [NativeMfPlayer].GetMethod($Name, $NP_I).Invoke($player, [object[]]$Args2) }
function Fmt { param([double]$Seconds) Invoke-Private 'FormatTime' @([long]($Seconds * 10000000)) }

T 'NativeMfPlayer.Start is public static Start(string)' {
    $m = [NativeMfPlayer].GetMethod('Start', [Type[]]@([string]))
    Need ($m -ne $null -and $m.IsStatic) 'missing public static Start(string)'
}
T 'Video player FormatTime: mm:ss under an hour, h:mm:ss above, never negative' {
    Need ((Fmt 0) -eq '00:00') (Fmt 0)
    Need ((Fmt 5) -eq '00:05') (Fmt 5)
    Need ((Fmt 65) -eq '01:05') (Fmt 65)
    Need ((Fmt 600) -eq '10:00') (Fmt 600)
    Need ((Fmt 3600) -eq '1:00:00') (Fmt 3600)
    Need ((Fmt 3725) -eq '1:02:05') (Fmt 3725)
    Need ((Fmt -5) -eq '00:00') (Fmt -5)
}
T 'Video player button captions are distinct and descriptive' {
    $v = @{}
    foreach ($n in 'PlayText', 'PauseText', 'StopText') { $v[$n] = [NativeMfPlayer].GetField($n, $NP_S).GetRawConstantValue() }
    Need ($v.PlayText -match 'PLAY') 'PlayText'; Need ($v.PauseText -match 'PAUSE') 'PauseText'; Need ($v.StopText -match 'STOP') 'StopText'
    Need ($v.PlayText -ne $v.PauseText) 'play/pause captions identical'
    foreach ($s in $v.Values) { foreach ($ch in $s.ToCharArray()) { } }
}
T 'Video player controls tolerate a missing player (no NullReferenceException)' {
    foreach ($n in 'TogglePlayback', 'SeekFromSlider', 'RefreshPosition') { [void](Invoke-Private $n) }
    [void](Invoke-Private 'Skip' @([long]10))
    [void](Invoke-Private 'Skip' @([long]-10))
}
T 'Video player: PROPVARIANT time helpers return 0 without a player' {
    Need ((Invoke-Private 'ReadTime' @($true)) -eq 0) 'duration'
    Need ((Invoke-Private 'ReadTime' @($false)) -eq 0) 'position'
    [void](Invoke-Private 'SetPosition' @([long]10000000))
}


$audioFixtureBase64 = [ordered]@{
    '.mp3' = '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O7v2r0e5v+4mrXq/Vcv7VW539q7P03oq///5tkCIa8EKzBwEjEUNzHobDOX/8zjEtRLgaiAA5/qAN04EngypFgQNZaDZjCeQXkz5Uc0a2QxnSQxDD0wGAwuusI1t2IxPmbmqtXPIU3+KWFbkXN2r6pNWrXp+xVqckr2bq7V2Knf21cAEf3/7MtyQmgUBGEQYYgCZjkPGYh7/8zjEyBUQdiIM7/iAmuUce08Zkp6i+aeIE0hwdeYBqBqmBQheRgHAIMYB4AbmAEgBRf1cz61hhRW2r29Mu+P+q3fuRe1VnSt7Pnt/l7U+5item9C9dpa/1v//5eeZJEDDjEmgA7EeYqgWY4D/8zjE0hcIdhQA7/qAshgBAgmYLvRwmGtCsZgNgLobCLh6krGqhIDoyLFIeCKhTUH7ldwltuYXsKLOftKZS9C3Edq/eTurtR+udKXI0KsznTc29qLUaF21gAAGaJOfv/+pE3AhtrABAJhIKGL/8zjE1Bh42hlI58SI8amYjsbxtpqRc9nXWPyYlwYRnhMGmc6YwQJhwHIPs4f+MU9vB/X7d38T/rcz/f6v/sL3p0K9/3N6rPXJqqAACAUj9c/7kEryS9AwQFo/DMehAz4PTlr2NoyyQ98xNjH/8zjE0RdYdhQA1/hkTAIDAwCWMEIg8wDwsTAVAeLUrmdmVXTT+u3Zv/Z09f/6/q0fej9Xu/bsXb66auAvcktuwz/WGH6wx3TxteAMABhgaGCssLM5OtYdWd+2n06R3gBkcMcHvwH+I9I7M/D/8zjE0hQIdioU57iAD/EfEM/+B/u/Az/8PeIMiCOr6D3yGRBHz+P934O/3p/d+nfm0HrwPiEGT8A86QzAzv7qCBjIRGASCFwQNBL/MghcySazBgnMFCH/LGkO0sECAQLgf/A9o4DDrgBpABD/8zjE4BPQbiX0xzxgRAGQgRCcDDBggCgMCwt/E3B6whCQ3w/IL6COBXRAMZkZ4pEGI34x45QpQdBFRcZiTpSUXjH8jyeHAShOkHKKzU4pJf+ViKFI1J8xPk4ZIqpLoq/88XzE+XEjQvmpugb/8zjE7xjQXnT/XBgDyter//5omam6BsaA6DgEJEVuTCZZn8LVTEFNRVVVTEFNRTMuMTAwVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVX/8zjE6iiajmADnKAAVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVX/8zjEoAAAA0gBwAAAVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVU='
    '.wav' = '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'
    '.ogg' = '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'
    '.aiff' = 'Rk9STQAAKz5BSUZGQ09NTQAAABIAAQAAFYgAEEANrEQAAAAAAABTU05EAAArGAAAAAAAAAAAAAAE4wmxDlkSyBbqGrEeDCDvI00lHiZZJvom/yZmJTQjbCEVHjoa5RckEwYOmwn2BSkAR/tk9pTx6e136VDlg+Ih3zfc0dr52bXZC9j+2Y3at9x33sXhmeTo6KPsvPEj9cX6kP9yBFUJJw3UEkoWdhpIHbEgoiMPJPAmPSbwJwYmfyVeI6chYB6TG0sXlhOCDx8KgAW2ANb78vce8m7t9enE5e3ift+G3RDbJ9nS2RbY99l12o3cPN574UHkgugx7EHwn/U8+gP+4wPHCJwNTxHMFgEZ3h1TIFIi0CTBJh8m4ycLJpclhyPgIake6xuxGAcT/Q+iCwkGQwFk/ID3qfL07nTqOuZX4tzf1t1R21fZ8dkk2PPZX9pm3ATeM+Dq5B3nwevG8B30s/l3/lUDOQgRDMkRTBWLGXMc9CACIo4kkCX/JtUnDyasJa0kFyHxH0EcFBh3FHcQJAuRBs8B8v0O+DXze+706rHmw+M84Cfdk9uJ2hLZM9jw2UvaQNvO3ezglOO651LrTe+b9Cv46v3GAqsHhgxCEMwVFBkGHJQfryJLJF0l3SbEJxAmvyXSJE0iNh+WHHcY5RTvEKYMGQdcAoH9nPjA9ALvdOsp5zHjneB73djbvto12UXY8Nk42hzbmd2o4EDjWebk6tXvGvOj+F79OAIdBvoLuhBLFJsYmBwyH1siBiQoJbgmsicPJtAl9SSBInof6RzYGVIVZxEmDKAH5wMP/ir5TfSK7/broueg4//g0N4e2/PaWtlY2PLZKNn722bdZd/u4vnmeOpd7przHffT/KoBjwZtCzIPyRQhGCkbzx8FIb8j8SWSJp0nDSbfJhUksiK8IDodNxm+Fd4Rpg0nCHMDnf64+dn1E/B47BzoD+Rj4SbeZdwr2oHZbtj22RrZ29s13SPfnuKa5gzp5+4b8pb3SPwcAQAF4QqpD0cTpxe4G2oeriF2I7glayaHJwgm7CY0JOIi/CCKHZUaKRZTEiQNrAj+BCv/R/pm9Zzw++yX6IHkyeF/3q/cZdqq2YXY+9kO2b3bBtzk30/iPeWj6XLtnfIR9r37jwByBVQKIA7DEysXRhsEHlUhLCN+JUEmbicBJvcmUSUQIzsg2B3xGpIWyBKiDjIJiAS4/9X68/Yl8X/tE+jz5TDh2N763KDa1dmf2QPZBNmi2tncp98C4eHlOuj/7R/xjPYz+wH/5ATGCZYOPxKvFtManB36IOAjQSUVJlMm+CcAJmslPCN4ISQeTBr5FzsTHw62ChIFRQBk+4H2r/IE7ZDpZ+WY4jTfR9ze2wLZu9kN2PzZiNqu3GvetuGH5NPojOyj8Qj1qfp0/1UEOQkLDboSMRZfGjMdniCSIwMk5yY3Ju0nByaEJWYjsiFvHqUbYBetE5oPOQqbBdIA8vwO9zryie4O6dzmAuKR35bdHdsx2djZGdj22XDahdwx3m3hL+Ru6BvsKPCF9SD55/7HA6sIgQ00EbIV6hnJHUAgQiLDJLcmGCbgJwwmmyWPI+shuB78G8UYHRQVD7wLJAZfAYH8nPfF8w/ujepR5m3i79/m3V7bYdn42SfY8tla2l7b+d4l4NjkCeer667wA/SY+Vv+OAMdB/UMrhEzFXMZXRzhH/EigSSGJfgm0icPJrAltSQiIf8fUhwoGI0UjxA+C6wG7AIP/Sr4UfOW7w3qyebZ40/gON2h25TaGdk32PDZR9o528Pd3uCD46fnPOs174H0EPjO/aoCjwdqDCYQsxT7GPAcgR+eIj0kUiXVJsEnECbCJdkkWCJEH6ccihj7FQgQvww0B3gCnf24+Nz0He+O60HnR+Ow4Izd5dvI2jzZSdjw2TXaFtuP3ZrgMONF5s7qve8A84j4Q/0cAgEG3gufEDEUgxiCHB4fSiH4JB0lsSauJw8m0yX7JIsihx/5HOsZaBV/EUAMuwgDAyv+Rvlp9KXwEOu657bkE+Dh3izb/tpi2V3Y8tkl2fTbXN1X397i5uZi6kbugPMC97f8jgFyBlELFg+vFAkYEhu7HvQhsCPmJYsmmScMJuImHCS8IskgSh1KGdQV9RG/DUEIjgO5/tX59fUu8JLsNOgm5HjhON503Dfaidly2PfZGNnV2yzdF9+O4ofl9+nQ7gLyfPcs/AAA5AXECo4PLBOOF6EbVh6cIWcjrSViJoInBybuJjok7CMJIJodpxo+FmsSPg3HCRkER/9j+oL1t/EV7LDol+Td4ZDevtxx2rPZitj92QzZuNr93NjfP+Iq5Y7pW+2E8fb2ovtyAFUFNwoEDqkTEhcvGu8eQyEdI3IlOCZpJv8m+SZWJRkjRyDnHgMapxbfErsOTAmkBNT/8vsP9kHxme0s6QrlReHr3wncrdre2aTZBdkC2Zza0dya3vLhz+Um6OjtB/Fy9hf65f/HBKoJeg4kEpUWvBqHHegg0CM1JQwmTib2JwImcSVFI4MhMx5eGw4XUhM4DtAKLQViAID7nfbL8h7tqel+5a3iRt9X3OrbC9nA2Q/Y+9mD2qbcX96n4Xbkv+h17Ivw7vWO+lj/OQQcCPANnxIYFkgaHh2LIIIi9iTeJjEm6ycIJoklbyO+IX4etxt0F8MTsw9UCrcF7wEP/Cr3VvKk7ijp8+YX4qPfpt0q2zrZ3tkc2PXZbNp93CbeXuEe5FnoBOwP8Gv1BfnL/qoDjwhlDRkRmRXSGbMdLSAyIrYkriYSJt4nDSafJZYj9iHGHw4b2Rg0FC4P1gs/BnsBnfy49+HzKu6n6mnmguMC3/bda9tr2f7ZKtjy2VbaVtvu3hbgx+P155Trle/p9Hz5P/4cAwEH2QyTERkVWxlHHM4f4SJzJHwl8SbOJw8mtCW8JC0iDR9jHDwYoxSnEFgLyAcIAiv9Rvhs87HvJ+rh5u/jYuBJ3a7bntog2TrY8NlD2jLbuN3R4HLjk+cm6x3vZ/P1+LL9jgJyB04MCxCZFOMY2hxtH44iLyRIJc4mvScQJsYl4CRiIlIftxyeGREVHxDZDE8HlAK6/dX4+PQ476jrWedd48Tgnd3z29PaRNlM2PHZMtoP24TdjeAf4zLmueql7ufzbfgn/P8B5AbBC4QQFxRrGGwcCx85IeokEiWqJqonDibWJgIklSKVIAoc/hl+FZcRWQzWCB8DSP5j+YX0wfAq69LnzOQn4PLeOtwK2mrZYdjz2SLZ7ttS3UrfzuLT5k3qLu5n8uf3m/xxAVYGNQr7D5UT8Rf8G6ce4iGiI9olgyaUJwsm5CYiJMYi1iBaHV0Z6RYNEdgNXAiqA9b+8foR9UnwrOxN6D3kjOFJ3oLcQtqR2XfY+NkV2c/bIt0K337ideXi6bjt6PJh9xD75ADHBagKcg8SE3UXixtBHoohWSOhJVomfScFJvEmQCT1IxYgqR26GlMWghJXDeIJNQRj/4D6nvXT8TDsyOiu5PLhot7N3H3au9mP2P7ZCtmy2vTcy98w4hjleelE7Wvx3PaG+1YAOQUbCekOjhL5Fxga2h4xIQ4jZiUvJmQm/ib7JlwlIiNTIPceFRq7FvYS1A5nCb8E8QAO+yz2XPG07UXpIeVZ4f3fGdy52ufZqtkH2QHZl9rI3I7e4+G95RHo0ezu8Vf1/PrJ/6sEjgleDgoSfBalGnId1iDBIyglAyZIJvQnAyZ2JU0jjyFCHnAbIxdpE1AO6wpJBX4Anfu59ufyOe3C6ZXlwuJZ32bc99sU2cbZEtj52X7antxT3pnhZOSq6F/scvDU9XL6PP8cBAAI1A2EEf4WMBoJHXkgciLpJNQmKyboJwkmjiV3I8khjB7IG4gX2hPMD24K0gYLASv8R/dy8r/uQeoL5izitt+23TfbRNnk2R7Y9Nln2nXcGt5Q4QzkRefu6/fwUfTq+a/+jgNyCEkM/hGAFboZnh0aICIiqSSkJgwm2ycOJqMlniQCIdQfHxvtGEoURg/wC1sGlwG6/NX3/fNF7sDqgeaY4xXgB91523XaBdkt2PHZUtpP2+PeCOC24+Lnfut978/0Yfki/f8C5Ae9DHgRABVDGTIcux/QImYkcSXqJssnECa3JcQkOCIbH3QcUBi5FL8QcgvjByQCSP1j+IjzzO9B6vjnBeN24FndvNuo2ifZPtjw2T/aK9uu3cPgYuN/5xDrBe9N89r4lv1xAlYHMgvwEH8UyxjEHFkffSIiJD0lxya5JxAmySXnJGwiXx/IHLEZJxU3EPMMagevAtb98fkU9FTvwutx53Pj2OCu3gHb3tpL2VDY8dku2gjbet1/4A/jH+aj6o3uzfNS+Av84wHIBqULaA/9FFIYVRv3Hygh2yQHJaImpicOJtkmCCSfIqIgGh0RGZMVrxFzDPEIOwNk/n/5ofTc8ETr6+fj5DvhBN5I3BXacdll2PTZINno20ndPd++4sDmN+oW7k7yzPd//FUBOQYZCuAPexPYF+Ubkh7RIZMjzyV7JpAnCibnJigkzyLjIGodbxn+FiQR8g13CMYD8v8O+i71ZfDH7GboU+Sg4VvekdxO2prZfNj52RPZydsZ3P3fbuJi5c3poe3P8kb29fvHAKsFjApXDvgTXRd0Gy0eeSFKI5UlUiZ4JwQm8yZFJP4jIiC5HcwaaBaZEnAN/AlRBH//nPq79e7xSuzh6MXlB+G03tzciNrE2ZXZANkI2a3a69y/3yDiBuVk6S3tUfHB9mr7OgAcBP8JzQ50EuEXARrGHh8g/iNZJScmXib8Jv0mYSUrI2AhBh4oGtAXDRLtDoEJ2wUNACv7SPZ48c7tXuk45W7iD98o3MXa8Nmv2QnY/9mS2r/cgt7U4avk/Oi67NXxPfXg+qz/jgRxCUMN7xJjFo4aXR3DILEjHCT6JkMm8icFJnslViObIVEegRs3F38TaQ8FCmQFmgC5+9X3AvJU7dzpreXX4mvfdt0E2x7ZzNkU2PjZedqV3EjeiuFS5JboSOxZ8Ln1V/of/wAD5Ai4DWoR5RYZGfQdZiBiIt0kyyYlJuYnCiaSJX8j1SGbHtobnRfxE+QPiArtBicBSPxj943y2e5a6iLmQuLJ38bdRNtO2evZIdjz2WPabtwP3kHg++Qx59fr3/A39M75k/5xA1YILQzjEWYVoxmIHQcgEiKbJJomBSbYJw4mqCWmJA0h4h8wHAEYYBReEAoLdgazAdb88fgZ82Du2uqZ5q7jKOAX3Ybbf9oL2TDY8dlO2kjb2N364KXjzudo62XvtfRG+Qb94wLIB6IMXRDmFSsZHBynH8AiWCRnJeQmyCcQJrslyyRCIigfhRxjGM8U1xCMC/4HQAJk/X/4pPPn71rrEecb44ngat3K27PaLtlB2PDZPNoj26PdteBR42zm+urs7zTzvvh6/VUCOgcWC9UQZRSzGK4cRh9sIhQkMiXAJrUnECbNJe4kdyJtH9kcxBk9FU8RDAyFB8sC8v4O+TH0b+/c64nniePs4L/eD9vp2lPZVNjx2SvaAdtw3XLf/uMM5o3qde608zf37/zHAasGiQtND+MUOhg/G+MfFiHNI/wlmiahJw0m3CYPJKkiryAqHSQZqRXGEYwNDAhXA4D+nPm99PfwXuwD5/nkT+EV3lfcINp52WnY9dkd2eHbP90w367ireYi6f/uNPKx92T8OQEdBf0KxA9hE78Xzxt+Hr8hhSPEJXMmiycJJuomLiTZIvAgeh2CGhMWPBILDZII4gQO/yr6SvWA8OHsfuhq5LXhbd6g3FnaotmB2PrZENnD2xDc8d9e4k/luOmK7bbyLPbZ+6sAjgVwCjsO3RNEF10bGB5nITsjiSVJJnMnAib1JkslByMvIMkd3xp9FrASiQ4XCWwEnP+5+tf2CvFl7Pro3OUb4cbe69yU2szZmtkB2QbZp9ri3LPfEeH05U/pFu048af2T/sdAAAE4wmxDlkSyBbqGrEeDCDvI00lHiZZJvom/yZmJTQjbCEVHjoa5RckEwYOmwn2BSkAR/tk9pTx6e136VDlg+Ih3zfc0dr52bXZC9j+2Y3at9x33sXhmeTo6KPsvPEj9cX6kP9yBFUJJw3UEkoWdhpIHbEgoiMPJPAmPSbwJwYmfyVeI6chYB6TG0sXlhOCDx8KgAW2ANb78vce8m7t9enE5e3ift+G3RDbJ9nS2RbY99l12o3cPN574UHkgugx7EHwn/U8+gP+4wPHCJwNTxHMFgEZ3h1TIFIi0CTBJh8m4ycLJpclhyPgIake6xuxGAcT/Q+iCwkGQwFk/ID3qfL07nTqOuZX4tzf1t1R21fZ8dkk2PPZX9pm3ATeM+Dq5B3nwevG8B30s/l3/lUDOQgRDMkRTBWLGXMc9CACIo4kkCX/JtUnDyasJa0kFyHxH0EcFBh3FHcQJAuRBs8B8v0O+DXze+706rHmw+M84Cfdk9uJ2hLZM9jw2UvaQNvO3ezglOO651LrTe+b9Cv46v3GAqsHhgxCEMwVFBkGHJQfryJLJF0l3SbEJxAmvyXSJE0iNh+WHHcY5RTvEKYMGQdcAoH9nPjA9ALvdOsp5zHjneB73djbvto12UXY8Nk42hzbmd2o4EDjWebk6tXvGvOj+F79OAIdBvoLuhBLFJsYmBwyH1siBiQoJbgmsicPJtAl9SSBInof6RzYGVIVZxEmDKAH5wMP/ir5TfSK7/broueg4//g0N4e2/PaWtlY2PLZKNn722bdZd/u4vnmeOpd7przHffT/KoBjwZtCzIPyRQhGCkbzx8FIb8j8SWSJp0nDSbfJhUksiK8IDodNxm+Fd4Rpg0nCHMDnf64+dn1E/B47BzoD+Rj4SbeZdwr2oHZbtj22RrZ29s13SPfnuKa5gzp5+4b8pb3SPwcAQAF4QqpD0cTpxe4G2oeriF2I7glayaHJwgm7CY0JOIi/CCKHZUaKRZTEiQNrAj+BCv/R/pm9Zzw++yX6IHkyeF/3q/cZdqq2YXY+9kO2b3bBtzk30/iPeWj6XLtnfIR9r37jwByBVQKIA7DEysXRhsEHlUhLCN+JUEmbicBJvcmUSUQIzsg2B3xGpIWyBKiDjIJiAS4/9X68/Yl8X/tE+jz5TDh2N763KDa1dmf2QPZBNmi2tncp98C4eHlOuj/7R/xjPYz+wH/5ATGCZYOPxKvFtManB36IOAjQSUVJlMm+CcAJmslPCN4ISQeTBr5FzsTHw62ChIFRQBk+4H2r/IE7ZDpZ+WY4jTfR9ze2wLZu9kN2PzZiNqu3GvetuGH5NPojOyj8Qj1qfp0/1UEOQkLDboSMRZfGjMdniCSIwMk5yY3Ju0nByaEJWYjsiFvHqUbYBetE5oPOQqbBdIA8vwO9zryie4O6dzmAuKR35bdHdsx2djZGdj22XDahdwx3m3hL+Ru6BvsKPCF9SD55/7HA6sIgQ00EbIV6hnJHUAgQiLDJLcmGCbgJwwmmyWPI+shuB78G8UYHRQVD7wLJAZfAYH8nPfF8w/ujepR5m3i79/m3V7bYdn42SfY8tla2l7b+d4l4NjkCeer667wA/SY+Vv+OAMdB/UMrhEzFXMZXRzhH/EigSSGJfgm0icPJrAltSQiIf8fUhwoGI0UjxA+C6wG7AIP/Sr4UfOW7w3qyebZ40/gON2h25TaGdk32PDZR9o528Pd3uCD46fnPOs174H0EPjO/aoCjwdqDCYQsxT7GPAcgR+eIj0kUiXVJsEnECbCJdkkWCJEH6ccihj7FQgQvww0B3gCnf24+Nz0He+O60HnR+Ow4Izd5dvI2jzZSdjw2TXaFtuP3ZrgMONF5s7qve8A84j4Q/0cAgEG3gufEDEUgxiCHB4fSiH4JB0lsSauJw8m0yX7JIsihx/5HOsZaBV/EUAMuwgDAyv+Rvlp9KXwEOu657bkE+Dh3izb/tpi2V3Y8tkl2fTbXN1X397i5uZi6kbugPMC97f8jgFyBlELFg+vFAkYEhu7HvQhsCPmJYsmmScMJuImHCS8IskgSh1KGdQV9RG/DUEIjgO5/tX59fUu8JLsNOgm5HjhON503Dfaidly2PfZGNnV2yzdF9+O4ofl9+nQ7gLyfPcs/AAA5AXECo4PLBOOF6EbVh6cIWcjrSViJoInBybuJjok7CMJIJodpxo+FmsSPg3HCRkER/9j+oL1t/EV7LDol+Td4ZDevtxx2rPZitj92QzZuNr93NjfP+Iq5Y7pW+2E8fb2ovtyAFUFNwoEDqkTEhcvGu8eQyEdI3IlOCZpJv8m+SZWJRkjRyDnHgMapxbfErsOTAmkBNT/8vsP9kHxme0s6QrlReHr3wncrdre2aTZBdkC2Zza0dya3vLhz+Um6OjtB/Fy9hf65f/HBKoJeg4kEpUWvBqHHegg0CM1JQwmTib2JwImcSVFI4MhMx5eGw4XUhM4DtAKLQViAID7nfbL8h7tqel+5a3iRt9X3OrbC9nA2Q/Y+9mD2qbcX96n4Xbkv+h17Ivw7vWO+lj/OQQcCPANnxIYFkgaHh2LIIIi9iTeJjEm6ycIJoklbyO+IX4etxt0F8MTsw9UCrcF7wEP/Cr3VvKk7ijp8+YX4qPfpt0q2zrZ3tkc2PXZbNp93CbeXuEe5FnoBOwP8Gv1BfnL/qoDjwhlDRkRmRXSGbMdLSAyIrYkriYSJt4nDSafJZYj9iHGHw4b2Rg0FC4P1gs/BnsBnfy49+HzKu6n6mnmguMC3/bda9tr2f7ZKtjy2VbaVtvu3hbgx+P155Trle/p9Hz5P/4cAwEH2QyTERkVWxlHHM4f4SJzJHwl8SbOJw8mtCW8JC0iDR9jHDwYoxSnEFgLyAcIAiv9Rvhs87HvJ+rh5u/jYuBJ3a7bntog2TrY8NlD2jLbuN3R4HLjk+cm6x3vZ/P1+LL9jgJyB04MCxCZFOMY2hxtH44iLyRIJc4mvScQJsYl4CRiIlIftxyeGREVHxDZDE8HlAK6/dX4+PQ476jrWedd48Tgnd3z29PaRNlM2PHZMtoP24TdjeAf4zLmueql7ufzbfgn/P8B5AbBC4QQFxRrGGwcCx85IeokEiWqJqonDibWJgIklSKVIAoc/hl+FZcRWQzWCB8DSP5j+YX0wfAq69LnzOQn4PLeOtwK2mrZYdjz2SLZ7ttS3UrfzuLT5k3qLu5n8uf3m/xxAVYGNQr7D5UT8Rf8G6ce4iGiI9olgyaUJwsm5CYiJMYi1iBaHV0Z6RYNEdgNXAiqA9b+8foR9UnwrOxN6D3kjOFJ3oLcQtqR2XfY+NkV2c/bIt0K337ideXi6bjt6PJh9xD75ADHBagKcg8SE3UXixtBHoohWSOhJVomfScFJvEmQCT1IxYgqR26GlMWghJXDeIJNQRj/4D6nvXT8TDsyOiu5PLhot7N3H3au9mP2P7ZCtmy2vTcy98w4hjleelE7Wvx3PaG+1YAOQUbCekOjhL5Fxga2h4xIQ4jZiUvJmQm/ib7JlwlIiNTIPceFRq7FvYS1A5nCb8E8QAO+yz2XPG07UXpIeVZ4f3fGdy52ufZqtkH2QHZl9rI3I7e4+G95RHo0ezu8Vf1/PrJ/6sEjgleDgoSfBalGnId1iDBIyglAyZIJvQnAyZ2JU0jjyFCHnAbIxdpE1AO6wpJBX4Anfu59ufyOe3C6ZXlwuJZ32bc99sU2cbZEtj52X7antxT3pnhZOSq6F/scvDU9XL6PP8cBAAI1A2EEf4WMBoJHXkgciLpJNQmKyboJwkmjiV3I8khjB7IG4gX2hPMD24K0gYLASv8R/dy8r/uQeoL5izitt+23TfbRNnk2R7Y9Nln2nXcGt5Q4QzkRefu6/fwUfTq+a/+jgNyCEkM/hGAFboZnh0aICIiqSSkJgwm2ycOJqMlniQCIdQfHxvtGEoURg/wC1sGlwG6/NX3/fNF7sDqgeaY4xXgB91523XaBdkt2PHZUtpP2+PeCOC24+Lnfut978/0Yfki/f8C5Ae9DHgRABVDGTIcux/QImYkcSXqJssnECa3JcQkOCIbH3QcUBi5FL8QcgvjByQCSP1j+IjzzO9B6vjnBeN24FndvNuo2ifZPtjw2T/aK9uu3cPgYuN/5xDrBe9N89r4lv1xAlYHMgvwEH8UyxjEHFkffSIiJD0lxya5JxAmySXnJGwiXx/IHLEZJxU3EPMMagevAtb98fkU9FTvwutx53Pj2OCu3gHb3tpL2VDY8dku2gjbet1/4A/jH+aj6o3uzfNS+Av84wHIBqULaA/9FFIYVRv3Hygh2yQHJaImpicOJtkmCCSfIqIgGh0RGZMVrxFzDPEIOwNk/n/5ofTc8ETr6+fj5DvhBN5I3BXacdll2PTZINno20ndPd++4sDmN+oW7k7yzPd//FUBOQYZCuAPexPYF+Ubkh7RIZMjzyV7JpAnCibnJigkzyLjIGodbxn+FiQR8g13CMYD8v8O+i71ZfDH7GboU+Sg4VvekdxO2prZfNj52RPZydsZ3P3fbuJi5c3poe3P8kb29fvHAKsFjApXDvgTXRd0Gy0eeSFKI5UlUiZ4JwQm8yZFJP4jIiC5HcwaaBaZEnAN/AlRBH//nPq79e7xSuzh6MXlB+G03tzciNrE2ZXZANkI2a3a69y/3yDiBuVk6S3tUfHB9mr7OgAcBP8JzQ50EuEXARrGHh8g/iNZJScmXib8Jv0mYSUrI2AhBh4oGtAXDRLtDoEJ2wUNACv7SPZ48c7tXuk45W7iD98o3MXa8Nmv2QnY/9mS2r/cgt7U4avk/Oi67NXxPfXg+qz/jgRxCUMN7xJjFo4aXR3DILEjHCT6JkMm8icFJnslViObIVEegRs3F38TaQ8FCmQFmgC5+9X3AvJU7dzpreXX4mvfdt0E2x7ZzNkU2PjZedqV3EjeiuFS5JboSOxZ8Ln1V/of/wAD5Ai4DWoR5RYZGfQdZiBiIt0kyyYlJuYnCiaSJX8j1SGbHtobnRfxE+QPiArtBicBSPxj943y2e5a6iLmQuLJ38bdRNtO2evZIdjz2WPabtwP3kHg++Qx59fr3/A39M75k/5xA1YILQzjEWYVoxmIHQcgEiKbJJomBSbYJw4mqCWmJA0h4h8wHAEYYBReEAoLdgazAdb88fgZ82Du2uqZ5q7jKOAX3Ybbf9oL2TDY8dlO2kjb2N364KXjzudo62XvtfRG+Qb94wLIB6IMXRDmFSsZHBynH8AiWCRnJeQmyCcQJrslyyRCIigfhRxjGM8U1xCMC/4HQAJk/X/4pPPn71rrEecb44ngat3K27PaLtlB2PDZPNoj26PdteBR42zm+urs7zTzvvh6/VUCOgcWC9UQZRSzGK4cRh9sIhQkMiXAJrUnECbNJe4kdyJtH9kcxBk9FU8RDAyFB8sC8v4O+TH0b+/c64nniePs4L/eD9vp2lPZVNjx2SvaAdtw3XLf/uMM5o3qde608zf37/zHAasGiQtND+MUOhg/G+MfFiHNI/wlmiahJw0m3CYPJKkiryAqHSQZqRXGEYwNDAhXA4D+nPm99PfwXuwD5/nkT+EV3lfcINp52WnY9dkd2eHbP90w367ireYi6f/uNPKx92T8OQEdBf0KxA9hE78Xzxt+Hr8hhSPEJXMmiycJJuomLiTZIvAgeh2CGhMWPBILDZII4gQO/yr6SvWA8OHsfuhq5LXhbd6g3FnaotmB2PrZENnD2xDc8d9e4k/luOmK7bbyLPbZ+6sAjgVwCjsO3RNEF10bGB5nITsjiSVJJnMnAib1JkslByMvIMkd3xp9FrASiQ4XCWwEnP+5+tf2CvFl7Pro3OUb4cbe69yU2szZmtkB2QbZp9ri3LPfEeH05U/pFu048af2T/sdAAAE4wmxDlkSyBbqGrEeDCDvI00lHiZZJvom/yZmJTQjbCEVHjoa5RckEwYOmwn2BSkAR/tk9pTx6e136VDlg+Ih3zfc0dr52bXZC9j+2Y3at9x33sXhmeTo6KPsvPEj9cX6kP9yBFUJJw3UEkoWdhpIHbEgoiMPJPAmPSbwJwYmfyVeI6chYB6TG0sXlhOCDx8KgAW2ANb78vce8m7t9enE5e3ift+G3RDbJ9nS2RbY99l12o3cPN574UHkgugx7EHwn/U8+gP+4wPHCJwNTxHMFgEZ3h1TIFIi0CTBJh8m4ycLJpclhyPgIake6xuxGAcT/Q+iCwkGQwFk/ID3qfL07nTqOuZX4tzf1t1R21fZ8dkk2PPZX9pm3ATeM+Dq5B3nwevG8B30s/l3/lUDOQgRDMkRTBWLGXMc9CACIo4kkCX/JtUnDyasJa0kFyHxH0EcFBh3FHcQJAuRBs8B8v0O+DXze+706rHmw+M84Cfdk9uJ2hLZM9jw2UvaQNvO3ezglOO651LrTe+b9Cv46v3GAqsHhgxCEMwVFBkGHJQfryJLJF0l3SbEJxAmvyXSJE0iNh+WHHcY5RTvEKYMGQdcAoH9nPjA9ALvdOsp5zHjneB73djbvto12UXY8Nk42hzbmd2o4EDjWebk6tXvGvOj+F79OAIdBvoLuhBLFJsYmBwyH1siBiQoJbgmsicPJtAl9SSBInof6RzYGVIVZxEmDKAH5wMP/ir5TfSK7/broueg4//g0N4e2/PaWtlY2PLZKNn722bdZd/u4vnmeOpd7przHffT/KoBjwZtCzIPyRQhGCkbzx8FIb8j8SWSJp0nDSbfJhUksiK8IDodNxm+Fd4Rpg0nCHMDnf64+dn1E/B47BzoD+Rj4SbeZdwr2oHZbtj22RrZ29s13SPfnuKa5gzp5+4b8pb3SPwcAQAF4QqpD0cTpxe4G2oeriF2I7glayaHJwgm7CY0JOIi/CCKHZUaKRZTEiQNrAj+BCv/R/pm9Zzw++yX6IHkyeF/3q/cZdqq2YXY+9kO2b3bBtzk30/iPeWj6XLtnfIR9r37jwByBVQKIA7DEysXRhsEHlUhLCN+JUEmbicBJvcmUSUQIzsg2B3xGpIWyBKiDjIJiAS4/9X68/Yl8X/tE+jz5TDh2N763KDa1dmf2QPZBNmi2tncp98C4eHlOuj/7R/xjPYz+wH/5ATGCZYOPxKvFtManB36IOAjQSUVJlMm+CcAJmslPCN4ISQeTBr5FzsTHw62ChIFRQBk+4H2r/IE7ZDpZ+WY4jTfR9ze2wLZu9kN2PzZiNqu3GvetuGH5NPojOyj8Qj1qfp0/1UEOQkLDboSMRZfGjMdniCSIwMk5yY3Ju0nByaEJWYjsiFvHqUbYBetE5oPOQqbBdIA8vwO9zryie4O6dzmAuKR35bdHdsx2djZGdj22XDahdwx3m3hL+Ru6BvsKPCF9SD55/7HA6sIgQ00EbIV6hnJHUAgQiLDJLcmGCbgJwwmmyWPI+shuB78G8UYHRQVD7wLJAZfAYH8nPfF8w/ujepR5m3i79/m3V7bYdn42SfY8tla2l7b+d4l4NjkCeer667wA/SY+Vv+OAMdB/UMrhEzFXMZXRzhH/EigSSGJfgm0icPJrAltSQiIf8fUhwoGI0UjxA+C6wG7AIP/Sr4UfOW7w3qyebZ40/gON2h25TaGdk32PDZR9o528Pd3uCD46fnPOs174H0EPjO/aoCjwdqDCYQsxT7GPAcgR+eIj0kUiXVJsEnECbCJdkkWCJEH6ccihj7FQgQvww0B3gCnf24+Nz0He+O60HnR+Ow4Izd5dvI2jzZSdjw2TXaFtuP3ZrgMONF5s7qve8A84j4Q/0cAgEG3gufEDEUgxiCHB4fSiH4JB0lsSauJw8m0yX7JIsihx/5HOsZaBV/EUAMuwgDAyv+Rvlp9KXwEOu657bkE+Dh3izb/tpi2V3Y8tkl2fTbXN1X397i5uZi6kbugPMC97f8jgFyBlELFg+vFAkYEhu7HvQhsCPmJYsmmScMJuImHCS8IskgSh1KGdQV9RG/DUEIjgO5/tX59fUu8JLsNOgm5HjhON503Dfaidly2PfZGNnV2yzdF9+O4ofl9+nQ7gLyfPcs/AAA5AXECo4PLBOOF6EbVh6cIWcjrSViJoInBybuJjok7CMJIJodpxo+FmsSPg3HCRkER/9j+oL1t/EV7LDol+Td4ZDevtxx2rPZitj92QzZuNr93NjfP+Iq5Y7pW+2E8fb2ovtyAFUFNwoEDqkTEhcvGu8eQyEdI3IlOCZpJv8m+SZWJRkjRyDnHgMapxbfErsOTAmkBNT/8vsP9kHxme0s6QrlReHr3wncrdre2aTZBdkC2Zza0dya3vLhz+Um6OjtB/Fy9hf65f/HBKoJeg4kEpUWvBqHHegg0CM1JQwmTib2JwImcSVFI4MhMx5eGw4XUhM4DtAKLQViAID7nfbL8h7tqel+5a3iRt9X3OrbC9nA2Q/Y+9mD2qbcX96n4Xbkv+h17Ivw7vWO+lj/OQQcCPANnxIYFkgaHh2LIIIi9iTeJjEm6ycIJoklbyO+IX4etxt0F8MTsw9UCrcF7wEP/Cr3VvKk7ijp8+YX4qPfpt0q2zrZ3tkc2PXZbNp93CbeXuEe5FnoBOwP8Gv1BfnL/qoDjwhlDRkRmRXSGbMdLSAyIrYkriYSJt4nDSafJZYj9iHGHw4b2Rg0FC4P1gs/BnsBnfy49+HzKu6n6mnmguMC3/bda9tr2f7ZKtjy2VbaVtvu3hbgx+P155Trle/p9Hz5P/4cAwEH2QyTERkVWxlHHM4f4SJzJHwl8SbOJw8mtCW8JC0iDR9jHDwYoxSnEFgLyAcIAiv9Rvhs87HvJ+rh5u/jYuBJ3a7bntog2TrY8NlD2jLbuN3R4HLjk+cm6x3vZ/P1+LI='
    '.aif' = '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'
    '.flac' = 'ZkxhQwAAACIEgASAAABvAAG0A+gA8AAAMgD3qH3c55781OTBsmUZAytEBAAALAwAAABMYXZmNjEuNy4xMDMBAAAAFAAAAGVuY29kZXI9TGF2ZjYxLjcuMTAzgQAgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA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'
    '.m4a' = 'AAAAHGZ0eXBNNEEgAAACAE00QSBpc29taXNvMgAAAAhmcmVlAAALGm1kYXTeAgBMYXZjNjEuMTkuMTAxAAI8qlqqCJ0hB0Sp4vfzX11WpLqpNxInPXKIj3HAO6u4e6uydjcW8bcW9xd4+teuz1PNNU7rbcPN3GuLZp4y6xgWgfzUAHJ5OByXH//foKlaq2Ls7LuJaDZrjPbblWU47E3LE46w2Ksz1xnqzPVmOsNysNysNajY59jn1spVKVSlUpVKVSlUpVKVSlUSUSUSUSUSUSUSUSUSUSUSUSUSUSUSUSUSUSUSUSUSUSUSUSUSUSUSUSUSVLLLLL9z+TfJvzW9b1LLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLLFFFFFFFFFFFFFFFwA9J7ayzLnXZUxC4E6bVNIU1XU51P/9X/3/WuNOLR5az1//p//P97I4uoev/9X/7v1gu9VJnr//l/6/voa1xVap26KCMG3fsB/t00kcbdGB+IUt32FOZWE88888l57zee73vOReirC5ZsHj5zcXO7VYLsVavB4sOplYYJUMlJaklopTvc073MpTyeaedT30+Xyn2D6fR75c2wA7bzvym5jooC9e4fJUhUUcZOjgU378/eo59+ez99CCAEYIK8LiRscZomNdZWZqyFYmmRnVOpvpISDBISDBISVBrAkJ+n02VfTn+nm9UNm7nv53k/IHgoeee3Ohbo3c/ObSPtwOeGjQViYU3xYGBgYkDMgwMONqoV7x9+AAOr1LSQoEUjHoRJoRE/+tfXPf7Z/p7v9nvrVrly5IlrX2/r5uXORh327OwP7QAAooooGMUZU9BoM6jyF24j5ywu3RMmtwINNOpau4HeWLOo3v7k8lVbbbY1U0cLLPuQyfBhn99AyfDYz+8IyfGYZ/fQH/j4DvvoQ/8fAXnhD/w4GveEDxzCz39wfJ8Ae+0D4+GO6PcH+Pis/ooTi3vRTpXMTwMxVMGZYuFyIQYi6wC6UQAUu2lwskAqRUHAA2jUg1kYhsWD+GpP/7+f/9031Xi75m+tb9fVXmnPXPFVrczQd13PtdyIInCCIIkWmWrmlRysmqYAFGdSVgBUANxYjT0Yu52uZLjhjWzs4Ezt3TOzwTEi3KfjN2YWc2kwRWIrGN4UHOSgv85L4CrDIZCJFwO7kOfAcdBAYDuD6tiw3ASAVY4/WJ9odYcoFQM8hx0K6AsVzDQcQ8xf4QO/8YOfSOv/WR4h1hkAWHOBzyKwAICwBxACAgAv+QdQcQ5hcjnyCBWBfWHtD1h1TwADeNRjWQiGxQmZSGNRPtd7r/6f8f/+L56nHzpie03zrnrep41xUTmpdDzeTHyM6O0k1WMmjVR28eHHhxqAvbJcL/6eADQb9NXh5eD66iiijXR0moqoRUTwMxiWPdTiunFRPEzmB4ZUgrxkvIuQZSqR9c78XtQuYXfCUWkHrkeAeAaDuCg1yHHgL4BAv4BsNSIke7gOfhBfIcfoPOz3UyqZpplwFEjmBdMA9obDUiYFhzkAQKwHANwMRwADgNRjWRhG5VmNRPlNZ/9f6//ycVeO1SZ9PVXd0uTLJznEB2i8jJYMjSy6zvz/b5d/ZlgASYTKm8sUSqAU/EHewO9gcbBdZB3LC3Lrd4uRXILGFmOSRXTBBkIrGynBXjJfSFBAZCgBzkc4F8AkX0h3B9uRQd0i5ALyOf2CfUHTA6pESOrkOPAc8i9h7Q0HbA8g6fAd/hBXtk6v8w98e4yANNOC4DGznliC6cAM/oD5B2wOIXA58ggXkPYHiHZI4uADiNSDWRhndRGR75q8//ra//9Sqtk3mca+PfnjLrrMlXTTZBU1WTVBEFIIgiRgRSo0rG6o0mVgClOxSahv8sN+5Sm2JRFzOlirprvdnZ2dnhz1uhJRe3SxrmJM8okXTguVZyDwiicH+A7ixgZTGnB7rvxfLEGqYXm4C8FQ0kv5L8sitFV34Pap4Fjx1j3DED08Bz8IOOBz+wb+kV7g6JFBUF0+4qAwB5MLkBP+QyFF4LpwCDzB47wYtrgDYNSDWKhoM5qURKJ+VK//i/t//+1apvNd1rXnv3+McVFSTJnOrg7ndZu6CIL5JRJTJRJRJRMaLGvHAIdk4fubyAajeqrDVWGMrlq4ld8m0MBS87rojMsotM7rWMKR5ZIuQVMSRieHBoJn+BLC3aXuvCMKZ5N3+6+USxvPjE8zFV34Kh6xH6Bf2h2hxDEF+QPCCvEIF/EIDqDiK/SHf4Djob/VI9AdwYAFCpBYBFQ8AVUECvIOgOoOYVA58gkVgVzD1B5hzcADgNRC2VBi1VmRQvlvWv/7n9f//03xOcuc6z4emmqzVa3rF5zqaF2+90WBowPUf8m0NbQiANz2/heul4BiE9wRraGNgTgZEDA790QtMiulmZSLOecgqQCDKYGWLIkefaOPQGQyGAoATwHPgL5BAcg7Q+qRQd8CwBVjn9orysdwdUioHOA4CsBkVzCQmBmSvfyHf4CuA4/I/OHoWYqF0oACAe4GmlET/lPMGytFR3+QSK0L+AfQHrwNxwADaNSDWNircxqJ+2rp//o1//5LPGSp1Pr39Na3rTnhMlbl2O67nyuCIIjJIpI2UmlRpM3VzdXN0gAPdchx4BUAN1XzI0R+/dfuprpKmul7CZ2vN2JnMiAkJCAkJD0wLAiYnlMTUirDIUFBYXA88BwCQkKDQUHXwHPgK8RexXUGQ5gCeAsAVwG/pF/UHeHbA4yO/gL8IOPQEi/gEB3SOqRHiO/wF8Br90PzJ/Kd8onBopQXARTOYGmRJE/qDgGZHEKkc+QSLyHiJ+wPsgd08ANo1INYoILlYIlE/bWaz/+96//j85rJ6mu+N+fv9vXF3at8ZFaznUDbbnttyIIgiJKJaJKJnRLa1jRZzwAw1qGXGX4oOdoa6LnWudFKJKJKJKC09s6btnsIrGhtIsRsSJ/Dj9J1MKxdnKkXnYvIrAcA5hIWHEOcDjgJDIdofbAsOuBYAuBXoFfMOIcQiRPAXwDgFh2hIcwxA9fIc/CDnkc/iHsD5hsAWMahUBgUPYF0gEegOQcwiQkc5AEitB8g7JGp4AOQ1BExLGxDopTI95pz//d9f/+bs8Jr1NeePnvzUXfjyut8VzoD91oWFyzyzy+Xf45ZzuAQCfINEkbIBTcUdbR5elueWc6wsLcMCVcAqRaB3W5IJnukVEoBBcwMsVCL2KeBcwJFEz2DvxfJhYi83Ad6DTDeHPzD7g6g6JFhvgOfAXkIDoCA2HXBf4Bz8IOexv9UmPsD4BqRYXBopRAFFzyYVTgJ/yHrnJTNJ34BBvj+Q8GLl8AFGNRB2SipbTiFdfXE/vf8pPe5aRJJEkkkjikkl/cAAAAAAAANDQ0NFsWxbGYONOyPWPuAiRyd8f749Wb+D6vteV4uxz8/Pz7dvHt27du3Dw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8Pl/jOaEjQqOAEINQvj05Bc85Wf/2X+fOruSIRCIRECAgHv7+/v7+/v7+4fD+YfA+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+PjgAAAAzJtb292AAAAbG12aGQAAAAAAAAAAAAAAAAAAAPoAAADIAABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAACXXRyYWsAAABcdGtoZAAAAAMAAAAAAAAAAAAAAAEAAAAAAAADIAAAAAAAAAAAAAAAAQEAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAACRlZHRzAAAAHGVsc3QAAAAAAAAAAQAAAyAAAAQAAAEAAAAAAdVtZGlhAAAAIG1kaGQAAAAAAAAAAAAAAAAAAD6AAAA2AFXEAAAAAAAtaGRscgAAAAAAAAAAc291bgAAAAAAAAAAAAAAAFNvdW5kSGFuZGxlcgAAAAGAbWluZgAAABBzbWhkAAAAAAAAAAAAAAAkZGluZgAAABxkcmVmAAAAAAAAAAEAAAAMdXJsIAAAAAEAAAFEc3RibAAAAGpzdHNkAAAAAAAAAAEAAABabXA0YQAAAAAAAAABAAAAAAAAAAAAAQAQAAAAAD6AAAAAAAA2ZXNkcwAAAAADgICAJQABAASAgIAXQBUAAAAAAGaAAABmgAWAgIAFFAhW5QAGgICAAQIAAAAgc3R0cwAAAAAAAAACAAAADQAABAAAAAABAAACAAAAABxzdHNjAAAAAAAAAAEAAAABAAAADgAAAAEAAABMc3RzegAAAAAAAAAAAAAADgAAAQsAAAEVAAAAvAAAAM4AAAC6AAAAwAAAALoAAADGAAAAugAAAM4AAADDAAAAtQAAAMMAAACrAAAAFHN0Y28AAAAAAAAAAQAAACwAAAAac2dwZAEAAAByb2xsAAAAAgAAAAH//wAAABxzYmdwAAAAAHJvbGwAAAABAAAADgAAAAEAAABhdWR0YQAAAFltZXRhAAAAAAAAACFoZGxyAAAAAAAAAABtZGlyYXBwbAAAAAAAAAAAAAAAACxpbHN0AAAAJKl0b28AAAAcZGF0YQAAAAEAAAAATGF2ZjYxLjcuMTAz'
    '.aac' = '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mhdvvdFgaMD1H/JtDW0IgDc9v4XrpeAYhPcEa2hjYE4GRAwO/dELTIrpZmUiznnIKkAgymBliyJHn2jj0BkMhgKAE8Bz4C+QQHIO0PqkUHfAsAVY5/aK8rHcHVIqBzgOArAZFcwkJgZkr38h3+ArgOPyPzh6FmKhdKAAgHuBppRE/5TzBsrRUd/kEitC/gH0B68DccD/8WBAGr/8ANo1INY2KtzGon7aun/+jX//ks8ZKnU+vf01retOeEyVuXY7rufK4IgiMkikjZSaVGkzdXN1c3SAA91yHHgFQA3VfMjRH791+6mukqa6XsJna83YmcyICQkICQkPTAsCJieUxNSKsMhQUFhcDzwHAJCQoNBQdfAc+ArxF7FdQZDmAJ4CwBXAb+kX9Qd4dsDjI7+Avwg49ASL+AQHdI6pEeI7/AXwGv3Q/Mn8p3yicGilBcBFM5gaZEkT+oOAZkcQqRz5BIvIeIn7A+yB3Tz/8WBAGV/8ANo1INYoILlYIlE/bWaz/+96//j85rJ6mu+N+fv9vXF3at8ZFaznUDbbnttyIIgiJKJaJKJnRLa1jRZzwAw1qGXGX4oOdoa6LnWudFKJKJKJKC09s6btnsIrGhtIsRsSJ/Dj9J1MKxdnKkXnYvIrAcA5hIWHEOcDjgJDIdofbAsOuBYAuBXoFfMOIcQiRPAXwDgFh2hIcwxA9fIc/CDnkc/iHsD5hsAWMahUBgUPYF0gEegOQcwiQkc5AEitB8g7JGp4//FgQBef/ADkNQRMSxsQ6KUyPeac//3fX//m7PCa9TXnj5781F348rrfFc6A/daFhcs8s8vl3+OWc7gEAnyDRJGyAU3FHW0eXpbnlnOsLC3DAlXAKkWgd1uSCZ7pFRKAQXMDLFQi9ingXMCRRM9g78XyYWIvNwHeg0w3hz8w+4OoOiRYb4DnwF5CA6AgNh1wX+Ac/CDnsb/VJj7A+AakWFwaKUQBRc8mFU4Cf8h65yUzSd+AQb4/kPBi5fD/8WBAGV/8AUY1EHZKKltOIV19cT+9/yk97lpEkkSSSSOKSSX9wAAAAAAAA0NDQ0WxbFsZg407I9Y+4CJHJ3x/vj1Zv4Pq+15Xi7HPz8/Pt28e3bt27cPDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw+X+M5oSNCo4//FgQBZf/AEINQvj05Bc85Wf/2X+fOruSIRCIRECAgHv7+/v7+/v7+4fD+YfA+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+PjgA=='
    '.wma' = 'MCaydY5mzxGm2QCqAGLObOwBAAAAAAAABQAAAAECodyrjEepzxGO5ADADCBTZWgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB4bAAAAAAAAAIA+1d6xnQECAAAAAAAAAMAXUwIAAAAAABJ6AAAAAAAcDAAAAAAAAAIAAACADAAAgAwAAAB9AAC1A79fLqnPEY7jAMAMIFNlLgAAAAAAAAAR0tOruqnPEY7mAMAMIFNlBgAAAAAAQKTQ0gfj0hGX8ACgyV6oUGIAAAAAAAAAAQAoAFcATQAvAEUAbgBjAG8AZABpAG4AZwBTAGUAdAB0AGkAbgBnAHMAAAAAABoATABhAHYAZgA2ADEALgA3AC4AMQAwADMAAACRB9y3t6nPEY7mAMAMIFNlcgAAAAAAAABAnmn4TVvPEaj9AIBfXEQrUM3Dv49hzxGLsgCqALTiIAAAAAAAAAAAHAAAAAgAAAABAAAAAABhAQEAgD4AAKAPAACAABAACgAAAAAAAQAAAAAAAYAAgAABAABAUtGGHTHQEaOkAKDJA0j2ZAAAAAAAAABBUtGGHTHQEaOkAKDJA0j2AQAAAAIAFwBXAGkAbgBkAG8AdwBzACAATQBlAGQAaQBhACAAQQB1AGQAaQBvACAAVgA4AAAAAAACAGEBNiaydY5mzxGm2QCqAGLObDIZAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIAAAAAAAAAAQGCAAAJXY4AAAAAgAKVAQEAAAAACIAAAAAcDAAAgADAD/QAAAZTlH5ZT+eUfl+eA/ywFgPzeAq4PN571weEHS+fK4iOkZ/Puny/yZ4CbwAdPm8BOQA+Ap8AfOM5VYrA50/2x7pbPbzfm8o/K3/vity3xrS0/W3z6l/Q+ppRQmlFCUoQUhBSEFIQUgEgEgEgEgEgTExMTExMTExMTEw8TgECAAAAAAiAAAAAPAwAAIAAwg/0AAAHtMFIWn+CZ8BRgAeA/IAcEtY6HxTEvE5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk4BAwAAAAAIgAAAAFwMAACAAMMP9AAAA74qu2H8+6fXwHsACtebNFWJeE5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OAQQAAAAACIAAAAB8DAAAgADBD/QAAAO8gJStW6tM+AwIAfAfEAP4u82/oQkgF4BOTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTgEFAAAAAAiAAAAAnAwAAIAAvw/0AAAHDEhBf0VjYJfAfgAPgM8AHzgT9/tFBSBMPE5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk4BBgAAAAAIgAAAALwMAACAAMAP9AAABwxNR2TWNR4D5gBcRsriOH7WFWJh4E5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OAQcAAAAACIAAAADcDAAAgAC/D/QAAAcMAlCH7+sbPk8B5YA+A5kALYasBfumgJIBeE5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTgEIAAAAAAiAAAAA/AwAAIAAwg/0AAADukIStrX894CuAB8B6wAZ8nmqaQgmHk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk4BCQAAAAAIgAAAABwNAACAAMMP9AAAA7pqO38BDQBUeA9wAHEEsakw8E5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OAQoAAAAACIAAAAA8DQAAgADCD/QAAAO6ShC2t/z3gK9ADwHpAA4h/NUUlAMPAE5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTgELAAAAAAiAAAAAXA0AAIAAvw/0AAAHBIBSh8/rHwbPAegAHgOPADzjP5fqmkIJh4BOTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk4BDAAAAAAIgAAAAHwNAACAAMAP9AAABwTFV2HSlR4D5gA/kyuI8fpY1JiXgE5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OAQ0AAAAACIAAAACcDQAAgAC/D/QAAAcEkBJfUVj+EfAfaAHgNHAFxLef3+kUlAMS8E5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTgEOAAAAAAiAAAAAvA0AAIAAwQ/0AAAHtIBShat9aZ8BfgAeA+gAawPrHfPkpAJeTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk4BDwAAAAAIgAAAANwNAACAAMMP9AAAA74qu2P8/nwLwHsgCt+bFFWJeE5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OARAAAAAACIAAAAD8DQAAgADCD/QAAAO+AkrT7BM+ApEAfAfeAOCSsdL4JiXgTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTgERAAAAAAiAAAAAHA4AAIAAvw/0AAADgJCEv1rzVaZ8B1AA+A90AcF3vN2+ihJAJeBOTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk4BEgAAAAAIgAAAADwOAACAAMAP9AAABwxNR2RWNx+A98AfATyANcR1P7FFWJeATk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OARMAAAAACIAAAABcDgAAgADAD/QAAAcMSUB+msbAXgPOAHwFqgBbDUtftNATEvBOTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTgEUAAAAAAiAAAAAfA4AAIAAwA/0AAAHuASEUreUYJjwGlgD4D7gAdPmrG436EEgPE5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk4BFQAAAAAIgAAAAJwOAACAAMMP9AAAA7pqFbR/PeAlMAfAecAH5eaNIRMPAE5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIIAABFdLgqgAgAAYACEARYAAAAACIAAAAC8DgAAgADDD/QAAAO6agW0/z3gJYADwHmABgPzQpKJh4BOTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTgEXAAAAAAiAAAAA3A4AAIAAwA/0AAADhAJRQt5TWmPAagAHgPnAB0+esbifpQCQ8E5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk4BGAAAAAAIgAAAAPwOAACAAMAP9AAABwTFUPk1j4C8B6AAeAssAPOMrX6NIRMPAE5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OARkAAAAACIAAAAAcDwAAgADAD/QAAAcExVL4Vj2/wHvAB4CgwBrTn0/oU1JiXk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'alac_m4a' = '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'
    'alac_caf' = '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'
    'opus_mono' = 'T2dnUwACAAAAAAAAAADfmGNgAAAAAIFVWH0BFk9wdXNIZWFkAQE4AYC7AAAAAAEBAABPZ2dTAAAAAAAAAAAAAN+YY2ABAAAAjndrSgE9T3B1c1RhZ3MMAAAATGF2ZjYxLjcuMTAzAQAAAB0AAABlbmNvZGVyPUxhdmM2MS4xOS4xMDEgbGlib3B1c09nZ1MAAIC7AAAAAAAA35hjYAIAAAAgk2szMgMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMD+P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/+T2dnUwAEuLwAAAAAAADfmGNgAwAAAPIt4mQBA/j//g=='
    'opus_stereo' = 'T2dnUwACAAAAAAAAAABAwNoJAAAAAJijQpsBF09wdXNIZWFkAQI4AYC7AAAAAAEBAQABT2dnUwAAAAAAAAAAAABAwNoJAQAAAH+Ys0sBPU9wdXNUYWdzDAAAAExhdmY2MS43LjEwMwEAAAAdAAAAZW5jb2Rlcj1MYXZjNjEuMTkuMTAxIGxpYm9wdXNPZ2dTAACAuwAAAAAAAEDA2gkCAAAAqkhKTzIDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDA/z//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//k9nZ1MABLi8AAAAAAAAQMDaCQMAAACM0IFPAQP8//4='
    'opus_5_1' = 'T2dnUwACAAAAAAAAAABQ5E3GAAAAAKzUIF4BG09wdXNIZWFkAQY4AYC7AAAAAAEEAgAEAQIDBU9nZ1MAAAAAAAAAAAAAUORNxgEAAABvumpjAT1PcHVzVGFncwwAAABMYXZmNjEuNy4xMDMBAAAAHQAAAGVuY29kZXI9TGF2YzYxLjE5LjEwMSBsaWJvcHVzT2dnUwAAgLsAAAAAAABQ5E3GAgAAAJOOLpYyDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw/8Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//78Av/+/AL//vgC//6Y//5PZ2dTAAS4vAAAAAAAAFDkTcYDAAAA1vYE/AEP/AL//vwC//74Av/+mP/+'
    'opus_7_1' = 'T2dnUwACAAAAAAAAAAAwjqyGAAAAAMbJ7ngBHU9wdXNIZWFkAQg4AYC7AAAAAAEFAwAGAQIDBAUHT2dnUwAAAAAAAAAAAAAwjqyGAQAAAJVJpcEBPU9wdXNUYWdzDAAAAExhdmY2MS43LjEwMwEAAAAdAAAAZW5jb2Rlcj1MYXZjNjEuMTkuMTAxIGxpYm9wdXNPZ2dTAACAuwAAAAAAADCOrIYCAAAA+zDHIzIqLS4uLi4uLi4uLi4uLi4uLi4uLi4uLi4uLi4uLi4uLi4uLi4uLi4uLi4uLi4uLi4uLvwC//78Av/+/AL//ngZC+ZbcaDXOa7F3PuZaAbZNt7/FduJPFf0AJj//vwC//78Av/+/AL//ngcCK9yJ+FE6lXx8MDV3hviYoQRMU7LnxTnZedlAJj//vwC//78Av/+/AL//ngdCK95yMlXwKISI/rvZ/Ms5m/n4u8wYdii8TzwvgCY//78Av/+/AL//vwC//54HQivecjJV8CiEiP672fzLOZv5+LvMGHYovE88TwAmP/+/AL//vwC//78Av/+eB0Ir3nIyVfAohIj+u9n8yz33eczpBDh2KL3LhF3AJj//vwC//78Av/+/AL//ngdCK95yMlXwKISI/rvZ/Ms9/49Mu8wYdiiEXcRdwCY//78Av/+/AL//vwC//54HQivecjJV8CiEiP672fzLOaQPTLvMGHYohF39y4AmP/+/AL//vwC//78Av/+eB0Ir3nIyVfAohIj+u9n8yz3/j0y7zBh2KIRdxF3AJj//vwC//78Av/+/AL//ngdCK95yMlXwKISI/rvZ/Ms5m/nM6QQ4dii9y73LgCY//78Av/+/AL//vwC//54HQivecjJV8CiEiP672fzLPf+PTLvMGHYohF3EXcAmP/+/AL//vwC//78Av/+eB0Ir3nIyVfAohIj+u9n8yzmb+fi7zBh2KL3LvcuAJj//vwC//78Av/+/AL//ngdCK95yMlXwKISI/rvZ/Ms5m/nM6QQ4dii9y73LgCY//78Av/+/AL//vwC//54HQivecjJV8CiEiP672fzLOZv5zOkEOHYovcu9y4AmP/+/AL//vwC//78Av/+eB0Ir3nIyVfAohIj+u9n8yzmb+czpBDh2KL3LvcuAJj//vwC//78Av/+/AL//ngdCK95yMlXwKISI/rvZ/Ms993nM6QQ4dii9y4RdwCY//78Av/+/AL//vwC//54HQivecjJV8CiEiP672fzLOZv5zOkEOHYovcu9y4AmP/+/AL//vwC//78Av/+eB0Ir3nIyVfAohIj+u9n8yzmb+czpBDh2KL3LvcuAJj//vwC//78Av/+/AL//ngdCK95yMlXwKISI/rvZ/Ms9/48i6QQ4diiEXcRdwCY//78Av/+/AL//vwC//54HQivecjJV8CiEiP672fzLOaQPIukEOHYohF39y4AmP/+/AL//vwC//78Av/+eB0Ir3nIyVfAohIj+u9n8yzmb+fi7zBh2KL3LvcuAJj//vwC//78Av/+/AL//ngdCK95yMlXwKISI/rvZ/Ms993n4u8wYdii9y4RdwCY//78Av/+/AL//vwC//54HQivecjJV8CiEiP672fzLOaQPTLvMGHYohF39y4AmP/+/AL//vwC//78Av/+eB0Ir3nIyVfAohIj+u9n8yzmkDyLpBDh2KIRd/cuAJj//vwC//78Av/+/AL//ngdCK95yMlXwKISI/rvZ/Ms5m/n4u8wYdii9y73LgCY//78Av/+/AL//vwC//54HQivecjJV8CiEiP672fzLOZv5+LvMGHYovcu9y4AmP/+/AL//vwC//78Av/+eB0Ir3nIyVfAohIj+u9n8yzmb+czpBDh2KL3LvcuAJj//vwC//78Av/+/AL//ngdCK95yMlXwKISI/rvZ/Ms5m/nM6QQ4dii9y73LgCY//78Av/+/AL//vwC//54HQivecjJV8CiEiP672fzLOZv5zOkEOHYovcu9y4AmP/+/AL//vwC//78Av/+eB0Ir3nIyVfAohIj+u9n8yzmb+czpBDh2KL3LvcuAJj//vwC//78Av/+/AL//ngdCK95yMlXwKISI/rvZ/Ms5m/nM6QQ4dii9y73LgCY//78Av/+/AL//vwC//54HQivecjJV8CiEiP672fzLOZv5zOkEOHYovcu9y4AmP/+/AL//vwC//78Av/+eB0Ir3nIyVfAohIj+u9n8yzmb+czpBDh2KL3LvcuAJj//vwC//78Av/+/AL//ngdCK95yMlXwKISI/rvZ/Ms5m/nM6QQ4dii9y73LgCY//78Av/+/AL//vwC//54HQivecjJV8CiEiP672fzLOZv5zOkEOHYovcu9y4AmP/+/AL//vwC//78Av/+eB0Ir3nIyVfAohIj+u9n8yzmb+czpBDh2KL3LvcuAJj//vwC//78Av/+/AL//ngdCK95yMlXwKISI/rvZ/Ms5m/nM6QQ4dii9y73LgCY//78Av/+/AL//vwC//54HQivecjJV8CiEiP672fzLOZv5zOkEOHYovcu9y4AmP/+/AL//vwC//78Av/+eB0Ir3nIyVfAohIj+u9n8yzmb+czpBDh2KL3LvcuAJj//vwC//78Av/+/AL//ngdCK95yMlXwKISI/rvZ/Ms5m/nM6QQ4dii9y73LgCY//78Av/+/AL//vwC//54HQivecjJV8CiEiP672fzLOZv5zOkEOHYovcu9y4AmP/+/AL//vwC//78Av/+eB0Ir3nIyVfAohIj+u9n8yzmb+czpBDh2KL3LvcuAJj//vwC//78Av/+/AL//ngdCK95yMlXwKISI/rvZ/Ms5m/nM6QQ4dii9y73LgCY//78Av/+/AL//vwC//54HQivecjJV8CiEiP672fzLOZv5zOkEOHYovcu9y4AmP/+/AL//vwC//78Av/+eB0Ir3nIyVfAohIj+u9n8yzmb+czpBDh2KL3LvcuAJj//vwC//78Av/+/AL//ngdCK95yMlXwKISI/rvZ/Ms5m/nM6QQ4dii9y73LgCY//78Av/+/AL//vwC//54HQivecjJV8CiEiP672fzLOZv5zOkEOHYovcu9y4AmP/+/AL//vwC//78Av/+eB0Ir3nIyVfAohIj+u9n8yzmb+czpBDh2KL3LvcuAJj//vwC//78Av/+/AL//ngdCK95yMlXwKISI/rvZ/Ms5m/nM6QQ4dii9y73LgCY//78Av/+/AL//vwC//54HQivecjJV8CiEiP672fzLOZv5zOkEOHYovcu9y4AmP/+/AL//vwC//78Av/+eB0Ir3nIyVfAohIj+u9n8yzmb+czpBDh2KL3LvcuAJj//k9nZ1MABLi8AAAAAAAAMI6shgMAAAAeGY+sAS78Av/+/AL//vwC//54HQivecjJV8CiEiP672fzLOZv5zOkEOHYovcu9y4AmP/+'
    'opus_ogg' = 'T2dnUwACAAAAAAAAAABAwNoJAAAAAJijQpsBF09wdXNIZWFkAQI4AYC7AAAAAAEBAQABT2dnUwAAAAAAAAAAAABAwNoJAQAAAH+Ys0sBPU9wdXNUYWdzDAAAAExhdmY2MS43LjEwMwEAAAAdAAAAZW5jb2Rlcj1MYXZjNjEuMTkuMTAxIGxpYm9wdXNPZ2dTAACAuwAAAAAAAEDA2gkCAAAAqkhKTzIDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDA/z//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//vz//k9nZ1MABLi8AAAAAAAAQMDaCQMAAACM0IFPAQP8//4='
    'ogg_flac' = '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'
    'opus_3ch' = 'T2dnUwACAAAAAAAAAACWH8g0AAAAAGaXrEcBGE9wdXNIZWFkAQM4AYC7AAAAAAECAQACAU9nZ1MAAAAAAAAAAAAAlh/INAEAAABNe/NJAT1PcHVzVGFncwwAAABMYXZmNjEuNy4xMDMBAAAAHQAAAGVuY29kZXI9TGF2YzYxLjE5LjEwMSBsaWJvcHVzT2dnUwAAgLsAAAAAAACWH8g0AgAAAKDVezMyBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwf8Av/++P/+/AL//vj//vwC//74//78Av/++P/+/AL//vj//vwC//74//78Av/++P/+/AL//vj//vwC//74//78Av/++P/+/AL//vj//vwC//74//78Av/++P/+/AL//vj//vwC//74//78Av/++P/+/AL//vj//vwC//74//78Av/++P/+/AL//vj//vwC//74//78Av/++P/+/AL//vj//vwC//74//78Av/++P/+/AL//vj//vwC//74//78Av/++P/+/AL//vj//vwC//74//78Av/++P/+/AL//vj//vwC//74//78Av/++P/+/AL//vj//vwC//74//78Av/++P/+/AL//vj//vwC//74//78Av/++P/+/AL//vj//vwC//74//78Av/++P/+/AL//vj//vwC//74//78Av/++P/+/AL//vj//vwC//74//78Av/++P/+/AL//vj//k9nZ1MABLi8AAAAAAAAlh/INAMAAAAhOpQRAQf8Av/++P/+'
    'opus_4ch' = 'T2dnUwACAAAAAAAAAAA8iRHzAAAAABpXlUwBGU9wdXNIZWFkAQQ4AYC7AAAAAAECAgABAgNPZ2dTAAAAAAAAAAAAADyJEfMBAAAAm1mqnQE9T3B1c1RhZ3MMAAAATGF2ZjYxLjcuMTAzAQAAAB0AAABlbmNvZGVyPUxhdmM2MS4xOS4xMDEgbGlib3B1c09nZ1MAAIC7AAAAAAAAPIkR8wIAAACSCGmwMgcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcH/AL//vz//vwC//78//78Av/+/P/+/AL//vz//vwC//78//78Av/+/P/+/AL//vz//vwC//78//78Av/+/P/+/AL//vz//vwC//78//78Av/+/P/+/AL//vz//vwC//78//78Av/+/P/+/AL//vz//vwC//78//78Av/+/P/+/AL//vz//vwC//78//78Av/+/P/+/AL//vz//vwC//78//78Av/+/P/+/AL//vz//vwC//78//78Av/+/P/+/AL//vz//vwC//78//78Av/+/P/+/AL//vz//vwC//78//78Av/+/P/+/AL//vz//vwC//78//78Av/+/P/+/AL//vz//vwC//78//78Av/+/P/+/AL//vz//vwC//78//78Av/+/P/+/AL//vz//vwC//78//78Av/+/P/+/AL//vz//vwC//78//78Av/+/P/+/AL//vz//vwC//78//5PZ2dTAAS4vAAAAAAAADyJEfMDAAAAm7CEPgEH/AL//vz//g=='
    'opus_5ch' = 'T2dnUwACAAAAAAAAAABwv8kfAAAAAK7uMYcBGk9wdXNIZWFkAQU4AYC7AAAAAAEDAgAEAQIDT2dnUwAAAAAAAAAAAABwv8kfAQAAADSZ7N8BPU9wdXNUYWdzDAAAAExhdmY2MS43LjEwMwEAAAAdAAAAZW5jb2Rlcj1MYXZjNjEuMTkuMTAxIGxpYm9wdXNPZ2dTAACAuwAAAAAAAHC/yR8CAAAAwj+CLDILCwsLCwsLCwsLCwsLCwsLCwsLCwsLCwsLCwsLCwsLCwsLCwsLCwsLCwsLCwsLCwsLC/wC//78Av/++P/+/AL//vwC//74//78Av/+/AL//vj//vwC//78Av/++P/+/AL//vwC//74//78Av/+/AL//vj//vwC//78Av/++P/+/AL//vwC//74//78Av/+/AL//vj//vwC//78Av/++P/+/AL//vwC//74//78Av/+/AL//vj//vwC//78Av/++P/+/AL//vwC//74//78Av/+/AL//vj//vwC//78Av/++P/+/AL//vwC//74//78Av/+/AL//vj//vwC//78Av/++P/+/AL//vwC//74//78Av/+/AL//vj//vwC//78Av/++P/+/AL//vwC//74//78Av/+/AL//vj//vwC//78Av/++P/+/AL//vwC//74//78Av/+/AL//vj//vwC//78Av/++P/+/AL//vwC//74//78Av/+/AL//vj//vwC//78Av/++P/+/AL//vwC//74//78Av/+/AL//vj//vwC//78Av/++P/+/AL//vwC//74//78Av/+/AL//vj//vwC//78Av/++P/+/AL//vwC//74//78Av/+/AL//vj//vwC//78Av/++P/+/AL//vwC//74//78Av/+/AL//vj//vwC//78Av/++P/+/AL//vwC//74//78Av/+/AL//vj//vwC//78Av/++P/+/AL//vwC//74//78Av/+/AL//vj//vwC//78Av/++P/+/AL//vwC//74//5PZ2dTAAS4vAAAAAAAAHC/yR8DAAAAwrdsLwEL/AL//vwC//74//4='
    'opus_7ch' = 'T2dnUwACAAAAAAAAAAAMgcKwAAAAACNEOVUBHE9wdXNIZWFkAQc4AYC7AAAAAAEEAwAEAQIDBQZPZ2dTAAAAAAAAAAAAAAyBwrABAAAAcG1YLQE9T3B1c1RhZ3MMAAAATGF2ZjYxLjcuMTAzAQAAAB0AAABlbmNvZGVyPUxhdmM2MS4xOS4xMDEgbGlib3B1c09nZ1MAAIC7AAAAAAAADIHCsAIAAABjaXnzMg8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8PDw8P/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+/AL//vwC//78Av/+mP/+T2dnUwAEuLwAAAAAAAAMgcKwAwAAACcVZ2wBD/wC//78Av/+/AL//pj//g=='
}

# RFC 8486 family-3 fixtures: Q15 demixing matrices are embedded here.
$audioFixtureBase64['opus_family3_bad_channels'] = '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'
$audioFixtureBase64['opus_family3_identity'] = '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'
$audioFixtureBase64['opus_family3_mixed'] = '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'
$audioFixtureBase64['opus_family3_multistream'] = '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'
$audioFixtureBase64['opus_family3_nondiegetic'] = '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'
$audioFixtureBase64['opus_family3_swapped'] = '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'
$audioFixtureBase64['opus_family3_too_many_coupled'] = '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'
$audioFixtureBase64['opus_family3_truncated'] = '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'
$audioFixtureBase64['opus_family3_zero_streams'] = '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'
# Real libopus encodes (0.4 s): 440 Hz tone and 0.1 s-onset fixtures for mapping families 0/1, RFC 8486 Ambisonics (families 2 and 3) and single-speaker surround checks.
$audioFixtureBase64['opus_ref_stereo'] = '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'
$audioFixtureBase64['opus_onset_stereo'] = 'T2dnUwACAAAAAAAAAAAchIiBAAAAAMMOSUEBE09wdXNIZWFkAQI4AYC7AAAAAABPZ2dTAAAAAAAAAAAAAByEiIEBAAAAQyXwaAE+T3B1c1RhZ3MNAAAATGF2ZjYwLjE2LjEwMAEAAAAdAAAAZW5jb2Rlcj1MYXZjNjAuMzEuMTAyIGxpYm9wdXNPZ2dTAAQ4TAAAAAAAAByEiIECAAAA9EDstBUDAwMDA3NAQEZGO0RDR0hAREdCQiz8//78//78//78//78//58h/y/jXY3/TJoACjb1++HZFBKMh5BLmMVA0IY6rpPdsoxngQIfAUau41juYoED2YrwTCYk+nsuDl91G6RwgAFRUvDCJ4BrDReml7QZwAKfjbz+qtUF+77HsVlg+79uMNfmHV/iuDs3aF8Dh1RUKRkaD//fIf/geCdzLboR4xq6JUcc9PjrSqZBBkLQunUC7L3t5GPoY7MYXTHrSj2D8CvK/mMasLLjakyGFAxFgH5BJgbP3yIAmpxx0aKvTmImee+E5aDBszzUjL2eRr+YG0JAd879hvaVvHC20vp8uYLAGelLsJ3YaFzaqHFzyE25vCtkA98iAJqccdGir06IXjwYxMW1v5EQYtS7nnzwPRUKfn+6AS0mf2y3LwKbv5tYx6BmBhTjaHTBV2XahnymKWfJMROWkRs0P/6fIgCanHHNducUJJST5q3vwpUvkLz3lPlERFFW/3ce+7tnwbBPocyBJGflnYbx3HIemQOOJHnwq0AHMCuYYs6KzMCbJWDOnyIAmpxx0aKvTl+CijIt+NzHpX4TanqNI4JeYN1nJ7DfoNbV7HtxAr6uZSOXVTrfxxtz/i0ko/tNlDPfIgCanHHNducUiEvCDyLjqDjyf61K9NbysLcIxqay4ubZfydcT9F/4nRTJE+PWQmMI6UQJKkNeGeclCRL3ldgZ1WdD98iAJqccdGir1HbnKWrtTec/MlZ1Lh/t+Svj0SGqi/miARaEgwH1Cw1Y9JYqPpJSKPWLsjfD2WcPb4CDHi+lnZvhQPfIgCanHHRoq9IyVeU0K6x48h/7kCjV6UIwteN5EHcH4xLtx0xKZiPC/fIYeElypHfYMN6LGDCrefVLZa2PYpNK5gwmzQ/Pp8iAJqccc125xQklA/SiiPSFecNNOK5vkS2zFsD+Ns3pwuphNjJFoJJmUojKfn5Kq2ER+WajvZRIKkbTevXHiL4zy2PYvbIzp8iAJqccdGir1IIXAUho1hBmS+yZ1GVX2ppQMk+vLYCgBzs0LQ5cihDlVqFYNntD0eAHvXk5xN5pPUpKKynaTPfIgCanHHNducUijQ8eFLHp8O+QDAfj09zdXXapr5QV23CheJ4H47BPo3jHEcMdPDTyaGKa0CoH/TSGnRdYTjwbOzqz98iAJqccdGir1IJfsP+DsKHIHgl4QY9pFyrvoNDpUTiNOkjoekaCKwiVpQ6p/LkTLowlo+Y+RhVyDh18DqzmmlE+WgbJ4UD3yIAmpxxzXbnDslWystXMry/6tGxWGVhI78n8j5zDjJ53mRjC27llju8FszHEHfEOhRf6G79hmuKChqyBhkz/D/+nyIAmpxxzXbnFGPKIJ0EmV4+fL7aN/rkuSml6zzKTVUtP3Wvsla6U0INqhL0r9mVREj1Xlg4BRj2f+ck0eCrBVXOnwIAd1VSlCoZnJ33RJZusPewb6DlzRjW3Ca9F7vT8ozbDB5drc5I4hfYMAK'
$audioFixtureBase64['opus_onset_5_1'] = 'T2dnUwACAAAAAAAAAAC2lBx3AAAAACfo4xkBG09wdXNIZWFkAQY4AYC7AAAAAAEEAgAEAQIDBU9nZ1MAAAAAAAAAAAAAtpQcdwEAAAATSl6dAT5PcHVzVGFncw0AAABMYXZmNjAuMTYuMTAwAQAAAB0AAABlbmNvZGVyPUxhdmM2MC4zMS4xMDIgbGlib3B1c09nZ1MABDhMAAAAAAAAtpQcdwIAAADAkPynFRMVFBQUNzQ9PjYzQTw2OTU4Njg+I7wC//68Av/+SAYL8jRQHoSY//68Av/+vAL//kgICntyJ+FE6lCY//68Av/+vAL//kgHCnt5yMlXwJj//rwC//68Av/+SAcKe3nIyVfAmP/+vAL//rwC//5IBwp7ecjJV8CY//68Av/+vAL//kgqnzYDVzT8VlxvrEEEEXuswHdZmD1aUyvu98JuQECrJNgno4PGUWNRPIP4mP/+vAL//rwC//5IJ5ujX3Wc/ElK6yv4SqsM7fTxxqG5Bd1w14WmgQr5UbWkO9qIjO/W+Jj//rwC//68Av/+SDCboxJRRP31wglk101Q1G5MpODuS/mLAEJAIJnWIMrhzvtPALL6MERy9lJOs0BOyYyY//68Av/+vAL//kgxm6MRtBy/qJsboW+YEIJO1SrEmHBU9TaXFteSGaNc+ZbW/nO8jg+jXn+mXMWNVz8AmZj//rwC//68Av/+SCmbo191nPxJDsczsAqnMYlEC35JAx6wJExkD8CwHnpMg/CoD52WqJqu0Jj//rwC//68Av/+SCaboxdL3bAKoxDEdyqWldBXUUhqMfebRHgiT6yZJIGeJWAcPNPyqJj//rwC//68Av/+SDSboxG0HL+omffUjtXX94ihE9+nmcSfu9hWdBHy8iseUWSKaKYFPhcKHugGefXoyNky4a6AmP/+vAL//rwC//5IL5ujElbOI3Z7dowOZxr+enTUFBF/NfvX1knrZ2wmtpV8rOt9W/wp2JL0VCzh92mAmP/+vAL//rwC//5IKZujElbOH+oQ9nzQ9z2+h7+FDI+pN9WOkz95jNPkGQ7Xwb9Fkvs0zgGxmP/+vAL//rwC//5ILJujX3Wc/EkOxzP+Yg8eYka3JSe0TQB7BvzDo+fjE0uYGbeRcBDMNF6pCsCwmP/+vAL//rwC//5IKJujF1FfJisoUcZZeapv1TClg+XAwDFAkQgnB/1+IpTAj45Ner0sS/CY//68Av/+vAL//kgrm6NfdZz8SUoir2EFcwOAyWnKEWMD8h6wgneeiPSUq4gQqRZTI4BHrn8SgJj//rwC//68Av/+SCmboxJP2cm2dAyEAZ6zknBsOnCLLkRSoCjoxGtsOEBm3iGf8BSaSerPgJj//rwC//68Av/+SCuboxJWzh/qEPbrQuZSH4cfXVU0kbbRREWQ6JODCNUrqqSndI3VL5h2LpSgmP/+vAL//rwC//5IMZujEbQcv6Z00oK/sotWXuecTUnWZ1H+VXdUhpCzjCIeBYLLb0l5SzPMz8TbJl0JtXyY//68Av/+vAL//kgWBerF8BHnjRJt37/krOW2OPhrTfo4ypj//g=='
$audioFixtureBase64['opus_onset_amb'] = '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'
$audioFixtureBase64['opus_amb_1st'] = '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'
$audioFixtureBase64['opus_amb_1st_ns'] = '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'
$audioFixtureBase64['opus_amb_0th_ns'] = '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'
$audioFixtureBase64['opus_amb_2nd'] = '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'
$audioFixtureBase64['opus_amb_mixed'] = 'T2dnUwACAAAAAAAAAAABAAAAAAAAAOt19NcBGU9wdXNIZWFkAQQ4AYC7AAAAAAIDAAD/AQJPZ2dTAAAAAAAAAAAAAAEAAAABAAAAv336jwE+T3B1c1RhZ3MNAAAATGF2ZjYwLjE2LjEwMAEAAAAdAAAAZW5jb2Rlcj1MYXZjNjAuMzEuMTAyIGxpYm9wdXNPZ2dTAADAAwAAAAAAAAEAAAACAAAA5NUCugHBeESCAbdsRyTqAkZv+rYDjIE01uheAesbsV7vyXgY8gqzIUHM0aaf4Yqbhp1rgeoEnutAiitHUCgJ0EZTAHRNtp96w/QA+Xg8guFTpvQVDDgy7S0zWI/kdDFngD6KDlFVmk6Y/4mJ6gpgKhTnO4MGn2HF374LJYYEmA/VnuJcFbFncHemeILhU6b0FQw4Mu0tM1iP5HQxZ4A+ig5RVZpOmP+JieoKYCoU5zuDBp9hxd++CyWGBJgP1Z7iXBWxZ3B3pk9nZ1MAAIAHAAAAAAAAAQAAAAMAAABJOCJRAa14OqM/96yYhQNcJgpXn4ryjT1shUzAE+pBtmHnd/t3FMxYda81Esf3CyEFeFvhRniy9eJ9j7V4+mkp08t4N6CvoAyujdbR0OYjm97VyOHb0R50CAlSMMxC9uAAELFW6Nhmif/LoFY5zc9VeXBpMS12f93CrUp4oK+gDK6N1tHQ5iOb3tXI4dvRHnQICVIwzEL24AAQsVbo2GaJ/8ugVjnNz1V5cGkxLXZ/3cKtSk9nZ1MAAEALAAAAAAAAAQAAAAQAAADvyaxaAaR4MZujElFFAKzjUZtzIbzvkYf9xoYkZjRJyLfYYOyuGQ16hsiSDl+FlUmChd1GPvaUKYt4N5ujXkPqi6AYo441mugvvLlvBZ4ePe8OwdfUisWJd2hVwOYAHZAk73zZ3nf097uw+0AlYqLFtnp4m6NeQ+qLoBijjjWa6C+8uW8Fnh497w7B19SKxYl3aFXA5gAdkCTvfNned/T3u7D7QCViosW2ek9nZ1MAAAAPAAAAAAAAAQAAAAUAAABIT3wvAat4NpujEbQcv1IogXs5lrlkfa5wF9Te33BWlTkQWxUPztFKEhLDz0IPl1AspvVpV83301vOtUSVAng4m6NeQ+qLoBiji8AFNP5LKCsH3AwtX3aWHlFoiCS6/sueiQS6EKOIgp/6mF68W0W06iXa6Ly1WVV4m6NeQ+qLoBiji8AFNP5LKCsH3AwtX3aWHlFoiCS6/sueiQS6EKOIgp/6mF68W0W06iXa6Ly1WVVPZ2dTAADAEgAAAAAAAAEAAAAGAAAAcLMB6QGqeDGbo191nPxJM79xrY92fNj6vJMJmYzNpVj325zkp1T5ixDQ0Ww+r6m9cISNTupnjCNLeDqbo15D6ougGKOJZvaqeAYn3e2vOaea4Od7+G+FyQEA+HtqMGHM3qsvQsBbKVmTV6kRZYk73CGCxbZ6eJujXkPqi6AYo4lm9qp4Bifd7a85p5rg53v4b4XJAQD4e2owYczeqy9CwFspWZNXqRFliTvcIYLFtnpPZ2dTAACAFgAAAAAAAAEAAAAHAAAAHr/EvwGeeDGboxJTqkh6nGQFwBlbEMRm6eGNUQzAJ9FRQ+ZnEQCuYScHAuPL5ldEp/aTV8lIg1KjeDSbo15D6ougGKOJUaYST35P6kFRC7Riu20j8Y2qFr6hBYRD/00SsubCNX/sYI1z9VxZYts9eJujXkPqi6AYo4lRphJPfk/qQVELtGK7bSPxjaoWvqEFhEP/TRKy5sI1f+xgjXP1XFli2z1PZ2dTAABAGgAAAAAAAAEAAAAIAAAAAieDfAGleC6bo191nPxF716VElxffwytIzcZwY6mzukzsvtm/vOpedow/dAE/ntZBPrZKc4LeDmbo15D6ougGKOHAxNEGe2tChPO669Yv5O2p8bJt7gXrlLdOrGE+O1uO993+qUsCr0Khnn2AHli2zV4m6NeQ+qLoBijhwMTRBntrQoTzuuvWL+TtqfGybe4F65S3TqxhPjtbjvfd/qlLAq9CoZ59gB5Yts1T2dnUwAAAB4AAAAAAAABAAAACQAAABVepIYBoHgxm6MSUUUArOKgZ5gyFjbQmEDarZiLwro8R6/fdX7l7WNrsTPyLahACjNzY6GiTjSwAXg1m6NeQ+qLoBiji6/MroB6an4vetI3AnRk/8HwQgfxo0QCvsH1LzGTWY8G3TUakYbsTELFtnp4m6NeQ+qLoBiji6/MroB6an4vetI3AnRk/8HwQgfxo0QCvsH1LzGTWY8G3TUakYbsTELFtnpPZ2dTAADAIQAAAAAAAAEAAAAKAAAAVGJ+QQGmeC+boxJWzh/qER4tXCwRqTetonJyHbMqhVvWRLkSUW/69bkLbhJbgIqIE1pP1kW0XXg5m6NeQ+qLoBiji940AgXijS15rxBy2cYTed6yXqZsr1YiLF5zX5ZjO7iaOaxzIzerMczPn4HDutb9eJujXkPqi6AYo4veNAIF4o0tea8QctnGE3nesl6mbK9WIixec1+WYzu4mjmscyM3qzHMz5+Bw7rW/U9nZ1MAAIAlAAAAAAAAAQAAAAsAAAAjQgs0AYdIKJsrH3Wc/EkzslN5xNK8xn7KT/s0B9QoWMqGXBKgvooMhcGqQVN8sKJILZujXkPqi6AYo4bwveg4ubq5rIRurmwOX3x/c/4w+qXgKVaB2UFIEsJScTcLLUibo15D6ougGKOG8L3oOLm6uayEbq5sDl98f3P+MPql4ClWgdlBSBLCUnE3Cy1PZ2dTAABAKQAAAAAAAAEAAAAMAAAAAQvFCQGJSCybKtJRRP3BE+FTYbX3zNaaMjYoiABxTlNZsDVxHKT5iFx7wU7bTTQ6ciO3fkgsm6NeQ+qLoBijjgzm7ve2LutkkKxAaUOYIlUwVqltbgKhL43eMcBtvE9pm2BIm6NeQ+qLoBijjgzm7ve2LutkkKxAaUOYIlUwVqltbgKhL43eMcBtvE9pm2BPZ2dTAAAALQAAAAAAAAEAAAANAAAADbGQzQGYSC2bKx91nPxJSi+6efHPbIjKT2qJgjRG9pCgXHiQ8ygoVy/8U1D0SDlPUk8io0BIM5ujXkPqi6AYo4vk9tNCvTi0mePow/qljramfaippCfy6fL+aLTw/TkI2xFbgdHhIpsX4Eibo15D6ougGKOL5PbTQr04tJnj6MP6pY62pn2oqaQn8uny/mi08P05CNsRW4HR4SKbF+BPZ2dTAADAMAAAAAAAAAEAAAAOAAAARQ5kaAGSSDObKtJTqkhOoLKt8U9TznqnhVjkIVPzK4pOX441sX/Hm0bRzBP5yNnPn9RGYu8Fp//UAlhILZujXkPqi6AYo4bhjzWgndhBsGoOMYuCIQ6BwbA7TBKFGePpCjIZdSNRxFTy4kibo15D6ougGKOG4Y81oJ3YQbBqDjGLgiEOgcGwO0wShRnj6QoyGXUjUcRU8uJPZ2dTAACANAAAAAAAAAEAAAAPAAAAKo/PXgGXSDCbKtG0HL+ouNhqxaYKBo0dZg/opgij9WPZnFgxFeEFEXJ8/MFdDV959sm9sUOk34BIMZujXkPqi6AYo4vE1jE39ps4ESEZoAQsq/6H7rOMyaGmjaYYfGdT7xbhJnk34xu2sIBIm6NeQ+qLoBiji8TWMTf2mzgRIRmgBCyr/ofus4zJoaaNphh8Z1PvFuEmeTfjG7awgE9nZ1MAAEA4AAAAAAAAAQAAABAAAABwQaF5AYxILZsrH3Wc/EtVEntbtKZlIvuO7PvSSoY/pteuoHC5njgHYYgP5br9Xt/j7kfHhkgtm6NeQ+qLoBiji15Ijm37Ro9TesVYQGrxYde2WRMtOpihswOEkSwQP8c451dUSJujXkPqi6AYo4teSI5t+0aPU3rFWEBq8WHXtlkTLTqYobMDhJEsED/HOOdXVE9nZ1MAAAA8AAAAAAAAAQAAABEAAAD8r/CgAZFIKpsq0lFFAM5QSmR3GMNyiVMzdZj9pzIH4Pk9wbFEXmJdzfBsS64mJOJpUEgxm6NeQ+qLoBijjmBqyuSXiJ392BB0xgJ72E6TqhHcJWrA70YM9IOoNFBuj6CaLClAwEibo15D6ougGKOOYGrK5JeInf3YEHTGAnvYTpOqEdwlasDvRgz0g6g0UG6PoJosKUDAT2dnUwAAwD8AAAAAAAABAAAAEgAAAO2zhosBikgtmysfdZz8Re9M2KesvyhRMeHkXKAOD8OofHCQtFkl0lw9ke5aZimfpvHSpxmASCybo15D6ougGKOLnL3CdHCXLZtDN/+v+vlr3vb9QesuFnJv47Ls7xzfuslRQEibo15D6ougGKOLnL3CdHCXLZtDN/+v+vlr3vb9QesuFnJv47Ls7xzfuslRQE9nZ1MAAIBDAAAAAAAAAQAAABMAAAALD6krAY1ILpsq0lFFANDLbKmqqKMnS5wKmQSQPqDSAovONZADdeL9WCilys5Rqiw5mnZoQKBILZujXkPqi6AYo4uiKdT8poqtXULZC3qDaSsiRCIoCSrNAyt305A4ytXeGcNmv0ibo15D6ougGKOLoinU/KaKrV1C2Qt6g2krIkQiKAkqzQMrd9OQOMrV3hnDZr9PZ2dTAABARwAAAAAAAAEAAAAUAAAAJr+m6AGFSCqbKtG0HL+omyPfbzi2SS3cU2rHbiNkVWPLol0kk9B34Z37ByeW5dFetFBIK5ujXkPqi6AYo4lRqkJr9ZAkxnk5n0UF2CWJsiu1TmxX18RGvYGKQdsU1thIm6NeQ+qLoBijiVGqQmv1kCTGeTmfRQXYJYmyK7VObFfXxEa9gYpB2xTW2E9nZ1MAAABLAAAAAAAAAQAAABUAAADxg1QuAZdIOJsrH3Wc/EkzslKMphCC36Z2QR2SdW5ZD9OoK46CNK7UnGOqBSqVW+k9Q+JU0tQceGCbp7varAnISC2bo15D6ougGKOG8rGAnIFB0sDt1SNPs3gmdKSDUZeoseZhe+9sw0e2KHh0+kBIm6NeQ+qLoBijhvKxgJyBQdLA7dUjT7N4JnSkg1GXqLHmYXvvbMNHtih4dPpAT2dnUwAEOEwAAAAAAAABAAAAFgAAANKMehQBfdhCficbbyc9JPW0CWiwC89LV5+4FCkR9KByvKxkiZ3p3grPAy0Uix1ujPmpZrM52o7AR3Q1nevTp4BGhrkTtZ0kiRN7SBsGJqaC74epmiLKmXtGhn5/m0YZkDbnMQsfqYhIBiamgu+HqZoiypl7RoZ+f5tGGZA25zELH6mI'
$audioFixtureBase64['opus_amb_0th'] = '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'
$audioFixtureBase64['opus_amb_matrix'] = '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'
$audioFixtureBase64['opus_amb_matrix_ns'] = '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'
$audioFixtureBase64['opus_5_1_fc'] = 'T2dnUwACAAAAAAAAAAB1Wv5RAAAAABTB/RIBG09wdXNIZWFkAQY4AYC7AAAAAAEEAgAEAQIDBU9nZ1MAAAAAAAAAAAAAdVr+UQEAAACAM0alAT5PcHVzVGFncw0AAABMYXZmNjAuMTYuMTAwAQAAAB0AAABlbmNvZGVyPUxhdmM2MC4zMS4xMDIgbGlib3B1c09nZ1MABDhMAAAAAAAAdVr+UQIAAADGt76NFUU+NTo1NjI2Mzc5Lzo/OzYyLDAtILwC//68Av/+SDiCAbdsRyTqAkZv+rYDjIE01uheAesbsV7vyXgY8gqzIUHM0aaf4Yqbhp1rgeoEnutAiitHUCgJyJj//rwC//68Av/+SDGjP/esmIUDXCYKV5+K8o09bIVMwBPqQbZh53f7dxTMWHWvNRLH9wshBXhb4UZ4svXhmP/+vAL//rwC//5IKJujElFFAKzjUZtzIbzvkYf9xoYkZjRJyLfYYOyuGQ16hsiSDl+FlUaY//68Av/+vAL//kgtm6MRtBy/UiiBezmWuWR9rnAX1N7fcFaVORBbFQ/O0UoSEsPPQg+XUCym9WlXmP/+vAL//rwC//5IKJujX3Wc/Ekzv3Gtj3Z82Pq8kwmZjM2lWPfbnOSnVPmLENDRbD6vqbiY//68Av/+vAL//kgpm6MSU6pIepxkBcAZWxDEZunhjVEMwCfRUUPmZxEArmEnBwLjy+ZXRJiY//68Av/+vAL//kglm6NfdZz8Re9elRJcX38MrSM3GcGOps7pM7L7Zv7zqXnaMP3QBJj//rwC//68Av/+SCmboxJRRQCs4qBnmDIWNtCYQNqtmIvCujxHr991fuXtY2uxM/ItqEAKMpj//rwC//68Av/+SCaboxJWzh/qER4tXCwRqTetonJyHbMqhVvWRLkSUW/69bkLbhJbfJj//rwC//68Av/+SCqbo191nPxJM7JaENipSTRmE4y7N+CjBR9Vw10+RAb5Sc3RLAxz4SCL7ryY//68Av/+vAL//kgsm6MXUV8aT7fJ7hrKftSd+KIEwPIro3T5eRZvAgKjXmePM9HgEDKsRX45LMuY//68Av/+vAL//kgim6NfdZz8SUovYs/Z+oxsPYlXEqqrT7N8TYKvBw1iqBNVoJj//rwC//68Av/+SC2boxJTqkhOoO2BhAmZrEru00o/0fn7VxthT6qGl955aI8PCoyc2qcun7d5ekKY//68Av/+vAL//kgym6MSVs4iKkTv15lUxieEqNRM9lVMaWkPB9NNi18YTrXU3STnHUsDDGeaKY6GJ6SHqsCY//68Av/+vAL//kgum6MRtBy/3VPRB0tFOGMzf32mUaiKjE2fswxHg8BI/tA9baW94tLJtO04d1lanJj//rwC//68Av/+SCmboxJWziOHNo1orPwHxaECwM+4V4vDmtJ6vo2sETdIfRcylxysojH8gJj//rwC//68Av/+SCWbo191nPxF700rQG8WM37sXz3EUPBzMzYeO28jmvNNJuMYMqwcmP/+vAL//rwC//5IH5ujF0vdtppKYWs6aEtiMDfYi3MKrqEBFvsWESeWmeCY//68Av/+vAL//kgjnBtSVs4iKX9kr+3ZOfJNPlLE3T7njN9a9jrw3vimBneyVK6Y//68Av/+vAL//kggnBtSVs4iGy/lERIeQjHGHnsCyax6ksz0G8u+e0ooO6aY//68Av/+vAL//kgTBerF8BHniBXkQmOq6n5ehDZg4Jj//g=='
$audioFixtureBase64['opus_7_1_sl'] = 'T2dnUwACAAAAAAAAAADDZ6t0AAAAADWSjfgBHU9wdXNIZWFkAQg4AYC7AAAAAAEFAwAGAQIDBAUHT2dnUwAAAAAAAAAAAADDZ6t0AQAAAFKTSB8BPk9wdXNUYWdzDQAAAExhdmY2MC4xNi4xMDABAAAAHQAAAGVuY29kZXI9TGF2YzYwLjMxLjEwMiBsaWJvcHVzT2dnUwAEOEwAAAAAAADDZ6t0AgAAAPZb1Y0VJTU2NzU3NzY3Nzk5ODk5Ojk5OTlFvAL//rwQtLNSW4qEK6botICxZuUJbbwC//5IBgvyNFAehJj//rwC//68HrGy//mpUFyB+lRCYs/TsZ+mcBCcsJSFN0dVeyoprrwC//5ICAp7cifhROpQmP/+vAL//rwgs47QXFLo6E177agJIbJMZWQyCQI20Th0J3widAcKAa68Av/+SAcKe3nIyVfAmP/+vAL//rwhs47QXFLo6E18/S6PXEkHIzndVeqzs6qoINNsnD5IooOuvAL//kgHCnt5yMlXwJj//rwC//68H7OO0FTYQKmJGRBxTKPtwC89QP/6/3fK+BCGhZ4gga68Av/+SAcKe3nIyVfAmP/+vAL//rwhs47QXFLol7afIUFWkqJqVvxpw9p07gYXmadAb4cAKAGuvAL//kgHCnt5yMlXwJj//rwC//68IbOO0FTYQKmJIeANbsJj7oOyHpwDuA38E6xQZfl1TiqLrrwC//5IBwp7ecjJV8CY//68Av/+vCCzjtBcUujoTXvtqAkgVTs7Ep9fgruyvu8Frx/EgigBrrwC//5IBwp7ecjJV8CY//68Av/+vCGzjtBcUujoTXz9Lo9cIVFaFdmxCTFsS9DdfqDwziiig668Av/+SAcKe3nIyVfAmP/+vAL//rwhs47QVNhAqYkZEHFMovCE/kUgJQbiKLjV/ekNIDBSCAGuvAL//kgHCnt5yMlXwJj//rwC//68I7OO0FxS6Je2nyFBVpKiSPyE4QqgGibjZfUx6RPiug9YoAGuvAL//kgHCnt5yMlXwJj//rwC//68I7OO0FTYQKmJIeAJ9GKRbWu0SjX62PoDCA9bKFZZvhRAiouuvAL//kgHCnt5yMlXwJj//rwC//68IrOO0FxS6OhNe+2oCSBTOdHMuMi20vqIj7GWJMmwaKCgga68Av/+SAcKe3nIyVfAmP/+vAL//rwjs47QXFLo6E18/TgMo8Xj92Jg5bBV4dYaLQt0xoe4IMKig668Av/+SAcKe3nIyVfAmP/+vAL//rwjs47QVNhAqYkZEHFMou8FPriOon2VXXNvBaV85D5xFMgAAa68Av/+SAcKe3nIyVfAmP/+vAL//rwks47QXFLol7afIUFWkqJI/IThCqAaJuNj5hXQJE+G++9YgAGuvAL//kgHCnt5yMlXwJj//rwC//68I7OO0FTYQKmJIeANbsJj2uj9tEuuP0cxFcw0C9D59hRAqouuvAL//kgHCnt5yMlXwJj//rwC//68I7OO0FxS6OhNe+2oCSBTLhBn2H1NvRAxZAEjp3ilnSDQoIGuvAL//kgHCnt5yMlXwJj//rwC//68I7OO0FxS6OhNfP0sFRep4J2I+Aw7BTO8NvgDdkK7lwDACoOuvAL//kgHCnt5yMlXwJj//rwC//68I7OO0FTYQKmJGRBxTKLvBT64jqJ9lV1zbwWlfORuzJTIIAGuvAL//kgHCnt5yMlXwJj//rwC//68L7U4yYyTvIYK027/1SEP2ozI9ONf8i2MoauSd75JrbLIzBAvdKg32ugiCSIAKiCsvAL//kgHCnt5yMlXwJj//g=='

$audioFixtureBase64['alac_m4b'] = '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'
$audioFixtureBase64['.caf'] = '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'

$alacType = [AppDomain]::CurrentDomain.GetAssemblies() |
    ForEach-Object { $_.GetType('AlacDecoder', $false) } |
    Where-Object { $_ -ne $null } | Select-Object -First 1

T 'ALAC decoder is present and exposes DecodeNative' {
    Need ($null -ne $alacType) 'AlacDecoder type was not found in the compiled embedded C#'
    $m = $alacType.GetMethod('DecodeNative', [Reflection.BindingFlags]'Public,Static')
    Need ($null -ne $m) 'DecodeNative(string, out byte[], out int, out int, out int, out int) is missing'
}

$alacFixtureDir = Join-Path ([IO.Path]::GetTempPath()) ('alac_tests_' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($alacFixtureDir)

function Invoke-AlacNativeDecode {
    param([string]$Path)
    $method = $alacType.GetMethod('DecodeNative', [Reflection.BindingFlags]'Public,Static')
    $args = [object[]]@($Path, $null, 0, 0, 0, 0)
    $errorText = [string]$method.Invoke($null, $args)
    return [pscustomobject]@{
        Error = $errorText
        Pcm = $args[1]
        Channels = [int]$args[2]
        SampleRate = [int]$args[3]
        Bits = [int]$args[4]
        ChannelMask = [int]$args[5]
    }
}

$m4aAlac = Join-Path $alacFixtureDir 'baseline_stereo.m4a'
$m4bAlac = Join-Path $alacFixtureDir 'baseline_stereo.m4b'
$cafAlac = Join-Path $alacFixtureDir 'baseline_stereo.caf'
[IO.File]::WriteAllBytes($m4aAlac, [Convert]::FromBase64String($audioFixtureBase64['alac_m4a']))
[IO.File]::WriteAllBytes($m4bAlac, [Convert]::FromBase64String($audioFixtureBase64['alac_m4b']))
[IO.File]::WriteAllBytes($cafAlac, [Convert]::FromBase64String($audioFixtureBase64['alac_caf']))
$cafPcmFixture = Join-Path $alacFixtureDir 'pcm_stereo.caf'
[IO.File]::WriteAllBytes($cafPcmFixture, [Convert]::FromBase64String($audioFixtureBase64['.caf']))

function Write-CafBE32 {
    param([System.IO.Stream]$Stream, [uint32]$Value)
    $b = [byte[]]@(
        (($Value -shr 24) -band 255),
        (($Value -shr 16) -band 255),
        (($Value -shr 8) -band 255),
        ($Value -band 255)
    )
    $Stream.Write($b, 0, $b.Length)
}

function Write-CafBE64([System.IO.BinaryWriter]$w, [int64]$v) {
    for ($i = 7; $i -ge 0; $i--) {
        $w.Write([byte](($v -shr (8 * $i)) -band 0xFF))
    }
}

function New-CafPcmFixture {
    param(
        [Parameter(Mandatory=$true)][string]$Path,
        [Parameter(Mandatory=$true)][int]$Bits,
        [Parameter(Mandatory=$true)][byte[]]$Samples
    )

    $bytesPerSample = [int]($Bits / 8)
    if ($Samples.Length -eq 0 -or ($Samples.Length % $bytesPerSample) -ne 0) {
        throw 'Sample bytes must contain complete PCM samples.'
    }

    $ms = New-Object System.IO.MemoryStream
    try {
        # CAF file header.
        $ms.Write([byte[]](0x63,0x61,0x66,0x66,0,1,0,0), 0, 8)

        # desc chunk: mono, 44.1 kHz, signed big-endian packed LPCM.
        $desc = New-Object System.IO.MemoryStream
        try {
            $rate = [BitConverter]::GetBytes([double]44100.0)
            if ([BitConverter]::IsLittleEndian) { [Array]::Reverse($rate) }
            $desc.Write($rate, 0, $rate.Length)
            $desc.Write([byte[]](0x6C,0x70,0x63,0x6D), 0, 4) # lpcm
            Write-CafBE32 $desc 14 # SignedInteger | Packed | BigEndian
            Write-CafBE32 $desc ([uint32]$bytesPerSample)
            Write-CafBE32 $desc 1
            Write-CafBE32 $desc 1
            Write-CafBE32 $desc ([uint32]$Bits)
            $descBytes = $desc.ToArray()
        }
        finally { $desc.Dispose() }

        $ms.Write([byte[]](0x64,0x65,0x73,0x63), 0, 4) # desc
        Write-CafBE64 $ms ([int64]$descBytes.Length)
        $ms.Write($descBytes, 0, $descBytes.Length)

        # data chunk: zero edit count followed by raw sample bytes.
        $ms.Write([byte[]](0x64,0x61,0x74,0x61), 0, 4) # data
        Write-CafBE64 $ms ([int64](4 + $Samples.Length))
        Write-CafBE32 $ms 0
        $ms.Write($Samples, 0, $Samples.Length)
        [IO.File]::WriteAllBytes($Path, $ms.ToArray())
    }
    finally { $ms.Dispose() }
}

function Invoke-CafPcmDecode {
    param([string]$Path)
    $pcm = $null; $channels = 0; $sampleRate = 0; $channelMask = 0
    $errorText = [AudioDecoders]::DecodeCafPcm(
        $Path, [ref]$pcm, [ref]$channels, [ref]$sampleRate, [ref]$channelMask)
    return [pscustomobject]@{
        Error = [string]$errorText
        Pcm = $pcm
        Channels = [int]$channels
        SampleRate = [int]$sampleRate
        ChannelMask = [int]$channelMask
    }
}

$caf16Signed = Join-Path $alacFixtureDir 'signed_16bit_1000.caf'
$caf8Signed = Join-Path $alacFixtureDir 'signed_8bit_127.caf'
New-CafPcmFixture -Path $caf16Signed -Bits 16 -Samples ([byte[]](0xE8,0x03))
New-CafPcmFixture -Path $caf8Signed -Bits 8 -Samples ([byte[]](0x7F))

T 'ALAC M4A fixture: decodes to stereo 16-bit PCM' {
    $r = Invoke-AlacNativeDecode $m4aAlac
    Need ([string]::IsNullOrEmpty($r.Error)) "decoder returned: $($r.Error)"
    Need ($r.Channels -eq 2) "channels=$($r.Channels)"
    Need ($r.SampleRate -eq 44100) "sampleRate=$($r.SampleRate)"
    Need ($r.Bits -eq 16) "bits=$($r.Bits)"
    Need ($r.Pcm -and $r.Pcm.Length -gt 0) 'PCM output is empty'
}

T 'ALAC M4B fixture: decodes to stereo 16-bit PCM' {
    $r = Invoke-AlacNativeDecode $m4bAlac
    Need ([string]::IsNullOrEmpty($r.Error)) "M4B: $($r.Error)"
    Need ($r.Channels -eq 2) "M4B channels $($r.Channels)"
    Need ($r.SampleRate -eq 44100) "M4B sample rate $($r.SampleRate)"
    Need ($r.Bits -eq 16) "M4B bits $($r.Bits)"
    Need ($r.Pcm -and $r.Pcm.Length -gt 0) 'M4B PCM output is empty'
}

T 'ALAC CAF fixture: decodes to stereo 16-bit PCM' {
    $r = Invoke-AlacNativeDecode $cafAlac
    Need ([string]::IsNullOrEmpty($r.Error)) "decoder returned: $($r.Error)"
    Need ($r.Channels -eq 2) "channels=$($r.Channels)"
    Need ($r.SampleRate -eq 44100) "sampleRate=$($r.SampleRate)"
    Need ($r.Bits -eq 16) "bits=$($r.Bits)"
    Need ($r.Pcm -and $r.Pcm.Length -gt 0) 'PCM output is empty'
}

T 'CAF PCM signed 16-bit sample 03 E8 decodes to little-endian E8 03' {
    $r = Invoke-CafPcmDecode $caf16Signed
    Need ([string]::IsNullOrEmpty($r.Error)) "decoder returned: $($r.Error)"
    Need ($r.Channels -eq 1) "channels=$($r.Channels)"
    Need ($r.SampleRate -eq 44100) "sampleRate=$($r.SampleRate)"
    Need ($r.Pcm -and $r.Pcm.Length -eq 2) "PCM length=$($r.Pcm.Length)"
    Need ($r.Pcm[0] -eq 0xE8 -and $r.Pcm[1] -eq 0x03) ("expected E8 03, got {0:X2} {1:X2}" -f $r.Pcm[0], $r.Pcm[1])
}

T 'CAF PCM signed 8-bit sample 7F decodes to positive 16-bit PCM' {
    $r = Invoke-CafPcmDecode $caf8Signed
    Need ([string]::IsNullOrEmpty($r.Error)) "decoder returned: $($r.Error)"
    Need ($r.Channels -eq 1) "channels=$($r.Channels)"
    Need ($r.SampleRate -eq 44100) "sampleRate=$($r.SampleRate)"
    Need ($r.Pcm -and $r.Pcm.Length -eq 2) "PCM length=$($r.Pcm.Length)"
    # Signed 8-bit 0x7F is +127; normalized conversion should produce +32511 (0x7EFF).
    Need ($r.Pcm[0] -eq 0xFF -and $r.Pcm[1] -eq 0x7E) ("expected FF 7E, got {0:X2} {1:X2}" -f $r.Pcm[0], $r.Pcm[1])
}

T 'CAF PCM fixture: decodes and plays through OpenCafPcm' {
    try {
        [DirectPcmAudioEngine]::OpenCafPcm($cafPcmFixture)
        $duration = [DirectPcmAudioEngine]::GetDurationMilliseconds()
        Need ($duration -gt 0) "CAF PCM decoder returned no playable audio ($duration ms)"
        $p1 = [DirectPcmAudioEngine]::GetPositionMilliseconds()
        Start-Sleep -Milliseconds 40
        $p2 = [DirectPcmAudioEngine]::GetPositionMilliseconds()
        Need ($p2 -gt $p1) "CAF PCM playback position did not advance ($p1 -> $p2)"
    }
    finally { [DirectPcmAudioEngine]::Close() }
}

T 'ALAC CAF: nonzero format flags (>4) are rejected explicitly' {
    $bad = Join-Path $alacFixtureDir 'bad_format_flags.caf'
    $bytes = [IO.File]::ReadAllBytes($cafAlac)
    # CAF desc payload starts at byte 20; mFormatFlags is at payload offset 12.
    $bytes[32] = 0; $bytes[33] = 0; $bytes[34] = 0; $bytes[35] = 5
    [IO.File]::WriteAllBytes($bad, $bytes)
    $r = Invoke-AlacNativeDecode $bad
    Need ($r.Error -match 'format flags') "unexpected result: $($r.Error)"
}

T 'ALAC CAF: truncated container is rejected' {
    $bad = Join-Path $alacFixtureDir 'truncated.caf'
    $bytes = [IO.File]::ReadAllBytes($cafAlac)
    [IO.File]::WriteAllBytes($bad, [byte[]]$bytes[0..([Math]::Max(0, $bytes.Length - 8))])
    $r = Invoke-AlacNativeDecode $bad
    Need (-not [string]::IsNullOrEmpty($r.Error)) 'truncated CAF unexpectedly decoded'
}

T 'ALAC M4A: truncated container is rejected' {
    $bad = Join-Path $alacFixtureDir 'truncated.m4a'
    $bytes = [IO.File]::ReadAllBytes($m4aAlac)
    # Truncate inside the first mdat payload, rather than removing trailing
    # metadata bytes that the decoder may not need for this fixture.
    $cutLength = [Math]::Min(64, $bytes.Length - 1)
    $short = New-Object byte[] $cutLength
    [Array]::Copy($bytes, $short, $cutLength)
    [IO.File]::WriteAllBytes($bad, $short)
    $r = Invoke-AlacNativeDecode $bad
    Need (-not [string]::IsNullOrEmpty($r.Error)) 'truncated M4A unexpectedly decoded'
}

# ---- Functions/lists from the script under test (this child process only has the compiled C#) ----
$alacTk = $null; $alacEr = $null
$alacTargetAst = [System.Management.Automation.Language.Parser]::ParseFile($TargetPath, [ref]$alacTk, [ref]$alacEr)
foreach ($alacStmt in $alacTargetAst.EndBlock.Statements) {
    if ($alacStmt -is [System.Management.Automation.Language.AssignmentStatementAst] -and
        $alacStmt.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
        @('AudioExt', 'VideoExt', 'AllExt') -contains $alacStmt.Left.VariablePath.UserPath) {
        . ([scriptblock]::Create($alacStmt.Extent.Text))
    }
}
function Get-TargetFunctionAst {
    param([string]$Name)
    $alacTargetAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Name }, $true)
}
foreach ($alacFn in 'Get-AlacProbeExt', 'Test-AlacFile', 'Get-MediaKind', 'Get-MediaFiles', 'Get-AudioMediaFiles') {
    $alacFnAst = Get-TargetFunctionAst $alacFn
    if ($null -ne $alacFnAst) { . ([scriptblock]::Create($alacFnAst.Extent.Text)) }
}
function New-AlacTouch {
    param([string]$Path)
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllBytes($Path, [byte[]](0))
}

function Set-AlacBE32 {
    param([byte[]]$Bytes, [int]$Offset, [uint32]$Value)
    $Bytes[$Offset]     = [byte](($Value -shr 24) -band 0xFF)
    $Bytes[$Offset + 1] = [byte](($Value -shr 16) -band 0xFF)
    $Bytes[$Offset + 2] = [byte](($Value -shr 8) -band 0xFF)
    $Bytes[$Offset + 3] = [byte]($Value -band 0xFF)
}

function Find-AlacTag {
    param([byte[]]$Bytes, [string]$Tag)
    return [Text.Encoding]::ASCII.GetString($Bytes).IndexOf($Tag, [StringComparison]::Ordinal)
}

# Writes a copy of the baseline M4A whose edit list (elst, version 0, one entry) is replaced.
# The baseline has movie timescale 1000 and media timescale 44100, so duration is in ms.
function New-AlacM4aEditVariant {
    param([string]$Path, [uint32]$DurationMs, [uint32]$MediaTime)
    $b = [IO.File]::ReadAllBytes($m4aAlac)
    $i = Find-AlacTag $b 'elst'
    if ($i -lt 0) { throw 'baseline M4A has no elst box' }
    Set-AlacBE32 $b ($i + 12) $DurationMs     # segment_duration
    Set-AlacBE32 $b ($i + 16) $MediaTime      # media_time
    [IO.File]::WriteAllBytes($Path, $b)
}

T 'ALAC M4A and CAF fixtures match; independent M4B fixture decodes' {
    $a = Invoke-AlacNativeDecode $m4aAlac
    $b = Invoke-AlacNativeDecode $m4bAlac
    $c = Invoke-AlacNativeDecode $cafAlac
    Need ([string]::IsNullOrEmpty($a.Error)) "M4A: $($a.Error)"
    Need ([string]::IsNullOrEmpty($b.Error)) "M4B: $($b.Error)"
    Need ([string]::IsNullOrEmpty($c.Error)) "CAF: $($c.Error)"
    Need ($b.Pcm.Length -gt 0) 'M4B PCM output is empty'
    Need ($a.Pcm.Length -eq 4410 * 4) "M4A PCM length $($a.Pcm.Length)"
    Need ($c.Pcm.Length -eq $a.Pcm.Length) "ALAC CAF PCM length $($c.Pcm.Length)"
    for ($k = 0; $k -lt $a.Pcm.Length; $k++) {
        if ($a.Pcm[$k] -ne $c.Pcm[$k]) { throw "PCM differs at byte $k" }
    }
}

T 'ALAC MP4 edit list: priming and valid length trim the output' {
    $p = Join-Path $alacFixtureDir 'edit_trim.m4a'
    New-AlacM4aEditVariant $p 91 100          # 91 ms = 4013 frames, starting 100 frames in
    $base = Invoke-AlacNativeDecode $m4aAlac
    $r = Invoke-AlacNativeDecode $p
    Need ([string]::IsNullOrEmpty($r.Error)) "decoder returned: $($r.Error)"
    Need ($r.Pcm.Length -eq 4013 * 4) "PCM length $($r.Pcm.Length), expected $(4013 * 4)"
    for ($k = 0; $k -lt $r.Pcm.Length; $k++) {
        if ($r.Pcm[$k] -ne $base.Pcm[400 + $k]) { throw "trimmed PCM differs from the baseline slice at byte $k" }
    }
}

T 'ALAC MP4 edit list: a duration within one movie tick keeps all real audio' {
    foreach ($ms in 99, 101) {
        $p = Join-Path $alacFixtureDir "edit_tick_$ms.m4a"
        New-AlacM4aEditVariant $p $ms 0       # 99 ms / 101 ms differ from 4410 frames by 44 frames
        $r = Invoke-AlacNativeDecode $p
        Need ([string]::IsNullOrEmpty($r.Error)) "decoder returned: $($r.Error)"
        Need ($r.Pcm.Length -eq 4410 * 4) "duration $ms ms: PCM length $($r.Pcm.Length), expected $(4410 * 4)"
    }
}

T 'ALAC MP4 edit list: an edit longer than the audio is ignored' {
    $p = Join-Path $alacFixtureDir 'edit_too_long.m4a'
    New-AlacM4aEditVariant $p 200 0           # 200 ms = 8820 frames, but only 4410 exist
    $r = Invoke-AlacNativeDecode $p
    Need ([string]::IsNullOrEmpty($r.Error)) "decoder returned: $($r.Error)"
    Need ($r.Pcm.Length -eq 4410 * 4) "PCM length $($r.Pcm.Length), expected $(4410 * 4)"
}

T 'ALAC probe: IsAlacFile accepts ALAC M4A/CAF and rejects other content' {
    Need (Test-AlacFile $m4aAlac) 'ALAC M4A was not recognised'
    Need (Test-AlacFile $cafAlac) 'ALAC CAF was not recognised'
    $zero = Join-Path $alacFixtureDir 'zeros.caf'
    [IO.File]::WriteAllBytes($zero, (New-Object byte[] 64))
    Need (-not (Test-AlacFile $zero)) 'zero-filled file was recognised as ALAC'
    $empty = Join-Path $alacFixtureDir 'empty.mp4'
    [IO.File]::WriteAllBytes($empty, [byte[]](0))
    Need (-not (Test-AlacFile $empty)) 'one-byte file was recognised as ALAC'
    Need (-not (Test-AlacFile (Join-Path $alacFixtureDir 'does_not_exist.m4b'))) 'missing file was recognised as ALAC'
    $bytes = [IO.File]::ReadAllBytes($m4aAlac)
    $short = New-Object byte[] 64
    [Array]::Copy($bytes, $short, 64)
    $cut = Join-Path $alacFixtureDir 'no_moov.mp4'
    [IO.File]::WriteAllBytes($cut, $short)
    Need (-not (Test-AlacFile $cut)) 'MP4 without a moov box was recognised as ALAC'
}

T 'ALAC probe: audio containers are audio; non-ALAC video containers remain video' {
    foreach ($e in '.mp4', '.m4a', '.mov', '.m4b') {
        $p = Join-Path $alacFixtureDir ("alac_as$e")
        [IO.File]::Copy($m4aAlac, $p, $true)
        Need ((Get-MediaKind $p) -eq 'audio') "ALAC in $e should be audio"
    }
    $c = Join-Path $alacFixtureDir 'alac_as.caf'
    [IO.File]::Copy($cafAlac, $c, $true)
    Need ((Get-MediaKind $c) -eq 'audio') 'ALAC in .caf should be audio'
    foreach ($e in '.mp4', '.mov') {
        $p = Join-Path $alacFixtureDir ("not_alac$e")
        [IO.File]::WriteAllBytes($p, (New-Object byte[] 64))
        Need ((Get-MediaKind $p) -eq 'video') "non-ALAC $e should keep its previous (video) handling"
    }
}

T 'ALAC probe: an MP4 that also has a video track is not treated as audio' {
    $b = [IO.File]::ReadAllBytes($m4aAlac)
    $i = Find-AlacTag $b 'hdlr'
    Need ($i -ge 0) 'baseline M4A has no hdlr box'
    # hdlr: type(4) version/flags(4) pre_defined(4) handler_type(4)
    $b[$i + 12] = [byte][char]'v'; $b[$i + 13] = [byte][char]'i'; $b[$i + 14] = [byte][char]'d'; $b[$i + 15] = [byte][char]'e'
    $p = Join-Path $alacFixtureDir 'alac_with_video.mp4'
    [IO.File]::WriteAllBytes($p, $b)
    Need (-not (Test-AlacFile $p)) 'a file with a vide track was recognised as audio-only ALAC'
    Need ((Get-MediaKind $p) -eq 'video') 'a file with a vide track must stay with the video player'
}

T 'ALAC routing: Play-Current probes the container before using the ALAC decoder' {
    $text = (Get-TargetFunctionAst 'Play-Current').Extent.Text
    Need ($text -match 'Get-AlacProbeExt') 'Play-Current does not use Get-AlacProbeExt'
    Need ($text -match 'Test-AlacFile') 'Play-Current does not probe the file'
    Need ($text -match '\[DirectPcmAudioEngine\]::OpenAlac\s*\(') 'Play-Current does not call OpenAlac'
}

T 'Get-AudioMediaFiles: includes audio extensions and ALAC containers, excludes unrelated files' {
    $d = Join-Path $alacFixtureDir 'alaclib'
    [void][IO.Directory]::CreateDirectory($d)
    New-AlacTouch (Join-Path $d 'plain.mp3')
    New-AlacTouch (Join-Path $d 'video.mp4')
    New-AlacTouch (Join-Path $d 'unrelated.txt')
    New-AlacTouch (Join-Path $d 'xyz.m4b')
    [IO.File]::Copy($cafAlac, (Join-Path $d 'a.caf'), $true)
    [IO.File]::Copy($m4aAlac, (Join-Path $d 'alac_in.mp4'), $true)
    [IO.File]::Copy($m4bAlac, (Join-Path $d 'book.m4b'), $true)
    [IO.File]::Copy($m4aAlac, (Join-Path $d 'clip.mov'), $true)
    $script:MediaDir = $d
    $leaves = @(Get-AudioMediaFiles | ForEach-Object { Split-Path $_ -Leaf } | Sort-Object)
    $expected = @('a.caf', 'alac_in.mp4', 'book.m4b', 'xyz.m4b', 'clip.mov', 'plain.mp3') | Sort-Object
    Need (($leaves -join '|') -eq ($expected -join '|')) "got: $($leaves -join ', ')"
}

T 'ALAC channel roles: Core Audio labels map to the supported decoder roles' {
    $roleMethod = $alacType.GetMethod('CafChannelRole', [Reflection.BindingFlags]'Public,NonPublic,Static')
    Need ($null -ne $roleMethod) 'CafChannelRole helper is missing'
    $expected = @(0,1,2,3,4,5,7,8,6,9,10,11,12,13,14,15,16,17)
    for ($label = 1; $label -le 18; $label++) {
        $actual = [int]$roleMethod.Invoke($null, [object[]]@([uint32]$label))
        Need ($actual -eq $expected[$label - 1]) "label $label mapped to $actual"
    }
    $extraLabels = @{ 33 = 4; 34 = 5; 44 = 6 }
    foreach ($label in $extraLabels.Keys) {
        $actual = [int]$roleMethod.Invoke($null, [object[]]@([uint32]$label))
        Need ($actual -eq $extraLabels[$label]) "label $label mapped to $actual"
    }
}

T 'ALAC channel masks: all extended speaker roles have nonzero distinct bits' {
    $roleBit = $alacType.GetMethod('RoleBit', [Reflection.BindingFlags]'Public,NonPublic,Static')
    Need ($null -ne $roleBit) 'RoleBit helper is missing'
    $seen = @{}
    for ($role = 0; $role -le 17; $role++) {
        $bit = [int]$roleBit.Invoke($null, [object[]]@($role))
        Need ($bit -ne 0) "role $role has an empty speaker mask"
        Need (-not $seen.ContainsKey($bit)) "roles share speaker mask 0x$('{0:X}' -f $bit)"
        $seen[$bit] = $true
    }
}

T 'ALAC bit reader: Peek at packet boundary does not consume padded bits' {
    $bitsType = [AppDomain]::CurrentDomain.GetAssemblies() |
        ForEach-Object { $_.GetType('AlacBits', $false) } |
        Where-Object { $_ -ne $null } | Select-Object -First 1
    Need ($null -ne $bitsType) 'AlacBits type was not found'

    $flags = [Reflection.BindingFlags]'Public,NonPublic,Instance,Static'
    $peekMethod = $bitsType.GetMethod('Peek', $flags)
    $read64Method = $bitsType.GetMethod('Read64', $flags)
    $posField = $bitsType.GetField('Pos', $flags)
    $overrunProperty = $bitsType.GetProperty('Overrun', $flags)
    Need ($null -ne $peekMethod) 'Peek method was not found'
    Need ($null -ne $read64Method) 'Read64 method was not found'
    Need ($null -ne $posField) 'Pos field was not found'
    Need ($null -ne $overrunProperty) 'Overrun property was not found'

    $reader = [Activator]::CreateInstance($bitsType, [object[]]@([byte[]]@(0xA0), 0, 1))
    $peek = [int]$peekMethod.Invoke($reader, [object[]]@(8))
    Need ($peek -eq 0xA0) "Peek returned 0x$('{0:X}' -f $peek)"
    $position = [long]$posField.GetValue($reader)
    Need ($position -eq 0) "Peek advanced bit position to $position"
    [void]$read64Method.Invoke($reader, [object[]]@(9))
    $overrun = [bool]$overrunProperty.GetValue($reader)
    Need $overrun 'Read64 crossing the packet boundary did not set Overrun'
}

# ===========================================================================
# Additional ALAC / CAF coverage
# ===========================================================================
function Add-TxBE32 {
    param($List, [uint32]$Value)
    $List.Add([byte](($Value -shr 24) -band 255)); $List.Add([byte](($Value -shr 16) -band 255))
    $List.Add([byte](($Value -shr 8) -band 255));  $List.Add([byte]($Value -band 255))
}

function Add-TxChunk {
    param($List, [string]$Tag, [byte[]]$Payload)
    $List.AddRange([Text.Encoding]::ASCII.GetBytes($Tag))
    $len = [int64]$Payload.Length
    for ($i = 7; $i -ge 0; $i--) { $List.Add([byte](($len -shr (8 * $i)) -band 255)) }
    if ($Payload.Length -gt 0) { $List.AddRange($Payload) }
}

# Writes a CAF with a desc chunk, an optional chan chunk and a data chunk (edit count + payload).
function New-TxCaf {
    param(
        [string]$Path, [string]$Format = 'lpcm', [uint32]$Flags = 0, [uint32]$BytesPerPacket = 2,
        [uint32]$FramesPerPacket = 1, [uint32]$Channels = 1, [uint32]$Bits = 16, [double]$Rate = 44100.0,
        [byte[]]$Payload = [byte[]]@(), [uint32]$EditCount = 0, [byte[]]$Chan = $null
    )
    $file = New-Object 'System.Collections.Generic.List[byte]'
    $file.AddRange([byte[]](0x63,0x61,0x66,0x66,0,1,0,0))
    $desc = New-Object 'System.Collections.Generic.List[byte]'
    $r = [BitConverter]::GetBytes($Rate)
    if ([BitConverter]::IsLittleEndian) { [Array]::Reverse($r) }
    $desc.AddRange($r)
    $desc.AddRange([Text.Encoding]::ASCII.GetBytes($Format))
    Add-TxBE32 $desc $Flags; Add-TxBE32 $desc $BytesPerPacket; Add-TxBE32 $desc $FramesPerPacket
    Add-TxBE32 $desc $Channels; Add-TxBE32 $desc $Bits
    Add-TxChunk $file 'desc' $desc.ToArray()
    if ($null -ne $Chan -and $Chan.Length -gt 0) { Add-TxChunk $file 'chan' $Chan }
    $data = New-Object 'System.Collections.Generic.List[byte]'
    Add-TxBE32 $data $EditCount
    if ($Payload.Length -gt 0) { $data.AddRange($Payload) }
    Add-TxChunk $file 'data' $data.ToArray()
    [IO.File]::WriteAllBytes($Path, $file.ToArray())
}

# Big-endian 16-bit sample bytes for the given values.
function ConvertTo-TxBE16 {
    param([int[]]$Values)
    $l = New-Object 'System.Collections.Generic.List[byte]'
    foreach ($v in $Values) { $l.Add([byte](($v -shr 8) -band 255)); $l.Add([byte]($v -band 255)) }
    return , $l.ToArray()
}

function Get-TxPcm16 {
    param([byte[]]$Pcm)
    $o = New-Object 'System.Collections.Generic.List[int]'
    for ($i = 0; $i + 1 -lt $Pcm.Length; $i += 2) { $o.Add([int][BitConverter]::ToInt16($Pcm, $i)) }
    return , $o.ToArray()
}

function Get-TxSha256 {
    param([byte[]]$Bytes)
    $h = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($h.ComputeHash($Bytes))).Replace('-', '').ToLowerInvariant() }
    finally { $h.Dispose() }
}

# chan payload: tag, bitmap, description count, then 20-byte channel descriptions.
function New-TxChan {
    param([uint32]$Tag, [uint32]$Bitmap = 0, [uint32[]]$Labels = @())
    $l = New-Object 'System.Collections.Generic.List[byte]'
    Add-TxBE32 $l $Tag; Add-TxBE32 $l $Bitmap; Add-TxBE32 $l ([uint32]$Labels.Length)
    foreach ($label in $Labels) { Add-TxBE32 $l $label; for ($k = 0; $k -lt 16; $k++) { $l.Add([byte]0) } }
    return , $l.ToArray()
}

# ---- CAF PCM ----------------------------------------------------------------
T 'CAF PCM: integer samples are signed whatever the format flags say' {
    $p = Join-Path $alacFixtureDir 'tx_signed_flags.caf'
    # Real CAF files only use the float (1) and little-endian (2) flags; integers are always signed.
    New-TxCaf -Path $p -Flags 0 -BytesPerPacket 2 -Bits 16 -Payload ([byte[]](0x03,0xE8))
    $r = Invoke-CafPcmDecode $p
    Need ([string]::IsNullOrEmpty($r.Error)) "big-endian flags 0: $($r.Error)"
    Need ($r.Pcm[0] -eq 0xE8 -and $r.Pcm[1] -eq 0x03) ('big-endian flags 0: got {0:X2} {1:X2}' -f $r.Pcm[0], $r.Pcm[1])
    New-TxCaf -Path $p -Flags 2 -BytesPerPacket 2 -Bits 16 -Payload ([byte[]](0xE8,0x03))
    $r = Invoke-CafPcmDecode $p
    Need ([string]::IsNullOrEmpty($r.Error)) "little-endian flags 2: $($r.Error)"
    Need ($r.Pcm[0] -eq 0xE8 -and $r.Pcm[1] -eq 0x03) ('little-endian flags 2: got {0:X2} {1:X2}' -f $r.Pcm[0], $r.Pcm[1])
    New-TxCaf -Path $p -Flags 0 -BytesPerPacket 1 -Bits 8 -Payload ([byte[]](0x80, 0x7F))
    $r = Invoke-CafPcmDecode $p
    Need ([string]::IsNullOrEmpty($r.Error)) "8-bit flags 0: $($r.Error)"
    $s = Get-TxPcm16 $r.Pcm
    Need ($s[0] -eq -32768) "8-bit 0x80 must be full-scale negative, got $($s[0])"
    Need ($s[1] -gt 32000) "8-bit 0x7F must be large and positive, got $($s[1])"
}

T 'CAF PCM: 16-bit negatives and zero are exact and positives are within one LSB' {
    $p = Join-Path $alacFixtureDir 'tx_pcm16_range.caf'
    $values = @(-32768, -1000, -1, 0, 1, 1000, 20000, 32767)
    New-TxCaf -Path $p -Flags 0 -BytesPerPacket 2 -Bits 16 -Payload (ConvertTo-TxBE16 $values)
    $r = Invoke-CafPcmDecode $p
    Need ([string]::IsNullOrEmpty($r.Error)) "decoder returned: $($r.Error)"
    $s = Get-TxPcm16 $r.Pcm
    Need ($s.Length -eq $values.Length) "sample count $($s.Length)"
    for ($k = 0; $k -lt $values.Length; $k++) {
        $limit = if ($values[$k] -le 0) { 0 } else { 1 }
        Need ([Math]::Abs($s[$k] - $values[$k]) -le $limit) "sample $k : expected $($values[$k]), got $($s[$k])"
    }
}

T 'CAF PCM: packed 24-bit integers convert to the matching 16-bit values' {
    $p = Join-Path $alacFixtureDir 'tx_pcm24.caf'
    New-TxCaf -Path $p -Flags 0 -BytesPerPacket 3 -Bits 24 -Payload ([byte[]](0x7F,0xFF,0xFF, 0x80,0x00,0x00, 0x00,0x01,0x00, 0x00,0x00,0x00))
    $r = Invoke-CafPcmDecode $p
    Need ([string]::IsNullOrEmpty($r.Error)) "decoder returned: $($r.Error)"
    $s = Get-TxPcm16 $r.Pcm
    Need ($s.Length -eq 4) "sample count $($s.Length)"
    Need ($s[0] -ge 32766) "positive full scale decoded as $($s[0])"
    Need ($s[1] -eq -32768) "negative full scale decoded as $($s[1])"
    Need ($s[2] -eq 1) "0x000100 decoded as $($s[2])"
    Need ($s[3] -eq 0) "silence decoded as $($s[3])"
}

T 'CAF PCM: float32 converts, clamps out-of-range values and silences NaN' {
    $p = Join-Path $alacFixtureDir 'tx_pcm_float.caf'
    $l = New-Object 'System.Collections.Generic.List[byte]'
    foreach ($v in @(0.5, -0.5, 2.0, -2.0, [single]::NaN)) { $l.AddRange([BitConverter]::GetBytes([single]$v)) }
    New-TxCaf -Path $p -Flags 3 -BytesPerPacket 4 -Bits 32 -Payload $l.ToArray()   # float + little-endian
    $r = Invoke-CafPcmDecode $p
    Need ([string]::IsNullOrEmpty($r.Error)) "decoder returned: $($r.Error)"
    $s = Get-TxPcm16 $r.Pcm
    Need ($s.Length -eq 5) "sample count $($s.Length)"
    Need ($s[0] -eq 16384) "0.5 decoded as $($s[0])"
    Need ($s[1] -eq -16384) "-0.5 decoded as $($s[1])"
    Need ($s[2] -eq 32767) "2.0 decoded as $($s[2])"
    Need ($s[3] -eq -32768) "-2.0 decoded as $($s[3])"
    Need ($s[4] -eq 0) "NaN decoded as $($s[4])"
}

T 'CAF PCM: a nonzero edit count does not stop playback' {
    $a = Join-Path $alacFixtureDir 'tx_edit0.caf'
    $b = Join-Path $alacFixtureDir 'tx_edit7.caf'
    $pl = ConvertTo-TxBE16 @(100, -200, 300, -400)
    New-TxCaf -Path $a -Flags 0 -BytesPerPacket 2 -Bits 16 -Payload $pl -EditCount 0
    New-TxCaf -Path $b -Flags 0 -BytesPerPacket 2 -Bits 16 -Payload $pl -EditCount 7
    $x = Invoke-CafPcmDecode $a
    $y = Invoke-CafPcmDecode $b
    Need ([string]::IsNullOrEmpty($y.Error)) "edited file rejected: $($y.Error)"
    Need ([Convert]::ToBase64String($x.Pcm) -eq [Convert]::ToBase64String($y.Pcm)) 'edited file decodes differently'
}

T 'CAF PCM: unsupported codecs and partial trailing frames are rejected clearly' {
    $p = Join-Path $alacFixtureDir 'tx_bad_pcm.caf'
    New-TxCaf -Path $p -Format 'zzzz' -BytesPerPacket 2 -Bits 16 -Payload ([byte[]](1,2))
    $r = Invoke-CafPcmDecode $p
    Need ($r.Error -match 'unsupported codec') "unexpected result: $($r.Error)"
    New-TxCaf -Path $p -Flags 0 -BytesPerPacket 4 -Channels 2 -Bits 16 -Payload ([byte[]](0,1,0,2,0,3))
    $r = Invoke-CafPcmDecode $p
    Need ($r.Error -match 'partial frame') "unexpected result: $($r.Error)"
}

T 'CAF PCM: channel descriptions are reordered into Windows speaker order' {
    $p = Join-Path $alacFixtureDir 'tx_chan_desc.caf'
    # File order is R, L, C (labels 2, 1, 3); Windows expects L, R, C.
    $chan = New-TxChan -Tag 0 -Labels @(2, 1, 3)
    New-TxCaf -Path $p -Flags 0 -BytesPerPacket 6 -Channels 3 -Bits 16 -Payload (ConvertTo-TxBE16 @(2000, 1000, 3000)) -Chan $chan
    $r = Invoke-CafPcmDecode $p
    Need ([string]::IsNullOrEmpty($r.Error)) "decoder returned: $($r.Error)"
    Need ($r.ChannelMask -eq 7) ('channel mask 0x{0:X}' -f $r.ChannelMask)
    $s = Get-TxPcm16 $r.Pcm
    Need ($s.Length -eq 3) "sample count $($s.Length)"
    foreach ($pair in @(@(0, 1000), @(1, 2000), @(2, 3000))) {
        Need ([Math]::Abs($s[$pair[0]] - $pair[1]) -le 1) "output channel $($pair[0]): expected $($pair[1]), got $($s[$pair[0]])"
    }
}

T 'CAF PCM: bitmap and layout-tag channel layouts set the mask and fall back when inconsistent' {
    $p = Join-Path $alacFixtureDir 'tx_chan_layouts.caf'
    $six = ConvertTo-TxBE16 @(100, 200, 300, 400, 500, 600)

    # Channel bitmap 0x3F: six channels already in ascending speaker order.
    New-TxCaf -Path $p -Flags 0 -BytesPerPacket 12 -Channels 6 -Bits 16 -Payload $six -Chan (New-TxChan -Tag 0x00010000 -Bitmap 0x3F)
    $r = Invoke-CafPcmDecode $p
    Need ([string]::IsNullOrEmpty($r.Error)) "bitmap layout: $($r.Error)"
    Need ($r.ChannelMask -eq 0x3F) ('bitmap mask 0x{0:X}' -f $r.ChannelMask)

    # A bitmap whose bit count disagrees with the channel count falls back to the default mask.
    New-TxCaf -Path $p -Flags 0 -BytesPerPacket 4 -Channels 2 -Bits 16 -Payload (ConvertTo-TxBE16 @(1, 2)) -Chan (New-TxChan -Tag 0x00010000 -Bitmap 0x7)
    $r = Invoke-CafPcmDecode $p
    Need ([string]::IsNullOrEmpty($r.Error)) "inconsistent bitmap: $($r.Error)"
    Need ($r.ChannelMask -eq 3) ('fallback mask 0x{0:X}' -f $r.ChannelMask)

    # MPEG 5.1 D (layout id 124): file order C L R Ls Rs LFE becomes L R C LFE Ls Rs.
    New-TxCaf -Path $p -Flags 0 -BytesPerPacket 12 -Channels 6 -Bits 16 -Payload $six -Chan (New-TxChan -Tag ((124 -shl 16) -bor 6))
    $r = Invoke-CafPcmDecode $p
    Need ([string]::IsNullOrEmpty($r.Error)) "layout tag: $($r.Error)"
    Need ($r.ChannelMask -eq 0x3F) ('tag mask 0x{0:X}' -f $r.ChannelMask)
    $s = Get-TxPcm16 $r.Pcm
    $expected = @(200, 300, 100, 600, 400, 500)
    for ($k = 0; $k -lt 6; $k++) { Need ([Math]::Abs($s[$k] - $expected[$k]) -le 1) "channel $k : expected $($expected[$k]), got $($s[$k])" }

    # A layout tag that claims a different channel count is ignored (file order, default mask).
    New-TxCaf -Path $p -Flags 0 -BytesPerPacket 4 -Channels 2 -Bits 16 -Payload (ConvertTo-TxBE16 @(1000, 2000)) -Chan (New-TxChan -Tag ((101 -shl 16) -bor 3))
    $r = Invoke-CafPcmDecode $p
    Need ([string]::IsNullOrEmpty($r.Error)) "mismatched tag: $($r.Error)"
    Need ($r.ChannelMask -eq 3) ('mismatch mask 0x{0:X}' -f $r.ChannelMask)
    $s = Get-TxPcm16 $r.Pcm
    Need ([Math]::Abs($s[0] - 1000) -le 1 -and [Math]::Abs($s[1] - 2000) -le 1) "samples were reordered: $($s -join ',')"
}

# ---- CAF IMA4 ---------------------------------------------------------------
function New-TxIma4Block {
    param([byte]$FirstByte = 0)
    $blk = New-Object byte[] 34          # header 0x0000: predictor 0, step index 0
    $blk[2] = $FirstByte                  # first two samples live in the first nibble pair (low nibble first)
    return , $blk
}

T 'CAF IMA4: packets decode with one 34-byte block per channel' {
    $p = Join-Path $alacFixtureDir 'tx_ima4_mono.caf'
    New-TxCaf -Path $p -Format 'ima4' -Flags 0 -BytesPerPacket 34 -FramesPerPacket 64 -Channels 1 -Bits 16 -Payload (New-TxIma4Block 0x77)
    $r = Invoke-CafPcmDecode $p
    Need ([string]::IsNullOrEmpty($r.Error)) "mono: $($r.Error)"
    Need ($r.Channels -eq 1 -and $r.SampleRate -eq 44100) "mono format $($r.Channels) ch / $($r.SampleRate) Hz"
    Need ($r.Pcm.Length -eq 64 * 2) "mono PCM length $($r.Pcm.Length)"
    $s = Get-TxPcm16 $r.Pcm
    # Two nibbles of 7 from step index 0 give +11, then +30 once the index has moved on.
    Need ($s[0] -eq 11 -and $s[1] -eq 41) "mono first samples $($s[0]), $($s[1])"

    $st = Join-Path $alacFixtureDir 'tx_ima4_stereo.caf'
    $payload = New-Object 'System.Collections.Generic.List[byte]'
    $payload.AddRange((New-TxIma4Block 0x77)); $payload.AddRange((New-TxIma4Block 0))
    New-TxCaf -Path $st -Format 'ima4' -Flags 0 -BytesPerPacket 68 -FramesPerPacket 64 -Channels 2 -Bits 16 -Payload $payload.ToArray()
    $r = Invoke-CafPcmDecode $st
    Need ([string]::IsNullOrEmpty($r.Error)) "stereo: $($r.Error)"
    Need ($r.Channels -eq 2) "stereo channels $($r.Channels)"
    Need ($r.Pcm.Length -eq 64 * 4) "stereo PCM length $($r.Pcm.Length)"
    $s = Get-TxPcm16 $r.Pcm
    Need ($s[0] -eq 11 -and $s[1] -eq 0 -and $s[2] -eq 41 -and $s[3] -eq 0) "stereo interleave $($s[0..3] -join ',')"
}

T 'CAF IMA4: wrong packet geometry and unsupported channel counts are rejected' {
    $p = Join-Path $alacFixtureDir 'tx_ima4_bad.caf'
    New-TxCaf -Path $p -Format 'ima4' -BytesPerPacket 33 -FramesPerPacket 64 -Channels 1 -Bits 16 -Payload (New-Object byte[] 33)
    $r = Invoke-CafPcmDecode $p
    Need ($r.Error -match 'geometry') "bytes per packet: $($r.Error)"
    New-TxCaf -Path $p -Format 'ima4' -BytesPerPacket 34 -FramesPerPacket 32 -Channels 1 -Bits 16 -Payload (New-Object byte[] 34)
    $r = Invoke-CafPcmDecode $p
    Need ($r.Error -match 'geometry') "frames per packet: $($r.Error)"
    New-TxCaf -Path $p -Format 'ima4' -BytesPerPacket 102 -FramesPerPacket 64 -Channels 3 -Bits 16 -Payload (New-Object byte[] 102)
    $r = Invoke-CafPcmDecode $p
    Need ($r.Error -match 'channel') "channel count: $($r.Error)"
}

# ---- AAC stored in CAF -------------------------------------------------------

$txAacCafBase64 = 'Y2FmZgABAABkZXNjAAAAAAAAACBA5YiAAAAAAGFhYyAAAAAAAAAAAAAABAAAAAABAAAAAGt1a2kAAAAAAAAAJwOAgIAiAAAABICAgBRAFQAAAAAAAAAAAAAABYCAgAISCAaAgIABAnBha3QAAAAAAAAAJgAAAAAAAAAMAAAAAAAAMAAAAAAAAAAAAIENgQw+PkJITmJWYVxYZGF0YQAAAAAAAAQ+AAAAAN4CAExhdmM2MC4zMS4xMDIAAlylU5ioXUkRV+Hrf0fUO/bvqbkR6SSJc9kDbuByrOfRvPa9cd27r6Dtnld75nn9T0aVdnOVXGvXGvVmSjWzVUxVGVTs7duPbi7O2E2E0k0lMjSMDGzYMDIkQMDGzZtEiRIpTZuKKKKKKKJEURESERRRRRRRRRIiIookcAE2lNrJXY5LnS5LnTZTnS+P1864afW5//T/n8eeJ1cr/+/+/69cXxNZ//e4/fzrWtXYM+eueeeeefqvrP71MUpk870873ynDwnE5+dfy48xfQVKVOg15REd9R+u/oZC29zc73N9Of5fR4fJXO89u4/L6LSY/NAxgTUjj9GazcHGySBgYGJAxsGNkiTPATDyixrTv38f1fv15+J5rqus1clxx2l1LqSrD+ZOfOk2bNmNn94SyfBg77wk/8Nge+gD4zAZ4QPjMBn0ADgBBDKLGtD+n/9TX/3/zrXVly+dJh31KlSqXvQ+n05zpTcTzzzPPnEF61g2taKU/RbFs5LELbAt4efQAlRufgEAMomivQiHVqP6f/3Pn/7/9+NdKtxrmpvinfmKVFXQfT6fRtCSKiiij6fRmuNuD4Nk+lo4WWc1tkxx7rIGHW6iXAD4MpTlHUmHRuT9v/6Xf/n/58cXNXJkpS3niNynetwJSmLdjjyF+uj9G6ADLPpSv4V+3ekdq/NxuhfmFdkCUo0AtTGIB34ZeAD+Mos6Eg6YQ6NFf0//q9f/u+OONXJrrustkt5MvJT3iD5fL5dhzwwzzzzzq5gp9Sp6tEHAmWkzQAiWq2JnoErReaoXBHOi5p9aGUAscAEEMpi2Nhk3RCHQiLRCTQi/n/6b/+3Ve0li5l1kd2SqqVWdVA7Ozs5Hmi765fX9tmSM7SM7cePGL5D2E6iRbMk4BJR+5OcG7lIGgWg4rhpStUCCmgDESjECgIcqYJ9QnXtwAQAyiJY0ITtKIdEItEqp4/4/p+P/nPg9si95pVnmlSmc8WEUURFtlb8b3cvX/ll6mWIiLZDVDxQetiEKQT4Cn6pwowUqtJLoDMVB+9KjTFUZ4DHZpOAA+jKIlkYZLEekEOjEOhETmbf+P2/9/5aziVxlDXjintdSshIDyXjo5t1nP9vby+rjezKy6yFJ5LGPJYvXENU60gzfQuBileMfNaWeVxt9llrM+iNbURFMtnGEiK1V7qLcASgyixoSDoiDoSDoSDpG95z/+F/+0u5IiREPiSrkiEFenq01pu6senuwk8Kr6tsd3VjXj0yYSX1X1Mju6sa8a5MJF1X1MjrkwQupdV9TI7r6r6mR3R1XqYq4xcABPjKLGnIOhIOhITndc/mvxdy5ESRB8IRxIgHS+6+7C5ozQt83PNBl3Pu5GnGmQt83PNBl3PuoacachbhgmgmS+txpim4TONMU3CaZpyFuHnmgmS+6hbjX'
$txAacCaf = Join-Path $alacFixtureDir 'aac_small.caf'
[IO.File]::WriteAllBytes($txAacCaf, [Convert]::FromBase64String($txAacCafBase64))

T 'CAF AAC: packets are remuxed to a well-formed ADTS stream' {
    Need ([DirectPcmAudioEngine]::IsCafAac($txAacCaf)) 'AAC CAF was not recognised'
    $out = Join-Path $alacFixtureDir 'tx_aac_out.aac'
    if (Test-Path -LiteralPath $out) { Remove-Item -LiteralPath $out -Force }
    $err = [DirectPcmAudioEngine]::CafAacToAdts($txAacCaf, $out)
    Need ([string]::IsNullOrEmpty($err)) "remux returned: $err"
    $b = [IO.File]::ReadAllBytes($out)
    Need ($b.Length -gt 7) "ADTS output is $($b.Length) bytes"
    # Walk the frame chain: every header must carry the sync word and the frames must tile the file exactly.
    $pos = 0; $frames = 0
    while ($pos + 7 -le $b.Length) {
        Need ($b[$pos] -eq 0xFF -and ($b[$pos + 1] -band 0xF6) -eq 0xF0) "bad ADTS sync at byte $pos"
        $profile = ($b[$pos + 2] -shr 6) -band 3
        $freq = ($b[$pos + 2] -shr 2) -band 15
        $chan = (($b[$pos + 2] -band 1) -shl 2) -bor ($b[$pos + 3] -shr 6)
        Need ($profile -eq 1) "frame $frames profile $profile (expected AAC-LC)"
        Need ($freq -eq 4) "frame $frames frequency index $freq (expected 44100 Hz)"
        Need ($chan -eq 1) "frame $frames channel configuration $chan"
        $len = (($b[$pos + 3] -band 3) -shl 11) -bor ($b[$pos + 4] -shl 3) -bor ($b[$pos + 5] -shr 5)
        Need ($len -gt 7) "frame $frames length $len"
        $pos += $len; $frames++
    }
    Need ($pos -eq $b.Length) "frames end at $pos, file is $($b.Length) bytes"
    Need ($frames -eq 12) "frame count $frames"
}

T 'CAF AAC: only AAC CAFs are remuxed, and a truncated file leaves no output' {
    Need (-not [DirectPcmAudioEngine]::IsCafAac($cafPcmFixture)) 'PCM CAF was recognised as AAC'
    Need (-not [DirectPcmAudioEngine]::IsCafAac($cafAlac)) 'ALAC CAF was recognised as AAC'
    $out = Join-Path $alacFixtureDir 'tx_aac_none.aac'
    $err = [DirectPcmAudioEngine]::CafAacToAdts($cafPcmFixture, $out)
    Need ($err -match 'not an AAC CAF') "unexpected result for a PCM CAF: $err"
    Need (-not (Test-Path -LiteralPath $out)) 'output was created for a non-AAC file'
    $bytes = [IO.File]::ReadAllBytes($txAacCaf)
    $short = New-Object byte[] 600
    [Array]::Copy($bytes, $short, 600)
    $cut = Join-Path $alacFixtureDir 'tx_aac_cut.caf'
    [IO.File]::WriteAllBytes($cut, $short)
    $out2 = Join-Path $alacFixtureDir 'tx_aac_cut.aac'
    $err = [DirectPcmAudioEngine]::CafAacToAdts($cut, $out2)
    Need (-not [string]::IsNullOrEmpty($err)) 'truncated AAC CAF was accepted'
    Need (-not (Test-Path -LiteralPath $out2)) 'a partial ADTS file was left behind'
}

T 'CAF AAC: Get-PlayablePath hands Media Foundation an ADTS file, and Play-Current skips the PCM path' {
    . ([scriptblock]::Create((Get-TargetFunctionAst 'Get-PlayablePath').Extent.Text))
    $global:TempAudioDir = Join-Path $alacFixtureDir 'tx_tempaudio'
    $global:TempAudioFile = $null
    $copy = Join-Path $alacFixtureDir 'tx_aac_route.caf'
    [IO.File]::Copy($txAacCaf, $copy, $true)
    $prepared = Get-PlayablePath $copy
    Need ($prepared -ne $copy) 'the AAC CAF was passed to the player unchanged'
    Need ([IO.Path]::GetExtension($prepared) -eq '.aac') "prepared file is $prepared"
    Need (Test-Path -LiteralPath $prepared) 'prepared ADTS file does not exist'
    Need ($global:TempAudioFile -eq $prepared) 'the temp file is not tracked for cleanup'
    $head = [IO.File]::ReadAllBytes($prepared)
    Need ($head[0] -eq 0xFF -and ($head[1] -band 0xF0) -eq 0xF0) 'prepared file is not ADTS'
    Remove-Item -LiteralPath $prepared -Force
    # A PCM CAF must still be left alone.
    Need ((Get-PlayablePath $cafPcmFixture) -eq $cafPcmFixture) 'a PCM CAF was rewritten'
    $text = (Get-TargetFunctionAst 'Play-Current').Extent.Text
    Need ($text -match 'IsCafAac') 'Play-Current does not check for AAC in CAF before the PCM decoder'
}

# ---- ALAC in CAF -------------------------------------------------------------
T 'ALAC CAF: source-depth format flags 1 to 4 are accepted' {
    $base = Invoke-AlacNativeDecode $cafAlac
    foreach ($flag in 1, 2, 3, 4) {
        $p = Join-Path $alacFixtureDir "tx_flags_$flag.caf"
        $bytes = [IO.File]::ReadAllBytes($cafAlac)
        $bytes[32] = 0; $bytes[33] = 0; $bytes[34] = 0; $bytes[35] = [byte]$flag
        [IO.File]::WriteAllBytes($p, $bytes)
        $r = Invoke-AlacNativeDecode $p
        Need ([string]::IsNullOrEmpty($r.Error)) "flags $flag rejected: $($r.Error)"
        Need ([Convert]::ToBase64String($r.Pcm) -eq [Convert]::ToBase64String($base.Pcm)) "flags $flag changed the decoded audio"
    }
}

T 'ALAC CAF: a nonzero edit count does not stop playback' {
    $bytes = [IO.File]::ReadAllBytes($cafAlac)
    $i = Find-AlacTag $bytes 'data'
    Need ($i -ge 0) 'baseline CAF has no data chunk'
    Set-AlacBE32 $bytes ($i + 12) 3          # mEditCount follows the 12-byte chunk header
    $p = Join-Path $alacFixtureDir 'tx_edit_count.caf'
    [IO.File]::WriteAllBytes($p, $bytes)
    $base = Invoke-AlacNativeDecode $cafAlac
    $r = Invoke-AlacNativeDecode $p
    Need ([string]::IsNullOrEmpty($r.Error)) "edited file rejected: $($r.Error)"
    Need ([Convert]::ToBase64String($r.Pcm) -eq [Convert]::ToBase64String($base.Pcm)) 'edit count changed the decoded audio'
}

T 'ALAC CAF: desc and cookie channel counts must agree' {
    $bytes = [IO.File]::ReadAllBytes($cafAlac)
    Set-AlacBE32 $bytes 44 1                 # desc mChannelsPerFrame: stereo cookie, mono desc
    $p = Join-Path $alacFixtureDir 'tx_channel_mismatch.caf'
    [IO.File]::WriteAllBytes($p, $bytes)
    $r = Invoke-AlacNativeDecode $p
    Need (-not [string]::IsNullOrEmpty($r.Error)) 'mismatched channel counts decoded'
    Need ($r.Error -match 'channel') "unexpected result: $($r.Error)"
}

T 'ALAC CAF: layout tag channel count is checked and unknown tags fall back' {
    $i = Find-AlacTag ([IO.File]::ReadAllBytes($cafAlac)) 'chan'
    Need ($i -ge 0) 'baseline CAF has no chan chunk'
    $base = Invoke-AlacNativeDecode $cafAlac
    # Layout tag = (layout id << 16) | channel count; the chunk payload starts 12 bytes after the tag.
    $bytes = [IO.File]::ReadAllBytes($cafAlac)
    Set-AlacBE32 $bytes ($i + 12) ((101 -shl 16) -bor 3)          # stereo layout claiming three channels
    $p = Join-Path $alacFixtureDir 'tx_layout_count.caf'
    [IO.File]::WriteAllBytes($p, $bytes)
    $r = Invoke-AlacNativeDecode $p
    Need (-not [string]::IsNullOrEmpty($r.Error)) 'a layout tag with the wrong channel count was accepted'
    $bytes = [IO.File]::ReadAllBytes($cafAlac)
    Set-AlacBE32 $bytes ($i + 12) ((250 -shl 16) -bor 2)          # unknown layout id, correct channel count
    $p = Join-Path $alacFixtureDir 'tx_layout_unknown.caf'
    [IO.File]::WriteAllBytes($p, $bytes)
    $r = Invoke-AlacNativeDecode $p
    Need ([string]::IsNullOrEmpty($r.Error)) "unknown layout tag rejected: $($r.Error)"
    Need ([Convert]::ToBase64String($r.Pcm) -eq [Convert]::ToBase64String($base.Pcm)) 'unknown layout tag changed the decoded audio'
}


$txAlacCaf = Join-Path $alacFixtureDir '_short.caf'
[IO.File]::WriteAllBytes($txAlacCaf, [Convert]::FromBase64String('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'))

T 'ALAC CAF: packet table (pakt after data, full-length final packet) decodes in full' {
    $r = Invoke-AlacNativeDecode $txAlacCaf
    Need ([string]::IsNullOrEmpty($r.Error)) "decoder returned: $($r.Error)"
    Need ($r.Channels -eq 2 -and $r.SampleRate -eq 44100 -and $r.Bits -eq 16) "format $($r.Channels) ch / $($r.SampleRate) Hz / $($r.Bits) bit"
    Need ($r.Pcm.Length -eq 8820 * 4) "PCM length $($r.Pcm.Length), expected $(8820 * 4)"
    Need ((Get-TxSha256 $r.Pcm) -eq '2cfb21eed577df483aa97545a758bc769e7ab6ab1b4169751dba5c32775e288e') 'decoded audio differs from the reference decoder'
}


# Audio-only QuickTime Player export: zlib-compressed moov (cmov), version-1 sound sample entry, 'wave' atom.
$txQuickTimeMov = Join-Path $alacFixtureDir 'quicktime_alac.mov'
[IO.File]::WriteAllBytes($txQuickTimeMov, [Convert]::FromBase64String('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'))

T 'ALAC MOV from QuickTime (compressed moov, wave atom): recognised as audio and decoded bit-exactly' {
    Need (Test-AlacFile $txQuickTimeMov) 'QuickTime ALAC movie was not recognised'
    Need ((Get-MediaKind $txQuickTimeMov) -eq 'audio') 'audio-only QuickTime movie should be audio'
    $r = Invoke-AlacNativeDecode $txQuickTimeMov
    Need ([string]::IsNullOrEmpty($r.Error)) "decoder returned: $($r.Error)"
    Need ($r.Channels -eq 1 -and $r.SampleRate -eq 22050 -and $r.Bits -eq 16) "format $($r.Channels) ch / $($r.SampleRate) Hz / $($r.Bits) bit"
    Need ($r.Pcm.Length -eq 14296 * 2) "PCM length $($r.Pcm.Length), expected $(14296 * 2) (edit list trims the 16384 decoded frames)"
    Need ((Get-TxSha256 $r.Pcm) -eq '375e687e30fe6e57cd9cf8b5732d10badb1ad53a06f5eef0f5c5df3f2c471437') 'decoded audio differs from the reference decoder'
}

function Zlib-TxBytes {
    param([byte[]]$Raw)
    Add-Type -AssemblyName System.IO.Compression -ErrorAction SilentlyContinue
    $ms = New-Object IO.MemoryStream
    $ms.WriteByte(0x78); $ms.WriteByte(0x9C)
    $ds = New-Object IO.Compression.DeflateStream($ms, [IO.Compression.CompressionMode]::Compress, $true)
    $ds.Write($Raw, 0, $Raw.Length); $ds.Dispose()
    [uint64]$a = 1; [uint64]$b = 0
    foreach ($x in $Raw) { $a = ($a + $x) % 65521; $b = ($b + $a) % 65521 }
    $adler = ($b * 65536) + $a
    $ms.WriteByte([byte](($adler -shr 24) -band 255)); $ms.WriteByte([byte](($adler -shr 16) -band 255))
    $ms.WriteByte([byte](($adler -shr 8) -band 255));  $ms.WriteByte([byte]($adler -band 255))
    return , $ms.ToArray()
}

# Rewrites the baseline M4A (moov is the last box) with a zlib-compressed movie header.
function New-TxCompressedMoovFile {
    param([string]$OutPath, [switch]$VideoTrack, [switch]$Corrupt)
    $b = [IO.File]::ReadAllBytes($m4aAlac)
    $tag = Find-AlacTag $b 'moov'
    if ($tag -lt 4) { throw 'baseline M4A has no moov box' }
    $start = $tag - 4
    $size = ([int]$b[$start] -shl 24) -bor ([int]$b[$start + 1] -shl 16) -bor ([int]$b[$start + 2] -shl 8) -bor [int]$b[$start + 3]
    if ($start + $size -ne $b.Length) { throw 'baseline M4A moov is not the last box' }
    $moov = New-Object byte[] $size
    [Array]::Copy($b, $start, $moov, 0, $size)
    if ($VideoTrack) {
        $h = Find-AlacTag $moov 'hdlr'
        if ($h -lt 0) { throw 'baseline M4A has no hdlr box' }
        $moov[$h + 12] = [byte][char]'v'; $moov[$h + 13] = [byte][char]'i'; $moov[$h + 14] = [byte][char]'d'; $moov[$h + 15] = [byte][char]'e'
    }
    $z = Zlib-TxBytes $moov
    if ($Corrupt) { for ($k = 2; $k -lt $z.Length; $k++) { $z[$k] = 0xFF } }
    $cmvd = New-Object 'System.Collections.Generic.List[byte]'
    Add-TxBE32 $cmvd ([uint32](12 + $z.Length)); $cmvd.AddRange([Text.Encoding]::ASCII.GetBytes('cmvd'))
    Add-TxBE32 $cmvd ([uint32]$moov.Length); $cmvd.AddRange($z)
    $cmov = New-Object 'System.Collections.Generic.List[byte]'
    Add-TxBE32 $cmov ([uint32](8 + 12 + $cmvd.Count)); $cmov.AddRange([Text.Encoding]::ASCII.GetBytes('cmov'))
    Add-TxBE32 $cmov 12; $cmov.AddRange([Text.Encoding]::ASCII.GetBytes('dcomzlib')); $cmov.AddRange($cmvd)
    $out = New-Object 'System.Collections.Generic.List[byte]'
    $out.AddRange([byte[]]$b[0..($start - 1)])
    Add-TxBE32 $out ([uint32](8 + $cmov.Count)); $out.AddRange([Text.Encoding]::ASCII.GetBytes('moov')); $out.AddRange($cmov)
    [IO.File]::WriteAllBytes($OutPath, $out.ToArray())
}

T 'ALAC MP4: a zlib-compressed movie header decodes identically to the uncompressed file' {
    $p = Join-Path $alacFixtureDir 'tx_cmov.mov'
    New-TxCompressedMoovFile -OutPath $p
    Need (Test-AlacFile $p) 'compressed-header ALAC movie was not recognised'
    Need ((Get-MediaKind $p) -eq 'audio') 'compressed-header ALAC movie should be audio'
    $base = Invoke-AlacNativeDecode $m4aAlac
    $r = Invoke-AlacNativeDecode $p
    Need ([string]::IsNullOrEmpty($r.Error)) "decoder returned: $($r.Error)"
    Need ($r.Pcm.Length -eq $base.Pcm.Length) "PCM length $($r.Pcm.Length), expected $($base.Pcm.Length)"
    Need ([Convert]::ToBase64String($r.Pcm) -eq [Convert]::ToBase64String($base.Pcm)) 'compressed header changed the decoded audio'
}

T 'ALAC MP4: a compressed movie header that hides a video track stays with the video player' {
    $p = Join-Path $alacFixtureDir 'tx_cmov_video.mov'
    New-TxCompressedMoovFile -OutPath $p -VideoTrack
    Need (-not (Test-AlacFile $p)) 'a compressed header with a vide track was treated as audio-only ALAC'
    Need ((Get-MediaKind $p) -eq 'video') 'a movie with a video track must stay with the video player'
}

T 'ALAC MP4: a corrupt compressed movie header is rejected without crashing' {
    $p = Join-Path $alacFixtureDir 'tx_cmov_corrupt.mov'
    New-TxCompressedMoovFile -OutPath $p -Corrupt
    Need (-not (Test-AlacFile $p)) 'a corrupt compressed header was treated as ALAC'
    $r = Invoke-AlacNativeDecode $p
    Need (-not [string]::IsNullOrEmpty($r.Error)) 'a corrupt compressed header decoded'
}

# ---- ALAC bit reader ---------------------------------------------------------
T 'ALAC bit reader: reading exactly to the end is not an overrun, one more bit is' {
    $bitsType = [AppDomain]::CurrentDomain.GetAssemblies() |
        ForEach-Object { $_.GetType('AlacBits', $false) } |
        Where-Object { $_ -ne $null } | Select-Object -First 1
    Need ($null -ne $bitsType) 'AlacBits type was not found'
    $flags = [Reflection.BindingFlags]'Public,NonPublic,Instance,Static'
    $read = $bitsType.GetMethod('Read', $flags)
    $read64 = $bitsType.GetMethod('Read64', $flags)
    $overrun = $bitsType.GetProperty('Overrun', $flags)
    Need ($null -ne $read -and $null -ne $read64 -and $null -ne $overrun) 'Read, Read64 or Overrun is missing'
    $reader = [Activator]::CreateInstance($bitsType, [object[]]@([byte[]]@(0xFF, 0xFF, 0xFF, 0xFF, 0xFF), 0, 5))
    $first = [uint64]$read64.Invoke($reader, [object[]]@(33))
    Need ($first -eq 8589934591) "33-bit read returned $first"
    $rest = [uint32]$read.Invoke($reader, [object[]]@(7))
    Need ($rest -eq 127) "7-bit read returned $rest"
    Need (-not [bool]$overrun.GetValue($reader)) 'reading exactly to the end was flagged as an overrun'
    [void]$read.Invoke($reader, [object[]]@(1))
    Need ([bool]$overrun.GetValue($reader)) 'reading past the end was not flagged as an overrun'
}

try { Remove-Item -LiteralPath $alacFixtureDir -Recurse -Force -ErrorAction SilentlyContinue } catch { }


# Small compiled helper so signal checks on ~20k-frame buffers stay fast.
Add-Type -Language CSharp -TypeDefinition @"
using System;
public static class OpusTestMath
{
    private static double S(byte[] p, int ch, int c, long f)
    {
        int i = (int)((f * ch + c) * 2);
        return (short)(p[i] | p[i + 1] << 8);
    }
    public static double Rms(byte[] pcm, int ch, int c)
    {
        long frames = pcm.Length / (ch * 2);
        if (frames == 0) return 0;
        double sum = 0;
        for (long f = 0; f < frames; f++) { double v = S(pcm, ch, c, f); sum += v * v; }
        return Math.Sqrt(sum / frames);
    }
    public static double MaxStep(byte[] pcm, int ch, int c)
    {
        long frames = pcm.Length / (ch * 2);
        double max = 0;
        for (long f = 1; f < frames; f++) max = Math.Max(max, Math.Abs(S(pcm, ch, c, f) - S(pcm, ch, c, f - 1)));
        return max;
    }
    // Index (frame number) of the largest sample-to-sample jump.
    public static int MaxStepIndex(byte[] pcm, int ch, int c)
    {
        long frames = pcm.Length / (ch * 2);
        double max = -1; int at = 0;
        for (long f = 1; f < frames; f++) { double d = Math.Abs(S(pcm, ch, c, f) - S(pcm, ch, c, f - 1)); if (d > max) { max = d; at = (int)f; } }
        return at;
    }
    public static int SampleAt(byte[] pcm, int ch, int c, long frame) { return (int)S(pcm, ch, c, frame); }
    // Offset (-55..+55 samples) at which frames [start, start+len) best match a sine of the given frequency that started at
    // phase 0 at sample 0.  Equal values for two regions mean they come from one continuous signal.
    public static int PhaseLag(byte[] pcm, int ch, int c, int start, int len, double freq)
    {
        double best = double.MinValue; int bestLag = 0;
        for (int lag = -55; lag <= 55; lag++)
        {
            double dot = 0;
            for (int n = start; n < start + len; n++) dot += S(pcm, ch, c, n) * Math.Sin(2 * Math.PI * freq * (n + lag) / 48000.0);
            if (dot > best) { best = dot; bestLag = lag; }
        }
        return bestLag;
    }
    // Index of the first frame whose magnitude reaches the threshold (-1 if none).
    public static int FirstOnset(byte[] pcm, int ch, int c, double threshold)
    {
        long frames = pcm.Length / (ch * 2);
        for (long f = 0; f < frames; f++) if (Math.Abs(S(pcm, ch, c, f)) >= threshold) return (int)f;
        return -1;
    }
    // Largest magnitude among the first n frames.
    public static double PeakOfFirst(byte[] pcm, int ch, int c, int n)
    {
        long frames = Math.Min(n, pcm.Length / (ch * 2));
        double max = 0;
        for (long f = 0; f < frames; f++) max = Math.Max(max, Math.Abs(S(pcm, ch, c, f)));
        return max;
    }
}
"@

# ---- Opus helpers: pure logic ------------------------------------
$opusLogicType = [AppDomain]::CurrentDomain.GetAssemblies() |
    ForEach-Object { $_.GetType('OpusMftDecoder', $false) } |
    Where-Object { $_ -ne $null } | Select-Object -First 1

function Invoke-OpusStatic {
    param([string]$Name, [object[]]$ArgList)
    # Pick the overload by argument count (DownmixToStereo has a 3- and an 8-argument form).
    $mi = $opusLogicType.GetMethods([Reflection.BindingFlags]'Public,NonPublic,Static') |
        Where-Object { $_.Name -eq $Name -and $_.GetParameters().Count -eq $ArgList.Count } | Select-Object -First 1
    if ($null -eq $mi) { throw "OpusMftDecoder.$Name with $($ArgList.Count) arguments was not found" }
    # Values that came out of a PowerShell function can be PSObject-wrapped; reflection needs the raw object.
    $pars = $mi.GetParameters()
    for ($i = 0; $i -lt $ArgList.Count; $i++) {
        if ($pars[$i].ParameterType -eq [byte[]] -and $null -ne $ArgList[$i]) { $ArgList[$i] = [byte[]]$ArgList[$i] }
    }
    return $mi.Invoke($null, $ArgList)
}
function New-S16Bytes {
    param([int[]]$Values)
    $bytes = New-Object byte[] ($Values.Count * 2)
    for ($i = 0; $i -lt $Values.Count; $i++) { [BitConverter]::GetBytes([int16]$Values[$i]).CopyTo($bytes, $i * 2) }
    return ,$bytes
}
function Read-S16 { param([byte[]]$Bytes, [int]$Index) return [int][BitConverter]::ToInt16($Bytes, $Index * 2) }

T 'Opus: OpusMftDecoder exposes Decode and its helper methods' {
    Need ($null -ne $opusLogicType) 'OpusMftDecoder type was not found in the compiled embedded C#'
    foreach ($n in 'Decode', 'DownmixToStereo', 'DownmixAmbisonicsToStereo', 'ReadAmbisonicSample', 'Clip16', 'AmbisonicsLayout', 'SplitSelfDelimited', 'TrimPcm', 'VorbisToWave', 'WaveMask') {
        Need (@($opusLogicType.GetMethods([Reflection.BindingFlags]'Public,NonPublic,Static') | Where-Object { $_.Name -eq $n }).Count -ge 1) "missing method $n"
    }
}

T 'Opus Ambisonics: AmbisonicsLayout accepts exactly the 30 channel counts allowed by RFC 8486' {
    $allowed = 1,3,4,6,9,11,16,18,25,27,36,38,49,51,64,66,81,83,100,102,121,123,144,146,169,171,196,198,225,227
    for ($ch = 0; $ch -le 255; $ch++) {
        $a = [object[]]@([int]$ch, [int]0, $false)
        $ok = [bool](Invoke-OpusStatic 'AmbisonicsLayout' $a)
        $want = $allowed -contains $ch
        Need ($ok -eq $want) "channel count $ch : accepted=$ok expected=$want"
        if ($ok) {
            $ambi = [int]$a[1]; $stereo = [bool]$a[2]
            $root = [Math]::Sqrt($ambi)
            Need ($root -eq [Math]::Floor($root)) "channel count $ch : Ambisonic channel count $ambi is not a perfect square"
            Need ($ch -eq ($ambi + $(if ($stereo) { 2 } else { 0 }))) "channel count $ch : layout ($ambi, stereo=$stereo) does not add up"
        }
    }
}

T 'Opus Ambisonics: stereo downmix without non-diegetic stereo is L = 0.5 W + 0.5 Y, R = 0.5 W - 0.5 Y' {
    $out = Invoke-OpusStatic 'DownmixAmbisonicsToStereo' ([object[]]@((New-S16Bytes 1000, 400, -600, 200), $true, $false, $false))
    Need ($out.Length -eq 8) "output length $($out.Length)"
    Need ((Read-S16 $out 0) -eq 700 -and (Read-S16 $out 1) -eq 300) "frame 0 was $((Read-S16 $out 0)),$((Read-S16 $out 1))"
    Need ((Read-S16 $out 2) -eq -200 -and (Read-S16 $out 3) -eq -400) "frame 1 was $((Read-S16 $out 2)),$((Read-S16 $out 3))"
}
T 'Opus Ambisonics: stereo downmix with non-diegetic stereo is L = 0.25 W + 0.25 Y + 0.5 Ls, R = 0.25 W - 0.25 Y + 0.5 Rs' {
    $out = Invoke-OpusStatic 'DownmixAmbisonicsToStereo' ([object[]]@((New-S16Bytes 1000, 400, -200, 300), $true, $true, $false))
    Need ((Read-S16 $out 0) -eq 250 -and (Read-S16 $out 1) -eq 300) "got $((Read-S16 $out 0)),$((Read-S16 $out 1))"
}
T 'Opus Ambisonics: zeroth order plus non-diegetic stereo (W, Ls, Rs) has no Y term' {
    $out = Invoke-OpusStatic 'DownmixAmbisonicsToStereo' ([object[]]@((New-S16Bytes 1000, -200, 300), $false, $true, $false))
    Need ((Read-S16 $out 0) -eq 150 -and (Read-S16 $out 1) -eq 400) "got $((Read-S16 $out 0)),$((Read-S16 $out 1))"
}
T 'Opus Ambisonics: stereo downmix clips instead of wrapping around' {
    $out = Invoke-OpusStatic 'DownmixAmbisonicsToStereo' ([object[]]@((New-S16Bytes 32767, 32767, -32768, -32768), $true, $false, $false))
    Need ((Read-S16 $out 0) -eq 32767) "positive peak was $((Read-S16 $out 0))"
    Need ((Read-S16 $out 1) -eq 0) "W-Y of equal peaks should be 0, got $((Read-S16 $out 1))"
    Need ((Read-S16 $out 2) -eq -32768) "negative peak was $((Read-S16 $out 2))"
    $hot = Invoke-OpusStatic 'DownmixAmbisonicsToStereo' ([object[]]@((New-S16Bytes 32767, 32767, 32767, -32768), $true, $true, $false))
    Need ((Read-S16 $hot 0) -ge 32000 -and (Read-S16 $hot 0) -le 32767) "hot left was $((Read-S16 $hot 0))"
}
T 'Opus Ambisonics: a PCM buffer that is not a whole number of frames is rejected' {
    $threw = $false
    try { [void](Invoke-OpusStatic 'DownmixAmbisonicsToStereo' ([object[]]@([byte[]](1,2,3), $true, $false, $false))) }
    catch { $threw = $true; Need ($_.Exception.InnerException -is [System.IO.InvalidDataException]) "unexpected exception: $($_.Exception.InnerException)" }
    Need $threw 'no exception was thrown for a ragged buffer'
}

function Test-SplitSelfDelimited {
    param([byte[]]$Packet)
    $a = [object[]]@($Packet, $null, $null)
    $ok = [bool](Invoke-OpusStatic 'SplitSelfDelimited' $a)
    return [pscustomobject]@{ Ok = $ok; Std = [byte[]]$a[1]; Rest = [byte[]]$a[2] }
}
function Join-Hex { param([byte[]]$Bytes) if ($null -eq $Bytes) { return '' } return (($Bytes | ForEach-Object { $_.ToString('X2') }) -join ' ') }

T 'Opus multistream: self-delimited code 0 packet becomes a standard packet and leaves the remainder' {
    $r = Test-SplitSelfDelimited ([byte[]](0x00, 3, 1, 2, 3, 9, 9))
    Need $r.Ok 'split failed'
    Need ((Join-Hex $r.Std) -eq '00 01 02 03') "std was $(Join-Hex $r.Std)"
    Need ((Join-Hex $r.Rest) -eq '09 09') "rest was $(Join-Hex $r.Rest)"
}
T 'Opus multistream: self-delimited code 1 (two equal frames) is split correctly' {
    $r = Test-SplitSelfDelimited ([byte[]](0x01, 2, 1, 2, 3, 4, 9))
    Need ($r.Ok -and (Join-Hex $r.Std) -eq '01 01 02 03 04' -and (Join-Hex $r.Rest) -eq '09') "std=$(Join-Hex $r.Std) rest=$(Join-Hex $r.Rest)"
}
T 'Opus multistream: self-delimited code 2 drops the explicit second length' {
    $r = Test-SplitSelfDelimited ([byte[]](0x02, 2, 3, 1, 2, 3, 4, 5, 9))
    Need ($r.Ok -and (Join-Hex $r.Std) -eq '02 02 01 02 03 04 05' -and (Join-Hex $r.Rest) -eq '09') "std=$(Join-Hex $r.Std) rest=$(Join-Hex $r.Rest)"
}
T 'Opus multistream: self-delimited code 3 VBR drops the last frame length' {
    $r = Test-SplitSelfDelimited ([byte[]](0x03, 0x82, 1, 1, 0xA1, 0xB2, 7))
    Need ($r.Ok -and (Join-Hex $r.Std) -eq '03 82 01 A1 B2' -and (Join-Hex $r.Rest) -eq '07') "std=$(Join-Hex $r.Std) rest=$(Join-Hex $r.Rest)"
}
T 'Opus multistream: self-delimited code 3 CBR with padding keeps the padding bytes' {
    $r = Test-SplitSelfDelimited ([byte[]](0x03, 0x41, 0x02, 0x03, 0xAA, 0xBB, 0xCC, 0x00, 0x00, 0x09))
    Need ($r.Ok -and (Join-Hex $r.Std) -eq '03 41 02 AA BB CC 00 00' -and (Join-Hex $r.Rest) -eq '09') "std=$(Join-Hex $r.Std) rest=$(Join-Hex $r.Rest)"
}
T 'Opus multistream: two-byte frame lengths (252 or more) are decoded' {
    $frame = New-Object byte[] 300
    for ($i = 0; $i -lt 300; $i++) { $frame[$i] = [byte]($i % 251) }
    $pkt = [byte[]](@(0x00, 0xFC, 0x0C) + $frame + @(0x55))   # 252 + 4*12 = 300
    $r = Test-SplitSelfDelimited $pkt
    Need $r.Ok 'split failed'
    Need ($r.Std.Length -eq 301 -and $r.Std[0] -eq 0x00 -and $r.Std[1] -eq $frame[0] -and $r.Std[300] -eq $frame[299]) "std length $($r.Std.Length)"
    Need ($r.Rest.Length -eq 1 -and $r.Rest[0] -eq 0x55) 'remainder is wrong'
}
T 'Opus multistream: truncated or empty self-delimited packets are rejected, not thrown' {
    Need (-not (Test-SplitSelfDelimited ([byte[]](0x00, 50, 1, 2))).Ok) 'overrunning length was accepted'
    Need (-not (Test-SplitSelfDelimited ([byte[]]@())).Ok) 'empty packet was accepted'
    Need (-not (Test-SplitSelfDelimited ([byte[]](0x03))).Ok) 'code 3 without a frame-count byte was accepted'
}

T 'Opus: TrimPcm removes pre-skip and honours the final granule position' {
    $all = New-Object byte[] 400   # 100 stereo frames
    $a = Invoke-OpusStatic 'TrimPcm' ([object[]]@($all, 4, 10, [int64]90))
    Need ($a.Length -eq 320) "length with granule was $($a.Length)"
    $b = Invoke-OpusStatic 'TrimPcm' ([object[]]@($all, 4, 10, [int64]-1))
    Need ($b.Length -eq 360) "length without granule was $($b.Length)"
    $c = Invoke-OpusStatic 'TrimPcm' ([object[]]@($all, 4, 10, [int64]1000))
    Need ($c.Length -eq 360) "a granule beyond the data must not extend it, got $($c.Length)"
    Need ($null -eq (Invoke-OpusStatic 'TrimPcm' ([object[]]@($all, 4, 200, [int64]-1)))) 'pre-skip beyond the data should yield nothing'
    Need ($null -eq (Invoke-OpusStatic 'TrimPcm' ([object[]]@($all, 4, 10, [int64]5)))) 'granule below pre-skip should yield nothing'
}
T 'Opus surround: Vorbis-to-WAVE channel permutations and WAVE masks for 1-8 channels' {
    $perm = @{ 3 = '0 2 1'; 4 = '0 1 2 3'; 5 = '0 2 1 3 4'; 6 = '0 2 1 5 3 4'; 7 = '0 2 1 6 5 3 4'; 8 = '0 2 1 7 5 6 3 4' }
    $mask = @{ 3 = 0x7; 4 = 0x33; 5 = 0x37; 6 = 0x3F; 7 = 0x70F; 8 = 0x63F }
    foreach ($n in 3..8) {
        $p = Invoke-OpusStatic 'VorbisToWave' ([object[]]@([int]$n))
        Need (($p -join ' ') -eq $perm[$n]) "$n channels: permutation was $($p -join ' ')"
        Need ([int](Invoke-OpusStatic 'WaveMask' ([object[]]@([int]$n))) -eq $mask[$n]) "$n channels: mask"
    }
    foreach ($n in 1, 2, 9) {
        Need ($null -eq (Invoke-OpusStatic 'VorbisToWave' ([object[]]@([int]$n)))) "$n channels should not be permuted"
        Need ([int](Invoke-OpusStatic 'WaveMask' ([object[]]@([int]$n))) -eq 0) "$n channels should have no mask"
    }
}
T 'Opus surround: stereo fallback downmix keeps FC in both ears, drops LFE, and treats mask 0 as WAVE order' {
    # 5.1 WAVE order: FL FR FC LFE BL BR
    $fc  = New-S16Bytes 0, 0, 1000, 0, 0, 0
    $lfe = New-S16Bytes 0, 0, 0, 5000, 0, 0
    $o = Invoke-OpusStatic 'DownmixToStereo' ([object[]]@($fc, 6, 0x3F))
    Need ((Read-S16 $o 0) -eq (Read-S16 $o 1) -and (Read-S16 $o 0) -gt 250 -and (Read-S16 $o 0) -lt 400) "FC downmix was $((Read-S16 $o 0)),$((Read-S16 $o 1))"
    $l = Invoke-OpusStatic 'DownmixToStereo' ([object[]]@($lfe, 6, 0x3F))
    Need ((Read-S16 $l 0) -eq 0 -and (Read-S16 $l 1) -eq 0) 'LFE leaked into the stereo downmix'
    $z = Invoke-OpusStatic 'DownmixToStereo' ([object[]]@($fc, 6, 0))
    Need ((Join-Hex $z) -eq (Join-Hex $o)) 'mask 0 should behave like the default WAVE order for 6 channels'
}

function New-F32Bytes {
    param([single[]]$Values)
    $bytes = New-Object byte[] ($Values.Count * 4)
    for ($i = 0; $i -lt $Values.Count; $i++) { [BitConverter]::GetBytes([single]$Values[$i]).CopyTo($bytes, $i * 4) }
    return ,$bytes
}

T 'Opus Ambisonics: floating-point input is scaled to 16-bit exactly like integer input' {
    # W = 0.5, Y = 0.25 (full scale = 1.0)  ->  L = 0.375, R = 0.125
    $out = Invoke-OpusStatic 'DownmixAmbisonicsToStereo' ([object[]]@((New-F32Bytes 0.5, 0.25), $true, $false, $true))
    Need ($out.Length -eq 4) "output length $($out.Length)"
    Need ((Read-S16 $out 0) -eq 12288) "left was $((Read-S16 $out 0)), expected 12288"
    Need ((Read-S16 $out 1) -eq 4096) "right was $((Read-S16 $out 1)), expected 4096"
}
T 'Opus Ambisonics: floating-point input with non-diegetic stereo uses the Figure 6 matrix' {
    $out = Invoke-OpusStatic 'DownmixAmbisonicsToStereo' ([object[]]@((New-F32Bytes 0.4, 0.2, -0.1, 0.3), $true, $true, $true))
    # L = 0.1 + 0.05 - 0.05 = 0.1 ; R = 0.1 - 0.05 + 0.15 = 0.2
    Need ([Math]::Abs((Read-S16 $out 0) - 3277) -le 1) "left was $((Read-S16 $out 0)), expected about 3277"
    Need ([Math]::Abs((Read-S16 $out 1) - 6554) -le 1) "right was $((Read-S16 $out 1)), expected about 6554"
}
T 'Opus Ambisonics: NaN samples become silence, not a full-scale click' {
    $out = Invoke-OpusStatic 'DownmixAmbisonicsToStereo' ([object[]]@((New-F32Bytes ([single]::NaN), 0.0), $true, $false, $true))
    Need ((Read-S16 $out 0) -eq 0 -and (Read-S16 $out 1) -eq 0) "NaN produced $((Read-S16 $out 0)),$((Read-S16 $out 1)); expected 0,0"
}
T 'Opus Ambisonics: infinite and out-of-range float samples saturate with the correct sign' {
    $pos = Invoke-OpusStatic 'DownmixAmbisonicsToStereo' ([object[]]@((New-F32Bytes ([single]::PositiveInfinity), 0.0), $true, $false, $true))
    Need ((Read-S16 $pos 0) -eq 32767 -and (Read-S16 $pos 1) -eq 32767) "+Inf produced $((Read-S16 $pos 0)),$((Read-S16 $pos 1)); expected 32767,32767"
    $neg = Invoke-OpusStatic 'DownmixAmbisonicsToStereo' ([object[]]@((New-F32Bytes ([single]::NegativeInfinity), 0.0), $true, $false, $true))
    Need ((Read-S16 $neg 0) -eq -32768 -and (Read-S16 $neg 1) -eq -32768) "-Inf produced $((Read-S16 $neg 0)),$((Read-S16 $neg 1)); expected -32768,-32768"
    $big = Invoke-OpusStatic 'DownmixAmbisonicsToStereo' ([object[]]@((New-F32Bytes 4.0, 0.0), $true, $false, $true))
    Need ((Read-S16 $big 0) -eq 32767) "2.0 full scale produced $((Read-S16 $big 0)); expected saturation at 32767"
}
T 'Opus Ambisonics: float buffers must be a whole number of 4-byte frames' {
    $threw = $false
    try { [void](Invoke-OpusStatic 'DownmixAmbisonicsToStereo' ([object[]]@([byte[]](1,2,3,4,5,6), $true, $false, $true))) }
    catch { $threw = $true }
    Need $threw 'a 6-byte float buffer (1.5 frames of 2 channels) was accepted'
}
T 'Opus downmix: gains outside their supported ranges or NaN are rejected' {
    $pcm = New-S16Bytes 1, 2, 3, 4
    foreach ($bad in @(
        @(-0.1, 0.707, 0.5, 0.0, 0.45), @(0.707, 2.5, 0.5, 0.0, 0.45), @(0.707, 0.707, 3.0, 0.0, 0.45),
        @(0.707, 0.707, 0.5, -1.0, 0.45), @(0.707, 0.707, 0.5, 0.0, 1.5),
        @([single]::NaN, 0.707, 0.5, 0.0, 0.45), @(0.707, [single]::PositiveInfinity, 0.5, 0.0, 0.45))) {
        $threw = $false
        try { [void](Invoke-OpusStatic 'DownmixToStereo' ([object[]]@($pcm, 4, 0x33, [single]$bad[0], [single]$bad[1], [single]$bad[2], [single]$bad[3], [single]$bad[4]))) }
        catch { $threw = $true }
        Need $threw "gains $($bad -join ', ') were accepted"
    }
}
T 'Opus downmix: invalid buffers and channel counts are rejected' {
    foreach ($case in @(@{ B = (New-S16Bytes 1, 2, 3); Ch = 2 }, @{ B = (New-S16Bytes 1, 2); Ch = 9 }, @{ B = (New-S16Bytes 1, 2); Ch = 0 })) {
        $threw = $false
        try { [void](Invoke-OpusStatic 'DownmixToStereo' ([object[]]@($case.B, [int]$case.Ch, 0))) }
        catch { $threw = $true }
        Need $threw "ch=$($case.Ch) with $($case.B.Length) bytes was accepted"
    }
}
T 'Opus downmix: the shipped default gains reproduce the original fixed mix' {
    $fields = @{ DownmixCenterGain = 0.707; DownmixSurroundGain = 0.707; DownmixBackCenterGain = 0.5; DownmixLfeGain = 0.0; DownmixOutputGain = 0.45 }
    foreach ($k in $fields.Keys) {
        $f = $opusLogicType.GetField($k, [Reflection.BindingFlags]'Public,NonPublic,Static')
        Need ($null -ne $f) "field $k is missing"
        Need ([Math]::Abs([double]$f.GetValue($null) - $fields[$k]) -lt 0.0005) "$k default is $($f.GetValue($null)), expected $($fields[$k])"
    }
}

T 'Opus: TrimPcmFrames skips an exact number of frames and caps the length independently of the pre-skip' {
    $all = New-Object byte[] 400   # 100 stereo frames
    $a = Invoke-OpusStatic 'TrimPcmFrames' ([object[]]@($all, 4, [int64]0, [int64]-1))
    Need ($a.Length -eq 400) "no skip and no limit returned $($a.Length)"
    $b = Invoke-OpusStatic 'TrimPcmFrames' ([object[]]@($all, 4, [int64]0, [int64]80))
    Need ($b.Length -eq 320) "no skip with an 80-frame limit returned $($b.Length)"
    $c = Invoke-OpusStatic 'TrimPcmFrames' ([object[]]@($all, 4, [int64]10, [int64]80))
    Need ($c.Length -eq 320) "skip 10 + limit 80 returned $($c.Length)"
    $d = Invoke-OpusStatic 'TrimPcmFrames' ([object[]]@($all, 4, [int64]60, [int64]80))
    Need ($d.Length -eq 160) "skip 60 + limit 80 must stop at the end of the data, returned $($d.Length)"
    $e = Invoke-OpusStatic 'TrimPcmFrames' ([object[]]@($all, 4, [int64]-5, [int64]-1))
    Need ($e.Length -eq 400) "a negative skip must be treated as 0, returned $($e.Length)"
    Need ($null -eq (Invoke-OpusStatic 'TrimPcmFrames' ([object[]]@($all, 4, [int64]100, [int64]-1)))) 'skipping everything should yield nothing'
}

# ---- Opus downmix gains: each gain reaches the right speakers (distinct values catch swapped parameters) ----
function Get-GainMix {
    param([int]$Channels, [int]$Mask, [int]$Index, [int]$Value, [single[]]$Gains)
    $v = New-Object int[] $Channels
    $v[$Index] = $Value
    $pcm = New-S16Bytes $v
    $out = Invoke-OpusStatic 'DownmixToStereo' ([object[]]@($pcm, [int]$Channels, [int]$Mask, [single]$Gains[0], [single]$Gains[1], [single]$Gains[2], [single]$Gains[3], [single]$Gains[4]))
    return @((Read-S16 $out 0), (Read-S16 $out 1))
}
# center 0.5, surround 0.25, back-centre 0.8, LFE 0.3, output 0.9: every gain is different
$distinctGains = [single[]](0.5, 0.25, 0.8, 0.3, 0.9)
$gainRoutes = @(
    @{ Name = 'front-left';        Ch = 6; Mask = 0x3F;  Idx = 0; L = 900; R = 0 },
    @{ Name = 'front-right';       Ch = 6; Mask = 0x3F;  Idx = 1; L = 0;   R = 900 },
    @{ Name = 'centre';            Ch = 6; Mask = 0x3F;  Idx = 2; L = 450; R = 450 },
    @{ Name = 'LFE';               Ch = 6; Mask = 0x3F;  Idx = 3; L = 270; R = 270 },
    @{ Name = 'back-left';         Ch = 6; Mask = 0x3F;  Idx = 4; L = 225; R = 0 },
    @{ Name = 'back-right';        Ch = 6; Mask = 0x3F;  Idx = 5; L = 0;   R = 225 },
    @{ Name = 'back-centre (7.0)'; Ch = 7; Mask = 0x70F; Idx = 4; L = 720; R = 720 },
    @{ Name = 'side-left (7.1)';   Ch = 8; Mask = 0x63F; Idx = 6; L = 225; R = 0 },
    @{ Name = 'side-right (7.1)';  Ch = 8; Mask = 0x63F; Idx = 7; L = 0;   R = 225 }
)
foreach ($route in $gainRoutes) {
    $rt = $route
    T "Opus downmix gains: the $($rt.Name) channel is scaled by its own gain and the output gain only" {
        $m = Get-GainMix $rt.Ch $rt.Mask $rt.Idx 1000 $distinctGains
        Need ([Math]::Abs($m[0] - $rt.L) -le 1 -and [Math]::Abs($m[1] - $rt.R) -le 1) "got $($m[0]),$($m[1]); expected $($rt.L),$($rt.R)"
    }
}
T 'Opus downmix gains: a zero output gain silences everything and zero channel gains silence those channels' {
    $m = Get-GainMix 6 0x3F 2 1000 ([single[]](0.5, 0.25, 0.8, 0.3, 0.0))
    Need ($m[0] -eq 0 -and $m[1] -eq 0) "output gain 0 gave $($m[0]),$($m[1])"
    $c = Get-GainMix 6 0x3F 2 1000 ([single[]](0.0, 0.25, 0.8, 0.3, 0.9))
    Need ($c[0] -eq 0 -and $c[1] -eq 0) "centre gain 0 gave $($c[0]),$($c[1])"
    $l = Get-GainMix 6 0x3F 3 1000 ([single[]](0.5, 0.25, 0.8, 0.0, 0.9))
    Need ($l[0] -eq 0 -and $l[1] -eq 0) "LFE gain 0 gave $($l[0]),$($l[1])"
}
T 'Opus downmix gains: the largest allowed values saturate cleanly instead of wrapping' {
    $loud = New-S16Bytes 32767, 32767, 32767, 32767, 32767, 32767
    $o = Invoke-OpusStatic 'DownmixToStereo' ([object[]]@($loud, 6, 0x3F, [single]2.0, [single]2.0, [single]2.0, [single]2.0, [single]1.0))
    Need ((Read-S16 $o 0) -eq 32767 -and (Read-S16 $o 1) -eq 32767) "positive peak gave $((Read-S16 $o 0)),$((Read-S16 $o 1))"
    $neg = New-S16Bytes -32768, -32768, -32768, -32768, -32768, -32768
    $p = Invoke-OpusStatic 'DownmixToStereo' ([object[]]@($neg, 6, 0x3F, [single]2.0, [single]2.0, [single]2.0, [single]2.0, [single]1.0))
    Need ((Read-S16 $p 0) -eq -32768 -and (Read-S16 $p 1) -eq -32768) "negative peak gave $((Read-S16 $p 0)),$((Read-S16 $p 1))"
}
T 'Opus downmix gains: the exact limits are accepted and the first value beyond each limit is rejected' {
    $pcm = New-S16Bytes 1, 2, 3, 4
    foreach ($ok in @(@(0, 0, 0, 0, 0), @(2, 2, 2, 2, 1))) {
        [void](Invoke-OpusStatic 'DownmixToStereo' ([object[]]@($pcm, 4, 0x33, [single]$ok[0], [single]$ok[1], [single]$ok[2], [single]$ok[3], [single]$ok[4])))
    }
    foreach ($bad in @(@(2.001, 1, 1, 1, 0.5), @(1, 2.001, 1, 1, 0.5), @(1, 1, 2.001, 1, 0.5), @(1, 1, 1, 2.001, 0.5), @(1, 1, 1, 1, 1.001))) {
        $threw = $false
        try { [void](Invoke-OpusStatic 'DownmixToStereo' ([object[]]@($pcm, 4, 0x33, [single]$bad[0], [single]$bad[1], [single]$bad[2], [single]$bad[3], [single]$bad[4]))) } catch { $threw = $true }
        Need $threw "gains $($bad -join ', ') were accepted"
    }
}
T 'Opus downmix gains: the five static fields are public, writable floats that can be changed and restored' {
    foreach ($f in 'DownmixCenterGain', 'DownmixSurroundGain', 'DownmixBackCenterGain', 'DownmixLfeGain', 'DownmixOutputGain') {
        $fi = $opusLogicType.GetField($f, [Reflection.BindingFlags]'Public,Static')
        Need ($null -ne $fi) "$f is not a public static field"
        Need ($fi.FieldType -eq [single]) "$f is $($fi.FieldType), expected float"
        Need (-not $fi.IsInitOnly) "$f is read-only"
        $old = $fi.GetValue($null)
        try { $fi.SetValue($null, [single]0.123); Need ([Math]::Abs([double]$fi.GetValue($null) - 0.123) -lt 1e-6) "$f did not keep the new value" }
        finally { $fi.SetValue($null, $old) }
        Need ([double]$fi.GetValue($null) -eq [double]$old) "$f was not restored"
    }
}
T 'Opus downmix gains: the three-argument overload ignores the configurable fields (fixed default mix)' {
    $fi = $opusLogicType.GetField('DownmixOutputGain', [Reflection.BindingFlags]'Public,Static')
    $old = $fi.GetValue($null)
    try {
        $fi.SetValue($null, [single]0.1)
        $o = Invoke-OpusStatic 'DownmixToStereo' ([object[]]@((New-S16Bytes 1000, 1000, 1000, 1000), 4, 0x33))
        Need ((Read-S16 $o 0) -eq 768 -and (Read-S16 $o 1) -eq 768) "default mix changed to $((Read-S16 $o 0)),$((Read-S16 $o 1)) when a field was modified"
    }
    finally { $fi.SetValue($null, $old) }
}

# ---- Integration: real MFPlay -----------------------------------------------
if (-not $Integration) {
    Report 'SKIP' 'Real MFPlay playback (audio engine)' 'run this suite with -Integration on Windows'
    Report 'SKIP' 'Video window smoke test (GUI)' 'run this suite with -Integration on Windows'
    exit 0
}

$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('mfplay_it_' + [guid]::NewGuid().ToString('N'))
[void][System.IO.Directory]::CreateDirectory($tmp)

# Offline media fixtures are embedded as Base64 so this remains a single file.
$fixtureRoot = Join-Path $tmp 'fixtures'
[void][System.IO.Directory]::CreateDirectory($fixtureRoot)

function Get-MediaFixture {
    param([string]$Name, [string]$Base64)
    $path = Join-Path $fixtureRoot $Name
    if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
    try {
        $bytes = [Convert]::FromBase64String($Base64)
        [System.IO.File]::WriteAllBytes($path, $bytes)
        if ((Get-Item -LiteralPath $path).Length -lt 256) { throw 'embedded fixture is unexpectedly small' }
        return $path
    }
    catch {
        Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        throw "Could not create embedded media fixture '$Name': $($_.Exception.Message)"
    }
}

$videoFixtureBase64 = [ordered]@{
    '.mp4' = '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'
    '.mkv' = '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'
    '.avi' = 'UklGRnAeAABBVkkgTElTVDgSAABoZHJsYXZpaDgAAABADQMAqGEAAAAAAAAQCQAABAAAAAAAAAABAAAAAAAQAGAAAAA2AAAAAAAAAAAAAAAAAAAAAAAAAExJU1TgEAAAc3RybHN0cmg4AAAAdmlkc0ZNUDQAAAAAAAAAAAAAAAABAAAABQAAAAAAAAAEAAAA+QUAAP////8AAAAAAAAAAGAANgBzdHJmKAAAACgAAABgAAAANgAAAAEAGABGTVA0wDwAAAAAAAAAAAAAAAAAAAAAAABKVU5LGBAAAAQAAAAAAAAAMDBkYwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB2cHJwRAAAAAAAAAAAAAAABQAAAGAAAAA2AAAACQAQAGAAAAA2AAAAAQAAADYAAABgAAAANgAAAGAAAAAAAAAAAAAAAAAAAAAAAAAASlVOSwQBAABvZG1sZG1saPgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAExJU1QaAAAASU5GT0lTRlQNAAAATGF2ZjYxLjcuMTAzAABKVU5L+AMAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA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'
    '.mov' = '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'
    '.wmv' = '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AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACQCAAzseXPEYn0AKDJA0nLVgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgJaYAAAAAAAAAAAABQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=='
    '.m4v' = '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'
}

function New-SineWav {
    param([string]$Path, [double]$Seconds, [switch]$Float, [int]$Junk = 0)
    $rate = 8000; $n = [int]($rate * $Seconds)
    $bits = if ($Float) { 32 } else { 16 }; $bp = $bits / 8
    $data = New-Object 'System.Collections.Generic.List[byte]'
    for ($i = 0; $i -lt $n; $i++) {
        $v = 0.3 * [Math]::Sin(2 * [Math]::PI * 440 * $i / $rate)
        if ($Float) { $data.AddRange([System.BitConverter]::GetBytes([single]$v)) }
        else { $data.AddRange([System.BitConverter]::GetBytes([int16]($v * 32767))) }
    }
    $f = New-Object 'System.Collections.Generic.List[byte]'
    for ($i = 0; $i -lt $Junk; $i++) { $f.Add([byte](0x20 + ($i % 40))) }
    $f.AddRange([System.Text.Encoding]::ASCII.GetBytes('RIFF'))
    $f.AddRange([System.BitConverter]::GetBytes([uint32](4 + 8 + 16 + 8 + $data.Count)))
    $f.AddRange([System.Text.Encoding]::ASCII.GetBytes('WAVEfmt '))
    $f.AddRange([System.BitConverter]::GetBytes([uint32]16))
    $f.AddRange([System.BitConverter]::GetBytes([uint16]$(if ($Float) { 3 } else { 1 })))
    $f.AddRange([System.BitConverter]::GetBytes([uint16]1))
    $f.AddRange([System.BitConverter]::GetBytes([uint32]$rate))
    $f.AddRange([System.BitConverter]::GetBytes([uint32]($rate * $bp)))
    $f.AddRange([System.BitConverter]::GetBytes([uint16]$bp))
    $f.AddRange([System.BitConverter]::GetBytes([uint16]$bits))
    $f.AddRange([System.Text.Encoding]::ASCII.GetBytes('data'))
    $f.AddRange([System.BitConverter]::GetBytes([uint32]$data.Count))
    $f.AddRange($data.ToArray())
    [System.IO.File]::WriteAllBytes($Path, $f.ToArray())
}
function Add-BE16 { param($L, [int]$V) $L.Add([byte](($V -shr 8) -band 255)); $L.Add([byte]($V -band 255)) }
function Add-BE32 { param($L, [long]$V) for ($k = 3; $k -ge 0; $k--) { $L.Add([byte](($V -shr (8 * $k)) -band 255)) } }
function Add-ASCII { param($L, [string]$V) $L.AddRange([Text.Encoding]::ASCII.GetBytes($V)) }
function New-AifcFixture {
    param(
        [string]$Path,
        [string]$Code = 'NONE',
        [int]$Bits = 16,
        [int]$Channels = 1,
        [int]$Frames = 8000,
        [int]$Rate = 8000,
        [switch]$NoFver,
        [switch]$BadFver,
        [switch]$BadNameLength,
        [switch]$BadSsndOffset,
        [switch]$TruncateData,
        [switch]$TruncateContainer,
        [switch]$NoComm,
        [switch]$NoSsnd,
        [switch]$BadRate,
        [switch]$OddJunkChunk
    )
    $payload = New-Object 'System.Collections.Generic.List[byte]'
    $containerBits = if ($Code -eq 'ima4') { 16 } else { $Bits }
    switch ($Code) {
        { $_ -in 'NONE','twos' } {
            for ($i = 0; $i -lt ($Frames * $Channels); $i++) {
                $sample = [int](12000 * [Math]::Sin(2 * [Math]::PI * 440 * $i / $Rate))
                if ($Bits -eq 12) { $sample = $sample -band 0xFFF0 }
                Add-BE16 $payload $sample
            }
            break
        }
        'sowt' {
            for ($i = 0; $i -lt ($Frames * $Channels); $i++) { $b = [BitConverter]::GetBytes([int16](12000 * [Math]::Sin(2 * [Math]::PI * 440 * $i / $Rate))); $payload.AddRange([byte[]]$b) }
            break
        }
        'raw ' { for ($i = 0; $i -lt ($Frames * $Channels); $i++) { $payload.Add([byte](128 + (40 * [Math]::Sin(2 * [Math]::PI * 440 * $i / $Rate)))) }; break }
        { $_ -in 'in24','42ni' } { for ($i = 0; $i -lt ($Frames * $Channels); $i++) { $v = [int](3000000 * [Math]::Sin(2 * [Math]::PI * 440 * $i / $Rate)); if ($Code -eq '42ni') { $payload.Add([byte]($v -band 255)); $payload.Add([byte](($v -shr 8) -band 255)); $payload.Add([byte](($v -shr 16) -band 255)) } else { $payload.Add([byte](($v -shr 16) -band 255)); $payload.Add([byte](($v -shr 8) -band 255)); $payload.Add([byte]($v -band 255)) } }; break }
        { $_ -in 'in32','23ni' } { for ($i = 0; $i -lt ($Frames * $Channels); $i++) { $v = [int]([int64](1000000000 * [Math]::Sin(2 * [Math]::PI * 440 * $i / $Rate))); if ($Code -eq '23ni') { for ($k = 0; $k -lt 4; $k++) { $payload.Add([byte](($v -shr (8 * $k)) -band 255)) } } else { for ($k = 3; $k -ge 0; $k--) { $payload.Add([byte](($v -shr (8 * $k)) -band 255)) } } }; break }
        { $_ -in 'fl32','FL32','fl64','FL64' } {
            for ($i = 0; $i -lt ($Frames * $Channels); $i++) {
                $v = [Math]::Sin(2 * [Math]::PI * 440 * $i / $Rate) * 0.4
                $b = if ($Bits -eq 64) { [BitConverter]::GetBytes([double]$v) } else { [BitConverter]::GetBytes([single]$v) }
                if ([BitConverter]::IsLittleEndian) { [Array]::Reverse($b) }
                $payload.AddRange([byte[]]$b)
            }
            break
        }
        { $_ -in 'ulaw','ULAW' } { for ($i = 0; $i -lt ($Frames * $Channels); $i++) { $payload.Add([byte]0xFF) }; break }
        { $_ -in 'alaw','ALAW' } { for ($i = 0; $i -lt ($Frames * $Channels); $i++) { $payload.Add([byte]0xD5) }; break }
        'ima4' {
            $packetCount = [int][Math]::Ceiling($Frames / 64.0)
            for ($p = 0; $p -lt $packetCount; $p++) {
                for ($ch = 0; $ch -lt $Channels; $ch++) {
                    Add-BE16 $payload 0
                    for ($j = 0; $j -lt 32; $j++) { $payload.Add([byte]0) }
                }
            }
            break
        }
        default { throw "No fixture encoder for AIFC compression '$Code'" }
    }
    if ($TruncateData -and $payload.Count -gt 4) { $payload.RemoveRange($payload.Count - 4, 4) }

    $form = New-Object 'System.Collections.Generic.List[byte]'
    Add-ASCII $form 'FORM'; Add-BE32 $form 0; Add-ASCII $form 'AIFC'
    if (-not $NoFver) {
        Add-ASCII $form 'FVER'; Add-BE32 $form 4
        Add-BE32 $form $(if ($BadFver) { 0x01020304 } else { 0xA2805140 })
    }
    if ($OddJunkChunk) { Add-ASCII $form 'JUNK'; Add-BE32 $form 1; $form.Add([byte]0x7F); $form.Add([byte]0) }
    $comm = New-Object 'System.Collections.Generic.List[byte]'
    Add-BE16 $comm $Channels; Add-BE32 $comm $Frames; Add-BE16 $comm $Bits
    # 80-bit extended float encodings for the rates used by this fixture set.
    if ($BadRate) { $comm.AddRange([byte[]](0,0,0,0,0,0,0,0,0,0)) }
    elseif ($Rate -eq 44100) { $comm.AddRange([byte[]](0x40,0x0E,0xAC,0x44,0,0,0,0,0,0)) }
    else { $comm.AddRange([byte[]](0x40,0x0B,0xFA,0,0,0,0,0,0,0)) }
    Add-ASCII $comm $Code
    $name = [Text.Encoding]::ASCII.GetBytes('test')
    $nameLength = if ($BadNameLength) { 250 } else { $name.Length }
    $comm.Add([byte]$nameLength); $comm.AddRange($name)
    if ((1 + $name.Length) % 2 -ne 0) { $comm.Add([byte]0) }
    if (-not $NoComm) {
        Add-ASCII $form 'COMM'; Add-BE32 $form $comm.Count; $form.AddRange($comm)
        if (($comm.Count % 2) -ne 0) { $form.Add([byte]0) }
    }
    $ssnd = New-Object 'System.Collections.Generic.List[byte]'
    Add-BE32 $ssnd $(if ($BadSsndOffset) { 0x7FFFFFFF } else { 0 })
    Add-BE32 $ssnd 0
    $ssnd.AddRange($payload)
    if (-not $NoSsnd) {
        Add-ASCII $form 'SSND'; Add-BE32 $form $ssnd.Count; $form.AddRange($ssnd)
        if (($ssnd.Count % 2) -ne 0) { $form.Add([byte]0) }
    }
    $formSize = $form.Count - 8
    $form[4] = [byte](($formSize -shr 24) -band 255)
    $form[5] = [byte](($formSize -shr 16) -band 255)
    $form[6] = [byte](($formSize -shr 8) -band 255)
    $form[7] = [byte]($formSize -band 255)
    $bytes = $form.ToArray()
    if ($TruncateContainer -and $bytes.Length -gt 5) { $bytes = $bytes[0..($bytes.Length - 6)] }
    [IO.File]::WriteAllBytes($Path, $bytes)
}
function Pump { param([int]$Ms) $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt $Ms) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 20 } }
function Wait-State { param([int]$State, [int]$TimeoutMs = 6000)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) { [System.Windows.Forms.Application]::DoEvents(); if ([NativeMfAudioEngine]::GetState() -eq $State) { return $true }; Start-Sleep -Milliseconds 20 }
    return $false
}

try {
    $wav = Join-Path $tmp 'tone.wav'
    New-SineWav -Path $wav -Seconds 3

    [NativeMfAudioEngine]::Open($wav)
    $started = Wait-State 2
    if (-not $started) {
        Report 'FAIL' 'MFPlay: a PCM WAV reaches PLAYING' 'state never became PLAYING within 6 s (no audio device, or messages not pumped?)'
        foreach ($n in 'duration is reported', 'position advances', 'pause/resume', 'seek while paused', 'seek past the end', 'volume', 'play to the end', 'stop/close', 'float WAV (converted)', 'WAV with junk (stripped)') {
            Report 'SKIP' "MFPlay: $n" 'engine never started'
        }
    }
    else {
        Report 'PASS' 'MFPlay: a PCM WAV reaches PLAYING'
        T 'MFPlay: duration is reported (about 3 s)' {
            $d = 0; $sw = [Diagnostics.Stopwatch]::StartNew()
            while ($sw.ElapsedMilliseconds -lt 3000 -and $d -le 0) { Pump 50; $d = [NativeMfAudioEngine]::GetDurationMilliseconds() }
            Need ($d -ge 2500 -and $d -le 3500) "duration was $d ms"
        }
        T 'MFPlay: position advances while playing' {
            $p1 = [NativeMfAudioEngine]::GetPositionMilliseconds(); Pump 500; $p2 = [NativeMfAudioEngine]::GetPositionMilliseconds()
            Need ($p2 -gt $p1) "position did not advance ($p1 -> $p2)"
        }
        T 'MFPlay: pause freezes the position, play resumes' {
            [NativeMfAudioEngine]::Pause(); Pump 150
            Need ([NativeMfAudioEngine]::GetState() -eq 3) 'state is not PAUSED'
            $p1 = [NativeMfAudioEngine]::GetPositionMilliseconds(); Pump 300; $p2 = [NativeMfAudioEngine]::GetPositionMilliseconds()
            Need (($p2 - $p1) -lt 120) "position moved while paused ($p1 -> $p2)"
            [NativeMfAudioEngine]::Play(); Pump 100
            Need ([NativeMfAudioEngine]::GetState() -eq 2) 'state is not PLAYING after resume'
        }
        T 'MFPlay: seek works while paused' {
            [NativeMfAudioEngine]::Pause(); Pump 100
            [NativeMfAudioEngine]::SetPositionMilliseconds(1500); Pump 250
            $p = [NativeMfAudioEngine]::GetPositionMilliseconds()
            Need ($p -ge 1300 -and $p -le 1900) "position after seek was $p ms"
            [NativeMfAudioEngine]::Play()
        }
        T 'MFPlay: seeking past the end is clamped and does not throw' {
            [NativeMfAudioEngine]::SetPositionMilliseconds(999999999); Pump 100
        }
        T 'MFPlay: volume changes are accepted' {
            Need ([NativeMfAudioEngine]::SetVolume(50)) 'SetVolume(50) failed'
            Need ([NativeMfAudioEngine]::SetVolume(100)) 'SetVolume(100) failed'
        }
        T 'MFPlay: a track plays to the end and then reports STOPPED' {
            [NativeMfAudioEngine]::Open($wav)
            Need (Wait-State 2) 'did not start'
            Need (Wait-State 1 8000) 'never reached STOPPED at the end of the track'
        }
        T 'MFPlay: Stop then Close return the engine to EMPTY' {
            [NativeMfAudioEngine]::Open($wav)
            Need (Wait-State 2) 'did not start'
            [NativeMfAudioEngine]::Stop(); Pump 100
            Need ([NativeMfAudioEngine]::GetState() -eq 1) 'not STOPPED after Stop'
            [NativeMfAudioEngine]::Close()
            Need ([NativeMfAudioEngine]::GetState() -eq 0) 'not EMPTY after Close'
        }
        # ---- Stress and reliability: native engine lifecycle -----------------
        T 'Stress: repeated MFPlay open/play/stop/close cycles' {
            try {
                for ($i = 1; $i -le 8; $i++) {
                    [NativeMfAudioEngine]::Open($wav)
                    Need (Wait-State 2 8000) "cycle $i did not reach PLAYING"
                    [NativeMfAudioEngine]::Stop(); Pump 40
                    [NativeMfAudioEngine]::Close(); Pump 40
                    Need ([NativeMfAudioEngine]::GetState() -eq 0) "cycle $i did not return to EMPTY"
                }
            }
            finally { [NativeMfAudioEngine]::Close() }
        }
        T 'Stress: rapid playback controls and close tolerate callback activity' {
            try {
                for ($i = 1; $i -le 6; $i++) {
                    [NativeMfAudioEngine]::Open($wav)
                    Need (Wait-State 2 8000) "cycle $i did not reach PLAYING"
                    # MFPlay callbacks are asynchronous; pump messages between
                    # rapid state changes and verify cleanup after each sequence.
                    [NativeMfAudioEngine]::Pause(); Pump 40
                    [NativeMfAudioEngine]::Play(); Pump 40
                    [NativeMfAudioEngine]::SetPositionMilliseconds(250); Pump 40
                    [void][NativeMfAudioEngine]::SetVolume(65)
                    [NativeMfAudioEngine]::Pause(); Pump 40
                    [NativeMfAudioEngine]::Stop(); Pump 40
                    [NativeMfAudioEngine]::Close(); Pump 100
                    Need ([NativeMfAudioEngine]::GetState() -eq 0) "cycle $i left the engine outside EMPTY"
                }
            }
            finally { [NativeMfAudioEngine]::Close() }
        }
        T 'Stress: repeated playback does not cause unbounded process resource growth' {
            $proc = [Diagnostics.Process]::GetCurrentProcess()
            try {
                # Warm up MFPlay before taking the baseline so one-time startup
                # allocations do not look like per-playback leaks.
                for ($i = 1; $i -le 2; $i++) {
                    [NativeMfAudioEngine]::Open($wav)
                    Need (Wait-State 2 8000) "warm-up $i did not reach PLAYING"
                    [NativeMfAudioEngine]::Close(); Pump 100
                }
                [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::Collect()
                Pump 200
                $proc.Refresh()
                $baseHandles = $proc.HandleCount
                $basePrivate = $proc.PrivateMemorySize64
                for ($i = 1; $i -le 10; $i++) {
                    [NativeMfAudioEngine]::Open($wav)
                    Need (Wait-State 2 8000) "cycle $i did not reach PLAYING"
                    [NativeMfAudioEngine]::Close(); Pump 80
                }
                [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::Collect()
                Pump 200
                $proc.Refresh()
                $handleGrowth = $proc.HandleCount - $baseHandles
                $privateGrowth = $proc.PrivateMemorySize64 - $basePrivate
                Need ($handleGrowth -le 32) "process handle count grew by $handleGrowth (baseline $baseHandles)"
                Need ($privateGrowth -le 67108864) "private memory grew by $([Math]::Round($privateGrowth / 1MB, 1)) MB"
            }
            finally { [NativeMfAudioEngine]::Close(); $proc.Dispose() }
        }
        T 'MFPlay: a WAV with leading junk is playable after stripping' {
            $jw = Join-Path $tmp 'junk.wav'; $out = Join-Path $tmp 'junk.clean.wav'
            New-SineWav -Path $jw -Seconds 2 -Junk 64
            Need ([WavFloatConverter]::TryPrepare($jw, $out, $true)) 'junk was not detected'
            [NativeMfAudioEngine]::Open($out)
            Need (Wait-State 2) 'stripped copy did not start playing'
            [NativeMfAudioEngine]::Close()
        }
    }
    [NativeMfAudioEngine]::Close()

    # ---- AIFF-C decoder verification: codec coverage, chunk parsing and rejection paths ----
    $aifcCases = @(
        @{ Code='NONE'; Bits=16; Name='uncompressed big-endian PCM' },
        @{ Code='NONE'; Bits=16; Channels=2; Frames=44100; Rate=44100; Name='44.1 kHz stereo PCM' },
        @{ Code='twos'; Bits=16; Name='twos big-endian PCM' },
        @{ Code='sowt'; Bits=16; Name='sowt little-endian PCM' },
        @{ Code='raw '; Bits=8; Name='unsigned 8-bit raw PCM' },
        @{ Code='NONE'; Bits=12; Name='12-bit PCM in a 16-bit container' },
        @{ Code='in24'; Bits=24; Name='24-bit PCM' },
        @{ Code='42ni'; Bits=24; Name='reversed 24-bit PCM identifier' },
        @{ Code='in32'; Bits=32; Name='32-bit PCM' },
        @{ Code='23ni'; Bits=32; Name='reversed 32-bit PCM identifier' },
        @{ Code='fl32'; Bits=32; Name='lowercase FL32 float' },
        @{ Code='FL32'; Bits=32; Name='uppercase FL32 float' },
        @{ Code='fl64'; Bits=64; Name='lowercase FL64 float' },
        @{ Code='FL64'; Bits=64; Name='uppercase FL64 float' },
        @{ Code='ulaw'; Bits=8; Name='G.711 mu-law' },
        @{ Code='ULAW'; Bits=8; Name='uppercase G.711 mu-law' },
        @{ Code='alaw'; Bits=8; Name='G.711 A-law' },
        @{ Code='ALAW'; Bits=8; Name='uppercase G.711 A-law' },
        @{ Code='ima4'; Bits=16; Name='IMA4 ADPCM' },
        @{ Code='ima4'; Bits=16; Channels=2; Name='stereo IMA4 packet interleaving' }
    )
    foreach ($c in $aifcCases) {
        $code = [string]$c.Code
        $bits = [int]$c.Bits
        $path = Join-Path $tmp ("aifc_" + ([BitConverter]::ToString([Text.Encoding]::ASCII.GetBytes($code)).Replace('-','')) + '.aifc')
        try {
            $channels = if ($c.ContainsKey('Channels')) { [int]$c.Channels } else { 1 }
            $frames = if ($c.ContainsKey('Frames')) { [int]$c.Frames } else { 8000 }
            $rate = if ($c.ContainsKey('Rate')) { [int]$c.Rate } else { 8000 }
            New-AifcFixture -Path $path -Code $code -Bits $bits -Channels $channels -Frames $frames -Rate $rate
            T "AIFC codec: $($c.Name) ($code)" {
                try {
                    [DirectPcmAudioEngine]::OpenAiff($path)
                    $duration = [DirectPcmAudioEngine]::GetDurationMilliseconds()
                    Need ($duration -ge 900 -and $duration -le 1100) "unexpected decoded duration: $duration ms"
                    $p1 = [DirectPcmAudioEngine]::GetPositionMilliseconds()
                    Pump 60
                    $p2 = [DirectPcmAudioEngine]::GetPositionMilliseconds()
                    Need ($p2 -gt $p1) "waveOut position did not advance ($p1 -> $p2)"
                }
                finally { [DirectPcmAudioEngine]::Close() }
            }
        }
        catch { Report 'FAIL' "AIFC fixture: $code" $_.Exception.Message }
    }
    foreach ($variant in @(
        @{ Name='valid FVER omitted (compatibility mode)'; Args=@{ NoFver=$true }; ShouldOpen=$true },
        @{ Name='odd-sized unknown chunk and padding'; Args=@{ OddJunkChunk=$true }; ShouldOpen=$true },
        @{ Name='unsupported FVER version'; Args=@{ BadFver=$true }; ShouldOpen=$false },
        @{ Name='invalid Pascal compression-name length'; Args=@{ BadNameLength=$true }; ShouldOpen=$false },
        @{ Name='SSND offset beyond available data'; Args=@{ BadSsndOffset=$true }; ShouldOpen=$false },
        @{ Name='COMM chunk missing'; Args=@{ NoComm=$true }; ShouldOpen=$false },
        @{ Name='SSND chunk missing'; Args=@{ NoSsnd=$true }; ShouldOpen=$false },
        @{ Name='invalid zero sample rate'; Args=@{ BadRate=$true }; ShouldOpen=$false },
        @{ Name='container truncated before declared FORM end'; Args=@{ TruncateContainer=$true }; ShouldOpen=$false },
        @{ Name='truncated compressed sample payload'; Args=@{ TruncateData=$true; Code='ima4'; Bits=16 }; ShouldOpen=$true }
    )) {
        $path = Join-Path $tmp ("aifc_validation_" + [guid]::NewGuid().ToString('N') + '.aifc')
        $args = @{ Path=$path; Code='NONE'; Bits=16 }
        foreach ($k in $variant.Args.Keys) { $args[$k] = $variant.Args[$k] }
        New-AifcFixture @args
        T "AIFC container: $($variant.Name)" {
            $opened = $false
            try {
                [DirectPcmAudioEngine]::OpenAiff($path)
                $opened = ([DirectPcmAudioEngine]::GetDurationMilliseconds() -gt 0)
            }
            catch { $opened = $false }
            finally { [DirectPcmAudioEngine]::Close() }
            Need ($opened -eq [bool]$variant.ShouldOpen) ("expected ShouldOpen={0}, actual={1}" -f $variant.ShouldOpen, $opened)
        }
    }
    T 'AIFC DirectPCM controls: pause/resume, seek, volume and close' {
        $controlPath = Join-Path $tmp 'aifc_controls.aifc'
        New-AifcFixture -Path $controlPath -Code 'NONE' -Bits 16 -Frames 24000
        try {
            [DirectPcmAudioEngine]::OpenAiff($controlPath)
            $duration = [DirectPcmAudioEngine]::GetDurationMilliseconds()
            Need ($duration -ge 2900 -and $duration -le 3100) "duration was $duration ms"
            [DirectPcmAudioEngine]::Pause()
            $pausedAt = [DirectPcmAudioEngine]::GetPositionMilliseconds()
            Pump 150
            $pausedAfter = [DirectPcmAudioEngine]::GetPositionMilliseconds()
            Need ([Math]::Abs($pausedAfter - $pausedAt) -lt 100) "position moved while paused ($pausedAt -> $pausedAfter)"
            [DirectPcmAudioEngine]::Play()
            Pump 100
            Need ([DirectPcmAudioEngine]::GetPositionMilliseconds() -gt $pausedAfter) 'position did not advance after resume'
            [DirectPcmAudioEngine]::SetPositionMilliseconds(1000)
            Pump 80
            $seek = [DirectPcmAudioEngine]::GetPositionMilliseconds()
            Need ($seek -ge 800 -and $seek -le 1300) "seek position was $seek ms"
            [DirectPcmAudioEngine]::SetVolume(50)
            [DirectPcmAudioEngine]::SetVolume(100)
        }
        finally { [DirectPcmAudioEngine]::Close() }
        Need ([DirectPcmAudioEngine]::GetDurationMilliseconds() -eq 0) 'engine did not reset after Close'
    }
    # Verify the actual application route, not just decoder availability.
    T 'AIFC application route: .aifc uses DirectPCM OpenAiff without a temp conversion' {
        $routePath = Join-Path $tmp 'route_test.aifc'
        New-AifcFixture -Path $routePath -Code 'NONE' -Bits 16
        $targetTokens = $null; $targetErrors = $null
        $routeAst = [System.Management.Automation.Language.Parser]::ParseFile($TargetPath, [ref]$targetTokens, [ref]$targetErrors)
        Need ($targetErrors.Count -eq 0) 'target script parse failed'
        $routeFn = @($routeAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Play-Current' }, $true))[0]
        $routeText = $routeFn.Extent.Text
        Need ($routeText -match '(?i)\.aifc') '.aifc extension check missing from Play-Current'
        Need ($routeText -match '(?i)\[DirectPcmAudioEngine\]::OpenAiff\s*\(') 'DirectPcmAudioEngine.OpenAiff call missing from Play-Current'
        # AIFC playback is decoded to in-memory PCM. It must not use the temporary
        # conversion helpers used by other media paths.
        $aifcAt = $routeText.IndexOf("'.aifc'", [StringComparison]::OrdinalIgnoreCase)
        Need ($aifcAt -ge 0) 'Could not locate the .aifc route condition'
        $openAiffAt = $routeText.IndexOf('OpenAiff', [StringComparison]::OrdinalIgnoreCase)
        Need ($openAiffAt -ge 0) 'Could not locate OpenAiff call'
        Need ($routeText -match '(?is)OpenAiff\s*\(\s*\$file\s*\)') 'OpenAiff is not called with the original media path'
        Need ($routeText -notmatch '(?is)OpenAiff.{0,500}(Get-PlayablePath|ConvertToWav|TempAudioFile)') 'AIFC direct path appears to invoke a temp conversion helper'
    }

    # ---- Real codec fixtures: automatically provision one file per audio extension ----
    foreach ($ext in $audioFixtureBase64.Keys) {
        if ($ext -like 'alac_*' -or $ext -like 'opus_*' -or $ext -eq '.caf' -or $ext -eq 'ogg_flac') { continue }
        $fixtureName = 'audio_' + $ext.TrimStart('.') + $ext
        $fixture = Get-MediaFixture -Name $fixtureName -Base64 $audioFixtureBase64[$ext]
        if (-not $fixture) {
            Report 'FAIL' "Audio playback: $ext" 'could not create the embedded test fixture'
            continue
        }
		$testExt = $ext
		$testFixture = $fixture
		
		T "Audio playback: $testExt decodes and plays" {
			try {
				switch ($testExt.ToLowerInvariant()) {
					'.ogg' {
						[DirectPcmAudioEngine]::Open($testFixture)
						break
					}
					'.aiff' {
						[DirectPcmAudioEngine]::OpenAiff($testFixture)
						break
					}
					'.aif' {
						[DirectPcmAudioEngine]::OpenAiff($testFixture)
						break
					}
					default {
						[NativeMfAudioEngine]::Open($testFixture)
						break
					}
				}
				
				if ($testExt -in @('.ogg', '.aiff', '.aif')) {
					$duration = [DirectPcmAudioEngine]::GetDurationMilliseconds()
					Need ($duration -gt 0) "decoder returned no playable audio ($duration ms)"
					$p1 = [DirectPcmAudioEngine]::GetPositionMilliseconds()
					Pump 40
					$p2 = [DirectPcmAudioEngine]::GetPositionMilliseconds()
					Need ($p2 -gt $p1) "waveOut playback position did not advance ($p1 -> $p2)"
				}				
				else {
					Need (Wait-State 2 8000) 'file did not reach PLAYING'
					$p1 = [NativeMfAudioEngine]::GetPositionMilliseconds()
					Pump 500
					$p2 = [NativeMfAudioEngine]::GetPositionMilliseconds()
					Need ($p2 -gt $p1) "MFPlay position did not advance ($p1 -> $p2)"
				}                
            }
            finally { 
				[DirectPcmAudioEngine]::Close()
				[NativeMfAudioEngine]::Close()
			}
        }
    }


    # ---- Opus decoder fixtures: mono, stereo, 5.1 and 7.1 ----------------------
    $opusDecoderType = [AppDomain]::CurrentDomain.GetAssemblies() |
        ForEach-Object { $_.GetType('OpusMftDecoder', $false) } |
        Where-Object { $_ -ne $null } | Select-Object -First 1
    $opusDecodeMethod = $null
    if ($opusDecoderType) {
        $opusDecodeMethod = $opusDecoderType.GetMethod(
            'Decode',
            [Reflection.BindingFlags]'Public,NonPublic,Static'
        )
    }

    function Invoke-OpusFixtureDecode {
        param([string]$Path, [Reflection.MethodInfo]$Method)
        Need ($null -ne $Method) 'OpusMftDecoder.Decode was not found in the embedded C#'
        $invokeArgs = [object[]]@([string]$Path, $null, 0, 0, 0)
        $decodeError = $Method.Invoke($null, $invokeArgs)
        Need ([string]::IsNullOrEmpty([string]$decodeError)) "Opus decode failed: $decodeError"
        Need ($null -ne $invokeArgs[1] -and $invokeArgs[1].Length -gt 0) 'decoder returned no PCM data'
        return [pscustomobject]@{
            Pcm = [byte[]]$invokeArgs[1]
            Channels = [int]$invokeArgs[2]
            Rate = [int]$invokeArgs[3]
            Mask = [int]$invokeArgs[4]
        }
    }

    foreach ($opusCase in @(
        @{ Key='opus_3ch'; Channels=3; Mask=0x7; Label='3-channel' },
        @{ Key='opus_4ch'; Channels=4; Mask=0x33; Label='quad (4-channel)' },
        @{ Key='opus_5ch'; Channels=5; Mask=0x37; Label='5-channel' },
        @{ Key='opus_mono'; Channels=1; Mask=0; Label='mono' },
        @{ Key='opus_stereo'; Channels=2; Mask=0; Label='stereo' },
        @{ Key='opus_5_1'; Channels=6; Mask=0x3F; Label='5.1 (6-channel)' },
        @{ Key='opus_7ch'; Channels=7; Mask=0x70F; Label='6.1 (7-channel)' },
        @{ Key='opus_7_1'; Channels=8; Mask=0x63F; Label='7.1 (8-channel)' }
    )) {
        $case = $opusCase
        $fixtureName = 'audio_' + $case.Key + '.opus'
        $fixture = Get-MediaFixture -Name $fixtureName -Base64 $audioFixtureBase64[$case.Key]
        T "Opus decoder: $($case.Label) fixture decodes with the expected channel layout" {
            Need ($null -ne $opusDecodeMethod) 'OpusMftDecoder.Decode was not found in the embedded C#'
            $invokeArgs = [object[]]@([string]$fixture, $null, 0, 0, 0)
            $decodeError = $opusDecodeMethod.Invoke($null, $invokeArgs)
            Need ([string]::IsNullOrEmpty([string]$decodeError)) "Opus decode failed: $decodeError"
            Need ($null -ne $invokeArgs[1] -and $invokeArgs[1].Length -gt 0) 'decoder returned no PCM data'
            Need ([int]$invokeArgs[2] -eq [int]$case.Channels) "expected $($case.Channels) channels, decoder returned $($invokeArgs[2])"
            Need ([int]$invokeArgs[3] -eq 48000) "expected 48000 Hz output, decoder returned $($invokeArgs[3])"
            Need ([int]$invokeArgs[1].Length % ([int]$invokeArgs[2] * 2) -eq 0) 'PCM byte count is not aligned to the decoded channel count'
            if ($case.Mask -ne 0) {
                Need ([int]$invokeArgs[4] -eq [int]$case.Mask) "expected channel mask 0x$('{0:X}' -f $case.Mask), got 0x$('{0:X}' -f $invokeArgs[4])"
            }
        }
    }

    # ---- Configurable Opus surround-to-stereo fallback -----------------------
    T 'Opus downmix: original three-argument API retains its previous default mix' {
        $pcm = New-Object byte[] 8
        for ($i = 0; $i -lt 4; $i++) {
            $sample = [BitConverter]::GetBytes([int16]1000)
            [Array]::Copy($sample, 0, $pcm, $i * 2, 2)
        }
        $mixed = [OpusMftDecoder]::DownmixToStereo($pcm, 4, 0x33)
        Need ([BitConverter]::ToInt16($mixed, 0) -eq 768) 'left default mix changed'
        Need ([BitConverter]::ToInt16($mixed, 2) -eq 768) 'right default mix changed'
    }

    T 'Opus downmix: custom surround gain is applied independently' {
        $pcm = New-Object byte[] 8
        for ($i = 0; $i -lt 4; $i++) {
            $sample = [BitConverter]::GetBytes([int16]1000)
            [Array]::Copy($sample, 0, $pcm, $i * 2, 2)
        }
        $mixed = [OpusMftDecoder]::DownmixToStereo($pcm, 4, 0x33, 0.707, 0.0, 0.5, 0.0, 1.0)
        Need ([BitConverter]::ToInt16($mixed, 0) -eq 1000) 'left channel did not retain front-left only'
        Need ([BitConverter]::ToInt16($mixed, 2) -eq 1000) 'right channel did not retain front-right only'
    }

    T 'Opus downmix: configurable LFE gain is included in both outputs' {
        $pcm = New-Object byte[] 12
        for ($i = 0; $i -lt 6; $i++) {
            $sample = [BitConverter]::GetBytes([int16]1000)
            [Array]::Copy($sample, 0, $pcm, $i * 2, 2)
        }
        $mixed = [OpusMftDecoder]::DownmixToStereo($pcm, 6, 0x3F, 0.0, 0.0, 0.0, 0.5, 1.0)
        Need ([BitConverter]::ToInt16($mixed, 0) -eq 1500) 'left output did not include the configured LFE contribution'
        Need ([BitConverter]::ToInt16($mixed, 2) -eq 1500) 'right output did not include the configured LFE contribution'
    }

    # ---- Opus mapping family 3: Q15 demixing matrix fixtures -----------------
    $opusFamily3Identity = Get-MediaFixture -Name 'audio_opus_family3_identity.opus' -Base64 $audioFixtureBase64['opus_family3_identity']
    $opusFamily3Swapped = Get-MediaFixture -Name 'audio_opus_family3_swapped.opus' -Base64 $audioFixtureBase64['opus_family3_swapped']
    $opusFamily3NonDiegetic = Get-MediaFixture -Name 'audio_opus_family3_nondiegetic.opus' -Base64 $audioFixtureBase64['opus_family3_nondiegetic']
    $opusFamily3Truncated = Get-MediaFixture -Name 'audio_opus_family3_truncated.opus' -Base64 $audioFixtureBase64['opus_family3_truncated']
    $opusFamily3BadChannels = Get-MediaFixture -Name 'audio_opus_family3_bad_channels.opus' -Base64 $audioFixtureBase64['opus_family3_bad_channels']

    $family3IdentityPcm = $null
    T 'Opus family 3: valid Q15 demixing matrix decodes to stereo' {
        $decoded = Invoke-OpusFixtureDecode -Path $opusFamily3Identity -Method $opusDecodeMethod
        Need ($decoded.Channels -eq 2) "expected stereo output, decoder returned $($decoded.Channels) channels"
        Need ($decoded.Rate -eq 48000) "expected 48000 Hz output, decoder returned $($decoded.Rate)"
        Need (($decoded.Pcm.Length % 4) -eq 0) 'family-3 stereo PCM is not frame-aligned'
        $nonZero = $false
        foreach ($sampleByte in $decoded.Pcm) { if ($sampleByte -ne 0) { $nonZero = $true; break } }
        Need $nonZero 'family-3 demixing matrix produced only silence'
        $script:Family3IdentityPcm = $decoded.Pcm
    }

    T 'Opus family 3: changing Q15 matrix coefficients changes the decoded mix' {
        $identity = $script:Family3IdentityPcm
        Need ($null -ne $identity -and $identity.Length -gt 0) 'identity matrix fixture did not produce reference PCM'
        $swapped = Invoke-OpusFixtureDecode -Path $opusFamily3Swapped -Method $opusDecodeMethod
        Need ($swapped.Channels -eq 2) "expected stereo output, decoder returned $($swapped.Channels) channels"
        Need ($swapped.Pcm.Length -eq $identity.Length) 'matrix comparison fixtures produced different PCM lengths'
        $different = $false
        for ($i = 0; $i -lt $identity.Length; $i++) {
            if ($identity[$i] -ne $swapped.Pcm[$i]) { $different = $true; break }
        }
        Need $different 'swapping the demixing matrix rows/columns did not change the output PCM'
    }

    T 'Opus family 3: multi-column Q15 mixing and signed coefficients are applied' {
        $identity = $script:Family3IdentityPcm
        Need ($null -ne $identity -and $identity.Length -gt 0) 'identity matrix fixture did not produce reference PCM'
        $mixedFixture = Get-MediaFixture -Name 'audio_opus_family3_mixed.opus' -Base64 $audioFixtureBase64['opus_family3_mixed']
        $mixed = Invoke-OpusFixtureDecode -Path $mixedFixture -Method $opusDecodeMethod
        Need ($mixed.Channels -eq 2) "expected stereo output, decoder returned $($mixed.Channels) channels"
        Need ($mixed.Pcm.Length -eq $identity.Length) 'mixed matrix fixture produced a different PCM length'
        $different = $false
        for ($i = 0; $i -lt $identity.Length; $i++) {
            if ($identity[$i] -ne $mixed.Pcm[$i]) { $different = $true; break }
        }
        Need $different 'multi-column/signed Q15 coefficients did not change the output PCM'
    }

    T 'Opus family 3: multistream matrix reads both coupled and uncoupled decoded streams' {
        $multiFixture = Get-MediaFixture -Name 'audio_opus_family3_multistream.opus' -Base64 $audioFixtureBase64['opus_family3_multistream']
        $decoded = Invoke-OpusFixtureDecode -Path $multiFixture -Method $opusDecodeMethod
        Need ($decoded.Channels -eq 2) "expected stereo output, decoder returned $($decoded.Channels) channels"
        Need ($decoded.Rate -eq 48000) "expected 48000 Hz output, decoder returned $($decoded.Rate)"
        Need (($decoded.Pcm.Length % 4) -eq 0) 'family-3 multistream PCM is not frame-aligned'
        $nonZero = $false
        foreach ($sampleByte in $decoded.Pcm) { if ($sampleByte -ne 0) { $nonZero = $true; break } }
        Need $nonZero 'family-3 multistream matrix produced only silence'
    }

    T 'Opus family 3: optional non-diegetic stereo rows are demixed and downmixed' {
        $decoded = Invoke-OpusFixtureDecode -Path $opusFamily3NonDiegetic -Method $opusDecodeMethod
        Need ($decoded.Channels -eq 2) "expected stereo output, decoder returned $($decoded.Channels) channels"
        Need ($decoded.Rate -eq 48000) "expected 48000 Hz output, decoder returned $($decoded.Rate)"
        Need (($decoded.Pcm.Length % 4) -eq 0) 'family-3 non-diegetic stereo PCM is not frame-aligned'
        $nonZero = $false
        foreach ($sampleByte in $decoded.Pcm) { if ($sampleByte -ne 0) { $nonZero = $true; break } }
        Need $nonZero 'family-3 non-diegetic stereo fixture produced only silence'
    }

    T 'Opus family 3: truncated demixing matrix is rejected' {
        Need ($null -ne $opusDecodeMethod) 'OpusMftDecoder.Decode was not found in the embedded C#'
        $invokeArgs = [object[]]@([string]$opusFamily3Truncated, $null, 0, 0, 0)
        $decodeError = [string]$opusDecodeMethod.Invoke($null, $invokeArgs)
        Need ($decodeError -match 'truncated Opus demixing matrix') "expected truncated matrix error, got: $decodeError"
    }

    T 'Opus family 3: unsupported output channel count is rejected' {
        Need ($null -ne $opusDecodeMethod) 'OpusMftDecoder.Decode was not found in the embedded C#'
        $invokeArgs = [object[]]@([string]$opusFamily3BadChannels, $null, 0, 0, 0)
        $decodeError = [string]$opusDecodeMethod.Invoke($null, $invokeArgs)
        Need ($decodeError -match 'invalid Opus Ambisonics channel count 5') "expected invalid channel-count error, got: $decodeError"
    }

    T 'Opus family 3: zero stream count is rejected' {
        $bad = Get-MediaFixture -Name 'audio_opus_family3_zero_streams.opus' -Base64 $audioFixtureBase64['opus_family3_zero_streams']
        $invokeArgs = [object[]]@([string]$bad, $null, 0, 0, 0)
        $decodeError = [string]$opusDecodeMethod.Invoke($null, $invokeArgs)
        Need ($decodeError -match 'invalid Opus stream counts') "expected invalid stream-count error, got: $decodeError"
    }

    T 'Opus family 3: coupled stream count greater than stream count is rejected' {
        $bad = Get-MediaFixture -Name 'audio_opus_family3_too_many_coupled.opus' -Base64 $audioFixtureBase64['opus_family3_too_many_coupled']
        $invokeArgs = [object[]]@([string]$bad, $null, 0, 0, 0)
        $decodeError = [string]$opusDecodeMethod.Invoke($null, $invokeArgs)
        Need ($decodeError -match 'invalid Opus stream counts') "expected invalid stream-count error, got: $decodeError"
    }

    $opusStereoFixture = Get-MediaFixture -Name 'audio_opus_stereo.opus' -Base64 $audioFixtureBase64['opus_stereo']
    T 'Opus playback: .opus fixture opens through OpenOpus' {
        [DirectPcmAudioEngine]::OpenOpus($opusStereoFixture)
        try {
            Need ([DirectPcmAudioEngine]::GetDurationMilliseconds() -gt 0) 'Opus decoder returned no playable duration'
        }
        finally { [DirectPcmAudioEngine]::Close() }
    }

    $opusOggFixture = Get-MediaFixture -Name 'audio_opus_ogg.ogg' -Base64 $audioFixtureBase64['opus_ogg']
    T 'Ogg Opus: OpusHead is recognised in an .ogg container' {
        Need ([DirectPcmAudioEngine]::IsOggOpus($opusOggFixture)) 'Ogg Opus fixture was not recognised'
    }
    T 'Ogg Opus: fixture opens through OpenOpus' {
        [DirectPcmAudioEngine]::OpenOpus($opusOggFixture)
        try {
            Need ([DirectPcmAudioEngine]::GetDurationMilliseconds() -gt 0) 'Ogg Opus decoder returned no playable duration'
        }
        finally { [DirectPcmAudioEngine]::Close() }
    }


    # ---- OggPCM fixtures: generated here so the test suite stays self-contained ----
    # These are Ogg container pages carrying OggPCM Draft 2 packets, not Vorbis/Opus.
    function Add-OggPcmBe {
        param([System.Collections.Generic.List[byte]]$Buffer, [uint64]$Value, [int]$Count)
        for ($i = $Count - 1; $i -ge 0; $i--) {
            [void]$Buffer.Add([byte](($Value -shr ($i * 8)) -band 0xFF))
        }
    }
    function Add-OggPcmLe {
        param([System.Collections.Generic.List[byte]]$Buffer, [uint64]$Value, [int]$Count)
        for ($i = 0; $i -lt $Count; $i++) {
            [void]$Buffer.Add([byte](($Value -shr ($i * 8)) -band 0xFF))
        }
    }
    function Get-OggPcmCrc {
        param([byte[]]$Bytes)
        [long]$crc = 0
        foreach ($b in $Bytes) {
            $crc = ($crc -bxor ([long]$b -shl 24)) -band 0xFFFFFFFFL
            for ($bit = 0; $bit -lt 8; $bit++) {
                if (($crc -band 0x80000000L) -ne 0) {
                    $crc = (($crc -shl 1) -bxor 0x04C11DB7L) -band 0xFFFFFFFFL
                } else {
                    $crc = ($crc -shl 1) -band 0xFFFFFFFFL
                }
            }
        }
        return [uint32]$crc
    }
    function New-OggPcmPage {
        param(
            [byte[]]$Packet, [uint32]$Serial, [uint32]$Sequence,
            [long]$Granule, [byte]$Flags
        )
        $laces = New-Object 'System.Collections.Generic.List[byte]'
        $remaining = $Packet.Length
        while ($remaining -ge 255) { [void]$laces.Add([byte]255); $remaining -= 255 }
        [void]$laces.Add([byte]$remaining)
        if ($Packet.Length -gt 0 -and ($Packet.Length % 255) -eq 0) { [void]$laces.Add([byte]0) }
        if ($laces.Count -gt 255) { throw 'OggPCM fixture packet requires more than 255 lacing values' }

        $page = New-Object 'System.Collections.Generic.List[byte]'
        foreach ($b in [Text.Encoding]::ASCII.GetBytes('OggS')) { [void]$page.Add($b) }
        [void]$page.Add([byte]0)
        [void]$page.Add($Flags)
        Add-OggPcmBe -Buffer $page -Value 0 -Count 0
        $granuleBytes = [BitConverter]::GetBytes([long]$Granule)
        if (-not [BitConverter]::IsLittleEndian) { [Array]::Reverse($granuleBytes) }
        foreach ($b in $granuleBytes) { [void]$page.Add($b) }
        $serialBytes = [BitConverter]::GetBytes([uint32]$Serial)
        $sequenceBytes = [BitConverter]::GetBytes([uint32]$Sequence)
        if (-not [BitConverter]::IsLittleEndian) { [Array]::Reverse($serialBytes); [Array]::Reverse($sequenceBytes) }
        foreach ($b in $serialBytes) { [void]$page.Add($b) }
        foreach ($b in $sequenceBytes) { [void]$page.Add($b) }
        for ($i = 0; $i -lt 4; $i++) { [void]$page.Add([byte]0) } # CRC placeholder
        [void]$page.Add([byte]$laces.Count)
        foreach ($b in $laces) { [void]$page.Add($b) }
        foreach ($b in $Packet) { [void]$page.Add($b) }

        $crc = Get-OggPcmCrc -Bytes $page.ToArray()
        $crcBytes = [BitConverter]::GetBytes([uint32]$crc)
        # Ogg stores the checksum little-endian.
        if (-not [BitConverter]::IsLittleEndian) { [Array]::Reverse($crcBytes) }
        for ($i = 0; $i -lt 4; $i++) { $page[22 + $i] = $crcBytes[$i] }
        return ,$page.ToArray()
    }
    function New-OggPcmFixture {
        param(
            [Parameter(Mandatory)][string]$Path,
            [Parameter(Mandatory)][uint32]$FormatId,
            [Parameter(Mandatory)][int]$Channels,
            [Parameter(Mandatory)][int]$Bits,
            [ValidateSet('S8','U8','S16LE','S16BE','S24LE','S24BE','S32LE','S32BE','F32LE','F32BE','F64LE','F64BE')]
            [string]$Encoding,
            [int]$Rate = 48000,
            [switch]$Explicit51Map,
            [switch]$Shuffled51Map,
            [switch]$PartialFrame
        )
        $header = New-Object 'System.Collections.Generic.List[byte]'
        foreach ($b in [Text.Encoding]::ASCII.GetBytes('PCM     ')) { [void]$header.Add($b) }
        Add-OggPcmBe -Buffer $header -Value 0 -Count 2 # major
        Add-OggPcmBe -Buffer $header -Value 0 -Count 2 # minor
        Add-OggPcmBe -Buffer $header -Value $FormatId -Count 4
        Add-OggPcmBe -Buffer $header -Value $Rate -Count 4
        [void]$header.Add([byte]$Bits)
        [void]$header.Add([byte]$Channels)
        Add-OggPcmBe -Buffer $header -Value 1024 -Count 2
        Add-OggPcmBe -Buffer $header -Value ([int]([bool]($Explicit51Map -or $Shuffled51Map))) -Count 4

        $vendor = [Text.Encoding]::UTF8.GetBytes('ChatGPT test fixture')
        $commentText = [Text.Encoding]::UTF8.GetBytes("TITLE=OggPCM $Encoding $Channels channel test")
        $comment = New-Object 'System.Collections.Generic.List[byte]'
        Add-OggPcmLe -Buffer $comment -Value $vendor.Length -Count 4
        foreach ($b in $vendor) { [void]$comment.Add($b) }
        Add-OggPcmLe -Buffer $comment -Value 1 -Count 4
        Add-OggPcmLe -Buffer $comment -Value $commentText.Length -Count 4
        foreach ($b in $commentText) { [void]$comment.Add($b) }

        $packets = New-Object 'System.Collections.Generic.List[byte[]]'
        [void]$packets.Add($header.ToArray())
        [void]$packets.Add($comment.ToArray())
        if ($Explicit51Map -or $Shuffled51Map) {
            $map = New-Object 'System.Collections.Generic.List[byte]'
            Add-OggPcmBe -Buffer $map -Value 0 -Count 4 # Channel Mapping Header ID
            Add-OggPcmBe -Buffer $map -Value 0 -Count 2
            Add-OggPcmBe -Buffer $map -Value 0 -Count 2
            if ($Shuffled51Map) {
                # Physical stream order is intentionally different from WAVE 5.1 order.
                $types = [uint32[]](1,0x300,0,0x301,0x100,0x200)
            }
            else {
                $types = [uint32[]](0,1,0x100,0x200,0x300,0x301)
            }
            for ($ch = 0; $ch -lt 6; $ch++) {
                Add-OggPcmBe -Buffer $map -Value $ch -Count 4
                Add-OggPcmBe -Buffer $map -Value $types[$ch] -Count 4
            }
            [void]$packets.Add($map.ToArray())
        }

        $bytesPerSample = [int][Math]::Ceiling($Bits / 8.0)
        $frames = 1024
        $audio = New-Object 'System.Collections.Generic.List[byte]'
        for ($frame = 0; $frame -lt $frames; $frame++) {
            for ($ch = 0; $ch -lt $Channels; $ch++) {
                $sampleBytes = $null
                switch ($Encoding) {
                    'S8' { $sampleBytes = [byte[]]@([byte]((($frame + $ch) % 100 - 50) -band 255)) }
                    'U8' { $sampleBytes = [byte[]]@([byte](128 + (($frame + $ch) % 100 - 50))) }
                    'S16LE' { $sampleBytes = [BitConverter]::GetBytes([int16](1000 + $ch * 100)) }
                    'S16BE' { $sampleBytes = [BitConverter]::GetBytes([int16](1000 + $ch * 100)); [Array]::Reverse($sampleBytes) }
                    'S24LE' { $v = [int](100000 + $ch * 1000); $sampleBytes = [byte[]]@(($v -band 255),(($v -shr 8)-band 255),(($v -shr 16)-band 255)) }
                    'S24BE' { $v = [int](100000 + $ch * 1000); $sampleBytes = [byte[]]@((($v -shr 16)-band 255),(($v -shr 8)-band 255),($v -band 255)) }
                    'S32LE' { $sampleBytes = [BitConverter]::GetBytes([int32](1000000 + $ch * 1000)) }
                    'S32BE' { $sampleBytes = [BitConverter]::GetBytes([int32](1000000 + $ch * 1000)); [Array]::Reverse($sampleBytes) }
                    'F32LE' { $sampleBytes = [BitConverter]::GetBytes([single]0.25) }
                    'F32BE' { $sampleBytes = [BitConverter]::GetBytes([single]0.25); [Array]::Reverse($sampleBytes) }
                    'F64LE' { $sampleBytes = [BitConverter]::GetBytes([double]0.25) }
                    'F64BE' { $sampleBytes = [BitConverter]::GetBytes([double]0.25); [Array]::Reverse($sampleBytes) }
                }
                foreach ($b in $sampleBytes) { [void]$audio.Add([byte]$b) }
            }
        }
        if ($PartialFrame) { [void]$audio.Add([byte]0x7F) }
        [void]$packets.Add($audio.ToArray())

        $stream = New-Object 'System.Collections.Generic.List[byte]'
        $serial = [uint32](0x50434D00 + $Channels + $FormatId)
        for ($i = 0; $i -lt $packets.Count; $i++) {
            $flags = [byte]0
            if ($i -eq 0) { $flags = [byte]2 }
            if ($i -eq ($packets.Count - 1)) { $flags = [byte]($flags -bor 4) }
            $granule = [long]0
            if ($i -eq ($packets.Count - 1)) { $granule = [long]$frames }
            $page = New-OggPcmPage -Packet $packets[$i] -Serial $serial -Sequence ([uint32]$i) -Granule $granule -Flags $flags
            foreach ($b in $page) { [void]$stream.Add($b) }
        }
        [IO.File]::WriteAllBytes($Path, $stream.ToArray())
        return $Path
    }

    $oggPcmFixtureDir = Join-Path $tmp 'oggpcm_fixtures'
    [void][IO.Directory]::CreateDirectory($oggPcmFixtureDir)
    $oggPcmCases = @(
        @{ Name='mono_s8'; Ext='.oga'; Format=[uint32]0x00; Channels=1; Bits=8; Encoding='S8'; Rate=22050 },
        @{ Name='mono_u8'; Ext='.ogg'; Format=[uint32]0x01; Channels=1; Bits=8; Encoding='U8'; Rate=22050 },
        @{ Name='stereo_s16le'; Ext='.oga'; Format=[uint32]0x02; Channels=2; Bits=16; Encoding='S16LE'; Rate=44100 },
        @{ Name='stereo_s16be'; Ext='.ogg'; Format=[uint32]0x03; Channels=2; Bits=16; Encoding='S16BE'; Rate=48000 },
        @{ Name='surround_5_1_s24le'; Ext='.oga'; Format=[uint32]0x04; Channels=6; Bits=24; Encoding='S24LE'; Rate=48000; Map=$true },
        @{ Name='surround_5_1_default_s24le'; Ext='.ogg'; Format=[uint32]0x04; Channels=6; Bits=24; Encoding='S24LE'; Rate=48000 },
        @{ Name='surround_6_1_s24le'; Ext='.oga'; Format=[uint32]0x04; Channels=7; Bits=24; Encoding='S24LE'; Rate=48000 },
        @{ Name='surround_7_1_s32be'; Ext='.ogg'; Format=[uint32]0x07; Channels=8; Bits=32; Encoding='S32BE'; Rate=48000 },
        @{ Name='stereo_float32be'; Ext='.oga'; Format=[uint32]0x21; Channels=2; Bits=32; Encoding='F32BE'; Rate=48000 },
        @{ Name='stereo_float64be'; Ext='.ogg'; Format=[uint32]0x23; Channels=2; Bits=64; Encoding='F64BE'; Rate=48000 }
    )
    $oggPcmFixtures = @()
    foreach ($case in $oggPcmCases) {
        $fixturePath = Join-Path $oggPcmFixtureDir ($case.Name + $case.Ext)
        New-OggPcmFixture -Path $fixturePath -FormatId $case.Format -Channels $case.Channels -Bits $case.Bits -Encoding $case.Encoding -Rate $case.Rate -Explicit51Map:([bool]$case.Map) | Out-Null
        $oggPcmFixtures += [pscustomobject]@{ Case=$case; Path=$fixturePath }
    }

    T 'OggPCM: .oga and .ogg fixtures are identified as OggPCM, not Vorbis/Opus' {
        foreach ($fixture in $oggPcmFixtures) {
            Need ([DirectPcmAudioEngine]::IsOggPcm($fixture.Path)) "$($fixture.Path) was not recognised as OggPCM"
            Need (-not [DirectPcmAudioEngine]::IsOggOpus($fixture.Path)) "$($fixture.Path) was incorrectly recognised as Ogg Opus"
        }
    }
    T 'OggPCM: mono, stereo, 5.1 and 7.1 integer PCM fixtures open' {
        foreach ($fixture in $oggPcmFixtures | Where-Object { $_.Case.Encoding -in @('S8','U8','S16LE','S16BE','S24LE','S32BE') }) {
            [DirectPcmAudioEngine]::OpenOggPcm($fixture.Path)
            Need ([DirectPcmAudioEngine]::GetDurationMilliseconds() -gt 0) "$($fixture.Case.Name) returned no duration"
            [DirectPcmAudioEngine]::Close()
        }
    }
    T 'OggPCM: big-endian floating-point PCM fixtures open' {
        foreach ($fixture in $oggPcmFixtures | Where-Object { $_.Case.Encoding -in @('F32BE','F64BE') }) {
            [DirectPcmAudioEngine]::OpenOggPcm($fixture.Path)
            Need ([DirectPcmAudioEngine]::GetDurationMilliseconds() -gt 0) "$($fixture.Case.Name) returned no duration"
            [DirectPcmAudioEngine]::Close()
        }
    }
    T 'OggPCM: 5.1 explicit channel mapping header is retained and accepted' {
        $mapped = $oggPcmFixtures | Where-Object { $_.Case.Name -eq 'surround_5_1_s24le' } | Select-Object -First 1
        Need ([DirectPcmAudioEngine]::IsOggPcm($mapped.Path)) 'mapped 5.1 OggPCM fixture was not identified'
        [DirectPcmAudioEngine]::OpenOggPcm($mapped.Path)
        Need ([DirectPcmAudioEngine]::GetDurationMilliseconds() -gt 0) 'mapped 5.1 fixture returned no duration'
        [DirectPcmAudioEngine]::Close()
    }
    T 'OggPCM: shuffled explicit 5.1 map reorders samples into WAVE speaker order' {
        $shuffled = Join-Path $oggPcmFixtureDir 'surround_5_1_shuffled.oga'
        New-OggPcmFixture -Path $shuffled -FormatId ([uint32]0x04) -Channels 6 -Bits 24 -Encoding 'S24LE' -Rate 48000 -Shuffled51Map | Out-Null
        $decoderType = [AppDomain]::CurrentDomain.GetAssemblies() |
            ForEach-Object { $_.GetType('OggPcmDecoder', $false) } |
            Where-Object { $_ -ne $null } | Select-Object -First 1
        Need ($null -ne $decoderType) 'OggPcmDecoder type was not loaded'
        $decodeMethod = $decoderType.GetMethod('Decode', [Reflection.BindingFlags]'Public,NonPublic,Static')
        Need ($null -ne $decodeMethod) 'OggPcmDecoder.Decode method was not found'
        $args = [object[]]@([string]$shuffled, $null, 0, 0, 0)
        $decodeError = [string]$decodeMethod.Invoke($null, $args)
        Need ([string]::IsNullOrEmpty($decodeError)) "shuffled 5.1 decode failed: $decodeError"
        Need ([int]$args[2] -eq 6) "expected 6 channels, got $($args[2])"
        Need ([int]$args[3] -eq 48000) "expected 48000 Hz, got $($args[3])"
        Need ([int]$args[4] -eq 0x003F) ('expected WAVE 5.1 mask 0x003F, got 0x{0:X}' -f [int]$args[4])
        $pcm = [byte[]]$args[1]
        $expectedInputOrder = @(2,0,4,5,1,3)
        for ($outChannel = 0; $outChannel -lt 6; $outChannel++) {
            $expectedSample = [int16]((100000 + $expectedInputOrder[$outChannel] * 1000) -shr 8)
            $actualSample = [BitConverter]::ToInt16($pcm, $outChannel * 2)
            Need ($actualSample -eq $expectedSample) "output channel $outChannel expected sample $expectedSample from input channel $($expectedInputOrder[$outChannel]), got $actualSample"
        }
    }
    T 'OggPCM: default mono, stereo, 5.1, 6.1 and 7.1 layouts report the expected WAVE masks' {
        $decoderType = [AppDomain]::CurrentDomain.GetAssemblies() |
            ForEach-Object { $_.GetType('OggPcmDecoder', $false) } |
            Where-Object { $_ -ne $null } | Select-Object -First 1
        Need ($null -ne $decoderType) 'OggPcmDecoder type was not loaded'
        $decodeMethod = $decoderType.GetMethod('Decode', [Reflection.BindingFlags]'Public,NonPublic,Static')
        $maskCases = @(
            @{ Name='mono_s8'; Mask=0x0004 },
            @{ Name='stereo_s16le'; Mask=0x0003 },
            @{ Name='surround_5_1_default_s24le'; Mask=0x003F },
            @{ Name='surround_6_1_s24le'; Mask=0x013F },
            @{ Name='surround_7_1_s32be'; Mask=0x063F }
        )
        foreach ($maskCase in $maskCases) {
            $fixture = $oggPcmFixtures | Where-Object { $_.Case.Name -eq $maskCase.Name } | Select-Object -First 1
            Need ($null -ne $fixture) "missing mask fixture $($maskCase.Name)"
            $args = [object[]]@([string]$fixture.Path, $null, 0, 0, 0)
            $decodeError = [string]$decodeMethod.Invoke($null, $args)
            Need ([string]::IsNullOrEmpty($decodeError)) "$($maskCase.Name) decode failed: $decodeError"
            Need ([int]$args[4] -eq $maskCase.Mask) ("{0}: expected WAVE mask 0x{1:X}, got 0x{2:X}" -f $maskCase.Name, $maskCase.Mask, [int]$args[4])
        }
    }
    T 'OggPCM: truncated header and partial PCM frame are rejected' {
        $valid = $oggPcmFixtures | Where-Object { $_.Case.Name -eq 'stereo_s16le' } | Select-Object -First 1
        $raw = [IO.File]::ReadAllBytes($valid.Path)
        $truncated = Join-Path $oggPcmFixtureDir 'truncated_header.ogg'
        [IO.File]::WriteAllBytes($truncated, [byte[]]$raw[0..35])
        $truncatedRejected = $false
        try { [DirectPcmAudioEngine]::OpenOggPcm($truncated) } catch { $truncatedRejected = $true }
        finally { [DirectPcmAudioEngine]::Close() }
        Need $truncatedRejected 'truncated OggPCM header was accepted'
        $partial = Join-Path $oggPcmFixtureDir 'partial_frame.ogg'
        $bad = New-OggPcmFixture -Path $partial -FormatId ([uint32]0x02) -Channels 2 -Bits 16 -Encoding 'S16LE' -Rate 44100 -PartialFrame
        Need ([DirectPcmAudioEngine]::IsOggPcm($bad)) 'partial-frame fixture was not recognised as an OggPCM stream'
        $thrown = $false
        try { [DirectPcmAudioEngine]::OpenOggPcm($bad) } catch { $thrown = $true }
        finally { [DirectPcmAudioEngine]::Close() }
        Need $thrown 'decoder accepted a data packet ending with an incomplete PCM frame'
    }

    $oggFlacFixture = Get-MediaFixture -Name 'audio_ogg_flac.ogg' -Base64 $audioFixtureBase64['ogg_flac']
    T 'Ogg FLAC: fixture is recognised by the Ogg FLAC probe' {
        Need ([OggFlacRemuxer]::IsOggFlac($oggFlacFixture)) 'Ogg FLAC fixture was not recognised'
    }
    T 'Ogg FLAC: Opus and Vorbis fixtures are not recognised as FLAC' {
        $vorbisFixture = Get-MediaFixture -Name 'audio_for_ogg_flac_negative.ogg' -Base64 $audioFixtureBase64['.ogg']
        Need (-not [OggFlacRemuxer]::IsOggFlac($opusOggFixture)) 'Ogg Opus fixture was recognised as FLAC'
        Need (-not [OggFlacRemuxer]::IsOggFlac($vorbisFixture)) 'Ogg Vorbis fixture was recognised as FLAC'
    }
    T 'Ogg FLAC: Remuxes to FLAC and MFPlay plays it' {
		$playableFlac = Join-Path $env:TEMP ([guid]::NewGuid().ToString() + '.flac')
		try {
			$remuxError = [OggFlacRemuxer]::Remux($oggFlacFixture, $playableFlac)
			Need ($null -eq $remuxError) "Ogg FLAC remux failed: $remuxError"
			Need (Test-Path -LiteralPath $playableFlac -PathType Leaf) 'remuxed FLAC file was not created'

			[NativeMfAudioEngine]::Open($playableFlac)
			Need (Wait-State 2 8000) 'MFPlay did not enter PLAYING for the remuxed FLAC'
			Need ([NativeMfAudioEngine]::GetDurationMilliseconds() -gt 0) 'MFPlay reported no duration for the remuxed FLAC'

			$positionBefore = [NativeMfAudioEngine]::GetPositionMilliseconds()
			Pump 150
			$positionAfter = [NativeMfAudioEngine]::GetPositionMilliseconds()
			Need ($positionAfter -gt $positionBefore) "MFPlay position did not advance ($positionBefore -> $positionAfter)"
		}
		finally {
			[NativeMfAudioEngine]::Close()
			if (Test-Path -LiteralPath $playableFlac) {
				Remove-Item -LiteralPath $playableFlac -Force
			}
		}

		Need (-not (Test-Path -LiteralPath $playableFlac)) 'temporary remuxed FLAC file was not deleted after playback'
	}
    T 'Ogg FLAC application route handles FLAC before generic Ogg decoding' {
        $routeTokens = $null; $routeErrors = $null
        $routeAst = [System.Management.Automation.Language.Parser]::ParseFile($TargetPath, [ref]$routeTokens, [ref]$routeErrors)
        Need ($routeErrors.Count -eq 0) 'target script parse failed'
        $routeFn = @($routeAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Play-Current' }, $true))[0]
        Need ($null -ne $routeFn) 'Play-Current was not found in the target script'
        $routeText = $routeFn.Extent.Text
        $flacProbeAt = $routeText.IndexOf('[OggFlacRemuxer]::IsOggFlac', [StringComparison]::OrdinalIgnoreCase)
        $mfOpenAt = $routeText.IndexOf('[NativeMfAudioEngine]::Open($flacPath)', [StringComparison]::OrdinalIgnoreCase)
        $genericOggAt = $routeText.IndexOf('[DirectPcmAudioEngine]::Open($file)', [StringComparison]::OrdinalIgnoreCase)
        Need ($flacProbeAt -ge 0) 'Ogg FLAC probe is missing from Play-Current'
        Need ($mfOpenAt -gt $flacProbeAt) 'Ogg FLAC does not open the remuxed FLAC through MFPlay'
        Need ($genericOggAt -gt $flacProbeAt) 'generic Ogg decoding appears before Ogg FLAC handling'
    }

    # ======================================================================================
    # Opus: real-decoder content checks, header validation, pre-skip, channel-count and
    # Ambisonics (families 2 and 3) behaviour.  Every fixture below is a real libopus encode.
    # ======================================================================================
    function Get-OpusFx { param([string]$Key) return (Get-MediaFixture -Name ('audio_' + $Key + '.opus') -Base64 $audioFixtureBase64[$Key]) }
    function Invoke-OpusDecodeRaw {
        param([string]$Path)
        Need ($null -ne $opusDecodeMethod) 'OpusMftDecoder.Decode was not found in the embedded C#'
        $a = [object[]]@([string]$Path, $null, 0, 0, 0)
        $err = [string]$opusDecodeMethod.Invoke($null, $a)
        return [pscustomobject]@{ Error = $err; Pcm = [byte[]]$a[1]; Channels = [int]$a[2]; Rate = [int]$a[3]; Mask = [int]$a[4] }
    }
    function Invoke-OpusDecodeOk {
        param([string]$Key)
        $r = Invoke-OpusDecodeRaw (Get-OpusFx $Key)
        Need ([string]::IsNullOrEmpty($r.Error)) "decode of $Key failed: $($r.Error)"
        Need ($null -ne $r.Pcm -and $r.Pcm.Length -gt 0) "decode of $Key returned no PCM"
        return $r
    }
    function Get-OggInfo {
        param([string]$Path)
        $bytes = [IO.File]::ReadAllBytes($Path)
        $text = [Text.Encoding]::GetEncoding(28591).GetString($bytes)
        $h = $text.IndexOf('OpusHead', [StringComparison]::Ordinal)
        $g = $text.LastIndexOf('OggS', [StringComparison]::Ordinal)
        return [pscustomobject]@{
            PreSkip = [int][BitConverter]::ToUInt16($bytes, $h + 10)
            Granule = [int64][BitConverter]::ToInt64($bytes, $g + 6)
        }
    }
    function New-OpusVariant {
        param([string]$SourceKey, [string]$Name, [scriptblock]$Edit)
        $bytes = [IO.File]::ReadAllBytes((Get-OpusFx $SourceKey))
        $text = [Text.Encoding]::GetEncoding(28591).GetString($bytes)
        $h = $text.IndexOf('OpusHead', [StringComparison]::Ordinal)
        & $Edit $bytes $h $text
        $path = Join-Path $tmp $Name
        [IO.File]::WriteAllBytes($path, $bytes)
        return $path
    }
    $opusToneRms = 2890.0   # RMS of the 440 Hz test tone in every content fixture (before any downmix)

    # ---- the stereo reference (mapping family 0) ----
    T 'Opus content: stereo fixture decodes to the expected tone on both channels' {
        $r = Invoke-OpusDecodeOk 'opus_ref_stereo'
        Need ($r.Channels -eq 2 -and $r.Rate -eq 48000 -and $r.Mask -eq 0) "layout was $($r.Channels) ch / $($r.Rate) Hz / mask $($r.Mask)"
        foreach ($c in 0, 1) {
            $rms = [OpusTestMath]::Rms($r.Pcm, 2, $c)
            Need ([Math]::Abs($rms - $opusToneRms) -lt 450) "channel $c RMS was $([int]$rms), expected about $([int]$opusToneRms)"
        }
    }
    foreach ($contKey in 'opus_ref_stereo', 'opus_5_1_fc', 'opus_7_1_sl') {
        $key = $contKey
        T "Opus content: $key decodes without clicks or dropped packets" {
            $r = Invoke-OpusDecodeOk $key
            $c = switch ($key) { 'opus_5_1_fc' { 2 } 'opus_7_1_sl' { 6 } default { 0 } }
            $step = [OpusTestMath]::MaxStep($r.Pcm, $r.Channels, $c)
            # a 440 Hz tone at this level never moves more than ~240 counts per sample
            $at = [OpusTestMath]::MaxStepIndex($r.Pcm, $r.Channels, $c)
            $frames = [int]($r.Pcm.Length / ($r.Channels * 2))
            $lagA = [OpusTestMath]::PhaseLag($r.Pcm, $r.Channels, $c, 20, 600, 440.0)
            $lagB = [OpusTestMath]::PhaseLag($r.Pcm, $r.Channels, $c, 1500, 4000, 440.0)
            Need ($step -lt 600) "$key : largest sample-to-sample jump was $([int]$step) at frame $at of $frames (samples $([OpusTestMath]::SampleAt($r.Pcm, $r.Channels, $c, $at - 1)) -> $([OpusTestMath]::SampleAt($r.Pcm, $r.Channels, $c, $at))); expected below 600. Tone phase offset in frames 20-620 is $lagA, in frames 1500-5500 it is $lagB (they should be equal)"
        }
    }

    # ---- pre-skip / length ----
    foreach ($lenKey in 'opus_ref_stereo', 'opus_5_1_fc', 'opus_7_1_sl', 'opus_amb_1st', 'opus_amb_1st_ns', 'opus_amb_matrix_ns') {
        $lk = $lenKey
        T "Opus pre-skip: $lk decodes to exactly (final granule - pre-skip) frames" {
            $info = Get-OggInfo (Get-OpusFx $lk)
            $r = Invoke-OpusDecodeOk $lk
            $frames = [int]($r.Pcm.Length / ($r.Channels * 2))
            $want = [int]($info.Granule - $info.PreSkip)
            Need ([Math]::Abs($frames - $want) -le 1) "$frames frames decoded, expected $want (granule $($info.Granule) - pre-skip $($info.PreSkip))"
        }
    }
    # Onset fixtures: digital silence, then a 440 Hz tone that starts at exactly 0.100 s (sample 4800).  A correct decode
    # puts the tone's first strong sample (>= 2000) at about 4805-4810.  Pre-skip left in -> about 312 samples late;
    # pre-skip removed twice -> about 312 samples early.  The silence before the tone must stay quiet.
    foreach ($onsetCase in @(
        @{ Key = 'opus_onset_stereo'; Ch = 0; Label = 'family 0 stereo' },
        @{ Key = 'opus_onset_5_1';    Ch = 2; Label = 'family 1 5.1 (centre)' },
        @{ Key = 'opus_onset_amb';    Ch = 0; Label = 'family 2 Ambisonic stereo downmix' })) {
        $oc = $onsetCase
        T "Opus pre-skip: $($oc.Label) - the tone starts at 0.100 s, so pre-skip is removed exactly once" {
            $r = Invoke-OpusDecodeOk $oc.Key
            $onset = [OpusTestMath]::FirstOnset($r.Pcm, $r.Channels, $oc.Ch, 2000)
            Need ($onset -ge 0) 'no tone was found in the decoded audio'
            Need ([Math]::Abs($onset - 4807) -le 40) "the tone starts at sample $onset, expected about 4807 ($($onset - 4807) samples off; +312 means pre-skip was not removed, -312 means it was removed twice)"
            $quiet = [OpusTestMath]::PeakOfFirst($r.Pcm, $r.Channels, $oc.Ch, 4500)
            Need ($quiet -lt 400) "the silence before the tone has a peak of $([int]$quiet); audio from later in the file has leaked to the start"
        }
    }
    T 'Opus pre-skip: a header with pre-skip 0 returns exactly 312 more frames than the original' {
        $base = Invoke-OpusDecodeOk 'opus_ref_stereo'
        $path = New-OpusVariant 'opus_ref_stereo' 'preskip0.opus' { param($b, $h, $t) $b[$h + 10] = 0; $b[$h + 11] = 0 }
        $r = Invoke-OpusDecodeRaw $path
        Need ([string]::IsNullOrEmpty($r.Error)) "decode failed: $($r.Error)"
        $diff = [int](($r.Pcm.Length - $base.Pcm.Length) / 4)
        Need ($diff -eq 312) "pre-skip 0 changed the length by $diff frames, expected 312"
    }

    # ---- decoder output channel count (mono streams vs coupled streams) ----
    foreach ($chKey in 'opus_amb_0th', 'opus_amb_0th_ns', 'opus_amb_1st_ns', 'opus_amb_matrix_ns') {
        $ck = $chKey
        T "Opus streams: $ck keeps mono and coupled streams aligned (frame count and sample order)" {
            $info = Get-OggInfo (Get-OpusFx $ck)
            $r = Invoke-OpusDecodeOk $ck
            $frames = [int]($r.Pcm.Length / ($r.Channels * 2))
            Need ([Math]::Abs($frames - ($info.Granule - $info.PreSkip)) -le 1) "frame count $frames does not match the stream length; the decoder probably returned a different channel count than the code assumes"
        }
    }

    # ---- surround channel-content (family 1) ----
    T 'Opus surround: 5.1 centre-only fixture plays on the centre speaker only' {
        $r = Invoke-OpusDecodeOk 'opus_5_1_fc'
        Need ($r.Channels -eq 6 -and $r.Mask -eq 0x3F) "layout was $($r.Channels) ch, mask 0x$('{0:X}' -f $r.Mask)"
        $fc = [OpusTestMath]::Rms($r.Pcm, 6, 2)
        Need ($fc -gt 2000) "centre RMS was only $([int]$fc)"
        foreach ($c in 0, 1, 3, 4, 5) {
            $o = [OpusTestMath]::Rms($r.Pcm, 6, $c)
            Need ($o -lt ($fc * 0.05)) "channel $c leaked: RMS $([int]$o) against centre $([int]$fc)"
        }
    }
    T 'Opus surround: 7.1 side-left-only fixture plays on the side-left speaker only' {
        $r = Invoke-OpusDecodeOk 'opus_7_1_sl'
        Need ($r.Channels -eq 8 -and $r.Mask -eq 0x63F) "layout was $($r.Channels) ch, mask 0x$('{0:X}' -f $r.Mask)"
        $sl = [OpusTestMath]::Rms($r.Pcm, 8, 6)
        Need ($sl -gt 1800) "side-left RMS was only $([int]$sl)"
        foreach ($c in 0, 1, 2, 3, 4, 5, 7) {
            $o = [OpusTestMath]::Rms($r.Pcm, 8, $c)
            Need ($o -lt ($sl * 0.05)) "channel $c leaked: RMS $([int]$o) against side-left $([int]$sl)"
        }
    }

    # ---- output gain ----
    T 'Opus header: an output gain of -6.02 dB halves the amplitude' {
        $base = Invoke-OpusDecodeOk 'opus_ref_stereo'
        $path = New-OpusVariant 'opus_ref_stereo' 'gain_minus6.opus' {
            param($b, $h, $t)
            $g = [BitConverter]::GetBytes([int16]-1541)
            $b[$h + 16] = $g[0]; $b[$h + 17] = $g[1]
        }
        $r = Invoke-OpusDecodeRaw $path
        Need ([string]::IsNullOrEmpty($r.Error)) "decode failed: $($r.Error)"
        $ratio = [OpusTestMath]::Rms($r.Pcm, 2, 0) / [OpusTestMath]::Rms($base.Pcm, 2, 0)
        Need ([Math]::Abs($ratio - 0.5) -lt 0.05) "amplitude ratio was $([Math]::Round($ratio, 3)), expected 0.5"
    }
    T 'Opus header: a positive output gain is applied to Ambisonic downmixes too' {
        $base = Invoke-OpusDecodeOk 'opus_amb_1st'
        $path = New-OpusVariant 'opus_amb_1st' 'amb_gain_minus6.opus' {
            param($b, $h, $t)
            $g = [BitConverter]::GetBytes([int16]-1541)
            $b[$h + 16] = $g[0]; $b[$h + 17] = $g[1]
        }
        $r = Invoke-OpusDecodeRaw $path
        Need ([string]::IsNullOrEmpty($r.Error)) "decode failed: $($r.Error)"
        $ratio = [OpusTestMath]::Rms($r.Pcm, 2, 0) / [OpusTestMath]::Rms($base.Pcm, 2, 0)
        Need ([Math]::Abs($ratio - 0.5) -lt 0.05) "amplitude ratio was $([Math]::Round($ratio, 3)), expected 0.5"
    }

    # ---- Ambisonics (family 2 and 3): real-decoder content checks ----
    $ambCases = @(
        @{ Key = 'opus_amb_1st';       Label = 'family 2, first order (W=Y)';                    L = 2890; TolL = 450; R = 0;    TolR = 150 },
        @{ Key = 'opus_amb_1st_ns';    Label = 'family 2, first order + non-diegetic stereo';     L = 2159; TolL = 450; R = 748;  TolR = 260 },
        @{ Key = 'opus_amb_0th_ns';    Label = 'family 2, zeroth order + non-diegetic stereo';    L = 752;  TolL = 260; R = 2145; TolR = 450 },
        @{ Key = 'opus_amb_2nd';       Label = 'family 2, second order (higher orders ignored)';  L = 2890; TolL = 450; R = 0;    TolR = 150 },
        @{ Key = 'opus_amb_mixed';     Label = 'family 2, silent Y channel (mapping 255)';        L = 1408; TolL = 320; R = 1408; TolR = 320 },
        @{ Key = 'opus_amb_matrix';    Label = 'family 3, Q15 matrix';                            L = 2890; TolL = 450; R = 0;    TolR = 150 },
        @{ Key = 'opus_amb_matrix_ns'; Label = 'family 3, Q15 matrix with coupled stream + stereo'; L = 2159; TolL = 450; R = 748; TolR = 260 }
    )
    foreach ($ambCase in $ambCases) {
        $ac = $ambCase
        T "Opus Ambisonics: $($ac.Label) downmixes to the RFC 8486 stereo values" {
            $r = Invoke-OpusDecodeOk $ac.Key
            Need ($r.Channels -eq 2 -and $r.Rate -eq 48000 -and $r.Mask -eq 0) "layout was $($r.Channels) ch / $($r.Rate) Hz / mask $($r.Mask); expected plain stereo"
            $l = [OpusTestMath]::Rms($r.Pcm, 2, 0); $rr = [OpusTestMath]::Rms($r.Pcm, 2, 1)
            Need ([Math]::Abs($l - $ac.L) -le $ac.TolL) "left RMS was $([int]$l), expected $($ac.L) +/- $($ac.TolL)"
            Need ([Math]::Abs($rr - $ac.R) -le $ac.TolR) "right RMS was $([int]$rr), expected $($ac.R) +/- $($ac.TolR)"
        }
    }
    T 'Opus Ambisonics: a one-channel Ambisonic file (W only) plays as mono' {
        $r = Invoke-OpusDecodeOk 'opus_amb_0th'
        Need ($r.Channels -eq 1 -and $r.Mask -eq 0) "layout was $($r.Channels) ch, mask $($r.Mask)"
        $rms = [OpusTestMath]::Rms($r.Pcm, 1, 0)
        Need ([Math]::Abs($rms - $opusToneRms) -lt 450) "W RMS was $([int]$rms)"
    }
    foreach ($clickKey in 'opus_amb_1st', 'opus_amb_1st_ns', 'opus_amb_matrix') {
        $ck2 = $clickKey
        T "Opus Ambisonics: $ck2 downmix is free of clicks" {
            $r = Invoke-OpusDecodeOk $ck2
            $step = [OpusTestMath]::MaxStep($r.Pcm, 2, 0)
            $at = [OpusTestMath]::MaxStepIndex($r.Pcm, 2, 0)
            Need ($step -lt 600) "$ck2 : largest sample jump was $([int]$step) at frame $at of $([int]($r.Pcm.Length / 4)) (samples $([OpusTestMath]::SampleAt($r.Pcm, 2, 0, $at - 1)) -> $([OpusTestMath]::SampleAt($r.Pcm, 2, 0, $at)))"
        }
    }
    T 'Opus Ambisonics: Ambisonic files are recognised as Opus and open through OpenOpus' {
        foreach ($key in 'opus_amb_1st_ns', 'opus_amb_matrix') {
            $p = Get-OpusFx $key
            Need ([DirectPcmAudioEngine]::IsOggOpus($p)) "$key was not recognised as Ogg Opus"
            [DirectPcmAudioEngine]::OpenOpus($p)
            try {
                $ms = [DirectPcmAudioEngine]::GetDurationMilliseconds()
                Need ($ms -ge 300 -and $ms -le 600) "$key duration was $ms ms, expected about 400"
            }
            finally { [DirectPcmAudioEngine]::Close() }
        }
    }
    T 'Opus playback: 5.1 and 7.1 fixtures open (natively or with the stereo fallback) and report the right duration' {
        foreach ($key in 'opus_5_1_fc', 'opus_7_1_sl') {
            [DirectPcmAudioEngine]::OpenOpus((Get-OpusFx $key))
            try {
                $ms = [DirectPcmAudioEngine]::GetDurationMilliseconds()
                Need ($ms -ge 300 -and $ms -le 600) "$key duration was $ms ms, expected about 400"
            }
            finally { [DirectPcmAudioEngine]::Close() }
        }
    }

    # ---- header validation on real files (each variant is a one-field edit of a real fixture) ----
    $opusErrorCases = @(
        @{ Name = 'bad OpusHead magic';                  Src = 'opus_ref_stereo'; Edit = { param($b, $h, $t) $b[$h + 7] = [byte][char]'x' };   Expect = 'does not contain Opus audio' },
        @{ Name = 'header version 0x10 (major 1)';       Src = 'opus_ref_stereo'; Edit = { param($b, $h, $t) $b[$h + 8] = 0x10 };               Expect = 'unsupported Opus header version' },
        @{ Name = 'header version 0xFF';                 Src = 'opus_ref_stereo'; Edit = { param($b, $h, $t) $b[$h + 8] = 0xFF };               Expect = 'unsupported Opus header version' },
        @{ Name = 'family 0 with 0 channels';            Src = 'opus_ref_stereo'; Edit = { param($b, $h, $t) $b[$h + 9] = 0 };                  Expect = 'family 0 allows 1 or 2' },
        @{ Name = 'family 0 with 3 channels';            Src = 'opus_ref_stereo'; Edit = { param($b, $h, $t) $b[$h + 9] = 3 };                  Expect = 'family 0 allows 1 or 2' },
        @{ Name = 'family 1 with 9 channels';            Src = 'opus_5_1_fc';     Edit = { param($b, $h, $t) $b[$h + 9] = 9 };                  Expect = 'only 1 to 8 Opus (?:surround )?channels' },
        @{ Name = 'family 1 table shorter than channels'; Src = 'opus_5_1_fc';    Edit = { param($b, $h, $t) $b[$h + 9] = 8 };                  Expect = 'truncated Opus channel mapping table' },
        @{ Name = 'family 255';                          Src = 'opus_ref_stereo'; Edit = { param($b, $h, $t) $b[$h + 18] = 255 };               Expect = 'family 255' },
        @{ Name = 'unknown family 7';                    Src = 'opus_ref_stereo'; Edit = { param($b, $h, $t) $b[$h + 18] = 7 };                 Expect = 'unsupported Opus channel mapping family 7' },
        @{ Name = 'family 2 with 5 channels';            Src = 'opus_amb_1st';    Edit = { param($b, $h, $t) $b[$h + 9] = 5 };                  Expect = 'invalid Opus Ambisonics channel count 5' },
        @{ Name = 'family 2 with 0 streams';             Src = 'opus_amb_1st';    Edit = { param($b, $h, $t) $b[$h + 19] = 0 };                 Expect = 'invalid Opus stream counts' },
        @{ Name = 'family 2 with coupled > streams';     Src = 'opus_amb_1st';    Edit = { param($b, $h, $t) $b[$h + 20] = 9 };                 Expect = 'invalid Opus stream counts' },
        @{ Name = 'family 2 mapping index out of range'; Src = 'opus_amb_1st';    Edit = { param($b, $h, $t) $b[$h + 21] = 200 };               Expect = 'invalid Opus channel mapping' },
        @{ Name = 'family 3 matrix too short for 6 channels'; Src = 'opus_amb_matrix'; Edit = { param($b, $h, $t) $b[$h + 9] = 6 };           Expect = 'truncated Opus demixing matrix' },
        @{ Name = 'missing OpusTags packet';             Src = 'opus_ref_stereo'; Edit = { param($b, $h, $t) $i = $t.IndexOf('OpusTags', [StringComparison]::Ordinal); $b[$i + 7] = [byte][char]'x' }; Expect = 'missing OpusTags header' }
    )
    foreach ($errCase in $opusErrorCases) {
        $ec = $errCase
        T "Opus validation: $($ec.Name) is rejected with a clear message" {
            $safe = ($ec.Name -replace '[^A-Za-z0-9]+', '_') + '.opus'
            $path = New-OpusVariant $ec.Src $safe $ec.Edit
            $r = Invoke-OpusDecodeRaw $path
            Need (-not [string]::IsNullOrEmpty($r.Error)) 'the file was accepted'
            Need ($r.Error -match $ec.Expect) "expected /$($ec.Expect)/ but got: $($r.Error)"
            Need ($null -eq $r.Pcm -and $r.Channels -eq 0) 'PCM or channel count was returned for a rejected file'
        }
    }
    T 'Opus validation: a version byte of 2 (a backwards-compatible minor revision) is still accepted' {
        $path = New-OpusVariant 'opus_ref_stereo' 'version2.opus' { param($b, $h, $t) $b[$h + 8] = 2 }
        $r = Invoke-OpusDecodeRaw $path
        Need ([string]::IsNullOrEmpty($r.Error)) "version 2 was rejected: $($r.Error)"
    }
    T 'Opus validation: a file that is not Ogg, an empty file and a missing file return errors instead of throwing' {
        $junk = Join-Path $tmp 'opus_junk.opus'
        $rnd = New-Object byte[] 4000; (New-Object Random 7).NextBytes($rnd); [IO.File]::WriteAllBytes($junk, $rnd)
        $r1 = Invoke-OpusDecodeRaw $junk
        Need ($r1.Error -match 'empty or invalid Ogg file') "junk file gave: $($r1.Error)"
        $empty = Join-Path $tmp 'opus_empty.opus'; [IO.File]::WriteAllBytes($empty, [byte[]]@())
        $r2 = Invoke-OpusDecodeRaw $empty
        Need ($r2.Error -match 'empty or invalid Ogg file') "empty file gave: $($r2.Error)"
        $r3 = Invoke-OpusDecodeRaw (Join-Path $tmp 'does_not_exist.opus')
        Need ($r3.Error -match '^Opus:') "missing file gave: $($r3.Error)"
    }
    T 'Opus validation: an Ogg Vorbis file is rejected as not Opus, and IsOggOpus says so' {
        $vorbis = Get-MediaFixture -Name 'audio_for_opus_negative.ogg' -Base64 $audioFixtureBase64['.ogg']
        Need (-not [DirectPcmAudioEngine]::IsOggOpus($vorbis)) 'IsOggOpus reported true for a Vorbis file'
        $r = Invoke-OpusDecodeRaw $vorbis
        Need ($r.Error -match 'does not contain Opus audio') "Vorbis file gave: $($r.Error)"
    }
    T 'Opus validation: headers with no audio pages report that nothing was decoded' {
        $bytes = [IO.File]::ReadAllBytes((Get-OpusFx 'opus_ref_stereo'))
        $text = [Text.Encoding]::GetEncoding(28591).GetString($bytes)
        $third = $text.IndexOf('OggS', $text.IndexOf('OggS', 1, [StringComparison]::Ordinal) + 1, [StringComparison]::Ordinal)
        $cut = Join-Path $tmp 'opus_headers_only.opus'
        $part = New-Object byte[] ($third + 10); [Array]::Copy($bytes, $part, $part.Length)
        [IO.File]::WriteAllBytes($cut, $part)
        $r = Invoke-OpusDecodeRaw $cut
        Need ($r.Error -match 'no audio data decoded') "headers-only file gave: $($r.Error)"
    }
    T 'Opus validation: corrupted audio data never throws and never returns misaligned PCM' {
        foreach ($key in 'opus_ref_stereo', 'opus_amb_1st', 'opus_5_1_fc') {
            $path = New-OpusVariant $key ('corrupt_' + $key + '.opus') {
                param($b, $h, $t)
                $start = [int]($b.Length * 0.4)
                for ($i = 0; $i -lt 60; $i++) { $b[$start + $i] = 0xFF }
            }
            $r = Invoke-OpusDecodeRaw $path
            if ([string]::IsNullOrEmpty($r.Error)) {
                Need ($null -ne $r.Pcm -and ($r.Pcm.Length % ($r.Channels * 2)) -eq 0) "$key returned misaligned PCM after corruption"
            }
        }
    }
    T 'Opus robustness: decoding the same file repeatedly gives identical output (no leaked decoder state)' {
        $first = Invoke-OpusDecodeOk 'opus_amb_1st_ns'
        for ($i = 0; $i -lt 3; $i++) {
            $again = Invoke-OpusDecodeOk 'opus_amb_1st_ns'
            Need ($again.Pcm.Length -eq $first.Pcm.Length) "run $($i + 2) returned $($again.Pcm.Length) bytes, first run returned $($first.Pcm.Length)"
            $same = $true
            for ($k = 0; $k -lt $first.Pcm.Length; $k += 97) { if ($first.Pcm[$k] -ne $again.Pcm[$k]) { $same = $false; break } }
            Need $same "run $($i + 2) differs from the first run"
        }
    }

    # ---- Exercise the actual queue functions with the real MFPlay engine -------
        $targetTokens = $null
        $targetParseErrors = $null
        $targetAst = [System.Management.Automation.Language.Parser]::ParseFile($TargetPath, [ref]$targetTokens, [ref]$targetParseErrors)
        Need ($targetParseErrors.Count -eq 0) 'play.ps1 failed to parse during queue integration setup'
        $targetFunctions = @($targetAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst]
        }, $true))
        foreach ($fn in $targetFunctions) {
            . ([scriptblock]::Create($fn.Extent.Text))
        }
        # Suppress tray notifications in this headless playback check.
        function Show-Notification { param($title, $text) }
        function Update-KeyBuffer { }
        $global:TempAudioDir = Join-Path $tmp 'queue-temp'
        $global:TempAudioFile = $null
        $global:Volume = 70
        $global:Paused = $false
        $global:Alias = $null
        $global:SeekEnabled = $false
        $global:ArrowSteps = 0
        $global:AudioHasPlayed = $false
        $queueFixtureA = Join-Path $tmp 'queue_fixture_a.wav'
        $queueFixtureB = Join-Path $tmp 'queue_fixture_b.wav'
        New-SineWav -Path $queueFixtureA -Seconds 2
        New-SineWav -Path $queueFixtureB -Seconds 2
        $global:Queue = @($queueFixtureA, $queueFixtureB)
        $global:Index = 0
        $global:LastPlayedIndex = 0
        T 'MFPlay queue: Next-Track and Prev-Track switch real files' {
            try {
                Play-Current
                Need (Wait-State 2 8000) 'first track did not start'
                Next-Track
                Need ($global:Index -eq 1) "Next-Track index was $global:Index"
                Need (Wait-State 2 8000) 'second track did not start'
                Prev-Track
                Need ($global:Index -eq 0) "Prev-Track index was $global:Index"
                Need (Wait-State 2 8000) 'previous track did not restart'
            }
            finally { Stop-Current }
        }

        # Execute the exact end-of-track branch extracted from play.ps1's main loop.
        $transitionAst = $targetAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.IfStatementAst] -and
            $node.Extent.Text -match '\$mediaState\s+-eq\s+1' -and
            $node.Extent.Text -match '\$global:RepeatOne'
        }, $true) | Select-Object -First 1
        if ($transitionAst) {
            $transitionBlock = [scriptblock]::Create($transitionAst.Extent.Text)
            $shortA = Join-Path $tmp 'queue_auto_a.wav'
            $shortB = Join-Path $tmp 'queue_auto_b.wav'
            New-SineWav -Path $shortA -Seconds 2
            New-SineWav -Path $shortB -Seconds 2
            $global:Queue = @($shortA, $shortB)
            $global:Index = 0
            $global:LoopMode = $false
            $global:RepeatOne = $false
            T 'MFPlay queue: natural end automatically starts the next track' {
                try {
                    Play-Current
                    Need (Wait-State 2 8000) 'first track did not start'
                    $global:AudioHasPlayed = $true
                    Need (Wait-State 1 8000) 'first track did not finish'
                    $mediaState = [NativeMfAudioEngine]::GetState()
                    & $transitionBlock
                    Need ($global:Index -eq 1) "automatic advance left index at $global:Index"
                    Need (Wait-State 2 8000) 'next track did not start after natural end'
                }
                finally { Stop-Current }
            }
            $global:Index = 0
            $global:LoopMode = $false
            $global:RepeatOne = $true
            T 'MFPlay queue: repeat-one restarts the current track after natural end' {
                try {
                    Play-Current
                    Need (Wait-State 2 8000) 'track did not start'
                    $global:AudioHasPlayed = $true
                    Need (Wait-State 1 8000) 'track did not finish'
                    $mediaState = [NativeMfAudioEngine]::GetState()
                    & $transitionBlock
                    Need ($global:Index -eq 0) "repeat-one changed index to $global:Index"
                    Need (Wait-State 2 8000) 'repeat-one did not restart playback'
                }
                finally { Stop-Current }
            }
            $global:Index = 1
            $global:LoopMode = $true
            $global:RepeatOne = $false
            T 'MFPlay queue: loop mode restarts the queue from its first track' {
                try {
                    Play-Current
                    Need (Wait-State 2 8000) 'last track did not start'
                    $global:AudioHasPlayed = $true
                    Need (Wait-State 1 8000) 'last track did not finish'
                    $mediaState = [NativeMfAudioEngine]::GetState()
                    & $transitionBlock
                    Need ($global:Index -eq 0) "loop mode left index at $global:Index"
                    Need (Wait-State 2 8000) 'loop mode did not restart the first track'
                }
                finally { Stop-Current }
            }
        }
        else {
            Report 'SKIP' 'MFPlay queue: natural-end, repeat-one and loop transitions' 'could not locate the end-of-track branch in play.ps1'
        }

    # ---- Full application smoke test: start the real main menu and exit ---------
    T 'Application: complete play.ps1 startup and clean menu exit' {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = (Get-Process -Id $PID).Path
        $escapedTarget = $TargetPath.Replace('"', '\"')
        $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $escapedTarget + '"'
        $psi.UseShellExecute = $false
        # Keep stdout attached to the console so Clear-Host is exercised in a
        # normal console environment; only stdin is piped to select Exit.
        $psi.CreateNoWindow = $false
        $psi.RedirectStandardInput = $true
        $proc = New-Object System.Diagnostics.Process
        $proc.StartInfo = $psi
        Need $proc.Start() 'could not launch play.ps1'
        try {
            $proc.StandardInput.WriteLine('0')
            $proc.StandardInput.Close()
            if (-not $proc.WaitForExit(15000)) {
                try { $proc.Kill() } catch { }
                throw 'application did not exit after selecting 0 (process was terminated)'
            }
            Need ($proc.ExitCode -eq 0) "application exited with code $($proc.ExitCode)"
        }
        finally { $proc.Dispose() }
    }

    # ---- GUI smoke test of the real video window --------------------------------
    if (-not [Environment]::UserInteractive) {
        Report 'SKIP' 'Video window smoke test (GUI)' 'no interactive desktop session'
        foreach ($ext in '.mp4', '.mkv', '.avi', '.mov', '.wmv', '.m4v') {
            Report 'SKIP' "GUI codec: video $ext" 'no interactive desktop session'
        }
    }
    elseif ([System.Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
        Report 'SKIP' 'Video window smoke test (GUI)' 'child process is not STA'
        foreach ($ext in '.mp4', '.mkv', '.avi', '.mov', '.wmv', '.m4v') {
            Report 'SKIP' "GUI codec: video $ext" 'child process is not STA'
        }
    }
    else {
        $guiWav = Join-Path $tmp 'gui_test_clip.wav'
        New-SineWav -Path $guiWav -Seconds 12
        $script:gui = @{}
        $timer = New-Object System.Windows.Forms.Timer; $timer.Interval = 2500
        $guard = New-Object System.Windows.Forms.Timer; $guard.Interval = 25000
        $guard.Add_Tick({
            $script:gui.Guard = $true
            try { [System.Windows.Forms.SendKeys]::SendWait('{ENTER}') } catch { }
            foreach ($f in @([System.Windows.Forms.Application]::OpenForms)) { try { $f.Close() } catch { } }
        })
        $timer.Add_Tick({
            $timer.Stop()
            try {
                $form = $null
                foreach ($f in [System.Windows.Forms.Application]::OpenForms) { if (-not $form) { $form = $f } }
                $script:gui.HasForm = ($null -ne $form)
                if ($form) {
                    $script:gui.Title = $form.Text
                    $all = New-Object System.Collections.ArrayList
                    $stack = New-Object System.Collections.Stack
                    $stack.Push($form)
                    while ($stack.Count -gt 0) { $c = $stack.Pop(); foreach ($ch in $c.Controls) { [void]$all.Add($ch); $stack.Push($ch) } }
                    $buttons = @($all | Where-Object { $_ -is [System.Windows.Forms.Button] })
                    $labels  = @($all | Where-Object { $_ -is [System.Windows.Forms.Label] })
                    $bars    = @($all | Where-Object { $_ -is [System.Windows.Forms.TrackBar] })
                    $script:gui.ButtonTexts = ($buttons | ForEach-Object { $_.Text }) -join ' | '
                    $script:gui.BarCount = $bars.Count
                    $status = $labels | Where-Object { @('Playing', 'Paused', 'Stopped', 'Finished', 'Playback error', 'Opening media...') -contains $_.Text } | Select-Object -First 1
                    $script:gui.StatusInitial = if ($status) { $status.Text } else { '<none>' }
                    $script:gui.TimeLabels = (($labels | Where-Object { $_.Text -match '^\d\d:\d\d$' }) | ForEach-Object { $_.Text }) -join ','
                    $seekBar = $bars | Where-Object { $_.Maximum -eq 1000 } | Select-Object -First 1
                    $script:gui.SeekValue = if ($seekBar) { $seekBar.Value } else { -1 }

                    $pause = $buttons | Where-Object { $_.Text -match 'PAUSE' } | Select-Object -First 1
                    if ($pause) {
                        $pause.PerformClick()
                        $script:gui.AfterPause = $pause.Text + ' / ' + $status.Text
                        $pause.PerformClick()
                        $script:gui.AfterResume = $pause.Text + ' / ' + $status.Text
                    }
                    $mute = $buttons | Where-Object { $_.Text -eq 'MUTE' } | Select-Object -First 1
                    if ($mute) { $mute.PerformClick(); $script:gui.MuteOn = $mute.Text; $mute.PerformClick(); $script:gui.MuteOff = $mute.Text }
                    $volBar = $bars | Where-Object { $_.Maximum -eq 100 } | Select-Object -First 1
                    if ($volBar) { $volBar.Value = 40; $script:gui.VolStatus = $status.Text; $script:gui.VolControlError = [NativeMfPlayer]::LastControlError }
                    $full = $buttons | Where-Object { $_.Text -eq 'FULLSCREEN' } | Select-Object -First 1
					$script:gui.InitialBorder = $form.FormBorderStyle.ToString()
                    if ($full) {
						$full.PerformClick()
						$script:gui.FullOn = $form.FormBorderStyle.ToString()
						$form.Activate()
						[System.Windows.Forms.SendKeys]::SendWait('{ESC}')
						$script:gui.FullOff = $form.FormBorderStyle.ToString()
                    }

                    # Exercise the actual Form.KeyDown shortcuts, not just button handlers.
                    $form.Activate()
                    $videoPanel = @($form.Controls | Where-Object {
                        $_ -is [System.Windows.Forms.Panel] -and
                        $_.BackColor.ToArgb() -eq [System.Drawing.Color]::Black.ToArgb()
                    } | Select-Object -First 1)
                    if ($videoPanel.Count -gt 0) { $videoPanel = $videoPanel[0] } else { $videoPanel = $null }
                    if ($videoPanel) {
                        $videoPanel.Focus()
                        [System.Windows.Forms.SendKeys]::SendWait(' ')
                        [System.Windows.Forms.Application]::DoEvents()
                        $script:gui.KeyboardPause = $status.Text
                        [System.Windows.Forms.SendKeys]::SendWait(' ')
                        [System.Windows.Forms.Application]::DoEvents()
                        $script:gui.KeyboardResume = $status.Text

                        [System.Windows.Forms.SendKeys]::SendWait('m')
                        [System.Windows.Forms.Application]::DoEvents()
                        $script:gui.KeyboardMute = ($buttons | Where-Object { $_.Text -eq 'UNMUTE' }).Count -gt 0
                        [System.Windows.Forms.SendKeys]::SendWait('m')

                        [System.Windows.Forms.SendKeys]::SendWait('f')
                        [System.Windows.Forms.Application]::DoEvents()
                        $script:gui.KeyboardFullscreen = $form.FormBorderStyle.ToString()
                        [System.Windows.Forms.SendKeys]::SendWait('{ESC}')
                        [System.Windows.Forms.Application]::DoEvents()
                        $script:gui.KeyboardRestored = $form.FormBorderStyle.ToString()
                    }
                    # Run the seek-to-end control last; it can naturally finish
                    # this short clip and would make subsequent key checks flaky.
                    $skip = $buttons | Where-Object { $_.Text -eq '10s >>' } | Select-Object -First 1
                    if ($skip) { $currentTimeLabel = $labels | Where-Object { $_.Name -eq 'currentTime' } | Select-Object -First 1; $script:gui.TimeBeforeSkip = if ($currentTimeLabel) { $currentTimeLabel.Text } else { '' }; $skip.PerformClick(); $script:gui.SkipStatus = $status.Text; $script:gui.SkipControlError = [NativeMfPlayer]::LastControlError; $script:gui.SkipTime = if ($currentTimeLabel) { $currentTimeLabel.Text } else { '' } }
                    $form.Close()
                }
            }
            catch { $script:gui.Error = $_.Exception.Message; foreach ($f in @([System.Windows.Forms.Application]::OpenForms)) { $f.Close() } }
        })
        $timer.Start(); $guard.Start()
        try { [NativeMfPlayer]::Start($guiWav) } catch { $script:gui.StartError = $_.Exception.Message }
        $timer.Stop(); $guard.Stop()

        T 'GUI: window opens and shows the file name in its title' {
            Need (-not $script:gui.StartError) "Start threw: $($script:gui.StartError)"
            Need (-not $script:gui.Guard) 'window never responded (modal error dialog?)'
            Need $script:gui.HasForm 'no form was open'
            Need ($script:gui.Title -like '*gui_test_clip.wav*') "title was '$($script:gui.Title)'"
        }
        T 'GUI: handler ran without errors' { Need (-not $script:gui.Error) $script:gui.Error }
        T 'GUI: transport controls, two sliders and a time display are present' {
            foreach ($t in '<< 10s', '10s >>', 'MUTE', 'FULLSCREEN', 'STOP') { Need ($script:gui.ButtonTexts -match [regex]::Escape($t)) "button '$t' missing in: $($script:gui.ButtonTexts)" }
            Need ($script:gui.BarCount -eq 2) "expected 2 sliders, found $($script:gui.BarCount)"
        }
        T 'GUI: playback starts (status Playing, pause button offered)' {
            Need ($script:gui.StatusInitial -eq 'Playing') "status was '$($script:gui.StatusInitial)'"
            Need ($script:gui.ButtonTexts -match 'PAUSE') 'no PAUSE button while playing'
        }
        T 'GUI: duration label and seek slider are updated by the timer' {
            Need ($script:gui.TimeLabels -match '00:1[12]') "time labels were '$($script:gui.TimeLabels)' (expected total about 00:12)"
            Need ($script:gui.SeekValue -gt 0) "seek slider still at $($script:gui.SeekValue)"
        }
        T 'GUI: pause button pauses and resumes' {
            Need ($script:gui.AfterPause -match 'PLAY.*Paused') "after pause: '$($script:gui.AfterPause)'"
            Need ($script:gui.AfterResume -match 'PAUSE.*Playing') "after resume: '$($script:gui.AfterResume)'"
        }
        T 'GUI: mute button toggles its caption' {
            Need ($script:gui.MuteOn -eq 'UNMUTE') "muted caption '$($script:gui.MuteOn)'"
            Need ($script:gui.MuteOff -eq 'MUTE') "unmuted caption '$($script:gui.MuteOff)'"
        }
        T 'GUI: volume slider and +10 s skip do not raise errors' {
            Need (-not $script:gui.VolControlError) "volume change raised an error: $($script:gui.VolControlError)"
            Need (-not $script:gui.SkipControlError) "skip raised an error: $($script:gui.SkipControlError)"
            Need (-not [NativeMfPlayer]::LastControlError) "a GUI control raised an error: $([NativeMfPlayer]::LastControlError)"
            Need ($script:gui.SkipTime -eq '00:12' -and $script:gui.SkipTime -ne $script:gui.TimeBeforeSkip) "+10s skip did not advance to the end; before '$($script:gui.TimeBeforeSkip)', after '$($script:gui.SkipTime)'"
        }
        T 'GUI: fullscreen button toggles the window border and restores it' {
            Need ($script:gui.FullOn -eq 'None') "fullscreen border was '$($script:gui.FullOn)'"
            Need ($script:gui.FullOff -eq $script:gui.InitialBorder) "restored border '$($script:gui.FullOff)' differs from initial '$($script:gui.InitialBorder)'"
        }
        T 'GUI: Space, M, F and Escape keyboard shortcuts work' {
            Need ($script:gui.KeyboardPause -eq 'Paused') "Space did not pause: '$($script:gui.KeyboardPause)'"
            Need ($script:gui.KeyboardResume -eq 'Playing') "Space did not resume: '$($script:gui.KeyboardResume)'"
            Need $script:gui.KeyboardMute 'M did not toggle mute'
            Need ($script:gui.KeyboardFullscreen -eq 'None') "F did not enter fullscreen: '$($script:gui.KeyboardFullscreen)'"
            Need ($script:gui.KeyboardRestored -eq $script:gui.InitialBorder) "Escape restored '$($script:gui.KeyboardRestored)', expected '$($script:gui.InitialBorder)'"
        }

        # Open each automatically provisioned video format in the real Media Engine video window.
        foreach ($ext in @($videoFixtureBase64.Keys | Where-Object { $_ -ne '.mp4' })) {
            $fixtureName = 'video_' + $ext.TrimStart('.') + $ext
            $videoFixture = Get-MediaFixture -Name $fixtureName -Base64 $videoFixtureBase64[$ext]
            if (-not $videoFixture) {
                Report 'FAIL' "GUI codec: video $ext" 'could not create the embedded test fixture'
                continue
            }

            $script:videoProbe = @{ Statuses = @(); Times = @() }
            $script:CurrentVideoFixture = $videoFixture
            $probeTimer = New-Object System.Windows.Forms.Timer; $probeTimer.Interval = 100
            $probeGuard = New-Object System.Windows.Forms.Timer; $probeGuard.Interval = 20000
            $probeGuard.Add_Tick({
                $script:videoProbe.Guard = $true
                try { [System.Windows.Forms.SendKeys]::SendWait('{ENTER}') } catch { }
                foreach ($f in @([System.Windows.Forms.Application]::OpenForms)) { try { $f.Close() } catch { } }
            })
            $probeTimer.Add_Tick({
                try {
                    $form = $null
                    foreach ($f in [System.Windows.Forms.Application]::OpenForms) {
                        if (-not $form -and $f.Text -eq [System.IO.Path]::GetFileName($script:CurrentVideoFixture)) { $form = $f }
                    }
                    if ($form) {
                        $script:videoProbe.Title = $form.Text
                        $labels = @()
                        $stack = New-Object System.Collections.Stack
                        $stack.Push($form)
                        while ($stack.Count -gt 0) {
                            $c = $stack.Pop()
                            foreach ($ch in $c.Controls) {
                                if ($ch -is [System.Windows.Forms.Label]) { $labels += $ch }
                                $stack.Push($ch)
                            }
                        }
                        $statusLabel = $labels | Where-Object { $_.Text -in @('Playing', 'Paused', 'Finished') -or $_.Text.StartsWith('Playback error') } | Select-Object -First 1
                        $status = if ($statusLabel) { $statusLabel.Text } else { '<missing>' }
                        $script:videoProbe.Status = $status
                        if ($status -ne '<missing>') { $script:videoProbe.Statuses += $status }
                        $timeLabels = @($labels | Where-Object { $_.Text -match '^\d\d:\d\d$' })
                        $script:videoProbe.Times = @($timeLabels | ForEach-Object { $_.Text })
                        # Embedded clips are intentionally very short, so their mm:ss
                        # display can remain 00:00 even when playback starts correctly.
                        if ($status.StartsWith('Playback error')) {
                            $script:videoProbe.PlaybackError = $status
                            $probeTimer.Stop()
                            $form.Close()
                        }
                        elseif ($status -eq 'Finished') {
                            # Short test media may finish between polling ticks; the PLAYING event is recorded by NativeMfPlayer.
                            $script:videoProbe.Finished = $true
                            $probeTimer.Stop()
                            $form.Close()
                        }
                    }
                }
                catch {
                    $script:videoProbe.Error = $_.Exception.Message
                    $probeTimer.Stop()
                    foreach ($f in @([System.Windows.Forms.Application]::OpenForms)) { try { $f.Close() } catch { } }
                }
            })
            $probeTimer.Start(); $probeGuard.Start()
            try { [NativeMfPlayer]::Start($videoFixture) }
            catch { $script:videoProbe.StartError = $_.Exception.Message }
            $probeTimer.Stop(); $probeGuard.Stop()
            $probeTimer.Dispose(); $probeGuard.Dispose()

            T "GUI codec: video $ext opens and starts playback in the real player" {
                Need (-not $script:videoProbe.StartError) "Start threw: $($script:videoProbe.StartError)"
                Need (-not $script:videoProbe.Error) $script:videoProbe.Error
                Need (-not $script:videoProbe.Guard) 'video window did not respond before timeout'
                Need ($script:videoProbe.Title -eq [System.IO.Path]::GetFileName($videoFixture)) "window title '$($script:videoProbe.Title)'"
                Need ([NativeMfPlayer]::LastPlaybackStarted) "Media Engine never raised PLAYING; states: $($script:videoProbe.Statuses -join ', '); error: $($script:videoProbe.PlaybackError)"
                Need (-not $script:videoProbe.PlaybackError) "player reported: $($script:videoProbe.PlaybackError)"
                Need ($script:videoProbe.Times.Count -ge 2) 'time labels were not populated'
            }
        }
    }
}
finally {
    try { [NativeMfAudioEngine]::Close() } catch { }
    try { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue } catch { }
}
'@

if (-not $onWindows) {
    Skip-Case 'Embedded C# compiles; COM interface layout; video player internals' 'Windows only (needs mfplay.dll / WinForms)'
    Skip-Case 'Real Media Engine playback, queue transitions, application startup and video tests' 'Windows only'
}
else {
    $csFile = Join-Path $script:Tmp 'embedded.cs'
    $childFile = Join-Path $script:Tmp 'child_checks.ps1'
    [System.IO.File]::WriteAllText($csFile, $csSource)
    [System.IO.File]::WriteAllText($childFile, $childScript)
    $psExe = (Get-Process -Id $PID).Path
    $childArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $childFile, '-CsPath', $csFile, '-TargetPath', $ScriptPath)
    if ($Integration) { $childArgs += '-Integration' }
    $childOut = @(& $psExe @childArgs 2>&1 | ForEach-Object { "$_" })
    $childExit = $LASTEXITCODE
    $got = 0
    foreach ($line in $childOut) {
        if ($line -match '^RESULT\|(PASS|FAIL|SKIP)\|([^|]*)\|(.*)$') {
            $got++
            Register-Result $Matches[1] $Matches[2] $Matches[3]
        }
    }
    if ($got -eq 0 -or $childExit -ne 0) {
        $tail = ($childOut | Where-Object { $_ -notmatch '^RESULT\|' } | Select-Object -Last 8) -join ' / '
        if ($got -eq 0) { Register-Result 'FAIL' 'Child process (C# + video checks) produced no results' $tail }
        elseif ($childExit -ne 0) { Register-Result 'FAIL' "Child process exited with code $childExit" $tail }
    }
}

}
finally {
    try { Remove-Item -LiteralPath $script:Tmp -Recurse -Force -ErrorAction SilentlyContinue } catch { }
}

Say ''
Say '----------------------------------------'
Say ("Passed:  {0}" -f $script:Passed) 'Green'
Say ("Failed:  {0}" -f $script:Failed) $(if ($script:Failed -gt 0) { 'Red' } else { 'Green' })
if ($script:Skipped -gt 0) { Say ("Skipped: {0}" -f $script:Skipped) 'Yellow' }
Say '----------------------------------------'

if ($script:Failed -gt 0) { exit 1 }
exit 0
