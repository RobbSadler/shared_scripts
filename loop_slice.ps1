param(
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Args
)

function Show-Help {
@"
loop_slice - Slice a WAV file by musical measures, time signatures, and beat offsets.

USAGE
  loop_slice.ps1 <file.wav> <bpm> [beatsPerMeasure] <section> ... [options]

SECTION FORMATS
  name:measures
      Take a contiguous number of measures from the current position.

  name:start-end
      Take an explicit 1-based inclusive measure range.

  name:start-end@startOffset,endOffset
      Apply beat offsets to the start and end boundaries.

OFFSET RULES
  Negative = earlier
  Positive = later
  Zero     = unchanged

  Offsets are measured in denominator beats from the applicable time signature.

  In 4/4:
      1 beat = one quarter note

  In 6/8:
      1 beat = one eighth note

  Example:
      pickup:9-16@-2,-2

  This starts two signature beats before measure 9 and ends two signature
  beats before the normal end of measure 16. Because both boundaries move
  by the same amount, the loop duration remains unchanged.

TIME SIGNATURE FORMAT
  --sig <startMeasure>:<numerator>/<denominator> ...

  Examples:
      --sig 1:4/4
      --sig 1:6/8
      --sig 1:4/4 33:3/4 49:4/4

OPTIONS
  --sig <m:n/d> ...          Time signature map
  --combine <a+b> ...        Export contiguous combined ranges
  --combined-only            Export only combined ranges
  --dry-run                  Show calculations without writing files
  --out <folder>             Override the default <input folder>\loops output folder
  --help, -h                 Show this help

LEGACY DEFAULT
  If --sig is omitted, the optional integer after BPM is treated as
  quarter-note beats per measure. If that value is omitted, 4/4 is used.

REQUIRES
  ffmpeg and ffprobe in PATH
"@
}

function Fail([string]$Message) {
    Write-Error $Message
    exit 1
}

function Parse-Number([string]$Text, [string]$Description) {
    $Value = 0.0
    if (![double]::TryParse(
        $Text,
        [Globalization.NumberStyles]::Float,
        [Globalization.CultureInfo]::InvariantCulture,
        [ref]$Value
    )) {
        Fail "$Description must be numeric: $Text"
    }
    return $Value
}

if ($Args.Count -eq 0 -or $Args -contains "--help" -or $Args -contains "-h") {
    Show-Help
    exit 0
}

if ($Args.Count -lt 3) {
    Show-Help
    exit 1
}

$InputFile = $Args[0]
if (!(Test-Path -LiteralPath $InputFile)) {
    Fail "Input file not found: $InputFile"
}

$BpmText = $Args[1] -replace '(?i)bpm$', ''
$Bpm = Parse-Number $BpmText "BPM"
if ($Bpm -le 0) {
    Fail "BPM must be greater than zero."
}

$DefaultBeatsPerMeasure = 4
$Index = 2

if ($Index -lt $Args.Count -and $Args[$Index] -match '^\d+$') {
    $DefaultBeatsPerMeasure = [int]$Args[$Index]
    if ($DefaultBeatsPerMeasure -le 0) {
        Fail "Beats per measure must be greater than zero."
    }
    $Index++
}

$Sections = @()
$Combines = @()
$SigChanges = @()
$DryRun = $false
$CombinedOnly = $false

$ResolvedInput = (Resolve-Path -LiteralPath $InputFile).Path
$InputFolder = Split-Path -Parent $ResolvedInput

if ([string]::IsNullOrWhiteSpace($InputFolder)) {
    $InputFolder = "."
}

$OutDir = Join-Path $InputFolder "loops"

$CurrentMeasureNumber = 1.0
$Mode = "sections"

