#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0'; MaximumVersion = '5.99.99' }, powershell-yaml
# Invoke-ZtpSbeAndDrivers.ps1, the last stage: the route comes from the toolkit's Resolve-AzlSbeDeliveryRoute, the call goes
# to the toolkit's Invoke-AzureLocalOsConfiguration.ps1 for the Sbe and Drivers steps, Plan without -Execute and with
# -WhatIf, Apply with -Execute. The toolkit is a stub in TestDrive (a route helper that follows the toolkit's rules and an
# entry script that records its parameters), so no node, share or Azure is touched. A last test runs the real toolkit helper
# when a toolkit clone is found.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'BeforeAll variables are consumed inside It blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub signatures mirror the real commands.')]
param()

$ztpRealToolkit = if ($env:AZL_TOOLKIT_ROOT) { $env:AZL_TOOLKIT_ROOT } else { Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) '..\azurelocal-toolkit' }
$ztpHaveRealHelper = Test-Path -LiteralPath (Join-Path $ztpRealToolkit 'scripts/common/node-configuration/AzlNodeConfiguration.psm1') -PathType Leaf

BeforeAll {
    Import-Module powershell-yaml
    $script:repoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:stage = Join-Path $script:repoRoot 'scripts/simplified-provisioning/Invoke-ZtpSbeAndDrivers.ps1'
    $script:fixture = Join-Path $PSScriptRoot 'fixtures/infrastructure.v5.example.yml'
    $script:savedRoot = $env:AZL_TOOLKIT_ROOT
    $script:realToolkit = if ($env:AZL_TOOLKIT_ROOT) { $env:AZL_TOOLKIT_ROOT } else { Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) "..\azurelocal-toolkit" }
    $script:toolkit = Join-Path $TestDrive 'toolkit'
    $module = Join-Path $script:toolkit 'scripts/common/node-configuration'
    $entry = Join-Path $script:toolkit 'scripts/deploy/04-cluster-deployment/phase-03-os-configuration'
    $null = New-Item -ItemType Directory -Path $module, $entry -Force
    # The toolkit's rule (AzlNodeConfiguration.psm1, Resolve-AzlSbeDeliveryRoute), as a stub.
    Set-Content -LiteralPath (Join-Path $module 'AzlNodeConfiguration.psm1') -Encoding utf8NoBOM -Value @'
function Resolve-AzlSbeDeliveryRoute {
    param($Infrastructure)
    $sbe = $Infrastructure['hardware']['sbe']
    $raw = if ($sbe -is [System.Collections.IDictionary] -and $sbe.Contains('delivery')) { ([string]$sbe['delivery']).Trim().ToLowerInvariant() } else { '' }
    if ($raw) { if ($raw -in 'winrm_copy', 'node_pull') { return $raw } else { return '' } }
    $source = if ($sbe -is [System.Collections.IDictionary] -and $sbe.Contains('source_path')) { [string]$sbe['source_path'] } else { '' }
    $requirement = if ($sbe -is [System.Collections.IDictionary] -and $sbe.Contains('requirement')) { ([string]$sbe['requirement']).ToLowerInvariant() } else { '' }
    if ($source -and $requirement -ne 'not_applicable') { return 'winrm_copy' }
    return ''
}
Export-ModuleMember -Function Resolve-AzlSbeDeliveryRoute
'@
    # The toolkit's entry script, as a stub: records what it was called with, exits with $env:ZTP_TEST_EXIT.
    Set-Content -LiteralPath (Join-Path $entry 'Invoke-AzureLocalOsConfiguration.ps1') -Encoding utf8NoBOM -Value @'
