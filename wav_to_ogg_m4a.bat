@echo off
setlocal enabledelayedexpansion

REM ==================================================
REM WAV to OPUS and M4A/AAC converter
REM
REM Default behavior:
REM   - Converts *.wav files
REM   - Creates .opus and .m4a files
REM   - Tries lower bitrates if output exceeds 7MB
REM   - Keeps files even if they remain over 7MB
REM   - Applies 5 ms fade-in and fade-out by default
REM
REM Fade method:
REM   - Fade in at beginning
REM   - Reverse audio
REM   - Fade in reversed beginning, which is original ending
REM   - Reverse audio back
REM
REM This avoids needing ffprobe to calculate duration.
REM ==================================================

REM 7MB in bytes
set "MAX_SIZE=7340032"

REM Defaults
set "pattern=*.wav"
set "ENABLE_FADE=true"
set "FADE_SECONDS=0.005"

REM Use ffmpeg from PATH by default
set "FFMPEG=ffmpeg"

REM ==================================================
REM Help
REM ==================================================

if /I "%~1"=="/help" goto show_help
if /I "%~1"=="-help" goto show_help
if /I "%~1"=="--help" goto show_help
if /I "%~1"=="/?" goto show_help

REM ==================================================
REM Parse arguments
REM ==================================================

:parse_args
if "%~1"=="" goto args_done

if /I "%~1"=="/nofade" (
    set "ENABLE_FADE=false"
    shift
    goto parse_args
)

if /I "%~1"=="/fade" (
    if "%~2"=="" (
        echo [ERROR] /fade requires a value in seconds.
        echo Example: %~nx0 /fade 0.005
        exit /b 1
    )
    set "ENABLE_FADE=true"
    set "FADE_SECONDS=%~2"
    shift
    shift
    goto parse_args
)

if /I "%~1"=="/ffmpeg" (
    if "%~2"=="" (
        echo [ERROR] /ffmpeg requires a full path to ffmpeg.exe.
        echo Example: %~nx0 /ffmpeg "C:\ffmpeg\bin\ffmpeg.exe"
        exit /b 1
    )
    set "FFMPEG=%~2"
    shift
    shift
    goto parse_args
)

set "pattern=%~1"
shift
goto parse_args

:args_done

echo Processing files matching: %pattern%
echo Fade enabled: %ENABLE_FADE%
if /I "%ENABLE_FADE%"=="true" echo Fade length: %FADE_SECONDS% seconds
echo --------------------------------------------------

REM ==================================================
REM Main processing loop
REM ==================================================

for %%f in (%pattern%) do (
    if exist "%%f" (
        set "filename=%%~nf"
        set "AUDIO_FILTER="

        echo(Processing: %%f

        REM Build optional audio fade filter
        if /I "!ENABLE_FADE!"=="true" (
            set "AUDIO_FILTER=-af afade=t=in:st=0:d=!FADE_SECONDS!,areverse,afade=t=in:st=0:d=!FADE_SECONDS!,areverse"
        )

        REM ==========================================
        REM Process OPUS
        REM ==========================================

        set "opus_success=false"

        for %%b in (160k 128k 96k) do (
            if "!opus_success!"=="false" (
                "%FFMPEG%" -y -i "%%f" !AUDIO_FILTER! -c:a libopus -b:a %%b -loglevel error "!filename!.opus"

                if exist "!filename!.opus" (
                    for %%A in ("!filename!.opus") do set "opus_size=%%~zA"

                    if !opus_size! LSS %MAX_SIZE% (
                        echo(Finished: !filename!.opus at %%b
                        set "opus_success=true"
                    ) else (
                        echo([WARNING] !filename!.opus at %%b exceeded 7MB.
                    )
                ) else (
                    echo([ERROR] ffmpeg failed creating !filename!.opus
                )
            )
        )

        if "!opus_success!"=="false" (
            echo([WARNING] !filename!.opus exceeds 7MB even at max compression. Keeping file.
        )

        REM ==========================================
        REM Process AAC / M4A
        REM ==========================================

        set "aac_success=false"

        for %%b in (256k 192k 128k) do (
            if "!aac_success!"=="false" (
                "%FFMPEG%" -y -i "%%f" !AUDIO_FILTER! -c:a aac -b:a %%b -loglevel error "!filename!.m4a"

                if exist "!filename!.m4a" (
                    for %%B in ("!filename!.m4a") do set "aac_size=%%~zB"

                    if !aac_size! LSS %MAX_SIZE% (
                        echo(Finished: !filename!.m4a at %%b
                        set "aac_success=true"
                    ) else (
                        echo([WARNING] !filename!.m4a at %%b exceeded 7MB.
                    )
                ) else (
                    echo([ERROR] ffmpeg failed creating !filename!.m4a
                )
            )
        )

        if "!aac_success!"=="false" (
            echo([WARNING] !filename!.m4a exceeds 7MB even at max compression. Keeping file.
        )

        echo --------------------------------------------------
    )
)

echo Batch conversion complete.
endlocal
exit /b 0

REM ==================================================
REM Help text
REM ==================================================

:show_help
echo.
echo WAV to OPUS and M4A/AAC converter
echo.
echo Usage:
echo   %~nx0 [pattern] [options]
echo.
echo Examples:
echo   %~nx0
echo   %~nx0 "*.wav"
echo   %~nx0 "Paper House*.wav"
echo   %~nx0 /nofade
echo   %~nx0 /fade 0.005
echo   %~nx0 /fade 0.01
echo   %~nx0 /fade 0.05
echo   %~nx0 "*.wav" /fade 0.01
echo   %~nx0 /ffmpeg "C:\ffmpeg\bin\ffmpeg.exe"
echo.
echo Parameters:
echo   pattern
echo       Optional file pattern.
echo       Default: *.wav
echo.
echo   /fade seconds
echo       Enables fade-in and fade-out and sets fade length.
echo       Default: 0.005 seconds, which is 5 ms.
echo       Examples:
echo         /fade 0.005   5 ms
echo         /fade 0.01    10 ms
echo         /fade 0.05    50 ms
echo.
echo   /nofade
echo       Disables fade-in and fade-out.
echo.
echo   /ffmpeg path
echo       Optional full path to ffmpeg.exe.
echo       Usually not needed if ffmpeg is already in PATH.
echo.
echo   /help, -help, --help, /?
echo       Shows this help screen.
echo.
echo Output:
echo   Creates .opus and .m4a files for each matching WAV file.
echo.
echo Bitrates:
echo   OPUS tries: 160k, 128k, 96k
echo   M4A tries:  256k, 192k, 128k
echo.
echo Size limit:
echo   Files larger than 7MB are retried at lower bitrates.
echo   If still larger than 7MB, the final file is kept.
echo.
echo Fade behavior:
echo   Fade is enabled by default.
echo   The default fade length is 0.005 seconds, or 5 ms.
echo   The fade-out is created by reversing the audio, applying a fade-in,
echo   and reversing it back. This avoids duration-detection problems.
echo.
exit /b 0