while ($Index -lt $Args.Count) {
    $Token = $Args[$Index]

    if ($Token -eq "--dry-run") {
        $DryRun = $true
        $Index++
        continue
    }
    elseif ($Token -eq "--combined-only") {
        $CombinedOnly = $true
        $Index++
        continue
    }
    elseif ($Token -eq "--combine") {
        $Mode = "combine"
        $Index++
        continue
    }
    elseif ($Token -eq "--sig") {
        $Mode = "sig"
        $Index++
        continue
    }
    elseif ($Token -eq "--out") {
        $Index++
        if ($Index -ge $Args.Count) {
            Fail "--out requires a folder path."
        }
        $OutDir = $Args[$Index]
        $Index++
        continue
    }

    if ($Mode -eq "sections") {
        if ($Token -notmatch '^([^:@]+):([^@]+)(?:@([+-]?(?:\d+(?:\.\d+)?|\.\d+)),([+-]?(?:\d+(?:\.\d+)?|\.\d+)))?$') {
            Fail "Invalid section: $Token"
        }

        $Name = $Matches[1]
        $Body = $Matches[2]
        $StartOffsetBeats = 0.0
        $EndOffsetBeats = 0.0

        if ($Matches[3]) {
            $StartOffsetBeats = Parse-Number $Matches[3] "Start offset"
            $EndOffsetBeats = Parse-Number $Matches[4] "End offset"
        }

        if ($Body -match '^(\d+)-(\d+)$') {
            $StartMeasureNumber = [int]$Matches[1]
            $EndMeasureNumber = [int]$Matches[2]

            if ($StartMeasureNumber -lt 1) {
                Fail "Measure ranges must start at 1 or higher: $Token"
            }
            if ($EndMeasureNumber -lt $StartMeasureNumber) {
                Fail "Invalid measure range: $Token"
            }
        }
        elseif ($Body -match '^(\d+(?:\.\d+)?)$') {
            $MeasureCount = Parse-Number $Matches[1] "Measure count"
            if ($MeasureCount -le 0) {
                Fail "Measure count must be greater than zero: $Token"
            }

            $StartMeasureNumber = $CurrentMeasureNumber
            $EndMeasureNumber = $CurrentMeasureNumber + $MeasureCount - 1
        }
        else {
            Fail "Invalid section body: $Token. Use name:measures or name:start-end."
        }

        if (@($Sections | Where-Object { $_.Name -eq $Name }).Count -gt 0) {
            Fail "Duplicate section name: $Name"
        }

        $Sections += [pscustomobject]@{
            Name = $Name
            StartMeasureNumber = [double]$StartMeasureNumber
            EndMeasureNumber = [double]$EndMeasureNumber
            StartOffsetBeats = [double]$StartOffsetBeats
            EndOffsetBeats = [double]$EndOffsetBeats
        }

        $CurrentMeasureNumber = [double]$EndMeasureNumber + 1
    }
    elseif ($Mode -eq "combine") {
        if ($Token -match '^--') {
            Fail "Unknown option in combine section: $Token"
        }
        if ($Token -notmatch '^[^+]+(?:\+[^+]+)+$') {
            Fail "Invalid combination: $Token. Use section1+section2."
        }
        $Combines += $Token
    }
    elseif ($Mode -eq "sig") {
        if ($Token -match '^--') {
            Fail "Unknown option in signature section: $Token"
        }

        if ($Token -notmatch '^(\d+):(\d+)\/(\d+)$') {
            Fail "Invalid time signature: $Token. Use startMeasure:numerator/denominator, e.g. 33:3/4"
        }

        $StartMeasure = [int]$Matches[1]
        $Numerator = [int]$Matches[2]
        $Denominator = [int]$Matches[3]

        if ($StartMeasure -lt 1 -or $Numerator -lt 1 -or $Denominator -lt 1) {
            Fail "Invalid time signature: $Token"
        }

        if (($Denominator -band ($Denominator - 1)) -ne 0) {
            Fail "Time-signature denominator must be a power of two: $Token"
        }

        $SigChanges += [pscustomobject]@{
            StartMeasure = $StartMeasure
            Numerator = $Numerator
            Denominator = $Denominator
        }
    }

    $Index++
}

if ($Sections.Count -eq 0) {
    Fail "No sections specified."
}

if (!(Get-Command ffmpeg -ErrorAction SilentlyContinue)) {
    Fail "ffmpeg not found in PATH."
}
if (!(Get-Command ffprobe -ErrorAction SilentlyContinue)) {
    Fail "ffprobe not found in PATH."
}

if (!(Test-Path -LiteralPath $OutDir)) {
    New-Item -ItemType Directory -Path $OutDir | Out-Null
}

if (@($SigChanges | Where-Object { $_.StartMeasure -eq 1 }).Count -eq 0) {
    $SigChanges += [pscustomobject]@{
        StartMeasure = 1
        Numerator = $DefaultBeatsPerMeasure
        Denominator = 4
    }
}

$SigChanges = @($SigChanges | Sort-Object StartMeasure)

