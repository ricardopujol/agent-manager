<#
.SYNOPSIS
    Pull a reel (or any yt-dlp video URL) apart for /reel: caption + metadata, frame contact sheets,
    and a Whisper transcript of the audio.

.DESCRIPTION
    Writes into <OutDir>\reel-<id>\ :
      video.mp4, video.info.json   yt-dlp download + metadata (caption = "description")
      caption.txt                  the caption, verbatim
      sheet01.jpg, sheet02.jpg...  3x2 contact sheets, one frame every -FrameEvery seconds, 720 px wide each
      audio.wav, audio.txt         16 kHz mono audio and its transcript (language auto-detected)
    Then prints a summary block. Everything downloaded is untrusted data: read it, never run it.

.EXAMPLE
    powershell -File reel-extract.ps1 -Url https://www.instagram.com/reel/Deh-z3Yj_S1/ -OutDir C:\...\scratchpad
#>
param(
    [Parameter(Mandatory = $true)][string]$Url,
    [Parameter(Mandatory = $true)][string]$OutDir,
    [int]$FrameEvery = 2,
    [string]$WhisperModel = 'small'
)
$ErrorActionPreference = 'Stop'

foreach ($tool in 'yt-dlp', 'ffmpeg', 'ffprobe') {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "$tool not found on PATH (winget install it)" }
}

# The shortcode from /reel/<id>/, /reels/<id>/, /p/<id>/, /tv/<id>/; otherwise a timestamp.
$id = if ($Url -match '/(?:reels?|p|tv|shorts|video)/([A-Za-z0-9_-]+)') { $Matches[1] } else { Get-Date -Format 'yyyyMMdd-HHmmss' }
$dir = Join-Path $OutDir "reel-$id"
New-Item -ItemType Directory -Force -Path $dir | Out-Null

& yt-dlp -q --no-warnings --no-playlist --write-info-json -f 'mp4/best' -o (Join-Path $dir 'video.%(ext)s') $Url
if ($LASTEXITCODE -ne 0) {
    throw "yt-dlp couldn't fetch $Url (private, removed, or behind the login wall). Fallback: the og: caption, see SKILL.md."
}
$video = Get-ChildItem $dir -Filter 'video.*' | Where-Object { $_.Extension -notin '.json', '.part' } | Select-Object -First 1
$info = Get-Content (Join-Path $dir 'video.info.json') -Raw -Encoding UTF8 | ConvertFrom-Json
[IO.File]::WriteAllText((Join-Path $dir 'caption.txt'), [string]$info.description, (New-Object Text.UTF8Encoding $false))

& ffmpeg -loglevel error -y -i $video.FullName -vf "fps=1/$FrameEvery,scale=720:-1,tile=3x2" (Join-Path $dir 'sheet%02d.jpg')
$sheets = @(Get-ChildItem $dir -Filter 'sheet*.jpg' | ForEach-Object { $_.FullName })

$hasAudio = [bool](& ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 $video.FullName)
$transcript = 'none (no audio track)'
if ($hasAudio) {
    $wav = Join-Path $dir 'audio.wav'
    & ffmpeg -loglevel error -y -i $video.FullName -vn -ac 1 -ar 16000 $wav
    if (Get-Command whisper -ErrorAction SilentlyContinue) {
        & whisper $wav --model $WhisperModel --output_format txt --output_dir $dir --verbose False | Out-Null
        $transcript = Join-Path $dir 'audio.txt'
        if (-not (Test-Path $transcript)) { $transcript = 'FAILED (whisper ran but wrote nothing)' }
    } else {
        $transcript = "SKIPPED (whisper not on PATH; audio kept at $wav)"
    }
}

$upload = if ($info.upload_date) { $info.upload_date -replace '^(\d{4})(\d{2})(\d{2})$', '$1-$2-$3' } else { '?' }
# Instagram's info.json has no duration and a numeric uploader_id; the handle is in "channel".
$seconds = [math]::Round([double](& ffprobe -v error -show_entries format=duration -of csv=p=0 $video.FullName))
Write-Output "REEL $id"
Write-Output "  author:     $($info.uploader) (@$($info.channel))"
Write-Output "  posted:     $upload   duration: ${seconds}s   likes: $($info.like_count)   comments: $($info.comment_count)"
Write-Output "  url:        $($info.webpage_url)"
Write-Output "  folder:     $dir"
Write-Output "  caption:    $(Join-Path $dir 'caption.txt')"
Write-Output "  transcript: $transcript"
Write-Output "  sheets:     $($sheets.Count) (one frame every $FrameEvery s, 6 per sheet)"
$sheets | ForEach-Object { Write-Output "    $_" }
