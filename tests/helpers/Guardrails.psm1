#Requires -Version 5.1
<#
.SYNOPSIS
    Static guardrail helpers for the repository tests.

.DESCRIPTION
    Used by ReadOnly.Tests.ps1, NoEmDash.Tests.ps1, and Compatibility.Tests.ps1.
    Every check works on parsed source text or raw file bytes. Nothing in this
    module runs the code it scans, and nothing here connects to a tenant.

    All names that the read-only scan treats as special (for example the Graph
    request cmdlet) come from tests\allowlist.json, so this file holds no
    literal that the scan itself would flag.
#>

Set-StrictMode -Version 2.0

function Get-ViolationRecord {
    <#
    .SYNOPSIS
        Builds one violation record.
    .PARAMETER File
        Repo-relative path, forward slashes.
    .PARAMETER Line
        Line number in the file.
    .PARAMETER Rule
        Short rule ID, for example VerbNotAllowed.
    .PARAMETER Target
        The command, string, or member that triggered the rule.
    .PARAMETER Message
        Plain explanation of the problem and the fix.
    .OUTPUTS
        PSCustomObject.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$File,
        [Parameter(Mandatory = $true)][int]$Line,
        [Parameter(Mandatory = $true)][string]$Rule,
        [AllowEmptyString()][string]$Target = '',
        [Parameter(Mandatory = $true)][string]$Message
    )
    [pscustomobject]@{
        File    = $File
        Line    = $Line
        Rule    = $Rule
        Target  = $Target
        Message = $Message
    }
}

function Get-RepoFile {
    <#
    .SYNOPSIS
        Lists repository files that are tracked, or would be tracked, by git.
    .DESCRIPTION
        Uses git ls-files (tracked files plus untracked files that .gitignore does not
        exclude) when git is installed and the root is a work tree. Otherwise walks the
        folder and skips .git, Output, and Imports.
    .PARAMETER Root
        Repository root folder.
    .PARAMETER Extension
        Optional extensions to keep, for example '.ps1', '.psm1'.
    .OUTPUTS
        PSCustomObject with FullName and RelativePath (forward slashes).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [string[]]$Extension
    )

    $rootFull = (Resolve-Path -LiteralPath $Root).ProviderPath.TrimEnd('\', '/')
    $relativePaths = $null

    $git = Get-Command -Name git -CommandType Application -ErrorAction SilentlyContinue
    if ($git) {
        try {
            $listing = & git -C $rootFull -c core.quotepath=off ls-files --cached --others --exclude-standard 2>$null
            if ($LASTEXITCODE -eq 0) {
                $relativePaths = @($listing | Where-Object { $_ })
            }
        }
        catch {
            $relativePaths = $null
        }
    }

    if ($null -eq $relativePaths) {
        $skip = @('.git', 'Output', 'Imports')
        $relativePaths = @(
            Get-ChildItem -LiteralPath $rootFull -Recurse -File -Force -ErrorAction SilentlyContinue |
                ForEach-Object { $_.FullName.Substring($rootFull.Length).TrimStart('\', '/') -replace '\\', '/' } |
                Where-Object {
                    $segments = $_ -split '/'
                    -not (@($segments | Where-Object { $skip -contains $_ }).Count)
                }
        )
    }

    foreach ($relative in ($relativePaths | Sort-Object -Unique)) {
        $full = Join-Path -Path $rootFull -ChildPath $relative
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
        if ($Extension) {
            $ext = [System.IO.Path]::GetExtension($relative)
            if (-not ($Extension -contains $ext)) { continue }
        }
        [pscustomobject]@{
            FullName     = $full
            RelativePath = ($relative -replace '\\', '/')
        }
    }
}

function Get-ReadOnlyAllowlist {
    <#
    .SYNOPSIS
        Loads tests\allowlist.json into lookup tables for Get-ReadOnlyViolation.
    .PARAMETER Path
        Path to allowlist.json.
    .OUTPUTS
        PSCustomObject with the lookup tables and the raw data.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )

    $data = [System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $Path).ProviderPath) | ConvertFrom-Json

    $constrained = @{}
    foreach ($entry in @($data.constrainedCommands)) {
        $constrained[$entry.name.ToLowerInvariant()] = $entry
    }

    $verbAlternation = (@($data.stringChecks.writeVerbs) | ForEach-Object { [regex]::Escape($_) }) -join '|'
    $prefixAlternation = (@($data.stringChecks.tenantNounPrefixes) | ForEach-Object { [regex]::Escape($_) }) -join '|'

    [pscustomobject]@{
        Raw                 = $data
        TenantVerbs         = @(@($data.tenantVerbs) | ForEach-Object { $_.verb })
        LocalCommands       = @(@($data.localCommands) | ForEach-Object { $_.name })
        LocalPatterns       = @(@($data.localPatterns) | ForEach-Object { $_.pattern })
        RepoFunctions       = @(@($data.repoFunctions) | ForEach-Object { $_.name })
        Constrained         = $constrained
        DynamicInvocations  = @($data.dynamicInvocations)
        DeniedCommands      = @(@($data.deniedCommands) | ForEach-Object { $_.name })
        DeniedMethods       = @(@($data.deniedMethods) | ForEach-Object { $_.name })
        DeniedTypeFactories = @(@($data.deniedTypeFactories) | ForEach-Object { $_.type })
        TestPathPrefix      = [string]$data.testOnly.pathPrefix
        TestCommands        = @(@($data.testOnly.commands) | ForEach-Object { $_.name })
        TenantWriteRegex    = '(?i)\b(' + $verbAlternation + ')-(' + $prefixAlternation + ')\w*'
        WriteScopeRegex     = [string]$data.stringChecks.writeScopePattern
    }
}

