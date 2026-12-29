#Requires -Version 5.1
<#
.SYNOPSIS
    Token estimator, CompressionReport builder, and hard phase budget enforcer.
#>

function Get-OrchTokenEstimate {
    <#
    .SYNOPSIS
        Estimates token count using Ceiling(chars / 3.8).
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Text
    )

    if ([string]::IsNullOrEmpty($Text)) {
        return 0
    }

    return [int][math]::Ceiling($Text.Length / 3.8)
}

function New-OrchCompressionReport {
    <#
    .SYNOPSIS
        Computes a CompressionReport comparing raw vs. slashed token counts.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Pure in-memory report object constructor.')]
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$RawText,

        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$SlashedText
    )

    $rawTokens = Get-OrchTokenEstimate -Text $RawText
    $slashedTokens = Get-OrchTokenEstimate -Text $SlashedText
    $savedTokens = [math]::Max(0, $rawTokens - $slashedTokens)
    $percentSaved = if ($rawTokens -gt 0) {
        [math]::Round((($rawTokens - $slashedTokens) / $rawTokens) * 100.0, 1)
    }
    else {
        0.0
    }

    return [PSCustomObject]@{
        RawTokens     = $rawTokens
        SlashedTokens = $slashedTokens
        TokensSaved   = $savedTokens
        PercentSaved  = $percentSaved
    }
}

function Invoke-OrchBudgetEnforce {
    <#
    .SYNOPSIS
        Enforces a hard token budget on prompt/context text and returns a CompressionReport.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Text,

        [Parameter(Mandatory)]
        [ValidateRange(1, 1000000)]
        [int]$MaxTokens,

        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$RawReferenceText
    )

    $safeText = if ($null -eq $Text) { '' } else { $Text }
    $reference = if (-not [string]::IsNullOrEmpty($RawReferenceText)) { $RawReferenceText } else { $safeText }

    $currentTokens = Get-OrchTokenEstimate -Text $safeText
    $wasTrimmed = $false
    $finalText = $safeText

    if ($currentTokens -gt $MaxTokens) {
        $wasTrimmed = $true
        $marker = "`n... [truncated to fit budget of $MaxTokens tokens]"
        $maxChars = [int][math]::Floor($MaxTokens * 3.8)
        $targetChars = [math]::Max(0, $maxChars - $marker.Length)

        if ($targetChars -eq 0) {
            $finalText = $marker.TrimStart()
        }
        else {
            $slice = $safeText.Substring(0, [math]::Min($targetChars, $safeText.Length))
            $lastNewline = $slice.LastIndexOf("`n")
            if ($lastNewline -gt ($targetChars * 0.5)) {
                $slice = $slice.Substring(0, $lastNewline)
            }
            $finalText = "$slice$marker"
        }
    }

    $report = New-OrchCompressionReport -RawText $reference -SlashedText $finalText

    return [PSCustomObject]@{
        Text       = $finalText
        WasTrimmed = $wasTrimmed
        MaxTokens  = $MaxTokens
        Report     = $report
    }
}
