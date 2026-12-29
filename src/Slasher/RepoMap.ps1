#Requires -Version 5.1
<#
.SYNOPSIS
    Token-efficient AST/regex repository symbol skeleton extractor.
.DESCRIPTION
    Walks a repository respecting exclude_globs. Uses native PowerShell AST
    parsing for .ps1/.psm1 files and lightweight regex extraction for .py, .js, .ts, .cs.
#>

$script:DefaultExcludeGlobs = @('.git/*', 'node_modules/*', '.runs/*', '*.lock', 'dist/*')
$script:DefaultExtensions = @('.ps1', '.psm1', '.py', '.js', '.ts', '.jsx', '.tsx', '.cs')

function Test-OrchPathExcluded {
    <#
    .SYNOPSIS
        Returns $true if a normalized relative path matches any exclude glob.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$RelativePath,

        [Parameter()]
        [string[]]$ExcludeGlobs = $script:DefaultExcludeGlobs
    )

    $normalized = $RelativePath.Replace('\', '/').TrimStart('./')
    $fileName = [System.IO.Path]::GetFileName($normalized)

    foreach ($glob in $ExcludeGlobs) {
        if ([string]::IsNullOrWhiteSpace($glob)) {
            continue
        }
        $pattern = $glob.Replace('\', '/').TrimStart('./')
        $wildcard = $pattern.Replace('**/', '*')
        if ($normalized -like $pattern -or $normalized -like $wildcard -or $fileName -like $pattern) {
            return $true
        }
        # Handle directory prefix globs like ".git/*" for nested paths
        if ($pattern.EndsWith('/*')) {
            $prefix = $pattern.Substring(0, $pattern.Length - 2)
            if ($normalized -eq $prefix -or $normalized.StartsWith("$prefix/") -or $normalized -like "*/$prefix/*") {
                return $true
            }
        }
    }

    return $false
}

function Get-OrchPowerShellSymbol {
    <#
    .SYNOPSIS
        Extracts class and function signatures from a PowerShell file using the native AST parser.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [string]$FilePath
    )

    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($FilePath, [ref]$tokens, [ref]$parseErrors)
    $symbols = [System.Collections.Generic.List[string]]::new()

    if ($null -eq $ast) {
        return @()
    }

    # Extract classes and their method signatures
    $typeDefs = $ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.TypeDefinitionAst]
        }, $true)

    foreach ($typeDef in $typeDefs) {
        $base = ''
        if ($typeDef.BaseTypes -and $typeDef.BaseTypes.Count -gt 0) {
            $baseNames = $typeDef.BaseTypes | ForEach-Object { $_.TypeName.FullName }
            $base = " : $($baseNames -join ', ')"
        }
        $symbols.Add("class $($typeDef.Name)$base")

        foreach ($member in $typeDef.Members) {
            if ($member -is [System.Management.Automation.Language.FunctionMemberAst]) {
                $params = @($member.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
                $symbols.Add("  method $($member.Name)($($params -join ', '))")
            }
        }
    }

    # Extract top-level / non-member functions
    $funcDefs = $ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
            $node.Parent -isnot [System.Management.Automation.Language.FunctionMemberAst]
        }, $true)

    foreach ($func in $funcDefs) {
        $paramNames = [System.Collections.Generic.List[string]]::new()
        if ($null -ne $func.Parameters) {
            foreach ($p in $func.Parameters) {
                $paramNames.Add($p.Name.VariablePath.UserPath)
            }
        }
        elseif ($null -ne $func.Body -and $null -ne $func.Body.ParamBlock) {
            foreach ($p in $func.Body.ParamBlock.Parameters) {
                $paramNames.Add($p.Name.VariablePath.UserPath)
            }
        }
        $symbols.Add("fn $($func.Name)($($paramNames -join ', '))")
    }

    return $symbols.ToArray()
}

