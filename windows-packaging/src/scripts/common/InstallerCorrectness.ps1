Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Join-InstallRelativePath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Root,
        [Parameter(Mandatory = $true)]
        [string]$RelativePath
    )

    $path = $Root
    foreach ($segment in @($RelativePath -split '[\\/]' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
        $path = Join-Path $path $segment
    }
    return $path
}

function Test-IsSecretEnvKey {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name
    )

    return [bool]($Name -match '(API_KEY|SECRET|TOKEN|PASSWORD|PRIVATE_KEY)')
}

function Get-RedactedEnvValue {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Value
    )

    if (Test-IsSecretEnvKey -Name $Name) {
        return '***REDACTED***'
    }

    return $Value
}

function Get-OptionalFeatureStateName {
    param(
        [AllowNull()]
        $Feature
    )

    if ($null -eq $Feature) {
        return ''
    }

    if ($Feature.PSObject.Properties.Name -contains 'State') {
        return [string]$Feature.State
    }

    return ''
}

function Test-IsSystemIdentity {
    param(
        [Parameter(Mandatory = $true)]
        [string]$IdentityName
    )

    return [string]::Equals(
        $IdentityName,
        'NT AUTHORITY\SYSTEM',
        [System.StringComparison]::OrdinalIgnoreCase
    )
}

function Get-RequiredComposeServiceNames {
    return @('postgres', 'redis', 'embedding-worker', 'orchestration-app')
}

function Get-RequiredAppHostPort {
    return 18001
}

function Get-PostgresReadyConsecutiveSuccessTarget {
    return 2
}

function Get-PostgresReadyStabilityDelaySeconds {
    return 2
}

function Get-F09ColdPostgresFatalShuttingDownOutput {
    return '2026-11-09 14:38:14.937 UTC [81] FATAL:  the database system is shutting down'
}

function Get-F09ColdPostgresPgIsReadyAcceptingOutput {
    return '/var/run/postgresql:5432 - accepting connections'
}

function Test-IsPostgresTransientUnavailableMessage {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Message
    )

    $text = [string]$Message
    if ([string]::IsNullOrWhiteSpace($text)) {
        return $false
    }

    $normalized = $text.ToLowerInvariant()
    $needles = @(
        'the database system is shutting down',
        'the database system is starting up',
        'the database system is not yet accepting connections',
        'the database system is in recovery mode',
        'connection refused',
        'could not connect to server',
        'database "ai_orchestration" does not exist'
    )
    foreach ($needle in $needles) {
        if ($normalized.Contains($needle.ToLowerInvariant())) {
            return $true
        }
    }

    return $false
}

function ConvertTo-PostgresQueryProbeResult {
    param(
        [Parameter(Mandatory = $true)]
        [int]$ExitCode,
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Output
    )

    $text = [string]$Output
    $firstDataLine = @(
        $text -split "`r?`n" |
            ForEach-Object { $_.Trim() } |
            Where-Object {
                -not [string]::IsNullOrWhiteSpace($_) -and
                $_ -notmatch '^(psql:|WARNING:|NOTICE:)'
            } |
            Select-Object -First 1
    )
    $ready = ($ExitCode -eq 0) -and ($firstDataLine.Count -eq 1) -and ($firstDataLine[0] -eq '1')
    return [pscustomobject]@{
        Ready = [bool]$ready
        Transient = (-not $ready) -and (Test-IsPostgresTransientUnavailableMessage -Message $text)
        Detail = $text
        ExitCode = $ExitCode
    }
}

function ConvertTo-PostgresHistoryTablePresenceResult {
    param(
        [Parameter(Mandatory = $true)]
        [int]$ExitCode,
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Output
    )

    $text = [string]$Output
    $firstDataLine = @(
        $text -split "`r?`n" |
            ForEach-Object { $_.Trim() } |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
            Select-Object -First 1
    )
    $present = ($ExitCode -eq 0) -and ($firstDataLine.Count -eq 1) -and ($firstDataLine[0] -eq 'offline_migration_history')
    return [pscustomobject]@{
        Present = [bool]$present
        Transient = (-not $present) -and (Test-IsPostgresTransientUnavailableMessage -Message $text)
        Detail = $text
        ExitCode = $ExitCode
    }
}

function Update-PostgresReadyConsecutiveCount {
    param(
        [int]$CurrentCount = 0,
        [Parameter(Mandatory = $true)]
        [bool]$ProbeReady
    )

    if ($ProbeReady) {
        return ([int]$CurrentCount + 1)
    }

    return 0
}

function Test-PostgresReadyConsecutiveCountMet {
    param(
        [int]$ConsecutiveCount = 0
    )

    return ([int]$ConsecutiveCount -ge (Get-PostgresReadyConsecutiveSuccessTarget))
}

function Test-PostgresReadyProbeSequence {
    param(
        [AllowEmptyCollection()]
        [object[]]$Probes = @()
    )

    $count = 0
    foreach ($probe in @($Probes)) {
        $ready = $false
        if ($null -ne $probe) {
            if ($probe -is [bool]) {
                $ready = [bool]$probe
            }
            elseif ($probe.PSObject.Properties.Name -contains 'Ready') {
                $ready = [bool]$probe.Ready
            }
        }
        $count = Update-PostgresReadyConsecutiveCount -CurrentCount $count -ProbeReady $ready
        if (Test-PostgresReadyConsecutiveCountMet -ConsecutiveCount $count) {
            return $true
        }
    }

    return $false
}

function Select-ComposeContainerId {
    param(
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$Output = @()
    )

    # docker compose prints warnings (obsolete `version` attribute, unset variables) on stderr.
    # Under 2>&1 they arrive as ErrorRecords mixed with the id line; joining them into one
    # string produced "time=... level=warning ... <id>" and docker exec failed with No such container.
    foreach ($item in @($Output)) {
        if ($null -eq $item -or $item -is [System.Management.Automation.ErrorRecord]) {
            continue
        }
        $line = ([string]$item).Trim()
        if ($line -match '^[0-9a-f]{12,64}$') {
            return $line
        }
    }
    return ''
}

function Test-PendingFileRenameRequiresReboot {
    param(
        [AllowNull()]
        [AllowEmptyCollection()]
        [string[]]$Entries = @()
    )

    # Windows keeps PendingFileRenameOperations for anything scheduled with MOVEFILE_DELAY_UNTIL_REBOOT:
    # Burn/MSI temp extraction (%TEMP%\DEL*.tmp), Edge updates, profile junk. Treating every entry as
    # "reboot required" forced a reboot on practically every upgrade (dot29: 36 Edge/temp entries, then
    # 8 DEL*.tmp left by the previous uninstall). Only renames touching the virtualization / Docker stack
    # the offline backend depends on are a real reason to reboot before loading images.
    # ponytail: path heuristic; extend the pattern if a prerequisite ever stages files elsewhere.
    $relevant = '(?i)\\(lxss|wsl|vmcompute|vmwp|hvsocket|drivers)\\|\\Program Files\\Docker\\|\\Program Files\\WSL\\|WindowsSubsystemForLinux|VirtualMachinePlatform|\\Hyper-V\\'
    foreach ($entry in @($Entries)) {
        if ([string]::IsNullOrWhiteSpace([string]$entry)) {
            continue
        }
        if ([string]$entry -match $relevant) {
            return $true
        }
    }
    return $false
}

function Get-WorkspacePreserveRelativePaths {
    return @('.env', '.env.local', 'secret.env')
}