function Get-ParameterUse {
    <#
    .SYNOPSIS
        Finds every use of a named parameter in a command, including abbreviations.
    .DESCRIPTION
        Matches -Name, -Name:value, and any shorter prefix of Name (PowerShell accepts
        unambiguous abbreviations). Returns the literal value when the argument is a
        string constant or an expandable string, otherwise Value is null.
    .PARAMETER CommandAst
        The command to inspect.
    .PARAMETER Name
        Full parameter name.
    .OUTPUTS
        PSCustomObject with ParameterName, IsExact, Value, and ValueText.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$CommandAst,
        [Parameter(Mandatory = $true)][string]$Name
    )

    $elements = $CommandAst.CommandElements
    for ($i = 1; $i -lt $elements.Count; $i++) {
        $element = $elements[$i]
        if (-not ($element -is [System.Management.Automation.Language.CommandParameterAst])) { continue }
        $parameterName = $element.ParameterName
        if ([string]::IsNullOrEmpty($parameterName)) { continue }
        if (-not $Name.StartsWith($parameterName, [System.StringComparison]::OrdinalIgnoreCase)) { continue }

        $valueAst = $element.Argument
        if ($null -eq $valueAst -and ($i + 1) -lt $elements.Count) {
            $next = $elements[$i + 1]
            if (-not ($next -is [System.Management.Automation.Language.CommandParameterAst])) {
                $valueAst = $next
            }
        }

        $value = $null
        $valueText = ''
        if ($null -ne $valueAst) {
            $valueText = $valueAst.Extent.Text
            if ($valueAst -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                $value = $valueAst.Value
            }
            elseif ($valueAst -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) {
                $value = $valueAst.Value
            }
        }

        [pscustomobject]@{
            ParameterName = $parameterName
            IsExact       = ($parameterName.Length -eq $Name.Length)
            Value         = $value
            ValueText     = $valueText
        }
    }
}