$DuplicateSig = @(
    $SigChanges |
        Group-Object StartMeasure |
        Where-Object { $_.Count -gt 1 }
)

if ($DuplicateSig.Count -gt 0) {
    Fail "Duplicate --sig start measure found: $($DuplicateSig[0].Name)"
}

$SampleRateText = & ffprobe -v error -select_streams a:0 `
    -show_entries stream=sample_rate `
    -of default=noprint_wrappers=1:nokey=1 `
    -- "$ResolvedInput"

$DurationText = & ffprobe -v error `
    -show_entries format=duration `
    -of default=noprint_wrappers=1:nokey=1 `
    -- "$ResolvedInput"

$SampleRate = 0
if (![int]::TryParse(($SampleRateText | Select-Object -First 1), [ref]$SampleRate) -or $SampleRate -le 0) {
    Fail "Could not determine sample rate from ffprobe."
}

$InputDurationSeconds = Parse-Number (($DurationText | Select-Object -First 1).Trim()) "Input duration"
$EstimatedInputSamples = [int64][math]::Floor($InputDurationSeconds * $SampleRate)

$SamplesPerQuarterNote = $SampleRate * 60.0 / $Bpm

function Get-SignatureAtMeasure([double]$MeasureNumber) {
    $Selected = $null

    foreach ($Sig in $SigChanges) {
        if ([double]$Sig.StartMeasure -le $MeasureNumber) {
            $Selected = $Sig
        }
        else {
            break
        }
    }

    if ($null -eq $Selected) {
        Fail "No time signature is defined at measure $MeasureNumber."
    }

    return $Selected
}

function Get-QuarterNotesAtMeasureStart([double]$MeasureNumber) {
    if ($MeasureNumber -le 1) {
        return 0.0
    }

    $TotalQuarterNotes = 0.0

    for ($i = 0; $i -lt $SigChanges.Count; $i++) {
        $Sig = $SigChanges[$i]
        $SegmentStart = [double]$Sig.StartMeasure

        if ($SegmentStart -ge $MeasureNumber) {
            break
        }

        if ($i -lt ($SigChanges.Count - 1)) {
            $NextSegmentStart = [double]$SigChanges[$i + 1].StartMeasure
        }
        else {
            $NextSegmentStart = $MeasureNumber
        }

        $SegmentEnd = [math]::Min($NextSegmentStart, $MeasureNumber)
        $MeasuresInSegment = $SegmentEnd - $SegmentStart

        if ($MeasuresInSegment -gt 0) {
            $QuarterNotesPerMeasure =
                [double]$Sig.Numerator * 4.0 / [double]$Sig.Denominator

            $TotalQuarterNotes += $MeasuresInSegment * $QuarterNotesPerMeasure
        }
    }

    return $TotalQuarterNotes
}

function Get-SampleAtMeasureStart([double]$MeasureNumber) {
    $QuarterNotes = Get-QuarterNotesAtMeasureStart $MeasureNumber
    return [int64][math]::Round($QuarterNotes * $SamplesPerQuarterNote)
}

function Get-SamplesPerSignatureBeat([double]$MeasureNumber) {
    $Sig = Get-SignatureAtMeasure $MeasureNumber
    $QuarterNotesPerSignatureBeat = 4.0 / [double]$Sig.Denominator
    return $QuarterNotesPerSignatureBeat * $SamplesPerQuarterNote
}

$BaseName = [IO.Path]::GetFileNameWithoutExtension($ResolvedInput)
$Timeline = @()

foreach ($Section in $Sections) {
    $NominalStartSample =
        Get-SampleAtMeasureStart $Section.StartMeasureNumber

    $NominalEndSample =
        Get-SampleAtMeasureStart ($Section.EndMeasureNumber + 1)

    $StartBeatSamples =
        Get-SamplesPerSignatureBeat $Section.StartMeasureNumber

    $EndBeatSamples =
        Get-SamplesPerSignatureBeat $Section.EndMeasureNumber

    $StartSample = [int64][math]::Round(
        $NominalStartSample +
        ($Section.StartOffsetBeats * $StartBeatSamples)
    )

    $EndSample = [int64][math]::Round(
        $NominalEndSample +
        ($Section.EndOffsetBeats * $EndBeatSamples)
    )

    if ($StartSample -lt 0) {
        Fail "Section '$($Section.Name)' starts before the beginning of the file."
    }

    if ($EndSample -le $StartSample) {
        Fail "Section '$($Section.Name)' has an empty or negative duration after offsets."
    }

    if ($EndSample -gt $EstimatedInputSamples) {
        Fail "Section '$($Section.Name)' ends beyond the input file."
    }

    $Timeline += [pscustomobject]@{
        Name = $Section.Name
        StartMeasureNumber = $Section.StartMeasureNumber
        EndMeasureNumber = $Section.EndMeasureNumber
        StartOffsetBeats = $Section.StartOffsetBeats
        EndOffsetBeats = $Section.EndOffsetBeats
        StartSample = $StartSample
        EndSample = $EndSample
    }
}