function Get-WorkspaceFingerprintRelativePaths {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RequiredRelativePath
    )

    $paths = @($RequiredRelativePath)
    if ([string]::Equals($RequiredRelativePath, 'app\main.py', [System.StringComparison]::OrdinalIgnoreCase)) {
        # app\main.py alone misses every other backend change: a fix only in app/browser_solver/client_font.py
        # (r20) left upgraded workspaces on the old source. The snapshot's revision changes with any backend commit.
        $paths += @('SOURCE_REVISION.txt')
    }
    if ([string]::Equals($RequiredRelativePath, 'Xdisplay.exe', [System.StringComparison]::OrdinalIgnoreCase)) {
        # The same Xdisplay.exe can ship different runtime data (0.1.4 replaced the font-bloated keyboard
        # templates with the official 2.4.4 ones). Fingerprint the templates too, otherwise an upgrade
        # from a package with the same exe decides 'keep' and customers never receive the new templates.
        $paths += @(
            'data/keyboard_a/keypage.json',
            'data/keyboard_b/keypage.json',
            'data/keyboard_c/keypage.json',
            'data/keyboard_d/keypage.json',
            'data/keyboard_e/keypage.json',
            'images/launch/logo_tricolor.png'
        )
    }
    return @($paths)
}

function Get-FileSha256Lower {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    return (Get-FileHash -Path $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-FileSha512Lower {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    return (Get-FileHash -Path $Path -Algorithm SHA512).Hash.ToLowerInvariant()
}

function Get-PathContentFingerprint {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Root,
        [Parameter(Mandatory = $true)]
        [string[]]$RelativePaths,
        # ci/Common.ps1 Get-SourceContentFingerprint (which labels the app image at build time) adds an
        # "input\0<path>" row per requested path in addition to the "file\0<path>\0<sha256>" rows. The installer's
        # expected s63f runtime fingerprint must be byte-identical to that payload, otherwise the running image never
        # "matches the package" and every bootstrap run re-imports the offline images instead of taking the
        # health-only skip. Workspace seed fingerprints keep the legacy row set (they are compared against themselves).
        [switch]$IncludeInputRows
    )

    $rows = New-Object System.Collections.Generic.List[string]
    foreach ($relativePath in @($RelativePaths | Sort-Object -Unique)) {
        $targetPath = Join-InstallRelativePath -Root $Root -RelativePath $relativePath
        if (-not (Test-Path -LiteralPath $targetPath)) {
            $rows.Add("missing`0$($relativePath.Replace('\', '/'))")
            continue
        }

        if ($IncludeInputRows) {
            $rows.Add("input`0$($relativePath.Replace('\', '/').TrimStart('/'))")
        }
        $fileHash = Get-FileSha256Lower -Path $targetPath
        $rows.Add("file`0$($relativePath.Replace('\', '/'))`0$fileHash")
    }

    $payload = ($rows | Sort-Object) -join "`n"
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
        return ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant()
    }
    finally {
        $sha.Dispose()
    }
}

function Get-WorkspaceSyncDecision {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Seed,
        [Parameter(Mandatory = $true)]
        [string]$Destination,
        [Parameter(Mandatory = $true)]
        [string]$RequiredRelativePath,
        [string]$LastSeedFingerprint = '',
        [string]$CurrentSeedFingerprint = ''
    )

    $requiredDestinationPath = Join-InstallRelativePath -Root $Destination -RelativePath $RequiredRelativePath
    if (-not (Test-Path -LiteralPath $Destination)) {
        return 'create'
    }

    if (-not (Test-Path -LiteralPath $requiredDestinationPath)) {
        return 'repair'
    }

    if (
        -not [string]::IsNullOrWhiteSpace($LastSeedFingerprint) -and
        -not [string]::IsNullOrWhiteSpace($CurrentSeedFingerprint) -and
        [string]::Equals($LastSeedFingerprint, $CurrentSeedFingerprint, [System.StringComparison]::OrdinalIgnoreCase)
    ) {
        return 'keep'
    }

    $fingerprintPaths = @(Get-WorkspaceFingerprintRelativePaths -RequiredRelativePath $RequiredRelativePath)
    $destinationFingerprint = Get-PathContentFingerprint -Root $Destination -RelativePaths $fingerprintPaths
    if (
        -not [string]::IsNullOrWhiteSpace($CurrentSeedFingerprint) -and
        [string]::Equals($destinationFingerprint, $CurrentSeedFingerprint, [System.StringComparison]::OrdinalIgnoreCase)
    ) {
        return 'keep'
    }

    if (-not [string]::IsNullOrWhiteSpace($CurrentSeedFingerprint)) {
        return 'update'
    }

    $seedFingerprint = Get-PathContentFingerprint -Root $Seed -RelativePaths $fingerprintPaths
    if ([string]::Equals($destinationFingerprint, $seedFingerprint, [System.StringComparison]::OrdinalIgnoreCase)) {
        return 'keep'
    }

    return 'update'
}

function Get-ProjectGenerationState {
    # Reads /api/v1/assistant/health: 'ready' when page plans can be made, 'pending-vision' while the vision upstream is not
    # usable yet (no key after a fresh install, or an upstream without the vision model), 'missing' when nothing explains it.
    param([Parameter(Mandatory = $true)]$Health)

    $capabilities = $Health.PSObject.Properties['capabilities']
    if ($capabilities -and $null -ne $capabilities.Value) {
        $binding = $capabilities.Value.PSObject.Properties['strictDesignAssemblyBindingV1']
        if ($binding -and $null -ne $binding.Value) { return 'ready' }
    }
    $vision = $Health.PSObject.Properties['strictVisionRuntime']
    if ($vision -and $null -ne $vision.Value -and $vision.Value.available -eq $false) { return 'pending-vision' }
    return 'missing'
}

function Test-BackendSourceHasAssemblySwitch {
    param([Parameter(Mandatory = $true)][string]$BackendSourceDir)

    $config = Join-Path $BackendSourceDir 'app\config.py'
    if (-not (Test-Path -LiteralPath $config -PathType Leaf)) { return $false }
    return [bool](Select-String -LiteralPath $config -Pattern 'strict_design_assembly_binding_enabled' -SimpleMatch -Quiet)
}