function Get-ConstraintViolation {
    <#
    .SYNOPSIS
        Applies one constrainedCommands entry to a command.
    .PARAMETER CommandAst
        The command to check.
    .PARAMETER Constraint
        The allowlist entry.
    .PARAMETER RelativePath
        Repo-relative path for the report.
    .OUTPUTS
        Violation records.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$CommandAst,
        [Parameter(Mandatory = $true)]$Constraint,
        [Parameter(Mandatory = $true)][string]$RelativePath
    )

    $line = $CommandAst.Extent.StartLineNumber
    $commandName = $Constraint.name

    if ($Constraint.PSObject.Properties['requiredParameters']) {
        foreach ($required in @($Constraint.requiredParameters)) {
            $uses = @(Get-ParameterUse -CommandAst $CommandAst -Name $required.name)
            if ($uses.Count -eq 0) {
                Get-ViolationRecord -File $RelativePath -Line $line -Rule 'ConstrainedParameter' -Target $commandName `
                    -Message ("{0} must pass -{1} as a literal matching '{2}'. Splatting or omitting it is not allowed." -f $commandName, $required.name, $required.allowedValuePattern)
                continue
            }
            if ($uses.Count -gt 1) {
                Get-ViolationRecord -File $RelativePath -Line $line -Rule 'ConstrainedParameter' -Target $commandName `
                    -Message ("{0} passes -{1} more than once." -f $commandName, $required.name)
            }
            foreach ($use in $uses) {
                if (-not $use.IsExact) {
                    Get-ViolationRecord -File $RelativePath -Line $line -Rule 'ConstrainedParameter' -Target $commandName `
                        -Message ("{0} abbreviates -{1} as -{2}. Spell the parameter in full." -f $commandName, $required.name, $use.ParameterName)
                }
                if ($null -eq $use.Value) {
                    Get-ViolationRecord -File $RelativePath -Line $line -Rule 'ConstrainedParameter' -Target $commandName `
                        -Message ("{0} -{1} must be a literal string, not '{2}'." -f $commandName, $required.name, $use.ValueText)
                }
                elseif ($use.Value -notmatch $required.allowedValuePattern) {
                    Get-ViolationRecord -File $RelativePath -Line $line -Rule 'ConstrainedParameter' -Target $commandName `
                        -Message ("{0} -{1} '{2}' does not match the allowed pattern '{3}'." -f $commandName, $required.name, $use.Value, $required.allowedValuePattern)
                }
            }
        }
    }

    if ($Constraint.PSObject.Properties['forbiddenParameters']) {
        foreach ($element in @($CommandAst.CommandElements | Select-Object -Skip 1)) {
            if (($element -is [System.Management.Automation.Language.VariableExpressionAst]) -and $element.Splatted) {
                Get-ViolationRecord -File $RelativePath -Line $line -Rule 'ForbiddenParameter' -Target $commandName `
                    -Message ("{0} must not be splatted ({1}): splatting hides which parameters are passed. Write each parameter out." -f $commandName, $element.Extent.Text)
            }
        }
        foreach ($forbidden in @($Constraint.forbiddenParameters)) {
            foreach ($use in @(Get-ParameterUse -CommandAst $CommandAst -Name $forbidden)) {
                Get-ViolationRecord -File $RelativePath -Line $line -Rule 'ForbiddenParameter' -Target $commandName `
                    -Message ("{0} must not use -{1} (found -{2})." -f $commandName, $forbidden, $use.ParameterName)
            }
        }
    }

    if ($Constraint.PSObject.Properties['forbiddenArgumentPattern']) {
        $elements = $CommandAst.CommandElements
        $argumentText = ''
        if ($elements.Count -gt 1) {
            $argumentText = (@($elements | Select-Object -Skip 1) | ForEach-Object { $_.Extent.Text }) -join ' '
        }
        if ($argumentText -match $Constraint.forbiddenArgumentPattern) {
            Get-ViolationRecord -File $RelativePath -Line $line -Rule 'ForbiddenArgument' -Target $commandName `
                -Message ("{0} arguments match the forbidden pattern (for example -Command or -EncodedCommand). Use -File." -f $commandName)
        }
    }
}

function Get-CommandViolation {
    <#
    .SYNOPSIS
        Checks one command against the read-only allowlist.
    .PARAMETER CommandAst
        The command to check.
    .PARAMETER RelativePath
        Repo-relative path, forward slashes.
    .PARAMETER IsTestFile
        True when the file is under the test-only path prefix.
    .PARAMETER Allowlist
        Output of Get-ReadOnlyAllowlist.
    .OUTPUTS
        Violation records.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$CommandAst,
        [Parameter(Mandatory = $true)][string]$RelativePath,
        [Parameter(Mandatory = $true)][bool]$IsTestFile,
        [Parameter(Mandatory = $true)]$Allowlist
    )

    $line = $CommandAst.Extent.StartLineNumber
    $name = $CommandAst.GetCommandName()
    $first = $CommandAst.CommandElements[0]

    if ([string]::IsNullOrEmpty($name)) {
        if ($first -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) {
            # & { ... } with a literal block. The block's contents are scanned like any other code.
            return
        }
        if ($first -is [System.Management.Automation.Language.ExpandableStringExpressionAst] -and $first.Value -match '(?i)\.ps1$') {
            # Dot-sourcing or calling a repo script by path. That script is scanned on its own.
            return
        }
        if ($first -is [System.Management.Automation.Language.VariableExpressionAst]) {
            $variableName = $first.VariablePath.UserPath
            $approved = @($Allowlist.DynamicInvocations | Where-Object {
                    ($_.file -eq $RelativePath) -and ($_.variable -eq $variableName)
                })
            if ($approved.Count -gt 0) { return }
        }
        Get-ViolationRecord -File $RelativePath -Line $line -Rule 'DynamicInvocation' -Target $first.Extent.Text `
            -Message 'Command name is computed at run time, so it cannot be checked. Call the cmdlet by name, or add a reviewed dynamicInvocations entry.'
        return
    }

    if ($name -match '(?i)\.ps1$') {
        # Calling a repo script by literal path. That script is scanned on its own.
        return
    }

    $leaf = $name
    if ($leaf.Contains('\')) {
        $leaf = $leaf.Substring($leaf.LastIndexOf('\') + 1)
    }

    if ($Allowlist.DeniedCommands -contains $leaf) {
        Get-ViolationRecord -File $RelativePath -Line $line -Rule 'DeniedCommand' -Target $leaf `
            -Message ("{0} is never allowed in this repo." -f $leaf)
        return
    }

    $allowed = $false
    if ($leaf -match '^[A-Za-z]+-[A-Za-z0-9]') {
        $verb = $leaf.Substring(0, $leaf.IndexOf('-'))
        if ($Allowlist.TenantVerbs -contains $verb) { $allowed = $true }
        elseif ($Allowlist.LocalCommands -contains $leaf) { $allowed = $true }
        elseif (@($Allowlist.LocalPatterns | Where-Object { $leaf -like $_ }).Count -gt 0) { $allowed = $true }
        elseif ($Allowlist.RepoFunctions -contains $leaf) { $allowed = $true }
        elseif ($IsTestFile -and ($Allowlist.TestCommands -contains $leaf)) { $allowed = $true }
        elseif ($Allowlist.Constrained.ContainsKey($leaf.ToLowerInvariant())) { $allowed = $true }

        if (-not $allowed) {
            Get-ViolationRecord -File $RelativePath -Line $line -Rule 'VerbNotAllowed' -Target $leaf `
                -Message ("{0} uses the verb '{1}', which is not on the read-only allowlist." -f $leaf, $verb)
            return
        }
    }
    else {
        if ($IsTestFile -and ($Allowlist.TestCommands -contains $leaf)) {
            $allowed = $true
        }
        if (-not $allowed) {
            Get-ViolationRecord -File $RelativePath -Line $line -Rule 'AliasOrNative' -Target $leaf `
                -Message ("'{0}' is an alias or a native command. Use the full cmdlet name." -f $leaf)
            return
        }
    }

    $key = $leaf.ToLowerInvariant()
    if ($Allowlist.Constrained.ContainsKey($key)) {
        Get-ConstraintViolation -CommandAst $CommandAst -Constraint $Allowlist.Constrained[$key] -RelativePath $RelativePath
    }
}

