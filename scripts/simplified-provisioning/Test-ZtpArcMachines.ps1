#Requires -Version 7.0
<#
.SYNOPSIS
Read-only verification of the Arc machines of a ZTP run, driven by the infrastructure file. Exits non-zero on any failure.
.DESCRIPTION
The Azure portal's "Ready to cluster" label is not a field. This script checks the fields behind it, for each node of the
infrastructure file (schema 5), so a run with a service principal or a managed identity can verify without the portal:
  - the edge machine's lifecycle is Provisioned and its machineState is Purposed;
  - the edge machine is Connected and its Arc machine exists and reads Connected;
  - the Arc machine's osSku is the expected one (osName reads windows on Azure Local; the product is in osSku);
  - the four mandatory Arc extensions are Succeeded: AzureEdgeDeviceManagement, AzureEdgeLifecycleManager,
    AzureEdgeRemoteSupport and AzureEdgeTelemetryAndDiagnostics.
It only sends GET requests (Invoke-AzRestMethod) and changes nothing, in Azure or on a node. Subscription and resource group
come from the file (provisioning.simplified.subscription_id and resource_group, else azure.*). Sign in first with
Connect-AzAccount (interactive, or -ServicePrincipal in the same session), or pass -UseManagedIdentity (with
-ManagedIdentityId for a user-assigned identity). It never prompts. A failed check throws, so the process exits non-zero.
.PARAMETER InfrastructureFile
The infrastructure.yml (schema 5) of the run.
.PARAMETER Node
Limit the check to these nodes. Default: every node of the file.
.PARAMETER ExpectedOsSku
The osSku the Arc machine must report. Default: Azure Stack HCI.
.PARAMETER ApiVersion
API version of the Microsoft.AzureStackHCI edge machines.
.PARAMETER UseManagedIdentity
Sign in as the host's managed identity (Connect-AzAccount -Identity).
.PARAMETER ManagedIdentityId
Client ID or resource ID of a user-assigned managed identity. Implies -UseManagedIdentity.
.PARAMETER PassThru
Return the rows even when a check fails (the script still throws after the rows are built unless this is set).
.EXAMPLE
./Test-ZtpArcMachines.ps1 -InfrastructureFile ./infrastructure.yml
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile,
    [string[]]$Node,
    [ValidateNotNullOrEmpty()][string]$ExpectedOsSku = 'Azure Stack HCI',
    [string]$ApiVersion = '2026-10-01',
    [switch]$UseManagedIdentity,
    [ValidatePattern('^[0-9a-fA-F-]{36}$|^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\.ManagedIdentity/userAssignedIdentities/[^/]+$')][string]$ManagedIdentityId,
    [switch]$PassThru
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ZtpEnvironment.Common.ps1')
. (Join-Path $PSScriptRoot 'ZtpAzure.Common.ps1')

if (-not (Test-Path -LiteralPath $InfrastructureFile -PathType Leaf)) { throw "Infrastructure file not found: $InfrastructureFile" }
$environment = Read-ZtpInfrastructure -Path $InfrastructureFile -ToolkitModulePath none
$ztp = $environment.ztp
$subscription = [string]$ztp.subscription_id
$resourceGroup = [string]$ztp.resource_group
if (-not $subscription -or -not $resourceGroup) { throw 'The infrastructure file names no subscription or resource group (azure.subscription_id, azure.resource_group).' }
$names = @(Resolve-ZtpNodeSelection -Environment $environment -Node $Node)

if ($ManagedIdentityId) { Connect-AzAccount -Identity -AccountId $ManagedIdentityId -WarningAction SilentlyContinue | Out-Null }
elseif ($UseManagedIdentity) { Connect-AzAccount -Identity -WarningAction SilentlyContinue | Out-Null }

$rows = foreach ($name in $names) {
    $problems = [System.Collections.Generic.List[string]]::new()
    $machine = Invoke-ZtpArm -Method GET -Path "/subscriptions/$subscription/resourceGroups/$resourceGroup/providers/Microsoft.AzureStackHCI/edgeMachines/$name" -ApiVersion $ApiVersion -AllowNotFound
    $status = Get-ZtpEdgeMachineStatus -Name $name -Machine $machine -Job $null
    $arc = $null
    if (-not $status.Exists) { $problems.Add('edge machine not found') }
    else {
        if ($status.Lifecycle -ne 'Provisioned') { $problems.Add("lifecycle is '$($status.Lifecycle)', expected Provisioned") }
        if ($status.MachineState -ne 'Purposed') { $problems.Add("machineState is '$($status.MachineState)', expected Purposed") }
        if ($status.Connectivity -ne 'Connected') { $problems.Add("connectivity is '$($status.Connectivity)', expected Connected") }
        if ($status.MissingExtensions.Count -gt 0) { $problems.Add("extensions not Succeeded: $($status.MissingExtensions -join ', ')") }
        if (-not $status.ArcMachineResourceId) { $problems.Add('the edge machine has no arcMachineResourceId') }
        else {
            $arc = Invoke-ZtpArm -Method GET -Path $status.ArcMachineResourceId -ApiVersion '2024-07-10' -AllowNotFound
            if (-not $arc) { $problems.Add('the Arc machine does not exist') }
            else {
                $arcStatus = [string](Get-ZtpPathValue $arc 'properties.status' '')
                $osSku = [string](Get-ZtpPathValue $arc 'properties.osSku' '')
                if ($arcStatus -ne 'Connected') { $problems.Add("Arc status is '$arcStatus', expected Connected") }
                if ($osSku -ne $ExpectedOsSku) { $problems.Add("osSku is '$osSku', expected '$ExpectedOsSku'") }
            }
        }
    }
    [pscustomobject]@{
        Node              = $name
        Lifecycle         = $status.Lifecycle
        MachineState      = $status.MachineState
        EdgeConnectivity  = $status.Connectivity
        ArcStatus         = if ($arc) { [string](Get-ZtpPathValue $arc 'properties.status' '') } else { '' }
        OsSku             = if ($arc) { [string](Get-ZtpPathValue $arc 'properties.osSku' '') } else { '' }
        MissingExtensions = @($status.MissingExtensions)
        Passed            = ($problems.Count -eq 0)
        Problems          = @($problems)
    }
}
$rows = @($rows)
$rows | Format-Table Node, Lifecycle, MachineState, EdgeConnectivity, ArcStatus, OsSku, Passed -AutoSize | Out-String | Write-Information -InformationAction Continue
$failed = @($rows | Where-Object { -not $_.Passed })
if ($failed.Count -gt 0 -and -not $PassThru) {
    throw "Arc verification failed: $(@($failed | ForEach-Object { "$($_.Node) ($($_.Problems -join '; '))" }) -join ' | ')"
}
$rows