[CmdletBinding()]
param([string]$InfrastructureFile, [string[]]$HandoffPath, [string[]]$Node, [string]$Mode, [string[]]$Step, [string]$ReportDirectory, [string]$EventLogPath)
$bound = @{}; foreach ($k in $PSBoundParameters.Keys) { $bound[$k] = $PSBoundParameters[$k] }
$bound | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $env:ZTP_TEST_RECORD -Encoding utf8NoBOM
exit ([int]$env:ZTP_TEST_EXIT)
'@
    $script:handoff = Join-Path $TestDrive 'ztp-handoff.json'
    Set-Content -LiteralPath $script:handoff -Value '{}'
    $script:record = Join-Path $TestDrive 'record.json'
    function script:New-Infra {
        param([string]$Name, [scriptblock]$Edit)
        $d = ConvertFrom-Yaml (Get-Content -LiteralPath $script:fixture -Raw) -Ordered
        if ($Edit) { & $Edit $d }
        $path = Join-Path $TestDrive "$Name.yml"
        Set-Content -LiteralPath $path -Value (ConvertTo-Yaml $d)
        $path
    }
    function script:Invoke-Stage {
        param([string]$Infra, [hashtable]$Arguments = @{}, [int]$Exit = 0)
        Remove-Item -LiteralPath $script:record -Force -ErrorAction SilentlyContinue
        $env:ZTP_TEST_RECORD = $script:record
        $env:ZTP_TEST_EXIT = "$Exit"
        $all = @{ HandoffPath = $script:handoff }; foreach ($k in $Arguments.Keys) { $all[$k] = $Arguments[$k] }
        try { & $script:stage -InfrastructureFile $Infra -InformationAction SilentlyContinue @all }
        finally { Remove-Item Env:\ZTP_TEST_RECORD, Env:\ZTP_TEST_EXIT -ErrorAction SilentlyContinue -WhatIf:$false }
    }
    function script:Get-Recorded { if (Test-Path -LiteralPath $script:record) { Get-Content -LiteralPath $script:record -Raw | ConvertFrom-Json -AsHashtable } else { $null } }
    $env:AZL_TOOLKIT_ROOT = $script:toolkit
}
AfterAll {
    if ($null -eq $script:savedRoot) { Remove-Item Env:\AZL_TOOLKIT_ROOT -ErrorAction SilentlyContinue } else { $env:AZL_TOOLKIT_ROOT = $script:savedRoot }
}