function Get-ReadOnlyViolation {
    <#
    .SYNOPSIS
        Scans PowerShell source text for anything that could change tenant state.
    .DESCRIPTION
        Parses the text with the PowerShell parser (it never runs it) and checks:
        every command against the allowlist, the parameter constraints, dynamic
        invocation, denied .NET methods and script block factories, and every
        string literal for write cmdlet names and write Graph scopes.
    .PARAMETER ScriptText
        The source text.
    .PARAMETER RelativePath
        Repo-relative path, used for scoping (tests/) and for the report.
    .PARAMETER Allowlist
        Output of Get-ReadOnlyAllowlist.
    .OUTPUTS
        Violation records. No output means the text is clean.
    .EXAMPLE
        $allow = Get-ReadOnlyAllowlist -Path .\tests\allowlist.json
        Get-ReadOnlyViolation -ScriptText (Get-Content .\lib\Common.psm1 -Raw) -RelativePath 'lib/Common.psm1' -Allowlist $allow
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$ScriptText,
        [Parameter(Mandatory = $true)][string]$RelativePath,
        [Parameter(Mandatory = $true)]$Allowlist
    )

    $relative = $RelativePath -replace '\\', '/'
    $isTestFile = $false
    if ($Allowlist.TestPathPrefix) {
        $isTestFile = $relative.StartsWith($Allowlist.TestPathPrefix, [System.StringComparison]::OrdinalIgnoreCase)
    }

    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($ScriptText, [ref]$tokens, [ref]$parseErrors)

    foreach ($parseError in @($parseErrors)) {
        if ($null -eq $parseError) { continue }
        Get-ViolationRecord -File $relative -Line $parseError.Extent.StartLineNumber -Rule 'ParseError' -Target '' `
            -Message ("The file does not parse, so it cannot be checked: {0}" -f $parseError.Message)
    }

    # 1. Commands.
    $commands = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true)
    foreach ($command in $commands) {
        Get-CommandViolation -CommandAst $command -RelativePath $relative -IsTestFile $isTestFile -Allowlist $Allowlist
    }

    # 2. String literals: write cmdlet names and write Graph scopes.
    $strings = $ast.FindAll({
            param($node)
            ($node -is [System.Management.Automation.Language.StringConstantExpressionAst]) -or
            ($node -is [System.Management.Automation.Language.ExpandableStringExpressionAst])
        }, $true)
    foreach ($stringAst in $strings) {
        $parent = $stringAst.Parent
        if (($parent -is [System.Management.Automation.Language.CommandAst]) -and
            [object]::ReferenceEquals($parent.CommandElements[0], $stringAst)) {
            # The command name itself. Already checked as a command.
            continue
        }
        $value = [string]$stringAst.Value
        $line = $stringAst.Extent.StartLineNumber
        foreach ($match in [regex]::Matches($value, $Allowlist.TenantWriteRegex)) {
            if ($Allowlist.Constrained.ContainsKey($match.Value.ToLowerInvariant())) {
                # A constrained command (for example Invoke-MgGraphRequest) is allowed by name. Every call
                # to it is checked against its constraint, and a computed command name is refused, so
                # naming it in a string (a mock, a log record) cannot reach a write.
                continue
            }
            Get-ViolationRecord -File $relative -Line $line -Rule 'TenantWriteString' -Target $match.Value `
                -Message ("String literal contains the write cmdlet name '{0}'. Write cmdlets may not appear in code, even as text. Put advice text in rules\findings.json or docs." -f $match.Value)
            break
        }
        if ($Allowlist.WriteScopeRegex) {
            $scopeMatch = [regex]::Match($value, $Allowlist.WriteScopeRegex)
            if ($scopeMatch.Success) {
                Get-ViolationRecord -File $relative -Line $line -Rule 'WriteScopeString' -Target $scopeMatch.Value `
                    -Message ("String literal contains the write permission scope '{0}'. Only read scopes are allowed." -f $scopeMatch.Value)
            }
        }
    }

    # 3. .NET method calls that run code or send data.
    $members = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)
    foreach ($member in $members) {
        $line = $member.Extent.StartLineNumber
        if (-not ($member.Member -is [System.Management.Automation.Language.StringConstantExpressionAst])) {
            Get-ViolationRecord -File $relative -Line $line -Rule 'DeniedMethod' -Target $member.Extent.Text `
                -Message 'Method name is computed at run time, so it cannot be checked.'
            continue
        }
        $memberName = $member.Member.Value
        if ($Allowlist.DeniedMethods -contains $memberName) {
            Get-ViolationRecord -File $relative -Line $line -Rule 'DeniedMethod' -Target $memberName `
                -Message ("The .{0}() method is not allowed (it runs code outside the scan or sends data)." -f $memberName)
        }
        if ($member.Static -and ($member.Expression -is [System.Management.Automation.Language.TypeExpressionAst])) {
            $typeName = $member.Expression.TypeName.FullName
            if ($Allowlist.DeniedTypeFactories -contains $typeName) {
                Get-ViolationRecord -File $relative -Line $line -Rule 'DeniedTypeFactory' -Target $typeName `
                    -Message ("Static calls on [{0}] are not allowed (they build or run code from strings)." -f $typeName)
            }
        }
    }

    # 4. Casts to script block or runspace types, for example [scriptblock]'code'.
    $casts = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.ConvertExpressionAst] }, $true)
    foreach ($cast in $casts) {
        $typeName = $cast.Type.TypeName.FullName
        if ($Allowlist.DeniedTypeFactories -contains $typeName) {
            Get-ViolationRecord -File $relative -Line $cast.Extent.StartLineNumber -Rule 'DeniedTypeFactory' -Target $typeName `
                -Message ("Casting to [{0}] is not allowed (it builds code from strings)." -f $typeName)
        }
    }
}

function Get-DecodedText {
    <#
    .SYNOPSIS
        Decodes file bytes using the byte order mark, defaulting to UTF-8.
    .PARAMETER Bytes
        Raw file bytes.
    .OUTPUTS
        System.String.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][byte[]]$Bytes
    )

    if ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE) {
        return [System.Text.Encoding]::Unicode.GetString($Bytes, 2, $Bytes.Length - 2)
    }
    if ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFE -and $Bytes[1] -eq 0xFF) {
        return [System.Text.Encoding]::BigEndianUnicode.GetString($Bytes, 2, $Bytes.Length - 2)
    }
    $offset = 0
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) {
        $offset = 3
    }
    $utf8 = New-Object System.Text.UTF8Encoding($false, $false)
    return $utf8.GetString($Bytes, $offset, $Bytes.Length - $offset)
}

function Get-EmDashMatch {
    <#
    .SYNOPSIS
        Finds lines in a file that contain U+2014 (em dash), or code that would produce one.
    .DESCRIPTION
        Reports the literal character in any encoding (UTF-8, UTF-16 with BOM).
        With -IncludeEscapes it also reports source that would generate the character at
        run time: a 0x2014 or 8212 char cast, a \u2014 escape, or an HTML entity.
    .PARAMETER Path
        File to scan.
    .PARAMETER IncludeEscapes
        Also report escape sequences that produce the character.
    .OUTPUTS
        PSCustomObject with Line, Kind, and Text.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [switch]$IncludeEscapes
    )

    $text = Get-DecodedText -Bytes ([System.IO.File]::ReadAllBytes($Path))
    $emDash = [string][char]0x2014
    $escapePattern = '(?i)0x2014|\\u2014|\\x\{?2014|&mdash;|&#8212;|&#x2014;|\[char\]\s*8212'
    $lines = $text -split "`n"
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $lineText = $lines[$i].TrimEnd("`r")
        if ($lineText.Contains($emDash)) {
            [pscustomobject]@{ Line = $i + 1; Kind = 'Character'; Text = $lineText.Replace($emDash, '<U+2014>').Trim() }
        }
        if ($IncludeEscapes -and ($lineText -match $escapePattern)) {
            [pscustomobject]@{ Line = $i + 1; Kind = 'Escape'; Text = $lineText.Trim() }
        }
    }
}