function Get-RetiredBackendEnvKeys {
    # s70 (24-869): behaviour (models, timeouts, prompt pins, PAGE_HTML/STYLESHEET, feature switches) comes from the
    # backend's code defaults = config/production_behaviour.env.snapshot, exactly as on .21. Earlier installers wrote these
    # keys into the backend .env; left in place they override the new defaults (PAGE_HTML v19 is not even a valid s70 value),
    # so install/upgrade removes them. User-added keys are never touched.
    return @(
        # Whole-project planning needs no switch. The backend dropped the first key; the other two default to on, and an old
        # override of either would switch page plans off.
        'XDISPLAY_AI_STRICT_DESIGN_ASSEMBLY_BINDING_ENABLED',
        'XDISPLAY_AI_STRICT_SKETCH_TARGET_ENABLED',
        'XDISPLAY_AI_DRAFT_ARCHIVE_ENABLED',
        'XDISPLAY_AI_STAGED_DRAFTER_ENABLED',
        'XDISPLAY_AI_PROMPT_VERSIONS',
        'XDISPLAY_AI_BROWSER_SOLVER_PAGE_HTML_PROMPT_VERSION',
        'XDISPLAY_AI_BROWSER_SOLVER_ENGINEERING_STYLESHEET_CONTRACT_VERSION',
        'XDISPLAY_AI_SKETCH_VISION_TIMEOUT_SECONDS',
        'XDISPLAY_AI_RAG_BACKEND',
        'XDISPLAY_AI_RAG_ACTIVE_INDEX_VERSION',
        'XDISPLAY_AI_RAG_EMBEDDING_VERSION',
        'XDISPLAY_AI_LLM_MODEL_DEFAULT',
        'XDISPLAY_AI_LLM_MODEL_AUDIT_PAGE_DRAFT',
        'XDISPLAY_AI_LLM_MODEL_INTENT_EXTRACTOR',
        'XDISPLAY_AI_LLM_MODEL_INTERPRET_SKETCH',
        'XDISPLAY_AI_LLM_TIMEOUT_SECONDS',
        'XDISPLAY_AI_LLM_TEMPERATURE',
        'XDISPLAY_AI_LLM_TEMPERATURE_AUDIT',
        'XDISPLAY_AI_LLM_TEMPERATURE_INTENT_EXTRACT',
        'XDISPLAY_AI_LLM_MAX_TOKENS_THINKING',
        'XDISPLAY_AI_LLM_OPENROUTER_PROVIDER_PREFS',
        'XDISPLAY_AI_INTENT_EXTRACT_TIMEOUT_SECONDS',
        'XDISPLAY_AI_INTENT_EXTRACT_MAX_ATTEMPTS',
        'XDISPLAY_AI_AUDIT_TOTAL_TIMEOUT_SECONDS',
        'XDISPLAY_AI_AGENT_RUNTIME_TIMEOUT_SECONDS',
        'XDISPLAY_AI_BROWSER_SOLVER_ENABLED',
        'XDISPLAY_AI_BROWSER_SOLVER_MODEL',
        'XDISPLAY_AI_BROWSER_SOLVER_PROVIDER_PREFS',
        'XDISPLAY_AI_BROWSER_SOLVER_BUTTON_SKIN_ENABLED',
        'XDISPLAY_AI_BROWSER_SOLVER_TWEAK_ENABLED',
        'XDISPLAY_AI_VISUAL_AUDITOR_ENABLED',
        'XDISPLAY_AI_VISUAL_AUDITOR_MODEL',
        'XDISPLAY_AI_VISUAL_AUDITOR_TIMEOUT_S',
        'XDISPLAY_AI_VISUAL_AUDITOR_RATE_LIMIT_PER_SESSION_PER_MINUTE',
        'XDISPLAY_AI_VISUAL_AUDITOR_MIN_SCORE',
        'XDISPLAY_AI_AUTOFIX_ENABLED',
        'XDISPLAY_AI_AUTOFIX_MAX_ROUNDS',
        'XDISPLAY_AI_AUTOFIX_TIMEOUT_S',
        'XDISPLAY_AI_AUTOFIX_MAX_COMPONENTS_CHANGED_PER_ROUND',
        'XDISPLAY_AI_FIXER_MODEL',
        'XDISPLAY_AI_FIXER_TIMEOUT_S',
        'XDISPLAY_AI_IMAGE_GEN_ENABLED',
        'XDISPLAY_AI_IMAGE_GEN_MODEL',
        'XDISPLAY_AI_IMAGE_GEN_TIMEOUT_SECONDS',
        'XDISPLAY_AI_IMAGE_GEN_DEFAULT_SIZE',
        'XDISPLAY_AI_MULTI_PAGE_ENABLED',
        'XDISPLAY_AI_RENDER_BACKEND',
        'XDISPLAY_AI_RENDER_CLI_BIN_PATH',
        'XDISPLAY_AI_RENDER_CLI_TIMEOUT_S',
        'XDISPLAY_AI_SHADOW_STORE_TTL_SECONDS'
    )
}

function Get-ApprovedBackendRevisionPrefix {
    return '5cddcac2f'
}

function Get-ApprovedBackendRevisionFull {
    return '5cddcac2f551a5676e791e52d2fd5ec0196b9afd'
}

function Get-ApprovedBackendTag {
    return '5cddcac2f'
}

function Get-S63fPackagingGitShaLabelName {
    return 'xdisplayai.packaging.git-sha'
}

function Get-S63fPackagingTagLabelName {
    return 'xdisplayai.packaging.tag'
}

function Get-S63fPackagingRuntimeFingerprintLabelName {
    return 'xdisplayai.packaging.runtime-fingerprint'
}

function Get-OrchestrationAppRuntimeFingerprintPaths {
    return @(
        'Dockerfile',
        'pyproject.toml',
        '.dockerignore',
        'external\xdisplay\bin\xd_render_cli\main.cpp',
        'external\xdisplay\bin\xd_render_cli\render_runner.cpp',
        'external\xdisplay\bin\xd_render_cli\render_runner.h',
        'external\xdisplay\bin\xd_render_cli\xd_render_cli.pro',
        'external\xdisplay\bin\xd_render_cli\Makefile'
    )
}

function Get-ObjectPropertyText {
    param(
        $Object,
        [Parameter(Mandatory = $true)]
        [string]$Name
    )

    if ($null -eq $Object) {
        return ''
    }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) {
            return [string]$Object[$Name]
        }
        return ''
    }
    if ($Object.PSObject.Properties.Name -contains $Name) {
        return [string]$Object.$Name
    }
    return ''
}

function Test-BackendImageMatchesS63fContract {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$GitSha = '',
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Tag = '',
        [AllowNull()]
        [AllowEmptyString()]
        [string]$RuntimeFingerprint = '',
        [AllowNull()]
        [AllowEmptyString()]
        [string]$ExpectedFingerprint = '',
        [AllowNull()]
        [AllowEmptyString()]
        [string]$ImageId = ''
    )

    $reasons = New-Object System.Collections.Generic.List[string]
    $gitShaText = [string]$GitSha
    $tagText = [string]$Tag
    $fingerprintText = [string]$RuntimeFingerprint
    $expectedText = [string]$ExpectedFingerprint
    $requiredPrefix = Get-ApprovedBackendRevisionPrefix
    $requiredTag = Get-ApprovedBackendTag

    if ([string]::IsNullOrWhiteSpace($gitShaText) -or -not $gitShaText.StartsWith($requiredPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        $shown = if ([string]::IsNullOrWhiteSpace($gitShaText)) { 'missing' } else { $gitShaText }
        $imageShown = if ([string]::IsNullOrWhiteSpace($ImageId)) { '' } else { " image=$ImageId" }
        $reasons.Add("orchestration-app git-sha $shown is not s63f $requiredPrefix$imageShown")
    }
    if (-not [string]::Equals($tagText, $requiredTag, [StringComparison]::OrdinalIgnoreCase)) {
        $shown = if ([string]::IsNullOrWhiteSpace($tagText)) { 'missing' } else { $tagText }
        $reasons.Add("orchestration-app tag $shown is not $requiredTag")
    }
    if (-not [string]::IsNullOrWhiteSpace($expectedText)) {
        if (-not [string]::Equals($fingerprintText, $expectedText, [StringComparison]::OrdinalIgnoreCase)) {
            $shown = if ([string]::IsNullOrWhiteSpace($fingerprintText)) { 'missing' } else { $fingerprintText }
            $reasons.Add("orchestration-app runtime-fingerprint $shown does not match package fingerprint")
        }
    }
    elseif ([string]::IsNullOrWhiteSpace($fingerprintText) -and [string]::IsNullOrWhiteSpace($gitShaText)) {
        $reasons.Add('running orchestration-app has no s63f packaging labels')
    }

    return [pscustomobject]@{
        Ok = ($reasons.Count -eq 0)
        Reasons = @($reasons)
    }
}

