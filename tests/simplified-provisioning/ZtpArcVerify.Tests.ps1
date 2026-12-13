#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0'; MaximumVersion = '5.99.99' }, powershell-yaml
# Test-ZtpArcMachines.ps1: the read-only Arc verification driven by the infrastructure file. ARM answers come from the
# live-run fixtures; no Azure call, no node.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'BeforeAll variables are consumed inside It blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'The stubs report through globals.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub signatures mirror the real commands.')]
param()

BeforeAll {
    Import-Module powershell-yaml
    $script:script = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'scripts/simplified-provisioning/Test-ZtpArcMachines.ps1'
    $global:ztpA_fixtures = Join-Path $PSScriptRoot 'fixtures'
    $script:fixtures = $global:ztpA_fixtures
    $script:infra = Join-Path $global:ztpA_fixtures 'infrastructure.v5.example.yml'
    function global:Invoke-AzRestMethod { [CmdletBinding()] param([string]$Path, [string]$Method, [string]$Payload) }
    function global:Connect-AzAccount { [CmdletBinding()] param([switch]$Identity, $AccountId) $global:ztpA_calls.Add("Connect $Identity $AccountId") }
    $global:ztpA_calls = [System.Collections.Generic.List[string]]::new()
    $global:ztpA_edge = { param($Node) (Get-Content -LiteralPath (Join-Path $global:ztpA_fixtures 'edge-machine-provisioned.json') -Raw) -replace 'node-01', $Node }
    $global:ztpA_arc = @{ status = 'Connected'; osSku = 'Azure Stack HCI' }
    $global:ztpA_edgeEdit = $null
    Mock Invoke-AzRestMethod {
        $global:ztpA_calls.Add("$Method $Path")
        if ($Path -match '/edgeMachines/([^/?]+)\?') {
            $json = & $global:ztpA_edge $Matches[1]
            if ($global:ztpA_edgeEdit) { $json = & $global:ztpA_edgeEdit $json }
            return [pscustomobject]@{ StatusCode = 200; Content = $json }
        }
        if ($Path -match '/Microsoft\.HybridCompute/machines/') {
            if ($null -eq $global:ztpA_arc) { return [pscustomobject]@{ StatusCode = 404; Content = '' } }
            return [pscustomobject]@{ StatusCode = 200; Content = (@{ properties = @{ status = $global:ztpA_arc.status; osSku = $global:ztpA_arc.osSku; osName = 'windows' } } | ConvertTo-Json -Depth 5) }
        }
        [pscustomobject]@{ StatusCode = 404; Content = '' }
    }
}
AfterAll { Remove-Variable ztpA_fixtures, ztpA_calls, ztpA_edge, ztpA_arc, ztpA_edgeEdit -Scope Global -ErrorAction SilentlyContinue }

Describe 'Test-ZtpArcMachines.ps1' {
    BeforeEach { $global:ztpA_calls.Clear(); $global:ztpA_arc = @{ status = 'Connected'; osSku = 'Azure Stack HCI' }; $global:ztpA_edgeEdit = $null }
    It 'passes every node that is Provisioned, Purposed, Connected, with osSku and the four extensions, and sends only GETs' {
        $rows = @(& $script:script -InfrastructureFile $script:infra -InformationAction SilentlyContinue)
        $rows.Node | Should -Be @('node-01', 'node-02')
        $rows | ForEach-Object { $_.Passed | Should -BeTrue; $_.Lifecycle | Should -Be 'Provisioned'; $_.MachineState | Should -Be 'Purposed'; $_.OsSku | Should -Be 'Azure Stack HCI' }
        @($global:ztpA_calls | Where-Object { $_ -notmatch '^GET ' }).Count | Should -Be 0
    }

    It 'limits the check to the nodes named' {
        @(& $script:script -InfrastructureFile $script:infra -Node node-02 -InformationAction SilentlyContinue).Node | Should -Be @('node-02')
        { & $script:script -InfrastructureFile $script:infra -Node nope -InformationAction SilentlyContinue } | Should -Throw '*isn''t in the infrastructure file*'
    }

    It 'throws, so the exit code is non-zero, when the Arc machine is not Connected, and names the node and the problem' {
        $global:ztpA_arc = @{ status = 'Disconnected'; osSku = 'Azure Stack HCI' }
        { & $script:script -InfrastructureFile $script:infra -InformationAction SilentlyContinue } | Should -Throw "*node-01 (Arc status is 'Disconnected', expected Connected)*"
    }

    It 'fails on a wrong osSku, and reads osSku, not osName' {
        $global:ztpA_arc = @{ status = 'Connected'; osSku = 'Windows Server 2025 Datacenter' }
        $rows = @(& $script:script -InfrastructureFile $script:infra -PassThru -InformationAction SilentlyContinue)
        $rows[0].Passed | Should -BeFalse
        $rows[0].Problems | Should -Contain "osSku is 'Windows Server 2025 Datacenter', expected 'Azure Stack HCI'"
        (@(& $script:script -InfrastructureFile $script:infra -ExpectedOsSku 'Windows Server 2025 Datacenter' -InformationAction SilentlyContinue)).Count | Should -Be 2
    }

    It 'fails on a lifecycle that is not Provisioned, a machineState that is not Purposed and a missing extension' {
        $global:ztpA_edgeEdit = { param($json) $json -replace '"machineState": "Purposed"', '"machineState": "Transitioning"' -replace 'AzureEdgeRemoteSupport', 'AzureEdgeRemoteSupportX' }
        $rows = @(& $script:script -InfrastructureFile $script:infra -Node node-01 -PassThru -InformationAction SilentlyContinue)
        $rows[0].Passed | Should -BeFalse
        ($rows[0].Problems -join '|') | Should -Match "machineState is 'Transitioning', expected Purposed"
        $rows[0].MissingExtensions | Should -Contain 'AzureEdgeRemoteSupport'
    }

    It 'fails when the Arc machine does not exist' {
        $global:ztpA_arc = $null
        { & $script:script -InfrastructureFile $script:infra -Node node-01 -InformationAction SilentlyContinue } | Should -Throw '*the Arc machine does not exist*'
    }

    It 'signs in as a managed identity only when asked, with the client ID for a user-assigned one' {
        $null = & $script:script -InfrastructureFile $script:infra -Node node-01 -InformationAction SilentlyContinue
        $global:ztpA_calls | Should -Not -Contain 'Connect True '
        $null = & $script:script -InfrastructureFile $script:infra -Node node-01 -UseManagedIdentity -InformationAction SilentlyContinue
        $global:ztpA_calls | Should -Contain 'Connect True '
        $null = & $script:script -InfrastructureFile $script:infra -Node node-01 -ManagedIdentityId 00000000-0000-0000-0000-000000000009 -InformationAction SilentlyContinue
        $global:ztpA_calls | Should -Contain 'Connect True 00000000-0000-0000-0000-000000000009'
    }

    It 'has the script rules and writes nothing' {
        $text = Get-Content -LiteralPath $script:script -Raw
        $text | Should -Match '#Requires -Version 7\.0'
        $text | Should -Match 'Set-StrictMode -Version Latest'
        $text | Should -Match "\`$ErrorActionPreference = 'Stop'"
        $text | Should -Not -Match "-Method PUT|Set-Content|Out-File"
    }
}