function Get-NonAsciiLine {
    <#
    .SYNOPSIS
        Finds lines with bytes outside 7-bit ASCII.
    .DESCRIPTION
        Windows PowerShell 5.1 reads a BOM-less script as the system ANSI code page,
        so any non-ASCII character in a .ps1 or .psm1 file is decoded incorrectly.
    .PARAMETER Path
        File to scan.
    .OUTPUTS
        PSCustomObject with Line and Column.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )

    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $line = 1
    $column = 0
    $reported = @{}
    for ($i = 0; $i -lt $bytes.Length; $i++) {
        $b = $bytes[$i]
        if ($b -eq 0x0A) { $line++; $column = 0; continue }
        $column++
        if ($b -gt 0x7F -and -not $reported.ContainsKey($line)) {
            $reported[$line] = $true
            [pscustomobject]@{ Line = $line; Column = $column }
        }
    }
}

function Get-CompatibilityViolation {
    <#
    .SYNOPSIS
        Finds syntax, commands, parameters, and variables that need PowerShell 6 or later.
    .DESCRIPTION
        The target runtime is Windows PowerShell 5.1. When these tests run under 5.1, newer
        syntax fails to parse and is reported as ParseError. When they run under PowerShell 7
        the parser accepts it, so the AST checks below catch it by node type and property.
    .PARAMETER ScriptText
        The source text.
    .PARAMETER RelativePath
        Repo-relative path for the report.
    .OUTPUTS
        Violation records.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$ScriptText,
        [Parameter(Mandatory = $true)][string]$RelativePath
    )

    $relative = $RelativePath -replace '\\', '/'
    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($ScriptText, [ref]$tokens, [ref]$parseErrors)

    foreach ($parseError in @($parseErrors)) {
        if ($null -eq $parseError) { continue }
        Get-ViolationRecord -File $relative -Line $parseError.Extent.StartLineNumber -Rule 'ParseError' -Target '' `
            -Message $parseError.Message
    }

    if ($null -ne $ast.ScriptRequirements) {
        $requirements = $ast.ScriptRequirements
        if ($null -ne $requirements.RequiredPSVersion -and $requirements.RequiredPSVersion -gt [version]'5.1') {
            Get-ViolationRecord -File $relative -Line 1 -Rule 'RequiresNewerVersion' -Target ([string]$requirements.RequiredPSVersion) `
                -Message '#Requires -Version must not be higher than 5.1.'
        }
        if (@($requirements.RequiredPSEditions) -contains 'Core') {
            Get-ViolationRecord -File $relative -Line 1 -Rule 'RequiresCore' -Target 'Core' `
                -Message '#Requires -PSEdition Core is not allowed. The target is Windows PowerShell 5.1 (Desktop).'
        }
    }

    $newerSyntax = @{
        'TernaryExpressionAst' = 'Ternary operator (a ? b : c) needs PowerShell 7.'
        'PipelineChainAst'     = 'Pipeline chain operators (&& and ||) need PowerShell 7.'
    }
    $newerCommands = @(
        'Join-String', 'Test-Json', 'Get-Error', 'ConvertFrom-Markdown', 'Show-Markdown', 'Get-MarkdownOption',
        'Set-MarkdownOption', 'Get-Uptime', 'Remove-Alias', 'Remove-Service', 'Get-PSSubsystem',
        'Get-ExperimentalFeature', 'Enable-ExperimentalFeature', 'Disable-ExperimentalFeature'
    )
    $newerParameters = @{
        'ForEach-Object'   = @('Parallel', 'ThrottleLimit', 'AsJob')
        'ConvertFrom-Json' = @('AsHashtable', 'Depth', 'NoEnumerate', 'DateKind')
        'ConvertTo-Json'   = @('AsArray', 'EnumsAsStrings', 'EscapeHandling')
        'Get-Content'      = @('AsByteStream')
        'Set-Content'      = @('AsByteStream')
        'Add-Content'      = @('AsByteStream')
        'Split-Path'       = @('LeafBase', 'Extension')
        'Select-String'    = @('Raw', 'NoEmphasis')
        'Get-ChildItem'    = @('FollowSymlink')
        'Export-Csv'       = @('UseQuotes', 'QuoteFields', 'IncludeTypeInformation')
        'ConvertTo-Csv'    = @('UseQuotes', 'QuoteFields', 'IncludeTypeInformation')
        'Sort-Object'      = @('Top', 'Bottom', 'Stable')
        'Get-Date'         = @('AsUTC', 'UnixTimeSeconds')
        'Measure-Object'   = @('AllStats', 'StandardDeviation')
        'Select-Object'    = @('SkipIndex')
        'Get-Random'       = @('Shuffle')
        'Start-Process'    = @('Environment')
    }
    $newerEncodings = @('utf8NoBOM', 'utf8BOM', 'ansi')
    $newerVariables = @('IsWindows', 'IsLinux', 'IsMacOS', 'IsCoreCLR', 'PSStyle', 'EnabledExperimentalFeatures')

    $nodes = $ast.FindAll({ $true }, $true)
    foreach ($node in $nodes) {
        $typeName = $node.GetType().Name
        $line = $node.Extent.StartLineNumber

        if ($newerSyntax.ContainsKey($typeName)) {
            Get-ViolationRecord -File $relative -Line $line -Rule 'NewerSyntax' -Target $node.Extent.Text -Message $newerSyntax[$typeName]
            continue
        }

        if ($node -is [System.Management.Automation.Language.BinaryExpressionAst] -and $node.Operator.ToString() -eq 'QuestionQuestion') {
            Get-ViolationRecord -File $relative -Line $line -Rule 'NewerSyntax' -Target $node.Extent.Text -Message 'Null-coalescing operator (??) needs PowerShell 7.'
        }
        if ($node -is [System.Management.Automation.Language.AssignmentStatementAst] -and $node.Operator.ToString() -eq 'QuestionQuestionEquals') {
            Get-ViolationRecord -File $relative -Line $line -Rule 'NewerSyntax' -Target $node.Extent.Text -Message 'Null-coalescing assignment (??=) needs PowerShell 7.'
        }
        if ($node.PSObject.Properties['NullConditional'] -and $node.NullConditional) {
            Get-ViolationRecord -File $relative -Line $line -Rule 'NewerSyntax' -Target $node.Extent.Text -Message 'Null-conditional access (?. or ?[]) needs PowerShell 7.'
        }
        if ($node -is [System.Management.Automation.Language.PipelineAst] -and $node.PSObject.Properties['Background'] -and $node.Background) {
            Get-ViolationRecord -File $relative -Line $line -Rule 'NewerSyntax' -Target $node.Extent.Text -Message 'Background operator (&) needs PowerShell 6.'
        }
        if ($node -is [System.Management.Automation.Language.ScriptBlockAst] -and $node.PSObject.Properties['CleanBlock'] -and $null -ne $node.CleanBlock) {
            Get-ViolationRecord -File $relative -Line $line -Rule 'NewerSyntax' -Target 'clean' -Message 'The clean block needs PowerShell 7.3.'
        }

        if ($node -is [System.Management.Automation.Language.VariableExpressionAst]) {
            $variableName = $node.VariablePath.UserPath
            if ($newerVariables -contains $variableName) {
                Get-ViolationRecord -File $relative -Line $line -Rule 'NewerVariable' -Target ('$' + $variableName) `
                    -Message ("`${0} does not exist in Windows PowerShell 5.1." -f $variableName)
            }
        }

        if ($node -is [System.Management.Automation.Language.CommandAst]) {
            $name = $node.GetCommandName()
            if ([string]::IsNullOrEmpty($name)) { continue }
            if ($newerCommands -contains $name) {
                Get-ViolationRecord -File $relative -Line $line -Rule 'NewerCommand' -Target $name `
                    -Message ("{0} does not exist in Windows PowerShell 5.1." -f $name)
            }
            if ($newerParameters.ContainsKey($name)) {
                foreach ($parameterName in $newerParameters[$name]) {
                    # Exact names only: a prefix such as -Skip is a valid 5.1 parameter in its own right.
                    foreach ($use in @(Get-ParameterUse -CommandAst $node -Name $parameterName | Where-Object { $_.IsExact })) {
                        Get-ViolationRecord -File $relative -Line $line -Rule 'NewerParameter' -Target ('{0} -{1}' -f $name, $parameterName) `
                            -Message ("{0} -{1} does not exist in Windows PowerShell 5.1." -f $name, $parameterName)
                    }
                }
            }
            foreach ($use in @(Get-ParameterUse -CommandAst $node -Name 'Encoding')) {
                if ($use.ParameterName.Length -lt 3) { continue }
                if ($null -ne $use.Value -and ($newerEncodings -contains $use.Value)) {
                    Get-ViolationRecord -File $relative -Line $line -Rule 'NewerParameter' -Target ('{0} -Encoding {1}' -f $name, $use.Value) `
                        -Message ("-Encoding {0} does not exist in Windows PowerShell 5.1. Use UTF8." -f $use.Value)
                }
            }
        }
    }
}

function Get-GuardrailFixture {
    <#
    .SYNOPSIS
        Loads scanner self-test fixtures from a folder of .txt files.
    .DESCRIPTION
        Each fixture starts with two header lines:
            # path: <repo-relative path the sample pretends to live at>
            # expect: <rule>[|<alternative rule>][, <rule>] or none
        The rest of the file is the PowerShell sample. Fixtures are .txt so the repo
        scan never treats them as real scripts.
    .PARAMETER Folder
        Folder that holds the .txt fixtures.
    .OUTPUTS
        Hashtable per fixture (Name, RelativePath, Expect, IsClean, ScriptText), ready for Pester -ForEach.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)][string]$Folder
    )

    foreach ($file in (Get-ChildItem -LiteralPath $Folder -Filter '*.txt' -File | Sort-Object -Property Name)) {
        $text = [System.IO.File]::ReadAllText($file.FullName)
        $relativePath = 'lib/Example.ps1'
        $expect = @()
        $pathMatch = [regex]::Match($text, '(?m)^#\s*path:\s*(\S+)\s*$')
        if ($pathMatch.Success) { $relativePath = $pathMatch.Groups[1].Value }
        $expectMatch = [regex]::Match($text, '(?m)^#\s*expect:\s*(.+?)\s*$')
        if ($expectMatch.Success -and $expectMatch.Groups[1].Value -ne 'none') {
            $expect = @($expectMatch.Groups[1].Value -split '\s*,\s*' | Where-Object { $_ })
        }
        @{
            Name         = $file.BaseName
            RelativePath = $relativePath
            Expect       = $expect
            ExpectText   = ($expect -join ', ')
            IsClean      = ($expect.Count -eq 0)
            ScriptText   = $text
        }
    }
}

Export-ModuleMember -Function @(
    'Get-GuardrailFixture',
    'Get-RepoFile',
    'Get-ReadOnlyAllowlist',
    'Get-ReadOnlyViolation',
    'Get-EmDashMatch',
    'Get-NonAsciiLine',
    'Get-CompatibilityViolation'
)
