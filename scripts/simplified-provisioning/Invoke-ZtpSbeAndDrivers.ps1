#Requires -Version 7.0
<#
.SYNOPSIS
The last ZTP stage: side-loads the OEM SBE and installs the network drivers by calling the azurelocal-toolkit.
.DESCRIPTION
ZTP carries no SBE or driver code. This stage works out the delivery route with the toolkit's own helper,
Resolve-AzlSbeDeliveryRoute (scripts/common/node-configuration/AzlNodeConfiguration.psm1), from hardware.sbe of the
infrastructure file, and then runs the toolkit's OS configuration entry point, Invoke-AzureLocalOsConfiguration.ps1, for the
Sbe and Drivers steps only, with the ZTP handoff:

  winrm_copy  the default when a package is configured: the toolkit copies the files over WinRM (TCP 5985) from this host.
  node_pull   each node downloads the files from hardware.sbe.node_pull_url.
  skip/none   an explicit opt-out: nothing is copied and nothing is installed from the package. The stage ends as skipped.

Nothing is hardcoded: the route, the package share, the pull address and the credentials are keys of the infrastructure file,
read by the toolkit. The toolkit checks each node first and copies the package only when it is missing, so a rerun, or the
OS configuration Sbe step later, does not copy again.

Without -Execute, or with -WhatIf, the toolkit runs in Plan mode: it reads each node and reports what it would copy or
install, and changes nothing. With -Execute it runs in Apply mode. The toolkit is found under $env:AZL_TOOLKIT_ROOT, else in
a clone next to this repository. The vendor package must already be on the share (hardware.sbe.source_path).

Outputs one object per run: Route, Mode, Status (Planned, Applied or Skipped), Reason, Command and ExitCode. Exit code of the
toolkit other than 0 stops the stage.
.PARAMETER InfrastructureFile
The infrastructure.yml (schema 5) of the run.
.PARAMETER HandoffPath
The ztp-handoff.json written by the Handoff stage. Optional for a plan.
.PARAMETER Node
Limit the call to these nodes. Default: every node of the file.
.PARAMETER ReportDirectory
Where the toolkit writes its plan and run reports. Default: the toolkit's own (a folder in the temp directory).
.PARAMETER EventLogPath
The toolkit's OS configuration event feed. Default: the toolkit's own.
.PARAMETER Execute
Apply instead of plan.
.EXAMPLE
./Invoke-ZtpSbeAndDrivers.ps1 -InfrastructureFile ./infrastructure.yml -HandoffPath ./ztp-handoff.json -WhatIf
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile,
    [string]$HandoffPath,
    [string[]]$Node,
    [string]$ReportDirectory,
    [string]$EventLogPath,
    [switch]$Execute
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ZtpEnvironment.Common.ps1')

function Invoke-ZtpToolkitOsConfiguration {
    # Runs the toolkit's entry point in its own PowerShell (it ends with exit) and returns its exit code.
    param([Parameter(Mandatory)][string]$ScriptPath, [Parameter(Mandatory)][hashtable]$Parameters)
    # The parameters travel as JSON in the child's environment, so an array (-Step Sbe, Drivers) binds as an array and no
    # value needs quoting. The toolkit script ends with exit, so the child's exit code is the toolkit's.
    $env:ZTP_TOOLKIT_SCRIPT = $ScriptPath
    $env:ZTP_TOOLKIT_PARAMETERS = $Parameters | ConvertTo-Json -Compress -Depth 5
    try {
        $pwsh = (Get-Process -Id $PID).Path
        & $pwsh -NoProfile -Command '$p = $env:ZTP_TOOLKIT_PARAMETERS | ConvertFrom-Json -AsHashtable; & $env:ZTP_TOOLKIT_SCRIPT @p; exit $LASTEXITCODE' | Out-Host
    }
    finally {
        Remove-Item -Path Env:\ZTP_TOOLKIT_SCRIPT, Env:\ZTP_TOOLKIT_PARAMETERS -ErrorAction SilentlyContinue -WhatIf:$false
    }
    return [int]$LASTEXITCODE
}

