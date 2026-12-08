param(
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Args
)

function Show-Help {
@"
loop_slice - Slice a WAV file into loop sections by BPM/measures.

Usage:
  loop_slice.ps1 <file.wav> <bpm> [beatsPerMeasure] <section> ... [options]

Section formats:
  name:measures        Count from the current position
  name:start-end       Explicit measure range, inclusive

Examples:
  loop_slice.ps1 mysong.wav 120 intro:4 verse:8 chorus:8

  loop_slice.ps1 mysong.wav 120 intro:1-4 verse:5-12 chorus:13-20

  loop_slice.ps1 mysong.wav 120 intro:1-4 verse:5-12 chorus:13-20 --combine intro+verse verse+chorus

Mixed time signatures:
  loop_slice.ps1 song.wav 120 intro:1-8 verse:9-32 waltz:33-48 final:49-64 --sig 1:4 33:3 49:4

Time signature format:
  --sig <startMeasure>:<beatsPerMeasure> ...

Meaning:
  --sig 1:4 33:3 49:4

  Measures 1-32 use 4 beats per measure.
  Measures 33-48 use 3 beats per measure.
  Measures 49+ use 4 beats per measure.

Notes:
  Measures in ranges are 1-based and inclusive.
  intro:1-4 means measure 1 through measure 4.
  A single measure can be written as hit:17-17.
  Count-based and range-based sections may be mixed.
  If --sig is omitted, the script uses beatsPerMeasure, or 4 if omitted.
  If --sig 1:4 is supplied by itself, that is valid and equivalent to the default 4/4 behavior.

Options:
  --sig <m:b> ...            Time signature map
  --combine <a+b> ...        Create longer combined loops from original WAV
  --combined-only            Only export combined loops
  --dry-run                  Show calculated slices without writing files
  --out <folder>             Output folder
  --help                     Show this help

Requires:
  ffmpeg and ffprobe in PATH
"@
}

