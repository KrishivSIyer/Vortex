BeforeAll {
    $projectRoot = Split-Path -Path $PSScriptRoot -Parent
    $manifestPath = Join-Path -Path $projectRoot -ChildPath 'src\JarvisOps.psd1'
    Import-Module -Name $manifestPath -Force
    $script:ProjectRoot = $projectRoot
}

Describe 'Phase 4 RepoMap (Native PowerShell AST & Regex Fallback)' {
    It 'extracts PowerShell classes, methods, and functions while respecting exclude_globs' {
        $sampleRoot = Join-Path -Path $TestDrive -ChildPath 'sample-repo'
        $null = New-Item -Path (Join-Path -Path $sampleRoot -ChildPath 'src') -ItemType Directory -Force
        $null = New-Item -Path (Join-Path -Path $sampleRoot -ChildPath 'node_modules\pkg') -ItemType Directory -Force
        $null = New-Item -Path (Join-Path -Path $sampleRoot -ChildPath '.runs\task-1') -ItemType Directory -Force

        @'
class TaskRunner {
    [string]$Name
    [string] Run([string]$TaskId, [string]$Mode) {
        return "$TaskId:$Mode"
    }
}

function Invoke-SamplePipeline {
    param(
        [string]$TaskId,
        [int]$MaxRetries = 3
    )
    Write-Output "Running $TaskId"
    return $MaxRetries
}
'@ | Set-Content -Path (Join-Path -Path $sampleRoot -ChildPath 'src\Pipeline.ps1') -Encoding UTF8

        'function Should-BeExcluded { param([string]$X) return $X }' |
            Set-Content -Path (Join-Path -Path $sampleRoot -ChildPath 'node_modules\pkg\skip.ps1') -Encoding UTF8
        'function Also-Excluded { return 1 }' |
            Set-Content -Path (Join-Path -Path $sampleRoot -ChildPath '.runs\task-1\temp.ps1') -Encoding UTF8

        $map = Get-OrchRepoMap -RootPath $sampleRoot -ExcludeGlobs @('node_modules/*', '.runs/*')
        $map | Should -Match 'src/Pipeline\.ps1:'
        $map | Should -Match 'class TaskRunner'
        $map | Should -Match 'method Run\(TaskId, Mode\)'
        $map | Should -Match 'fn Invoke-SamplePipeline\(TaskId, MaxRetries\)'
        $map | Should -Not -Match 'Should-BeExcluded'
        $map | Should -Not -Match 'Also-Excluded'
    }

    It 'extracts regex symbols for Python, TypeScript, and C# files' {
        $multiRoot = Join-Path -Path $TestDrive -ChildPath 'multi-lang'
        $null = New-Item -Path $multiRoot -ItemType Directory -Force

        "class Worker:`n    def execute(self, task_id):`n        return task_id" |
            Set-Content -Path (Join-Path -Path $multiRoot -ChildPath 'worker.py') -Encoding UTF8
        "export interface Config { mode: string }`nexport function runTask(id: string) { return id; }`nexport const helper = (a: number) => a + 1;" |
            Set-Content -Path (Join-Path -Path $multiRoot -ChildPath 'index.ts') -Encoding UTF8
        "public class Engine {`n    public string Start(string id) { return id; }`n}" |
            Set-Content -Path (Join-Path -Path $multiRoot -ChildPath 'Engine.cs') -Encoding UTF8

        $map = Get-OrchRepoMap -RootPath $multiRoot
        $map | Should -Match 'worker\.py:'
        $map | Should -Match 'class Worker'
        $map | Should -Match 'def execute\(self, task_id\)'
        $map | Should -Match 'index\.ts:'
        $map | Should -Match 'interface Config'
        $map | Should -Match 'function runTask\(id: string\)'
        $map | Should -Match 'fn helper\(a: number\)'
        $map | Should -Match 'Engine\.cs:'
        $map | Should -Match 'class Engine'
        $map | Should -Match 'method Start\(string id\)'
    }

    It 'achieves at least 60% token reduction on the repository src/ folder' {
        $srcDir = Join-Path -Path $script:ProjectRoot -ChildPath 'src'
        $rawSource = (Get-ChildItem -Path $srcDir -Recurse -File -Include '*.ps1', '*.psm1' |
            ForEach-Object { Get-Content -Path $_.FullName -Raw -Encoding UTF8 }) -join "`n"

        $repoMap = Get-OrchRepoMap -RootPath $srcDir
        $report = New-OrchCompressionReport -RawText $rawSource -SlashedText $repoMap

        $report.RawTokens | Should -BeGreaterThan 0
        $report.SlashedTokens | Should -BeLessThan $report.RawTokens
        $report.PercentSaved | Should -BeGreaterOrEqual 60.0
    }
}