function Test-BackendPromptContractFromEnvEntries {
    <# s70 contract: the backend .env must not override behaviour. Prompt versions, PAGE_HTML (v24) and STYLESHEET (v7)
       come from the backend's code defaults, which equal the production snapshot. A .env still carrying a retired
       behaviour key (e.g. an upgraded 0.1.3 .env with PAGE_HTML v19) is not this package's contract. #>
    param(
        [AllowNull()]
        [System.Collections.IDictionary]$Entries = $null
    )

    $reasons = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Entries) {
        $reasons.Add('backend .env is missing')
        return [pscustomobject]@{ Ok = $false; Reasons = @($reasons); AgentCount = 0 }
    }
    foreach ($retired in @(Get-RetiredBackendEnvKeys)) {
        if ($Entries.Contains($retired)) {
            $reasons.Add("retired env key $retired is still present (behaviour must come from the s70 code defaults)")
        }
    }
    return [pscustomobject]@{
        Ok = ($reasons.Count -eq 0)
        Reasons = @($reasons)
        AgentCount = @((ConvertTo-PromptVersionMap -Value (Get-S63fSettingsDefaultPromptVersionTable)).Keys).Count
    }
}

function Test-LocalBackendSkipAllowed {
    param(
        [Parameter(Mandatory = $true)]
        [bool]$HealthReady,
        [AllowNull()]
        $ImageContract = $null,
        [AllowNull()]
        $PromptContract = $null
    )

    $reasons = New-Object System.Collections.Generic.List[string]
    if (-not $HealthReady) {
        $reasons.Add('local 127.0.0.1:18001 health/origin is not ready')
    }
    $imageOk = $false
    if ($null -ne $ImageContract -and $ImageContract.PSObject.Properties.Name -contains 'Ok') {
        $imageOk = [bool]$ImageContract.Ok
        if (-not $imageOk) {
            foreach ($reason in @($ImageContract.Reasons)) {
                $reasons.Add([string]$reason)
            }
        }
    }
    else {
        $reasons.Add('running app image contract was not evaluated')
    }

    $promptOk = $false
    if ($null -ne $PromptContract -and $PromptContract.PSObject.Properties.Name -contains 'Ok') {
        $promptOk = [bool]$PromptContract.Ok
        if (-not $promptOk) {
            foreach ($reason in @($PromptContract.Reasons)) {
                $reasons.Add([string]$reason)
            }
        }
    }
    else {
        $reasons.Add('prompt contract was not evaluated')
    }

    if ($HealthReady -and -not $imageOk) {
        $reasons.Add('HTTP 200 must not skip offline image load when the running app image is not this package s63f')
    }
    if ($HealthReady -and -not $promptOk) {
        $reasons.Add('HTTP 200 must not skip prompt/config initialization when the s63f prompt contract is stale')
    }

    return [pscustomobject]@{
        Ok = ($HealthReady -and $imageOk -and $promptOk)
        Reasons = @($reasons)
    }
}

function Get-ApprovedXdisplaySubmoduleCommit {
    return '0c657ad3eac7ece814206bd40fea807ec6568f81'
}

function Get-ApprovedS63fSourceArchiveSha256 {
    return '767E9305A7C9C6B57CE9220A971C9F1BE0F8102E46F9A8C67444203253B76A84'
}

function Get-ForbiddenS63fAppImageSha256 {
    # the s63f app tar shipped in 0.1.4 r6..r12 must not be relabelled as s70
    return '514ACD60DF0D7D6FAB00684116F9F863A6A58F161A4C9BAF73CFAD76E0B83A24'
}

function Get-S63fPlaywrightVersion {
    return '1.56.0'
}

function Get-S63fChromiumRevision {
    return '1194'
}

function Get-S63fMigrationFileNames {
    return @(
        '0001_init.sql',
        '0002_rag.sql',
        '0003_orch_runtime.sql'
    )
}

function Get-S63fExportMachOXdRenderCliSha256 {
    return '58618EC212229AC900E48304922AFD50EDFFD0F54CB325DCFA60F34382A606EA'
}

function Get-S63fExportMachOXdRenderCliBytes {
    return [long]50200
}

function ConvertTo-PromptVersionMap {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Value
    )

    $map = [ordered]@{}
    foreach ($rawEntry in $Value.Split(',')) {
        $entry = $rawEntry.Trim()
        if ([string]::IsNullOrWhiteSpace($entry)) {
            continue
        }

        $separatorIndex = $entry.IndexOf(':')
        if ($separatorIndex -le 0 -or $separatorIndex -eq ($entry.Length - 1)) {
            throw "Invalid prompt version entry: $entry"
        }

        $agent = $entry.Substring(0, $separatorIndex).Trim()
        $version = $entry.Substring($separatorIndex + 1).Trim()
        if ($map.Contains($agent)) {
            throw "Duplicate prompt agent: $agent"
        }
        $map[$agent] = $version
    }

    return $map
}

function ConvertFrom-PromptVersionMap {
    param(
        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary]$Map
    )

    return @(
        foreach ($agent in @($Map.Keys)) {
            "$agent`:$($Map[$agent])"
        }
    ) -join ','
}

function Get-S63fSettingsDefaultPromptVersionTable {
    # Settings.prompt_versions default of the packaged backend (app/config.py at prod/s119 5cddcac2f).
    return 'sketch_interpreter:v4.0,sketch_layout_auditor:v1.0,intent_extractor:v2.27,write_action_declarer:v1.11,nav_declarer:v1.6,engineering_setting_declarer:v1.1,write_action_declarer_link:v1.11,page_set_skeleton_declarer:v1.5,placement_declarer:v1.0,read_display_declarer:v1.19,point_table_column_annotator:v1.1,repeated_series_declarer:v1.2,style_token_declarer:v1.2,strict_region_reader:v1.0,navigation_target_grouping_judge:v1.0,project_reader:v1.15,project_data_reader:v12,project_designer:v27,project_design_review:v1,project_design_patch:v7,project_design_audit:v4,turn_reader:v1.52,behavior_reader:v1.1,strict_designation_reader:v1.1,attachment_reader:v1.2,page_edit_reader:v1.4,edit_part_reader:v1.0,panel_item:v1.2,display_pairing_reader:v1.4,screen_reader:v1.0,source_claims:v1.0,project_key_names:v1,merge_group_reader:v1.0,project_first_sheet:v1,project_drawn_pictures:v4,drawn_places:v4,drawn_wording_reader:v1.0,drawn_lines_reader:v1.0'
}

function Get-S63fAuthorAgentPromptPins {
    return 'intent_extractor:v2.27,read_display_declarer:v1.19,write_action_declarer:v1.11,write_action_declarer_link:v1.11,sketch_interpreter:v4.0'
}

function Get-S63fNonAgentPromptPinNames {
    return @('PAGE_HTML', 'STYLESHEET')
}

