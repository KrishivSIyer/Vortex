BeforeAll {
    $projectRoot = Split-Path -Path $PSScriptRoot -Parent
    $manifestPath = Join-Path -Path $projectRoot -ChildPath 'src\JarvisOps.psd1'
    Import-Module -Name $manifestPath -Force
    $script:Config = Get-OrchConfig -Path (Join-Path -Path $projectRoot -ChildPath 'orchestrator.json')
}

Describe 'Phase 7 Event Message Formatting & Quiet Hours' {
    It 'returns default messages for all required workflow event hooks' -TestCases @(
        @{ EventName = 'plan_ready'; Expected = 'Plan ready' }
        @{ EventName = 'safety_downgrade'; Expected = 'Warning' }
        @{ EventName = 'verify_failed'; Expected = 'Verification failed' }
        @{ EventName = 'pr_ready'; Expected = 'Pull request' }
        @{ EventName = 'task_error'; Expected = 'Error' }
        @{ EventName = 'TASK_STARTED'; Expected = 'JARVIS Ops' }
    ) {
        param($EventName, $Expected)
        $msg = Format-JarvisMessage -Event $EventName -MaxWords 20
        $msg | Should -Match $Expected
    }

    It 'truncates overly long messages to max_words with ellipsis' {
        $long = (1..30 | ForEach-Object { "word$_" }) -join ' '
        $msg = Format-JarvisMessage -Event 'task_error' -Message $long -MaxWords 10
        $msg | Should -Match '\.\.\.$'
        ($msg.TrimEnd('.') -split ' ').Count | Should -Be 10
    }

    It 'detects overnight quiet_hours spans correctly' {
        Test-JarvisQuietHour -QuietHours @('23:00', '07:00') -Now ([DateTime]'2026-12-29 23:30:00') | Should -BeTrue
        Test-JarvisQuietHour -QuietHours @('23:00', '07:00') -Now ([DateTime]'2026-12-29 06:15:00') | Should -BeTrue
        Test-JarvisQuietHour -QuietHours @('23:00', '07:00') -Now ([DateTime]'2026-12-29 14:00:00') | Should -BeFalse
        Test-JarvisQuietHour -QuietHours @() -Now ([DateTime]'2026-12-29 02:00:00') | Should -BeFalse
    }
}

Describe 'Phase 7 Tiered Backend Fallback & Ultron FFmpeg Preset' {
    It 'loads ultron voice preset from orchestrator.json' {
        $script:Config.tts.voice_preset | Should -Be 'ultron'
    }

    It 'selects piper when available, falls back to sapi, then console' {
        Get-JarvisTtsBackend -Config $script:Config -HasPiper $true -HasSapi $true | Should -Be 'piper'
        Get-JarvisTtsBackend -Config $script:Config -HasPiper $false -HasSapi $true | Should -Be 'sapi'
        Get-JarvisTtsBackend -Config $script:Config -HasPiper $false -HasSapi $false | Should -Be 'console'
    }

    It 'forces console fallback when mock, quiet hours, or disabled' {
        Get-JarvisTtsBackend -Config $script:Config -Mock -HasPiper $true -HasSapi $true | Should -Be 'console'
        Get-JarvisTtsBackend -Config $script:Config -InQuietHours -HasPiper $true -HasSapi $true | Should -Be 'console'

        $disabledCfg = Get-OrchConfig -Path (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'orchestrator.json')
        $disabledCfg.tts.enabled = $false
        Get-JarvisTtsBackend -Config $disabledCfg -HasPiper $true -HasSapi $true | Should -Be 'console'
    }

    It 'builds ffmpeg filter arguments for the ultron preset and returns empty for none' {
        $ultronArgs = Get-JarvisFfmpegArg -InputWav 'in.wav' -OutputWav 'out.wav' -Preset 'ultron'
        $joined = $ultronArgs -join ' '
        $joined | Should -Match '-af'
        $joined | Should -Match 'asetrate'
        $joined | Should -Match 'flanger'
        $joined | Should -Match 'aecho'
        $ultronArgs[-1] | Should -Be 'out.wav'

        $noneArgs = @(Get-JarvisFfmpegArg -InputWav 'in.wav' -OutputWav 'out.wav' -Preset 'none')
        $noneArgs.Count | Should -Be 0
    }
}

Describe 'Phase 7 Send-JarvisAlert Non-Blocking Dispatch' {
    It 'dispatches mock alerts to console without blocking or throwing' {
        $res = Send-JarvisAlert -Event 'plan_ready' -Message 'Plan ready for task 14.' -Config $script:Config -Mock
        $res.Dispatched | Should -BeTrue
        $res.Backend | Should -Be 'console'
        $res.Message | Should -Be 'Plan ready for task 14.'
        $res.Error | Should -Be ''
    }

    It 'handles ForceConsole cleanly across all event hooks' {
        $res = Send-JarvisAlert -Event 'safety_downgrade' -Config $script:Config -ForceConsole
        $res.Dispatched | Should -BeTrue
        $res.Backend | Should -Be 'console'
        $res.Message | Should -Match 'sensitive scope'
    }
}
