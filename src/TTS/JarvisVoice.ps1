#Requires -Version 5.1
<#
.SYNOPSIS
    Non-blocking asynchronous JARVIS / Ultron TTS notification bus.
.DESCRIPTION
    Supports tiered free/OSS backends with automatic fallback:
      1. Piper TTS (piper --model <onnx> --output-file <wav>) + optional ffmpeg preset (e.g. "ultron")
      2. Windows System.Speech.Synthesis fallback
      3. Console fallback ([TTS] <message>)
    Uses Start-ThreadJob for non-blocking execution and never throws on audio errors.
#>

$script:DefaultEventMessages = @{
    'task_started'      = 'JARVIS Ops online. Task initialized.'
    'plan_ready'        = 'Plan ready. Awaiting your approval.'
    'approval_required' = 'Approval required to proceed.'
    'safety_downgrade'  = 'Warning: sensitive scope detected. Downgrading to gated mode.'
    'verify_failed'     = 'Verification failed. Compressing logs and retrying.'
    'pr_ready'          = 'All checks passed. Pull request is ready for review.'
    'task_complete'     = 'Task complete. All systems nominal.'
    'task_error'        = 'Error encountered. Manual attention required.'
}

function Format-JarvisMessage {
    <#
    .SYNOPSIS
        Formats an event notification message and enforces max_words truncation.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [Alias('Event')]
        [string]$EventName,

        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Message,

        [Parameter()]
        [ValidateRange(1, 200)]
        [int]$MaxWords = 20
    )

    $key = $EventName.Trim().ToLowerInvariant()
    $raw = if (-not [string]::IsNullOrWhiteSpace($Message)) {
        $Message.Trim()
    }
    elseif ($script:DefaultEventMessages.ContainsKey($key)) {
        $script:DefaultEventMessages[$key]
    }
    else {
        "Event triggered: $EventName."
    }

    $collapsed = ($raw -replace '\s+', ' ').Trim()
    $words = $collapsed -split ' '
    if ($words.Count -le $MaxWords) {
        return $collapsed
    }

    return (($words[0..($MaxWords - 1)]) -join ' ') + '...'
}

function Test-JarvisQuietHour {
    <#
    .SYNOPSIS
        Returns $true when the given timestamp falls inside configured quiet_hours (supports overnight spans).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [AllowEmptyCollection()]
        [AllowNull()]
        [string[]]$QuietHours = @(),

        [Parameter()]
        [DateTime]$Now = [DateTime]::Now
    )

    if ($null -eq $QuietHours -or $QuietHours.Count -ne 2) {
        return $false
    }

    try {
        $start = [TimeSpan]::Parse($QuietHours[0])
        $end = [TimeSpan]::Parse($QuietHours[1])
        $current = $Now.TimeOfDay

        if ($start -le $end) {
            return ($current -ge $start -and $current -lt $end)
        }
        # Overnight window (e.g. 23:00 -> 07:00)
        return ($current -ge $start -or $current -lt $end)
    }
    catch {
        return $false
    }
}

function Get-JarvisFfmpegArg {
    <#
    .SYNOPSIS
        Builds ffmpeg audio filter arguments for optional voice post-processing presets.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [string]$InputWav,

        [Parameter(Mandatory)]
        [string]$OutputWav,

        [Parameter()]
        [string]$Preset = 'ultron'
    )

    $key = if ([string]::IsNullOrWhiteSpace($Preset)) { 'none' } else { $Preset.Trim().ToLowerInvariant() }
    switch ($key) {
        'ultron' {
            # Deepen pitch slightly, add subtle robotic flanger + metallic room echo
            $filter = 'asetrate=22050*0.86,aresample=22050,atempo=1.12,flanger=delay=4:depth=2:speed=0.5,aecho=0.8:0.7:45|90:0.25|0.15'
        }
        'jarvis' {
            $filter = 'highpass=f=120,aecho=0.8:0.85:25:0.12'
        }
        default {
            return @()
        }
    }

    return @('-y', '-i', $InputWav, '-af', $filter, $OutputWav)
}