function Get-S63fRejectedTruncatedPromptVersionPins {
    # Exact a62 native crash table: author-card pins written as the entire XDISPLAY_AI_PROMPT_VERSIONS value.
    return 'intent_extractor:v2.24,PAGE_HTML:v19,read_display_declarer:v1.15,write_action_declarer:v1.10,write_action_declarer_link:v1.8,sketch_interpreter:v4.0,STYLESHEET:v6'
}

function Get-S63fBrowserSolverPageHtmlPromptVersion {
    return 'v28'
}

function Get-S63fBrowserSolverEngineeringStylesheetContractVersion {
    return 'v7'
}

function Get-S63fRegisteredPromptVersionTable {
    $map = ConvertTo-PromptVersionMap -Value (Get-S63fSettingsDefaultPromptVersionTable)
    $authorPins = ConvertTo-PromptVersionMap -Value (Get-S63fAuthorAgentPromptPins)
    $nonAgentNames = @(Get-S63fNonAgentPromptPinNames)
    foreach ($agent in @($authorPins.Keys)) {
        if ($nonAgentNames -contains $agent) {
            continue
        }
        $map[$agent] = $authorPins[$agent]
    }

    return ConvertFrom-PromptVersionMap -Map $map
}

function Get-S63fPromptVersionPins {
    # Compatibility alias: this is the FULL registered-agent table, never the 7-entry author-card replacement.
    return Get-S63fRegisteredPromptVersionTable
}

function Get-PromptVersionTableStartupProblems {
    param(
        [Parameter(Mandatory = $true)]
        [string]$EffectiveTable,
        [Parameter(Mandatory = $true)]
        [string]$DefaultTable,
        [AllowEmptyCollection()]
        [string[]]$RegisteredAgentNames = @()
    )

    $effective = ConvertTo-PromptVersionMap -Value $EffectiveTable
    $defaults = ConvertTo-PromptVersionMap -Value $DefaultTable
    $problems = New-Object System.Collections.Generic.List[string]
    foreach ($agent in @($defaults.Keys)) {
        if (-not $effective.Contains($agent)) {
            $problems.Add("missing registered agent $agent")
        }
    }

    $nonAgentNames = @(Get-S63fNonAgentPromptPinNames)
    $registeredSet = @{}
    foreach ($name in @($RegisteredAgentNames)) {
        $registeredSet[$name] = $true
    }

    foreach ($agent in @($effective.Keys)) {
        if ($nonAgentNames -contains $agent) {
            $problems.Add("non-directory agent alias $agent")
            continue
        }
        if ($registeredSet.Count -gt 0 -and -not $registeredSet.ContainsKey($agent)) {
            $problems.Add("unregistered agent $agent")
        }
    }

    return @($problems)
}

function Merge-EnvEntries {
    param(
        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary]$Defaults,
        [AllowNull()]
        [System.Collections.IDictionary]$Existing = $null,
        [AllowNull()]
        [System.Collections.IDictionary]$ForceEntries = $null,
        [AllowEmptyCollection()]
        [string[]]$DropKeys = @()
    )

    $merged = [ordered]@{}
    foreach ($key in @($Defaults.Keys)) {
        $merged[$key] = $Defaults[$key]
    }

    if ($null -ne $Existing) {
        foreach ($key in @($Existing.Keys)) {
            $merged[$key] = $Existing[$key]
        }
    }

    if ($null -ne $ForceEntries) {
        foreach ($key in @($ForceEntries.Keys)) {
            $merged[$key] = $ForceEntries[$key]
        }
    }

    foreach ($dropKey in @($DropKeys)) {
        if ($merged.Contains($dropKey)) {
            $merged.Remove($dropKey)
        }
    }

    return $merged
}

function Remove-RetiredBackendEnvKeys {
    param(
        [Parameter(Mandatory = $true)]
        [string]$EnvPath
    )

    if (-not (Test-Path -LiteralPath $EnvPath -PathType Leaf)) {
        return [pscustomobject]@{
            Changed = $false
            Removed = @()
        }
    }

    $retired = @(Get-RetiredBackendEnvKeys)
    $original = [System.IO.File]::ReadAllText($EnvPath)
    $removed = New-Object System.Collections.Generic.List[string]
    $kept = New-Object System.Collections.Generic.List[string]
    foreach ($line in @($original -split "`r?`n", [System.StringSplitOptions]::None)) {
        $trimmed = $line.Trim()
        $dropped = $false
        if ($trimmed -and -not $trimmed.StartsWith('#')) {
            $eq = $trimmed.IndexOf('=')
            if ($eq -gt 0) {
                $name = $trimmed.Substring(0, $eq).Trim()
                if ($retired -contains $name) {
                    $removed.Add($name)
                    $dropped = $true
                }
            }
        }
        if (-not $dropped) {
            $kept.Add($line)
        }
    }

    if ($removed.Count -eq 0) {
        return [pscustomobject]@{
            Changed = $false
            Removed = @()
        }
    }

    $updated = ($kept -join "`n")
    if ($original.Contains("`r`n")) {
        $updated = ($kept -join "`r`n")
    }
    [System.IO.File]::WriteAllText($EnvPath, $updated, (New-Object System.Text.UTF8Encoding($false)))
    return [pscustomobject]@{
        Changed = $true
        Removed = @($removed)
    }
}

function Get-LegacyApplicationEnvEntries {
    param(
        [AllowNull()]
        [System.Collections.IDictionary]$RuntimeEntries = $null
    )

    $legacy = [ordered]@{}
    if ($null -eq $RuntimeEntries) {
        return $legacy
    }

    $retired = @(Get-RetiredBackendEnvKeys)
    foreach ($key in @($RuntimeEntries.Keys)) {
        if ($key -like 'XDISPLAY_AI_*' -and $retired -notcontains $key) {
            $legacy[$key] = $RuntimeEntries[$key]
        }
    }

    return $legacy
}

function Get-BootstrapRebootAction {
    param(
        [Parameter(Mandatory = $true)]
        [bool]$RebootRequired,
        [bool]$NoAutoReboot = $false,
        [ValidateRange(0, [int]::MaxValue)]
        [int]$AutomaticRebootCount = 0,
        [ValidateRange(1, [int]::MaxValue)]
        [int]$MaximumAutomaticReboots = 2,
        [bool]$InstallerCustomAction = $false
    )

    if (-not $RebootRequired) {
        return [pscustomobject]@{
            Name = 'continue'
            Persist = $false
            RegisterResumeTask = $false
            AutoReboot = $false
            ClearState = $false
            UnregisterResumeTask = $false
            ExitZero = $true
            Throw = $false
            NextAutomaticRebootCount = $AutomaticRebootCount
        }
    }

    $nextCount = $AutomaticRebootCount + 1
    $loopExceeded = $nextCount -gt $MaximumAutomaticReboots
    $mustExitZero = $InstallerCustomAction -or $NoAutoReboot -or (-not $loopExceeded)

    if ($loopExceeded) {
        return [pscustomobject]@{
            Name = 'abort-loop'
            Persist = $true
            RegisterResumeTask = $true
            AutoReboot = $false
            ClearState = $false
            UnregisterResumeTask = $false
            ExitZero = [bool]$InstallerCustomAction
            Throw = -not $InstallerCustomAction
            NextAutomaticRebootCount = $AutomaticRebootCount
        }
    }

    if ($NoAutoReboot) {
        return [pscustomobject]@{
            Name = 'persist-wait'
            Persist = $true
            RegisterResumeTask = $true
            AutoReboot = $false
            ClearState = $false
            UnregisterResumeTask = $false
            ExitZero = $true
            Throw = $false
            NextAutomaticRebootCount = $nextCount
        }
    }

    return [pscustomobject]@{
        Name = 'persist-reboot'
        Persist = $true
        RegisterResumeTask = $true
        AutoReboot = $true
        ClearState = $false
        UnregisterResumeTask = $false
        ExitZero = $true
        Throw = $false
        NextAutomaticRebootCount = $nextCount
    }
}

