BeforeAll {
    $script:RepoRoot = Split-Path -Path $PSScriptRoot -Parent
    $script:LauncherPath = Join-Path -Path $script:RepoRoot -ChildPath 'scripts\Start-VortexWeb.ps1'
}

Describe 'Vortex Mission Control Web UI' {
    Context 'Required file layout' {
        It 'includes server, public assets, and launcher script' {
            $requiredFiles = @(
                'web\server.mjs',
                'web\public\index.html',
                'web\public\style.css',
                'web\public\app.js',
                'web\tests\server.test.mjs',
                'scripts\Start-VortexWeb.ps1'
            )

            foreach ($relativePath in $requiredFiles) {
                $fullPath = Join-Path -Path $script:RepoRoot -ChildPath $relativePath
                Test-Path -Path $fullPath -PathType Leaf | Should -BeTrue -Because "$relativePath must exist"
            }
        }
    }

    Context 'Start-VortexWeb.ps1 launcher' {
        It 'parses cleanly with zero syntax errors' {
            $tokens = $null
            $parseErrors = $null
            $null = [System.Management.Automation.Language.Parser]::ParseFile(
                $script:LauncherPath,
                [ref]$tokens,
                [ref]$parseErrors
            )

            $parseErrors | Should -HaveCount 0
        }

        It 'defines -Port (default 8080) and -NoBrowser parameters' {
            $tokens = $null
            $parseErrors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile(
                $script:LauncherPath,
                [ref]$tokens,
                [ref]$parseErrors
            )

            $paramNames = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
            $paramNames | Should -Contain 'Port'
            $paramNames | Should -Contain 'NoBrowser'

            $portParam = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'Port' }
            $portParam.DefaultValue.Value | Should -Be 8080
        }

        It 'binds to 127.0.0.1 in server.mjs' {
            $serverContent = Get-Content -Path (Join-Path -Path $script:RepoRoot -ChildPath 'web\server.mjs') -Raw
            $serverContent | Should -Match "127\.0\.0\.1"
        }
    }
}
