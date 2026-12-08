param(
    [Parameter(
        Mandatory = $true,
        Position = 0,
        ValueFromRemainingArguments = $true
    )]
    [string[]]$Files
)

$ErrorActionPreference = 'Stop'

# Change this to the complete ffmpeg.exe path if ffmpeg is not in PATH.
$ffmpeg = 'ffmpeg.exe'

try {
    $null = Get-Command $ffmpeg -ErrorAction Stop
}
catch {
    Add-Type -AssemblyName PresentationFramework
    [System.Windows.MessageBox]::Show(
        "FFmpeg could not be found.`n`nEither add FFmpeg to PATH or set the full path in Make-Wav.ps1.",
        "Make WAV File",
        "OK",
        "Error"
    )
    exit 1
}

foreach ($file in $Files) {
    try {
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
            Write-Warning "File not found: $file"
            continue
        }

        $source = Get-Item -LiteralPath $file

        # Do not reconvert WAV files.
        if ($source.Extension -ieq '.wav') {
            Write-Host "Skipping WAV file: $($source.FullName)"
            continue
        }

        $directory = $source.DirectoryName
        $baseName = [System.IO.Path]::GetFileNameWithoutExtension($source.Name)
        $output = Join-Path $directory "$baseName.wav"

        # Avoid silently replacing an existing file.
        if (Test-Path -LiteralPath $output) {
            $number = 2

            do {
                $output = Join-Path $directory "$baseName ($number).wav"
                $number++
            }
            while (Test-Path -LiteralPath $output)
        }

        Write-Host ""
        Write-Host "Converting:"
        Write-Host "  $($source.FullName)"
        Write-Host "To:"
        Write-Host "  $output"

        & $ffmpeg `
            -hide_banner `
            -loglevel warning `
            -i $source.FullName `
            -map_metadata 0 `
            -vn `
            -c:a pcm_s16le `
            $output

        if ($LASTEXITCODE -ne 0) {
            throw "FFmpeg exited with code $LASTEXITCODE."
        }

        Write-Host "Finished: $output"
    }
    catch {
        Write-Warning "Could not convert '$file': $($_.Exception.Message)"
    }
}

Write-Host ""
Write-Host "Conversion complete."