function Test-IsLocalDockerEngine {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$DockerHost = '',
        [AllowNull()]
        [AllowEmptyString()]
        [string]$ServerOs = '',
        [AllowNull()]
        [AllowEmptyString()]
        [string]$OperatingSystem = ''
    )

    if ([string]::IsNullOrWhiteSpace($DockerHost)) {
        return $false
    }

    $normalizedHost = $DockerHost.Trim()
    if ($normalizedHost -match '^(tcp|http|https)://') {
        if ($normalizedHost -match '://(127\.0\.0\.1|localhost)(:|/|$)') {
            return $false
        }
        return $false
    }

    $localPipes = @(
        'npipe:////./pipe/dockerDesktopLinuxEngine',
        'npipe:////./pipe/docker_engine'
    )
    $isLocalPipe = $false
    foreach ($pipeName in $localPipes) {
        if ([string]::Equals($normalizedHost, $pipeName, [System.StringComparison]::OrdinalIgnoreCase)) {
            $isLocalPipe = $true
            break
        }
    }

    if (-not $isLocalPipe) {
        return $false
    }

    if (-not [string]::IsNullOrWhiteSpace($ServerOs) -and $ServerOs -ne 'linux') {
        return $false
    }

    if (
        -not [string]::IsNullOrWhiteSpace($OperatingSystem) -and
        ($OperatingSystem -notmatch 'docker[\s-]?desktop')
    ) {
        return $false
    }

    return $true
}

function ConvertTo-PortProxyListenEntries {
    param(
        [AllowEmptyCollection()]
        [AllowNull()]
        [string[]]$Lines = @()
    )

    $entries = @()
    foreach ($line in @($Lines)) {
        if ($line -match '^\s*(127\.0\.0\.1|localhost)\s+(\d+)\s+(\S+)\s+(\d+)\s*$') {
            $entries += [pscustomobject]@{
                ListenAddress = $Matches[1]
                ListenPort = [int]$Matches[2]
                ConnectAddress = $Matches[3]
                ConnectPort = [int]$Matches[4]
            }
        }
    }
    return @($entries)
}

function Test-AppPortProxyPresent {
    param(
        [AllowEmptyCollection()]
        [AllowNull()]
        [object[]]$Entries = @(),
        [int]$Port = 18001
    )

    foreach ($entry in @($Entries)) {
        if ($null -eq $entry) {
            continue
        }
        if ([int]$entry.ListenPort -eq $Port) {
            return $true
        }
    }
    return $false
}

function Resolve-AppHostPortContract {
    param(
        [int]$RequiredPort = 18001,
        [bool]$LoopbackFree = $true,
        [bool]$OwnedByLocalCompose = $false,
        [bool]$PortProxyPresent = $false,
        [string]$ListenerProcess = ''
    )

    if ($PortProxyPresent) {
        throw "127.0.0.1:$RequiredPort 存在 Windows portproxy 转发，不能当作本机后端。请删除该转发后重试，安装器不会改用其他端口。"
    }

    if ($OwnedByLocalCompose) {
        return $RequiredPort
    }

    if ($LoopbackFree) {
        return $RequiredPort
    }

    $listenerText = if ([string]::IsNullOrWhiteSpace($ListenerProcess)) { '未知进程' } else { $ListenerProcess }
    throw "127.0.0.1:$RequiredPort 被 $listenerText 占用，且不是本机 XDisplay compose 栈。安装器不会把 APP_HOST_PORT 改到 18002 或其他端口。请释放 18001 后重试。"
}

function Test-LocalBackendOrigin {
    param(
        [int]$HealthzStatus = 0,
        [int]$AssistantStatus = 0,
        [string]$PublishedBinding = '',
        [string]$ListenerProcess = '',
        [AllowEmptyCollection()]
        [AllowNull()]
        [object[]]$PortProxyEntries = @(),
        [AllowEmptyCollection()]
        [AllowNull()]
        [string[]]$RunningServices = @(),
        [string]$DockerHost = '',
        [string]$ServerOs = '',
        [string]$OperatingSystem = '',
        [int]$RequiredPort = 18001
    )

    $reasons = New-Object System.Collections.Generic.List[string]
    $expectedServices = @(Get-RequiredComposeServiceNames)

    if ($HealthzStatus -ne 200 -or $AssistantStatus -ne 200) {
        $reasons.Add("localhost:$RequiredPort 健康检查不是 200（healthz=$HealthzStatus assistant=$AssistantStatus）")
    }

    $expectedBinding = "127.0.0.1:$RequiredPort"
    if (-not [string]::Equals($PublishedBinding, $expectedBinding, [System.StringComparison]::OrdinalIgnoreCase)) {
        $reasons.Add("应用未发布在 $expectedBinding（实际：$PublishedBinding）")
    }

    if (Test-AppPortProxyPresent -Entries $PortProxyEntries -Port $RequiredPort) {
        $reasons.Add("127.0.0.1:$RequiredPort 存在 portproxy 转发，HTTP 200 不能证明本机后端")
    }

    if (-not (Test-IsLocalDockerEngine -DockerHost $DockerHost -ServerOs $ServerOs -OperatingSystem $OperatingSystem)) {
        $reasons.Add("Docker 引擎不是本机 Docker Desktop Linux named pipe（DockerHost=$DockerHost）")
    }

    $runningSet = @{}
    foreach ($serviceName in @($RunningServices)) {
        if (-not [string]::IsNullOrWhiteSpace($serviceName)) {
            $runningSet[$serviceName] = $true
        }
    }
    foreach ($expectedService in $expectedServices) {
        if (-not $runningSet.ContainsKey($expectedService)) {
            $reasons.Add("缺少本机 compose 服务：$expectedService")
        }
    }

    $listenerOk = $false
    foreach ($allowedListener in @('com.docker.backend', 'com.docker.backend.exe', 'docker-proxy', 'docker-proxy.exe')) {
        if ([string]::Equals($ListenerProcess, $allowedListener, [System.StringComparison]::OrdinalIgnoreCase)) {
            $listenerOk = $true
            break
        }
    }
    if (-not $listenerOk) {
        $reasons.Add("18001 监听进程不是本机 Docker backend（实际：$ListenerProcess）")
    }

    return [pscustomobject]@{
        Ok = ($reasons.Count -eq 0)
        Reasons = @($reasons)
    }
}

function Test-SecretLikeValue {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Value
    )

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return $false
    }

    $trimmed = $Value.Trim()
    if ($trimmed -like '__SET_ME__*' -or $trimmed -match '^\{\{.+\}\}$') {
        return $false
    }

    if ($trimmed -match '^sk-[A-Za-z0-9]') {
        return $true
    }
    if ($trimmed -match 'BEGIN (RSA |OPENSSH |EC )?PRIVATE KEY') {
        return $true
    }
    if ($trimmed -match '^(ghp|gho|github_pat)_[A-Za-z0-9_]+') {
        return $true
    }
    if ($trimmed -match '^(xox[baprs]-)[A-Za-z0-9-]+') {
        return $true
    }

    return $false
}