function Export-Range(
    [string]$Name,
    [int64]$StartSample,
    [int64]$EndSample,
    [double]$StartMeasureNumber,
    [double]$EndMeasureNumber,
    [double]$StartOffsetBeats,
    [double]$EndOffsetBeats
) {
    $SafeName = $Name -replace '[\\/:*?"<>|]', '_'
    $OutFile = Join-Path $OutDir "$BaseName`_$SafeName.wav"

    $StartSeconds = $StartSample / [double]$SampleRate
    $EndSeconds = $EndSample / [double]$SampleRate
    $DurationSeconds = ($EndSample - $StartSample) / [double]$SampleRate

    Write-Host ""
    Write-Host $SafeName
    Write-Host "  measures : $StartMeasureNumber - $EndMeasureNumber"
    Write-Host "  offsets  : start $StartOffsetBeats beat(s), end $EndOffsetBeats beat(s)"
    Write-Host "  samples  : $StartSample - $EndSample"
    Write-Host ("  seconds  : {0:N6} - {1:N6}" -f $StartSeconds, $EndSeconds)
    Write-Host ("  duration : {0:N6}" -f $DurationSeconds)
    Write-Host "  output   : $OutFile"

    if ($DryRun) {
        return
    }

    & ffmpeg -y -hide_banner -loglevel error `
        -i "$ResolvedInput" `
        -af "atrim=start_sample=$StartSample`:end_sample=$EndSample,asetpts=N/SR/TB" `
        "$OutFile"

    if ($LASTEXITCODE -ne 0) {
        Fail "ffmpeg failed while exporting $SafeName"
    }

    $OutItem = Get-Item -LiteralPath $OutFile -ErrorAction SilentlyContinue
    if (!$OutItem -or $OutItem.Length -le 78) {
        Fail "Output appears empty or invalid: $OutFile"
    }
}

Write-Host "Input: $ResolvedInput"
Write-Host "BPM: $Bpm"
Write-Host "Sample rate: $SampleRate"
Write-Host ""
Write-Host "Time signature map:"

foreach ($Sig in $SigChanges) {
    Write-Host "  Measure $($Sig.StartMeasure): $($Sig.Numerator)/$($Sig.Denominator)"
}

if (!$CombinedOnly) {
    foreach ($Item in $Timeline) {
        Export-Range `
            $Item.Name `
            $Item.StartSample `
            $Item.EndSample `
            $Item.StartMeasureNumber `
            $Item.EndMeasureNumber `
            $Item.StartOffsetBeats `
            $Item.EndOffsetBeats
    }
}

foreach ($Combo in $Combines) {
    $Parts = $Combo -split '\+'
    $Matched = @()

    foreach ($Part in $Parts) {
        $Found =
            $Timeline |
            Where-Object { $_.Name -eq $Part } |
            Select-Object -First 1

        if (!$Found) {
            Fail "Combine references unknown section: $Part"
        }

        $Matched += $Found
    }

    for ($i = 0; $i -lt ($Matched.Count - 1); $i++) {
        if (($Matched[$i].EndMeasureNumber + 1) -ne
            $Matched[$i + 1].StartMeasureNumber) {
            Fail "Combine is not contiguous in the source WAV: $Combo"
        }
    }

    $Start = $Matched[0]
    $End = $Matched[$Matched.Count - 1]
    $ComboName = $Parts -join "_"

    Export-Range `
        $ComboName `
        $Start.StartSample `
        $End.EndSample `
        $Start.StartMeasureNumber `
        $End.EndMeasureNumber `
        $Start.StartOffsetBeats `
        $End.EndOffsetBeats
}

Write-Host ""
if ($DryRun) {
    Write-Host "Dry run complete. No files were written."
}
else {
    Write-Host "Done."
}