if (-not (Test-Path -LiteralPath $InfrastructureFile -PathType Leaf)) { throw "Infrastructure file not found: $InfrastructureFile" }
$module = Find-ZtpToolkitFile -Relative 'scripts\common\node-configuration\AzlNodeConfiguration.psm1'
$entry = Find-ZtpToolkitFile -Relative 'scripts\deploy\04-cluster-deployment\phase-03-os-configuration\Invoke-AzureLocalOsConfiguration.ps1'
if (-not $module -or -not $entry) {
    $e = [System.InvalidOperationException]::new("The azurelocal-toolkit isn't found under $(Get-ZtpToolkitRoot) (needs scripts/common/node-configuration/AzlNodeConfiguration.psm1 and scripts/deploy/04-cluster-deployment/phase-03-os-configuration/Invoke-AzureLocalOsConfiguration.ps1). Set AZL_TOOLKIT_ROOT to a toolkit clone, or clone it next to this repository.")
    $e.Data['ZtpExit'] = 2
    throw $e
}

# The route, from the toolkit's helper over the parsed file (the toolkit's validator already ran in Invoke-ZtpEnvironment.ps1).
$environment = Read-ZtpInfrastructure -Path $InfrastructureFile -ToolkitModulePath none
$infrastructure = Get-ZtpEnvValue -Environment $environment -Path '_source.infrastructure'
Import-Module $module -Force
$route = [string](Resolve-AzlSbeDeliveryRoute -Infrastructure $infrastructure)
$configured = ([string](Get-ZtpEnvValue -Environment $infrastructure -Path 'hardware.sbe.delivery')).Trim()

if (-not $route) {
    $reason = if ($configured) { "hardware.sbe.delivery is '$configured': no SBE side-load and no drivers from it." } else { 'no SBE package is configured (hardware.sbe.source_path or bundle_path) or hardware.sbe.requirement is not_applicable: nothing to side-load.' }
    Write-Information -MessageData "[ztp] SBE and drivers skipped: $reason" -InformationAction Continue
    return [pscustomobject]@{ Route = ''; Mode = 'None'; Status = 'Skipped'; Reason = $reason; Command = ''; ExitCode = 0 }
}

$apply = $Execute -and $PSCmdlet.ShouldProcess("nodes of $InfrastructureFile", "Side-load the SBE ($route) and install the drivers through the azurelocal-toolkit")
$mode = if ($apply) { 'Apply' } else { 'Plan' }
$parameters = [ordered]@{ InfrastructureFile = $InfrastructureFile; Mode = $mode; Step = @('Sbe', 'Drivers') }
if ($HandoffPath) {
    if (-not (Test-Path -LiteralPath $HandoffPath -PathType Leaf)) { throw "Handoff file not found: $HandoffPath. Run the Handoff stage first." }
    $parameters.HandoffPath = $HandoffPath
}
if ($Node) { $parameters.Node = @($Node) }
if ($ReportDirectory) { $parameters.ReportDirectory = $ReportDirectory }
if ($EventLogPath) { $parameters.EventLogPath = $EventLogPath }
$command = "Invoke-AzureLocalOsConfiguration.ps1 $((@($parameters.Keys | ForEach-Object { $v = $parameters[$_]; "-$_ $(@($v) -join ',')" })) -join ' ')"
Write-Information -MessageData "[ztp] SBE and drivers, route $route, toolkit mode ${mode}: $command" -InformationAction Continue

$exit = Invoke-ZtpToolkitOsConfiguration -ScriptPath $entry -Parameters $parameters
if ($exit -ne 0) { throw "SBE and drivers: the toolkit's Invoke-AzureLocalOsConfiguration.ps1 (Sbe, Drivers; route $route; $mode) ended with exit code $exit. See its report and the output above." }
[pscustomobject]@{ Route = $route; Mode = $mode; Status = $(if ($apply) { 'Applied' } else { 'Planned' }); Reason = ''; Command = $command; ExitCode = $exit }