function Get-RequiredOfflineInputRelativePaths {
    param([ValidateSet('docker', 'native')][string]$RuntimeMode = 'docker')
    if ($RuntimeMode -eq 'native') {
        return @(
            'prerequisites/vcredist/VC_redist.x64.exe',
            'runtime/native/native-runtime.json',
            'runtime/native/python/python.exe',
            'runtime/native/pgsql/bin/pg_ctl.exe',
            'runtime/native/pgsql/lib/vector.dll',
            'runtime/native/browsers/chromium_headless_shell-1194/chrome-win/headless_shell.exe',
            'runtime/native/browsers/winldd-1007/PrintDeps.exe',
            'runtime/native/winsw/WinSW-x64.exe'
        )
    }
    return @(
        'prerequisites/docker-desktop/Docker Desktop Installer.exe',
        'prerequisites/vcredist/VC_redist.x64.exe',
        'prerequisites/wsl/wsl_update_x64.msi',
        'backend/images/orches_orchestration-app_latest.tar',
        'backend/images/orches_embedding-http_latest.tar',
        'backend/images/pgvector_pgvector_pg15.tar',
        'backend/images/redis_7.tar'
    )
}

function Get-MissingOfflineInputRelativePaths {
    param(
        [Parameter(Mandatory = $true)]
        [string]$InputsRoot,
        [AllowEmptyCollection()]
        [string[]]$RequiredRelativePaths = @(),
        [ValidateSet('docker', 'native')][string]$RuntimeMode = 'docker'
    )

    $missing = @()
    $paths = if ($RequiredRelativePaths.Count -gt 0) {
        $RequiredRelativePaths
    }
    else {
        @(Get-RequiredOfflineInputRelativePaths -RuntimeMode $RuntimeMode)
    }

    foreach ($relativePath in $paths) {
        $absolutePath = Join-InstallRelativePath -Root $InputsRoot -RelativePath $relativePath
        if (-not (Test-Path -LiteralPath $absolutePath)) {
            $missing += $relativePath
        }
    }

    return @($missing)
}

function Convert-ToNormalizedSha512 {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Value
    )

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return ''
    }
    return $Value.Replace('-', '').Trim().ToUpperInvariant()
}

function Get-BurnManifestExternalPayloads {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ManifestPath
    )

    if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) {
        throw "Burn manifest.xml 不存在：$ManifestPath"
    }

    $xml = New-Object System.Xml.XmlDocument
    $xml.XmlResolver = $null
    $xml.Load((Resolve-Path -LiteralPath $ManifestPath).Path)
    $namespaceManager = New-Object System.Xml.XmlNamespaceManager($xml.NameTable)
    $namespaceManager.AddNamespace('burn', 'http://wixtoolset.org/schemas/v4/2008/Burn')
    $nodes = $xml.SelectNodes('//burn:Payload[@Packaging="external"]', $namespaceManager)
    if ($null -eq $nodes) {
        return @()
    }

    $payloads = New-Object System.Collections.Generic.List[object]
    foreach ($node in $nodes) {
        $filePath = [string]$node.GetAttribute('FilePath')
        $hash = Convert-ToNormalizedSha512 -Value ([string]$node.GetAttribute('Hash'))
        $sizeText = [string]$node.GetAttribute('FileSize')
        $fileSize = [int64]0
        if (-not [string]::IsNullOrWhiteSpace($sizeText)) {
            $fileSize = [int64]$sizeText
        }
        $payloads.Add([pscustomobject]@{
            Id = [string]$node.GetAttribute('Id')
            FilePath = $filePath
            FileName = [IO.Path]::GetFileName($filePath)
            Hash = $hash
            FileSize = $fileSize
        })
    }
    return @($payloads.ToArray())
}

function Resolve-WixBurnExtractCommand {
    $command = Get-Command wix -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $command -and -not [string]::IsNullOrWhiteSpace([string]$command.Source)) {
        return [string]$command.Source
    }
    foreach ($candidate in @('C:\WINDOWS\wix.cmd', 'C:\Program Files\WiX Toolset v5.0\bin\wix.exe')) {
        if (Test-Path -LiteralPath $candidate) {
            return $candidate
        }
    }
    throw 'Official WiX burn extract is required to read BurnManifest payload hashes. WiX 5 stores Hash attributes in the compressed UX container; grepping uncompressed EXE bytes is not a Burn binding.'
}

function Export-BurnBundleApplicationManifest {
    param(
        [Parameter(Mandatory = $true)]
        [string]$BundlePath,
        [string]$OutputDirectory = ''
    )

    if (-not (Test-Path -LiteralPath $BundlePath -PathType Leaf)) {
        throw "Burn bundle 不存在：$BundlePath"
    }

    $wix = Resolve-WixBurnExtractCommand
    $extractRoot = $OutputDirectory
    if ([string]::IsNullOrWhiteSpace($extractRoot)) {
        $tempRoot = [string]$env:XDISPLAYAI_TEMP_ROOT
        if ([string]::IsNullOrWhiteSpace($tempRoot)) {
            $tempRoot = [IO.Path]::GetTempPath()
        }
        $extractRoot = Join-Path $tempRoot ('burn-oba-' + [guid]::NewGuid().ToString('N'))
    }
    $obaDirectory = Join-Path $extractRoot 'oba'
    $intermediateDirectory = Join-Path $extractRoot 'intermediate'
    New-Item -ItemType Directory -Path $obaDirectory -Force | Out-Null
    New-Item -ItemType Directory -Path $intermediateDirectory -Force | Out-Null

    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        & $wix burn extract $BundlePath -oba $obaDirectory -intermediateFolder $intermediateDirectory
        $extractExitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    if ($extractExitCode -ne 0) {
        throw "wix burn extract failed for $BundlePath (exit $extractExitCode). Official WiX 5.0.2 BA extract is the source of Burn SHA512 bindings."
    }

    $manifestPath = Join-Path $obaDirectory 'manifest.xml'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        $found = @(Get-ChildItem -LiteralPath $obaDirectory -Filter 'manifest.xml' -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 1)
        if ($found.Count -lt 1) {
            throw "wix burn extract did not produce manifest.xml under $obaDirectory"
        }
        $manifestPath = $found[0].FullName
    }

    return [pscustomobject]@{
        ManifestPath = $manifestPath
        ExtractRoot = $extractRoot
        ObaDirectory = $obaDirectory
    }
}

function Get-BurnPayloadBindingVerdict {
    param(
        [Parameter(Mandatory = $true)]
        $ManifestEntry,
        [Parameter(Mandatory = $true)]
        [string]$PayloadPath
    )

    if ($null -eq $ManifestEntry -or [string]::IsNullOrWhiteSpace([string]$ManifestEntry.Hash)) {
        return 'missing'
    }
    if (-not (Test-Path -LiteralPath $PayloadPath -PathType Leaf)) {
        return 'missing-file'
    }

    $actualHash = Convert-ToNormalizedSha512 -Value ((Get-FileHash -LiteralPath $PayloadPath -Algorithm SHA512).Hash)
    $actualSize = [int64](Get-Item -LiteralPath $PayloadPath).Length
    if ($actualHash -eq [string]$ManifestEntry.Hash -and $actualSize -eq [int64]$ManifestEntry.FileSize) {
        return 'match'
    }
    return 'mismatch'
}