function Get-JarvisTtsBackend {
    <#
    .SYNOPSIS
        Selects the best available TTS backend using tiered fallback:
        piper -> sapi (Windows System.Speech) -> console.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [PSCustomObject]$Config,

        [Parameter()]
        [switch]$Mock,

        [Parameter()]
        [switch]$InQuietHours,

        [Parameter()]
        [object]$HasPiper,

        [Parameter()]
        [object]$HasSapi
    )

    if ($Mock -or $InQuietHours) {
        return 'console'
    }

    if ($null -eq $Config) {
        $Config = Get-OrchConfig
    }

    if (-not $Config.tts.enabled) {
        return 'console'
    }

    $preferred = [string]$Config.tts.backend
    if ($preferred -eq 'console') {
        return 'console'
    }

    $piperAvailable = if ($null -ne $HasPiper) {
        [bool]$HasPiper
    }
    else {
        $piperExe = [string]$Config.tts.piper_exe
        $piperModel = [string]$Config.tts.piper_model
        ($null -ne (Get-Command -Name $piperExe -ErrorAction SilentlyContinue)) -and
        (-not [string]::IsNullOrWhiteSpace($piperModel)) -and
        (Test-Path -Path $piperModel -PathType Leaf)
    }

    $sapiAvailable = if ($null -ne $HasSapi) {
        [bool]$HasSapi
    }
    else {
        [bool]$Config.tts.fallback_to_windows_sapi -and ($IsWindows -or $PSVersionTable.PSVersion.Major -le 5)
    }

    if ($preferred -eq 'piper') {
        if ($piperAvailable) {
            return 'piper'
        }
        if ($sapiAvailable) {
            return 'sapi'
        }
        return 'console'
    }

    if ($preferred -eq 'sapi') {
        if ($sapiAvailable) {
            return 'sapi'
        }
        return 'console'
    }

    return 'console'
}