Describe 'Invoke-ZtpSbeAndDrivers.ps1' {
    It 'has the script rules and is a stage the orchestrator knows' {
        $text = Get-Content -LiteralPath $script:stage -Raw
        $text | Should -Match '(?m)^#Requires -Version 7\.0'
        $text | Should -Match 'Set-StrictMode -Version Latest'
        $text | Should -Match "\`$ErrorActionPreference = 'Stop'"
        (Get-Content -LiteralPath (Join-Path $script:repoRoot 'scripts/simplified-provisioning/Invoke-ZtpProvisioning.ps1') -Raw) | Should -Match "Script = 'Invoke-ZtpSbeAndDrivers.ps1'"
    }

    It 'plans by default: the toolkit runs in Plan mode for the Sbe and Drivers steps, with the file and the handoff' {
        $infra = New-Infra -Name 'plan' -Edit { param($d) $d.hardware['sbe'] = [ordered]@{ source_path = '//server/share/sbe' } }
        $r = Invoke-Stage -Infra $infra -Arguments @{ Node = 'node-01' }
        $r.Status | Should -Be 'Planned'
        $r.Route | Should -Be 'winrm_copy' -Because 'a package is configured and hardware.sbe.delivery is unset'
        $call = Get-Recorded
        $call.Mode | Should -Be 'Plan'
        @($call.Step) | Should -Be @('Sbe', 'Drivers')
        $call.InfrastructureFile | Should -Be $infra
        @($call.HandoffPath) | Should -Be @($script:handoff)
        @($call.Node) | Should -Be @('node-01')
    }

    It 'applies with -Execute' {
        $infra = New-Infra -Name 'apply' -Edit { param($d) $d.hardware['sbe'] = [ordered]@{ source_path = '//server/share/sbe'; delivery = 'node_pull'; node_pull_url = 'https://sbe.example.test/sbe' } }
        $r = Invoke-Stage -Infra $infra -Arguments @{ Execute = $true; Confirm = $false }
        $r.Status | Should -Be 'Applied'
        $r.Route | Should -Be 'node_pull'
        (Get-Recorded).Mode | Should -Be 'Apply'
    }

    It 'plans with -WhatIf even with -Execute' {
        $infra = New-Infra -Name 'whatif' -Edit { param($d) $d.hardware['sbe'] = [ordered]@{ source_path = '//server/share/sbe' } }
        $r = Invoke-Stage -Infra $infra -Arguments @{ Execute = $true; WhatIf = $true }
        $r.Status | Should -Be 'Planned'
        (Get-Recorded).Mode | Should -Be 'Plan'
    }

    It 'skips, and never calls the toolkit, for skip or none, with no package, or for not_applicable' -ForEach @(
        @{ Name = 'skip'; Sbe = @{ source_path = '//server/share/sbe'; delivery = 'skip' }; Reason = '*hardware.sbe.delivery is ''skip''*' }
        @{ Name = 'none'; Sbe = @{ source_path = '//server/share/sbe'; delivery = 'none' }; Reason = '*hardware.sbe.delivery is ''none''*' }
        @{ Name = 'nopackage'; Sbe = @{ requirement = 'required' }; Reason = '*no SBE package is configured*' }
        @{ Name = 'na'; Sbe = @{ source_path = '//server/share/sbe'; requirement = 'not_applicable' }; Reason = '*no SBE package is configured*' }
    ) {
        $sbe = $Sbe
        $infra = New-Infra -Name "skip-$Name" -Edit { param($d) $d.hardware['sbe'] = [ordered]@{}; foreach ($k in $sbe.Keys) { $d.hardware.sbe[$k] = $sbe[$k] } }.GetNewClosure()
        $r = Invoke-Stage -Infra $infra -Arguments @{ Execute = $true; Confirm = $false }
        $r.Status | Should -Be 'Skipped'
        $r.Reason | Should -BeLike $Reason
        Get-Recorded | Should -BeNullOrEmpty
    }

    It 'stops when the toolkit call fails' {
        $infra = New-Infra -Name 'fail' -Edit { param($d) $d.hardware['sbe'] = [ordered]@{ source_path = '//server/share/sbe' } }
        { Invoke-Stage -Infra $infra -Arguments @{ Execute = $true; Confirm = $false } -Exit 1 } | Should -Throw '*ended with exit code 1*'
    }

    It 'stops with exit code 2 data when the toolkit is not found, and without a handoff file' {
        $infra = New-Infra -Name 'notoolkit' -Edit { param($d) $d.hardware['sbe'] = [ordered]@{ source_path = '//server/share/sbe' } }
        $env:AZL_TOOLKIT_ROOT = Join-Path $TestDrive 'nothing-here'
        try { { Invoke-Stage -Infra $infra } | Should -Throw "*The azurelocal-toolkit isn't found*" }
        finally { $env:AZL_TOOLKIT_ROOT = $script:toolkit }
        { Invoke-Stage -Infra $infra -Arguments @{ HandoffPath = (Join-Path $TestDrive 'missing.json') } } | Should -Throw '*Handoff file not found*'
    }

    It 'hardcodes no route, share or credential' {
        $text = Get-Content -LiteralPath $script:stage -Raw
        $text | Should -Not -Match '(?i)\\\\[a-z0-9.-]+\\|https?://|password\s*='
        $text | Should -Match 'Resolve-AzlSbeDeliveryRoute'
    }

    It 'uses the real toolkit helper when a toolkit clone is found' -Skip:(-not $ztpHaveRealHelper) {
        $env:AZL_TOOLKIT_ROOT = $script:realToolkit
        try {
            Import-Module (Join-Path $script:realToolkit 'scripts/common/node-configuration/AzlNodeConfiguration.psm1') -Force
            $pull = [ordered]@{ hardware = [ordered]@{ sbe = [ordered]@{ delivery = 'node_pull' } } }
            Resolve-AzlSbeDeliveryRoute -Infrastructure $pull | Should -Be 'node_pull'
            $skip = [ordered]@{ hardware = [ordered]@{ sbe = [ordered]@{ delivery = 'skip'; source_path = 'x' } } }
            Resolve-AzlSbeDeliveryRoute -Infrastructure $skip | Should -Be ''
            $default = [ordered]@{ hardware = [ordered]@{ sbe = [ordered]@{ source_path = 'x' } } }
            Resolve-AzlSbeDeliveryRoute -Infrastructure $default | Should -Be 'winrm_copy'
        }
        finally { $env:AZL_TOOLKIT_ROOT = $script:toolkit }
    }
}