function Test-BurnPayloadSha512Binding {
    param(
        [Parameter(Mandatory = $true)]
        [string]$BundlePath,
        [Parameter(Mandatory = $true)]
        [string]$PayloadPath,
        [string]$ManifestXmlPath = ''
    )

    if (-not (Test-Path -LiteralPath $BundlePath)) {
        throw "Burn bundle 不存在：$BundlePath"
    }
    if (-not (Test-Path -LiteralPath $PayloadPath)) {
        throw "Burn 相邻 payload 不存在：$PayloadPath"
    }

    $extractRoot = ''
    try {
        if ([string]::IsNullOrWhiteSpace($ManifestXmlPath)) {
            $exported = Export-BurnBundleApplicationManifest -BundlePath $BundlePath
            $ManifestXmlPath = $exported.ManifestPath
            $extractRoot = [string]$exported.ExtractRoot
        }

        $leaf = [IO.Path]::GetFileName($PayloadPath)
        $entry = @(Get-BurnManifestExternalPayloads -ManifestPath $ManifestXmlPath | Where-Object {
            [string]::Equals([string]$_.FileName, $leaf, [StringComparison]::OrdinalIgnoreCase)
        } | Select-Object -First 1)
        if ($entry.Count -lt 1) {
            return $false
        }
        return ((Get-BurnPayloadBindingVerdict -ManifestEntry $entry[0] -PayloadPath $PayloadPath) -eq 'match')
    }
    finally {
        if (-not [string]::IsNullOrWhiteSpace($extractRoot) -and (Test-Path -LiteralPath $extractRoot)) {
            Remove-Item -LiteralPath $extractRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Test-WindowsAcceptanceEvidence {
    param(
        [AllowNull()]
        $Evidence
    )

    $failures = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Evidence) {
        $failures.Add('缺少隔离 Windows 验收证据；源码测试通过不能当成安装器已接受。')
        return [pscustomobject]@{
            Ok = $false
            Failures = @($failures)
        }
    }

    $fresh = $null
    $upgrade = $null
    $nativeEvidence = ($Evidence.PSObject.Properties.Name -contains 'runtimeMode' -and [string]$Evidence.runtimeMode -eq 'native')
    if ($Evidence.PSObject.Properties.Name -contains 'freshOfflineRebootResume') {
        $fresh = $Evidence.freshOfflineRebootResume
    }
    if ($Evidence.PSObject.Properties.Name -contains 'oldVersionPreservation') {
        $upgrade = $Evidence.oldVersionPreservation
    }

    if ($null -eq $fresh -or [string]$fresh.status -ne 'pass') {
        $failures.Add('fresh-offline→reboot-resume→4 local containers/local 18001 验收未 PASS。')
    }
    else {
        if (-not [bool]$fresh.localBackend) {
            $failures.Add('全新安装验收未证明本机后端。')
        }
        if ($nativeEvidence) {
            if ([int]$fresh.services -ne 3) {
                $failures.Add("全新安装验收本机原生服务数不是 3（实际：$($fresh.services)）。")
            }
        }
        elseif ([int]$fresh.containers -ne 4) {
            $failures.Add("全新安装验收容器数不是 4（实际：$($fresh.containers)）。")
        }
        if ([int]$fresh.appPort -ne 18001) {
            $failures.Add("全新安装验收应用端口不是 18001（实际：$($fresh.appPort)）。")
        }
        if ([string]$fresh.origin -ne 'local') {
            $failures.Add('全新安装验收 origin 不是 local。')
        }
    }

    if ($null -eq $upgrade -or [string]$upgrade.status -ne 'pass') {
        $failures.Add('旧版本配置/项目/数据库保留验收未 PASS。')
    }
    else {
        if (-not [bool]$upgrade.configSentinel) {
            $failures.Add('升级验收未保留配置哨兵。')
        }
        if (-not [bool]$upgrade.projects) {
            $failures.Add('升级验收未保留用户项目。')
        }
        if ($nativeEvidence) {
            if (-not [bool]$upgrade.dbPreserved) {
                $failures.Add('升级验收未保留数据库数据。')
            }
        }
        elseif (-not [bool]$upgrade.dbVolumes) {
            $failures.Add('升级验收未保留数据库卷。')
        }
    }

    return [pscustomobject]@{
        Ok = ($failures.Count -eq 0)
        Failures = @($failures)
    }
}

function New-BoundedWaitStatus {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Stage,
        [Parameter(Mandatory = $true)]
        [int]$Attempt,
        [Parameter(Mandatory = $true)]
        [int]$MaxAttempts,
        [AllowNull()]
        [AllowEmptyString()]
        [string]$LastError = '',
        [int]$TimeoutSeconds = 0
    )

    $errorText = if ([string]::IsNullOrWhiteSpace($LastError)) { 'none' } else { $LastError }
    if ($errorText.Length -gt 180) {
        $errorText = $errorText.Substring(0, 180)
    }

    $timeoutText = if ($TimeoutSeconds -gt 0) { " timeoutSec=$TimeoutSeconds" } else { '' }
    return "$Stage ($Attempt/$MaxAttempts)$timeoutText lastError=$errorText"
}

function Sync-WorkspaceTreeFromSeed {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Seed,
        [Parameter(Mandatory = $true)]
        [string]$Destination,
        [AllowEmptyCollection()]
        [string[]]$PreserveRelativePaths = @(),
        # Source-only subtrees mirrored exactly: a file the new seed dropped (r35: app/prompts/write_action_declarer/v1.10.md)
        # must go, or s127's one-v*.md-per-role prompt pins refuse to import and the upgrade fails health.
        [AllowEmptyCollection()]
        [string[]]$PruneSubtrees = @()
    )

    if (-not (Test-Path -LiteralPath $Seed)) {
        throw "安装种子不存在：$Seed"
    }

    if (-not (Test-Path -LiteralPath $Destination)) {
        New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    }

    $preserveSet = @{}
    foreach ($relativePath in @($PreserveRelativePaths)) {
        $preserveSet[$relativePath.Replace('\', '/').Trim('/')] = $true
    }

    $seedFiles = @(Get-ChildItem -LiteralPath $Seed -Recurse -File -Force)
    foreach ($seedFile in $seedFiles) {
        $relativePath = $seedFile.FullName.Substring($Seed.Length).TrimStart('\', '/').Replace('\', '/')
        $destinationPath = Join-InstallRelativePath -Root $Destination -RelativePath $relativePath
        $preserveExisting = $preserveSet.ContainsKey($relativePath) -and (Test-Path -LiteralPath $destinationPath)
        if ($preserveExisting) {
            continue
        }

        $parent = Split-Path -Path $destinationPath -Parent
        if (-not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        Copy-Item -LiteralPath $seedFile.FullName -Destination $destinationPath -Force
    }

    foreach ($subtree in @($PruneSubtrees)) {
        $root = Join-InstallRelativePath -Root $Destination -RelativePath $subtree
        if (-not (Test-Path -LiteralPath $root -PathType Container)) { continue }
        foreach ($file in @(Get-ChildItem -LiteralPath $root -Recurse -File -Force)) {
            $relativePath = $file.FullName.Substring($Destination.Length).TrimStart('\', '/')
            if ($relativePath -match '(^|[\\/])__pycache__[\\/]') { continue }
            if (-not (Test-Path -LiteralPath (Join-InstallRelativePath -Root $Seed -RelativePath $relativePath))) {
                Remove-Item -LiteralPath $file.FullName -Force
            }
        }
    }
}