function Get-OrchRegexSymbol {
    <#
    .SYNOPSIS
        Extracts lightweight class/function/method signatures for non-PowerShell source files.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [string]$FilePath
    )

    $ext = [System.IO.Path]::GetExtension($FilePath).ToLowerInvariant()
    $lines = Get-Content -Path $FilePath -Encoding UTF8 -ErrorAction SilentlyContinue
    if ($null -eq $lines) {
        return @()
    }

    $symbols = [System.Collections.Generic.List[string]]::new()

    switch ($ext) {
        '.py' {
            foreach ($line in $lines) {
                if ($line -match '^\s*(class\s+[A-Za-z_]\w*(?:\([^)]*\))?)\s*:') {
                    $symbols.Add($Matches[1].Trim())
                }
                elseif ($line -match '^\s*((?:async\s+)?def\s+[A-Za-z_]\w*\s*\([^)]*\))') {
                    $symbols.Add($Matches[1].Trim())
                }
            }
        }
        { $_ -in @('.js', '.ts', '.jsx', '.tsx') } {
            foreach ($line in $lines) {
                if ($line -match '^\s*(?:export\s+)?((?:default\s+)?(?:class|interface)\s+[A-Za-z_]\w*)') {
                    $symbols.Add($Matches[1].Trim())
                }
                elseif ($line -match '^\s*(?:export\s+)?((?:async\s+)?function\s+[A-Za-z_]\w*\s*\([^)]*\))') {
                    $symbols.Add($Matches[1].Trim())
                }
                elseif ($line -match '^\s*(?:export\s+)?const\s+([A-Za-z_]\w*)\s*=\s*(?:async\s*)?\(([^)]*)\)\s*=>') {
                    $symbols.Add("fn $($Matches[1])($($Matches[2].Trim()))")
                }
            }
        }
        '.cs' {
            foreach ($line in $lines) {
                if ($line -match '^\s*(?:public|private|protected|internal)?\s*(?:static|abstract|sealed|partial)?\s*((?:class|interface|struct|record)\s+[A-Za-z_]\w*)') {
                    $symbols.Add($Matches[1].Trim())
                }
                elseif ($line -match '^\s*(?:public|private|protected|internal)\s+(?:static\s+|async\s+|virtual\s+|override\s+)*[A-Za-z0-9_<>\[\],\s]+\s+([A-Za-z_]\w*\s*\([^)]*\))\s*(?:\{|=>|$)') {
                    $symbols.Add("method $($Matches[1].Trim())")
                }
            }
        }
        default { }
    }

    return $symbols.ToArray()
}

function Get-OrchRepoMap {
    <#
    .SYNOPSIS
        Builds a compact AST/regex symbol map for a repository, respecting exclude_globs.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [string]$RootPath = (Get-Location).Path,

        [Parameter()]
        [string[]]$ExcludeGlobs = $script:DefaultExcludeGlobs,

        [Parameter()]
        [string[]]$Extensions = $script:DefaultExtensions
    )

    if (-not (Test-Path -Path $RootPath -PathType Container)) {
        throw [System.IO.DirectoryNotFoundException]::new("Repository path not found: '$RootPath'.")
    }

    $resolvedRoot = (Resolve-Path -Path $RootPath).Path.TrimEnd('\', '/')
    $extSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($ext in $Extensions) {
        $null = $extSet.Add($ext.ToLowerInvariant())
    }

    $outputLines = [System.Collections.Generic.List[string]]::new()
    $files = Get-ChildItem -Path $resolvedRoot -Recurse -File -ErrorAction SilentlyContinue | Sort-Object -Property FullName

    foreach ($file in $files) {
        $ext = $file.Extension.ToLowerInvariant()
        if (-not $extSet.Contains($ext)) {
            continue
        }

        $relative = $file.FullName.Substring($resolvedRoot.Length).TrimStart('\', '/').Replace('\', '/')
        if (Test-OrchPathExcluded -RelativePath $relative -ExcludeGlobs $ExcludeGlobs) {
            continue
        }

        $symbols = @(
            if ($ext -in @('.ps1', '.psm1')) {
                Get-OrchPowerShellSymbol -FilePath $file.FullName
            }
            else {
                Get-OrchRegexSymbol -FilePath $file.FullName
            }
        )

        if ($symbols.Count -eq 0) {
            continue
        }

        $outputLines.Add("${relative}:")
        foreach ($sym in $symbols) {
            $outputLines.Add("  $sym")
        }
    }

    return ($outputLines -join "`n")
}