function Fail($Message) {
    Write-Error $Message
    exit 1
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
$BpmText = $Args[1] -replace "bpm$", ""

if (!(Test-Path $InputFile)) {
    Fail "Input file not found: $InputFile"
}

try {
    $Bpm = [double]$BpmText
}
catch {
    Fail "BPM must be numeric, e.g. 120"
}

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

$ResolvedInput = Resolve-Path $InputFile
$OutDir = Split-Path -Parent $ResolvedInput
if ([string]::IsNullOrWhiteSpace($OutDir)) {
    $OutDir = "."
}

$Mode = "sections"
$CurrentMeasureNumber = 1.0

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
        if ($Token -match '^([^:]+):(\d+(\.\d+)?)$') {
            $Name = $Matches[1]
            $MeasureCount = [double]$Matches[2]

            if ($MeasureCount -le 0) {
                Fail "Measure count must be greater than zero: $Token"
            }

            $StartMeasureNumber = $CurrentMeasureNumber
            $EndMeasureNumber = $CurrentMeasureNumber + $MeasureCount - 1

            $Sections += [pscustomobject]@{
                Name = $Name
                StartMeasureNumber = [double]$StartMeasureNumber
                EndMeasureNumber = [double]$EndMeasureNumber
            }

            $CurrentMeasureNumber = $EndMeasureNumber + 1
        }
        elseif ($Token -match '^([^:]+):(\d+)-(\d+)$') {
            $Name = $Matches[1]
            $StartMeasureNumber = [int]$Matches[2]
            $EndMeasureNumber = [int]$Matches[3]

            if ($StartMeasureNumber -lt 1 -or $EndMeasureNumber -lt 1) {
                Fail "Measure ranges must start at 1 or higher: $Token"
            }

            if ($EndMeasureNumber -lt $StartMeasureNumber) {
                Fail "Invalid measure range: $Token"
            }

            $Sections += [pscustomobject]@{
                Name = $Name
                StartMeasureNumber = [double]$StartMeasureNumber
                EndMeasureNumber = [double]$EndMeasureNumber
            }

            $CurrentMeasureNumber = $EndMeasureNumber + 1
        }
        else {
            Fail "Invalid section: $Token. Use name:measures or name:start-end, e.g. verse:8 or verse:5-12"
        }
    }
    elseif ($Mode -eq "combine") {
        if ($Token -match '^--') {
            Fail "Unknown option in combine section: $Token"
        }

        $Combines += $Token
    }
    elseif ($Mode -eq "sig") {
        if ($Token -match '^--') {
            Fail "Unknown option in signature section: $Token"
        }

        if ($Token -notmatch '^(\d+):(\d+)$') {
            Fail "Invalid time signature entry: $Token. Use startMeasure:beatsPerMeasure, e.g. 33:3"
        }

        $StartMeasure = [int]$Matches[1]
        $Beats = [int]$Matches[2]

        if ($StartMeasure -lt 1 -or $Beats -lt 1) {
            Fail "Invalid time signature entry: $Token"
        }

        $SigChanges += [pscustomobject]@{
            StartMeasure = $StartMeasure
            BeatsPerMeasure = $Beats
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

if (!(Test-Path $OutDir)) {
    New-Item -ItemType Directory -Path $OutDir | Out-Null
}

if (@($SigChanges | Where-Object { $_.StartMeasure -eq 1 }).Count -eq 0) {
    $SigChanges += [pscustomobject]@{
        StartMeasure = 1
        BeatsPerMeasure = $DefaultBeatsPerMeasure
    }
}

$SigChanges = @($SigChanges | Sort-Object StartMeasure)

$DuplicateSig = @($SigChanges | Group-Object StartMeasure | Where-Object { $_.Count -gt 1 })
if ($DuplicateSig.Count -gt 0) {
    Fail "Duplicate --sig start measure found: $($DuplicateSig[0].Name)"
}

$SampleRateText = ffprobe -v error -select_streams a:0 `
    -show_entries stream=sample_rate `
    -of default=noprint_wrappers=1:nokey=1 `
    "$InputFile"

try {
    $SampleRate = [int]$SampleRateText
}
catch {
    Fail "Could not determine sample rate from ffprobe."
}

if ($SampleRate -le 0) {
    Fail "Invalid sample rate returned by ffprobe: $SampleRateText"
}

$SecondsPerBeat = 60.0 / $Bpm
$SamplesPerBeat = $SampleRate * $SecondsPerBeat

function Get-SampleAtMeasureStart([double]$MeasureNumber) {
    if ($MeasureNumber -le 1) {
        return 0
    }

    $TotalBeats = 0.0

    for ($i = 0; $i -lt $SigChanges.Count; $i++) {
        $ThisSig = $SigChanges[$i]
        $ThisStart = [double]$ThisSig.StartMeasure

        if ($ThisStart -ge $MeasureNumber) {
            break
        }

        if ($i -lt ($SigChanges.Count - 1)) {
            $NextStart = [double]$SigChanges[$i + 1].StartMeasure
        }
        else {
            $NextStart = $MeasureNumber
        }

        $SegmentEnd = [math]::Min($NextStart, $MeasureNumber)
        $MeasuresInSegment = $SegmentEnd - $ThisStart

        if ($MeasuresInSegment -gt 0) {
            $TotalBeats += $MeasuresInSegment * [double]$ThisSig.BeatsPerMeasure
        }
    }

    return [int64][math]::Round($TotalBeats * $SamplesPerBeat)
}

$BaseName = [IO.Path]::GetFileNameWithoutExtension($InputFile)

$Timeline = @()

foreach ($Section in $Sections) {
    $StartSample = Get-SampleAtMeasureStart $Section.StartMeasureNumber
    $EndSample = Get-SampleAtMeasureStart ($Section.EndMeasureNumber + 1)

    if ($EndSample -le $StartSample) {
        Fail "Calculated empty or invalid range for section '$($Section.Name)': samples $StartSample - $EndSample"
    }

    $Timeline += [pscustomobject]@{
        Name = $Section.Name
        StartMeasureNumber = $Section.StartMeasureNumber
        EndMeasureNumber = $Section.EndMeasureNumber
        StartSample = $StartSample
        EndSample = $EndSample
    }
}

function Export-Range($Name, $StartSample, $EndSample, $StartMeasureNumber, $EndMeasureNumber) {
    $SafeName = $Name -replace '[\\/:*?"<>|]', '_'
    $OutFile = Join-Path $OutDir "$BaseName`_$SafeName.wav"

    $StartSeconds = $StartSample / $SampleRate
    $EndSeconds = $EndSample / $SampleRate

    Write-Host ""
    Write-Host "$SafeName"
    Write-Host "  measures: $StartMeasureNumber - $EndMeasureNumber"
    Write-Host "  samples : $StartSample - $EndSample"
    Write-Host ("  seconds : {0:N6} - {1:N6}" -f $StartSeconds, $EndSeconds)
    Write-Host "  output  : $OutFile"

    if ($EndSample -le $StartSample) {
        Fail "Refusing to export empty range for $SafeName."
    }

    if (!$DryRun) {
        ffmpeg -y -hide_banner -loglevel error `
            -i "$InputFile" `
            -af "atrim=start_sample=$StartSample`:end_sample=$EndSample,asetpts=N/SR/TB" `
            "$OutFile"

        if ($LASTEXITCODE -ne 0) {
            Fail "ffmpeg failed while exporting $SafeName"
        }

        $OutItem = Get-Item $OutFile -ErrorAction SilentlyContinue
        if (!$OutItem -or $OutItem.Length -le 78) {
            Fail "Output appears empty or invalid: $OutFile"
        }
    }
}

Write-Host "Input: $InputFile"
Write-Host "BPM: $Bpm"
Write-Host "Default beats/measure: $DefaultBeatsPerMeasure"
Write-Host "Sample rate: $SampleRate"
Write-Host ""
Write-Host "Time signature map:"
foreach ($Sig in $SigChanges) {
    Write-Host "  Measure $($Sig.StartMeasure): $($Sig.BeatsPerMeasure) beats/measure"
}

if (!$CombinedOnly) {
    foreach ($Item in $Timeline) {
        Export-Range $Item.Name $Item.StartSample $Item.EndSample $Item.StartMeasureNumber $Item.EndMeasureNumber
    }
}

foreach ($Combo in $Combines) {
    $Parts = $Combo -split '\+'
    $Matched = @()

    foreach ($Part in $Parts) {
        $Found = $Timeline | Where-Object { $_.Name -eq $Part } | Select-Object -First 1
        if (!$Found) {
            Fail "Combine references unknown section: $Part"
        }
        $Matched += $Found
    }

    for ($i = 0; $i -lt $Matched.Count - 1; $i++) {
        if (($Matched[$i].EndMeasureNumber + 1) -ne $Matched[$i + 1].StartMeasureNumber) {
            Fail "Combine is not contiguous in the source WAV: $Combo"
        }
    }

    $Start = $Matched[0]
    $End = $Matched[$Matched.Count - 1]
    $ComboName = ($Parts -join "_")

    Export-Range $ComboName $Start.StartSample $End.EndSample $Start.StartMeasureNumber $End.EndMeasureNumber
}

Write-Host ""
if ($DryRun) {
    Write-Host "Dry run complete. No files were written."
}
else {
    Write-Host "Done."
}