function Send-JarvisAlert {
    <#
    .SYNOPSIS
        Dispatches a non-blocking JARVIS/Ultron TTS alert via Start-ThreadJob with automatic
        tiered backend fallback (Piper -> System.Speech -> Console).
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [Alias('Event')]
        [string]$EventName,

        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Message,

        [Parameter()]
        [PSCustomObject]$Config,

        [Parameter()]
        [switch]$Mock,

        [Parameter()]
        [switch]$Wait,

        [Parameter()]
        [switch]$ForceConsole,

        [Parameter()]
        [object]$HasPiper,

        [Parameter()]
        [object]$HasSapi
    )

    try {
        if ($null -eq $Config) {
            $Config = Get-OrchConfig
        }

        $maxWords = if ($Config.tts.PSObject.Properties.Name -contains 'max_words') { [int]$Config.tts.max_words } else { 20 }
        $quietHours = if ($Config.tts.PSObject.Properties.Name -contains 'quiet_hours') { @($Config.tts.quiet_hours) } else { @() }
        $formatted = Format-JarvisMessage -EventName $EventName -Message $Message -MaxWords $maxWords
        $inQuiet = Test-JarvisQuietHour -QuietHours $quietHours

        $backend = if ($ForceConsole) {
            'console'
        }
        else {
            Get-JarvisTtsBackend -Config $Config -Mock:$Mock -InQuietHours:$inQuiet -HasPiper $HasPiper -HasSapi $HasSapi
        }

        $preset = if ($Config.tts.PSObject.Properties.Name -contains 'voice_preset') { [string]$Config.tts.voice_preset } else { 'ultron' }
        $piperExe = if ($Config.tts.PSObject.Properties.Name -contains 'piper_exe') { [string]$Config.tts.piper_exe } else { 'piper.exe' }
        $piperModel = if ($Config.tts.PSObject.Properties.Name -contains 'piper_model') { [string]$Config.tts.piper_model } else { '' }
        $ffmpegExe = if ($Config.tts.PSObject.Properties.Name -contains 'ffmpeg_exe') { [string]$Config.tts.ffmpeg_exe } else { 'ffmpeg' }
        $ffmpegArgsPreview = if ($backend -eq 'piper') {
            Get-JarvisFfmpegArg -InputWav 'input.wav' -OutputWav 'output.wav' -Preset $preset
        }
        else {
            @()
        }

        if ($backend -eq 'console') {
            Write-Output "[TTS] $formatted"
            return [PSCustomObject]@{
                Dispatched   = $true
                Event        = $EventName
                Message      = $formatted
                Backend      = 'console'
                Preset       = $preset
                Async        = $false
                InQuietHours = $inQuiet
                FfmpegArgs   = @()
                Job          = $null
                Error        = ''
            }
        }

        $workerBlock = {
            param($SelectedBackend, $Text, $PiperPath, $ModelPath, $FfmpegPath, $VoicePreset)
            try {
                if ($SelectedBackend -eq 'piper') {
                    $rawWav = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("jarvis-{0}.wav" -f [guid]::NewGuid().ToString('N'))
                    $finalWav = $rawWav
                    $Text | & $PiperPath --model $ModelPath --output-file $rawWav | Out-Null

                    if ((Get-Command -Name $FfmpegPath -ErrorAction SilentlyContinue) -and $VoicePreset -and $VoicePreset.ToLowerInvariant() -ne 'none') {
                        $fxWav = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("jarvis-fx-{0}.wav" -f [guid]::NewGuid().ToString('N'))
                        $filter = if ($VoicePreset.ToLowerInvariant() -eq 'ultron') {
                            'asetrate=22050*0.86,aresample=22050,atempo=1.12,flanger=delay=4:depth=2:speed=0.5,aecho=0.8:0.7:45|90:0.25|0.15'
                        }
                        else {
                            'highpass=f=120,aecho=0.8:0.85:25:0.12'
                        }
                        & $FfmpegPath -y -i $rawWav -af $filter $fxWav 2>$null | Out-Null
                        if ($LASTEXITCODE -eq 0 -and (Test-Path -Path $fxWav)) {
                            $finalWav = $fxWav
                        }
                    }

                    if (Test-Path -Path $finalWav) {
                        $player = [System.Media.SoundPlayer]::new($finalWav)
                        $player.PlaySync()
                        $player.Dispose()
                    }
                    Remove-Item -Path $rawWav -Force -ErrorAction SilentlyContinue
                    if ($finalWav -ne $rawWav) {
                        Remove-Item -Path $finalWav -Force -ErrorAction SilentlyContinue
                    }
                    return 'piper'
                }

                if ($SelectedBackend -eq 'sapi') {
                    Add-Type -AssemblyName System.Speech -ErrorAction Stop
                    $synth = [System.Speech.Synthesis.SpeechSynthesizer]::new()
                    $synth.Speak($Text)
                    $synth.Dispose()
                    return 'sapi'
                }
            }
            catch {
                return "error:$($_.Exception.Message)"
            }
            return 'console'
        }

        $job = $null
        $isAsync = $false
        if ($null -ne (Get-Command -Name 'Start-ThreadJob' -ErrorAction SilentlyContinue)) {
            $job = Start-ThreadJob -ScriptBlock $workerBlock -ArgumentList @($backend, $formatted, $piperExe, $piperModel, $ffmpegExe, $preset)
            $isAsync = $true
            if ($Wait) {
                $null = Wait-Job -Job $job
                $null = Receive-Job -Job $job -ErrorAction SilentlyContinue
                Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
                $job = $null
            }
        }
        else {
            # Graceful console fallback when ThreadJob module isn't available (e.g. PS 5.1)
            Write-Output "[TTS] $formatted"
        }

        return [PSCustomObject]@{
            Dispatched   = $true
            Event        = $EventName
            Message      = $formatted
            Backend      = $backend
            Preset       = $preset
            Async        = $isAsync
            InQuietHours = $inQuiet
            FfmpegArgs   = $ffmpegArgsPreview
            Job          = $job
            Error        = ''
        }
    }
    catch {
        # Graceful failure handling: TTS must never crash the orchestrator
        return [PSCustomObject]@{
            Dispatched   = $false
            Event        = $EventName
            Message      = ''
            Backend      = 'console'
            Preset       = ''
            Async        = $false
            InQuietHours = $false
            FfmpegArgs   = @()
            Job          = $null
            Error        = $_.Exception.Message
        }
    }
}