Describe 'Phase 4 LogTrim (ANSI Strip, Dedupe & Line Cap)' {
    It 'strips ANSI codes, drops passing lines, deduplicates frames, caps lines, and saves 60%+ tokens' {
        $esc = [char]27
        $lines = [System.Collections.Generic.List[string]]::new()
        $lines.Add("${esc}[31mERROR: Test suite failed${esc}[0m")

        for ($i = 1; $i -le 45; $i++) {
            $lines.Add("${esc}[32m  [+] passes sample assertion number $i successfully 12ms${esc}[0m")
        }
        for ($j = 1; $j -le 20; $j++) {
            $lines.Add('    at Invoke-Widget, C:\repo\src\Widget.ps1:42')
        }
        for ($k = 1; $k -le 25; $k++) {
            $lines.Add("  [info] verbose diagnostic line $k from build runner output stream")
        }
        $lines.Add("${esc}[31m  Expected 42, but got 99.${esc}[0m")

        $rawLog = $lines -join "`n"
        $trimmed = Invoke-OrchLogTrim -LogText $rawLog -MaxLogLines 20
        $trimmedLines = $trimmed -split '\r?\n'

        $trimmed | Should -Not -Match '\x1B\['
        $trimmed | Should -Not -Match '\[\+\]'
        $trimmed | Should -Match '\[x20\]'
        $trimmed | Should -Match 'Expected 42, but got 99\.'
        $trimmedLines.Count | Should -BeLessOrEqual 20

        $report = New-OrchCompressionReport -RawText $rawLog -SlashedText $trimmed
        $report.PercentSaved | Should -BeGreaterOrEqual 60.0
    }
}

Describe 'Phase 4 Budget Enforcer (Budget.ps1)' {
    It 'estimates tokens using Ceiling(chars / 3.8)' {
        Get-OrchTokenEstimate -Text '' | Should -Be 0
        Get-OrchTokenEstimate -Text ('a' * 38) | Should -Be 10
        Get-OrchTokenEstimate -Text ('a' * 39) | Should -Be 11
    }

    It 'enforces hard max token budget and returns CompressionReport' {
        $hugeText = ((1..200) | ForEach-Object { "Line $_ with sample context payload for token budget enforcement." }) -join "`n"
        $result = Invoke-OrchBudgetEnforce -Text $hugeText -MaxTokens 120

        $result.WasTrimmed | Should -BeTrue
        $result.Text | Should -Match 'truncated to fit budget of 120 tokens'
        $result.Report.SlashedTokens | Should -BeLessOrEqual 120
        $result.Report.PercentSaved | Should -BeGreaterOrEqual 60.0
    }

    It 'leaves text untouched when within max_plan_tokens budget' {
        $cfg = Get-OrchConfig -Path (Join-Path -Path $script:ProjectRoot -ChildPath 'orchestrator.json')
        $shortText = 'Compact plan summary.'
        $result = Invoke-OrchBudgetEnforce -Text $shortText -MaxTokens $cfg.token_slasher.max_plan_tokens

        $result.WasTrimmed | Should -BeFalse
        $result.Text | Should -Be $shortText
        $result.Report.PercentSaved | Should -Be 0.0
    }
}
