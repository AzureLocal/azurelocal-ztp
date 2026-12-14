#Requires -Version 7.0
<#
.SYNOPSIS
Follows the ZTP provisioning: by default it prints how to watch the event file of the bootstrap watch and, as an option, the
AzureLocal Sonar command. With -MonitorWith Sonar it builds a Sonar config and starts Sonar. Plan by default.
.DESCRIPTION
ZTP and Sonar are standalone solutions. ZTP neither requires nor starts Sonar: no stage of the orchestrator calls this script, and
without -MonitorWith Sonar it needs no Sonar clone, no subscription and no node list. By default (-MonitorWith None) it prints the
command that follows the event file that Wait-ZtpBootstrapComplete.ps1 writes (Get-Content -Wait -Path <EventLogPath>) and, when
-SonarPath is given, the Sonar command it would run; it starts nothing and writes nothing.

Opt-in Sonar (-MonitorWith Sonar): builds a Sonar config (provisioningRoute simplified, the nodes of the node list, ztpEvents.path =
the event file) and starts Start-AzlSonar.ps1 from a clone of the Sonar repository (main;
https://github.com/AzureLocal/azurelocal-sonar, docs at https://azurelocal.cloud/azurelocal-sonar/ztp). Sonar then shows, in one page, the ZTP events
(Mounted, Booting, MaintenanceEnvironmentRunning, VoucherWritten, ReadyForPortal) in its log pane and, once the edge machines
exist, their ProvisionOs jobs and lifecycle stages read from Azure (read-only; sign in with Connect-AzAccount first). Sonar
only reads; this script changes nothing but the generated config file, and only with -Execute.
A Sonar without the ztpEvents option ignores the key and still shows the edge machines; the events stay in the file.
.PARAMETER IdentityModel
The identity model written into the generated Sonar config (identityModel): ActiveDirectory (default) or LocalIdentity. Only used with -MonitorWith Sonar.
.PARAMETER MonitorWith
None (default): print how to follow the event file, and the Sonar command when -SonarPath is given. Sonar: build the config and, with -Execute, start Sonar
(needs -SonarPath, -SubscriptionId, -ResourceGroupName and -NodesFile).
.PARAMETER SonarPath
Folder of the Sonar repository (contains Start-AzlSonar.ps1). Only for Sonar: -MonitorWith Sonar, or to print the Sonar command.
.PARAMETER SubscriptionId
Subscription of the resource group the edge machines are created in.
.PARAMETER ResourceGroupName
Resource group of the edge machines.
.PARAMETER NodesFile
Node list (name, service_tag, bmc_address; optional management_ip is used as the node address).
.PARAMETER NodeName
Nodes to follow (default: all).
.PARAMETER EventLogPath
The event file of Wait-ZtpBootstrapComplete.ps1 (default ./ztp-events.jsonl).
.PARAMETER ClusterName
Label Sonar shows (default ztp-provisioning).
.PARAMETER SonarConfigPath
Where the generated Sonar config is written (default ./ztp-sonar.config.json).
.PARAMETER Port
Local port of the Sonar page.
.PARAMETER Credential
The node log account for Sonar's log tailer, handed to Start-AzlSonar.ps1 -Credential (credential.source parameter). With it Sonar
does not wait at a prompt, so a run with no console works. Without -Credential the source is prompt (the default), unless
-CredentialSource says otherwise.
.PARAMETER CredentialSource
prompt (asked at start; the default), parameter (-Credential; chosen automatically when -Credential is given) or keyvault
(-CredentialVault, -UsernameSecret and -PasswordSecret, names only; Sonar reads them with the signed-in Azure account and
needs Az.KeyVault). The log account is only used once the deployment starts (Validate and Deploy); following the provisioning
needs no node account, so on an unattended run give one of the two non-prompt sources.
.PARAMETER CredentialVault
keyvault source: the name of the Key Vault that holds the log account. A name, never a value.
.PARAMETER UsernameSecret
keyvault source: the name of the secret that holds the user name.
.PARAMETER PasswordSecret
keyvault source: the name of the secret that holds the password.
.PARAMETER NoBrowser
Do not open the browser.
.PARAMETER Record
Also record the run to this file (replayable with Start-AzlSonar.ps1 -Replay).
.PARAMETER Execute
With -MonitorWith Sonar: write the config and start Sonar. Without it the config and the command are printed. Has no effect with -MonitorWith None.
.EXAMPLE
./Start-ZtpMonitor.ps1 -EventLogPath ./ztp-events.jsonl
.EXAMPLE
./Start-ZtpMonitor.ps1 -MonitorWith Sonar -SonarPath D:\git\azurelocal-sonar -SubscriptionId 00000000-0000-0000-0000-000000000000 -ResourceGroupName rg-iic-azl-01 -NodesFile ./nodes.json -Execute
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', 'CredentialSource', Justification = 'A source name (prompt, parameter or keyvault), not a secret.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', 'CredentialVault', Justification = 'The name of a Key Vault, not a secret.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', 'PasswordSecret', Justification = 'The name of a Key Vault secret, never its value.')]
[CmdletBinding()]
param(
    [ValidateSet('ActiveDirectory', 'LocalIdentity')][string]$IdentityModel = 'ActiveDirectory',
    [ValidateSet('None', 'Sonar')][string]$MonitorWith = 'None',
    [string]$SonarPath,
    [ValidatePattern('^$|^[0-9a-fA-F-]{36}$')][string]$SubscriptionId,
    [string]$ResourceGroupName,
    [string]$NodesFile,
    [string[]]$NodeName,
    [string]$EventLogPath = (Join-Path (Get-Location) 'ztp-events.jsonl'),
    [string]$ClusterName = 'ztp-provisioning',
    [string]$SonarConfigPath = (Join-Path (Get-Location) 'ztp-sonar.config.json'),
    [ValidateRange(1, 65535)][int]$Port = 8642,
    [pscredential]$Credential,
    [ValidateSet('prompt', 'parameter', 'keyvault')][string]$CredentialSource,
    [string]$CredentialVault,
    [string]$UsernameSecret,
    [string]$PasswordSecret,
    [switch]$NoBrowser,
    [string]$Record,
    [switch]$Execute
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ZtpVirtualUsb.Common.ps1')

if ($MonitorWith -eq 'None') {
    "ZTP does not require or start Sonar. Follow the provisioning events with:"
    "  Get-Content -Wait -Path $([System.IO.Path]::GetFullPath($EventLogPath))"
    "Optional: AzureLocal Sonar (a separate solution, https://github.com/AzureLocal/azurelocal-sonar) shows the same events with the edge machines read from Azure. Run:"
    "  $PSCommandPath -MonitorWith Sonar -SonarPath <sonar clone> -SubscriptionId <subscription id> -ResourceGroupName <resource group> -NodesFile <nodes file> -EventLogPath $EventLogPath [-Execute]"
    return
}
foreach ($need in 'SonarPath', 'SubscriptionId', 'ResourceGroupName', 'NodesFile') {
    if (-not (Get-Variable -Name $need -ValueOnly)) { throw "-MonitorWith Sonar needs -$need." }
}
$start = Join-Path $SonarPath 'Start-AzlSonar.ps1'
if (-not (Test-Path -LiteralPath $start)) { throw "Start-AzlSonar.ps1 not found in $SonarPath. Pass the folder of the azurelocal-sonar repository." }
$raw = Import-ZtpNodeFile -Path $NodesFile
$list = @(Get-ZtpNodeList -Nodes $raw -NodeName $(if ($NodeName) { $NodeName } else { @($raw | ForEach-Object { if ($_ -is [System.Collections.IDictionary]) { $_['name'] } else { $_.name } }) }))
$address = @{}
foreach ($n in $raw) {
    $name = if ($n -is [System.Collections.IDictionary]) { $n['name'] } else { $n.name }
    $mgmt = if ($n -is [System.Collections.IDictionary]) { $n['management_ip'] } else { $n.PSObject.Properties['management_ip']?.Value }
    $address[[string]$name] = [string]$mgmt
}
$nodes = foreach ($n in $list) {
    $a = if ($address[$n.Name]) { $address[$n.Name] } else { $n.BmcAddress }
    if (-not $a) { throw "Node $($n.Name) has neither management_ip nor bmc_address." }
    [ordered]@{ name = $n.Name; address = $a }
}
$nodes = @($nodes)
$nodes[0].seed = $true
# The node log account: prompt (Sonar asks and waits), parameter (-Credential) or keyvault (names only). Never a value in the file.
$source = if ($CredentialSource) { $CredentialSource } elseif ($Credential) { 'parameter' } else { 'prompt' }
if ($source -eq 'parameter' -and -not $Credential) { throw "-CredentialSource parameter needs -Credential." }
if ($source -eq 'keyvault' -and -not ($CredentialVault -and $UsernameSecret -and $PasswordSecret)) { throw '-CredentialSource keyvault needs -CredentialVault, -UsernameSecret and -PasswordSecret (names only).' }
if ($source -ne 'keyvault' -and ($CredentialVault -or $UsernameSecret -or $PasswordSecret)) { throw '-CredentialVault, -UsernameSecret and -PasswordSecret go with -CredentialSource keyvault.' }
$config = [ordered]@{
    subscriptionId    = $SubscriptionId.ToLowerInvariant()
    resourceGroup     = $ResourceGroupName
    clusterName       = $ClusterName
    provisioningRoute = 'simplified'
    identityModel     = $IdentityModel
    pollSeconds       = 20
    nodes             = $nodes
    ztpEvents         = [ordered]@{ path = [System.IO.Path]::GetFullPath($EventLogPath) }
    credential        = [ordered]@{ source = $source }
}
if ($source -eq 'keyvault') { $config.credential.vault = $CredentialVault; $config.credential.usernameSecret = $UsernameSecret; $config.credential.passwordSecret = $PasswordSecret }
$sonarArgs = @{ ConfigPath = $SonarConfigPath; Port = $Port }
if ($NoBrowser) { $sonarArgs.NoBrowser = $true }
if ($Record) { $sonarArgs.Record = $Record }
if ($source -eq 'parameter') { $sonarArgs.Credential = $Credential }
if (-not $Execute) {
    "PLAN: write $SonarConfigPath :"
    ($config | ConvertTo-Json -Depth 6)
    "PLAN: & $start $(($sonarArgs.GetEnumerator() | Where-Object { $_.Key -ne 'Credential' } | ForEach-Object { if ($_.Value -is [bool]) { "-$($_.Key)" } else { "-$($_.Key) $($_.Value)" } }) -join ' ')$(if ($source -eq 'parameter') { ' -Credential <the log account you passed>' })   (read-only; sign in with Connect-AzAccount first)"
    return
}
$folder = Split-Path -Parent $SonarConfigPath
if ($folder -and -not (Test-Path -LiteralPath $folder)) { $null = New-Item -ItemType Directory -Path $folder -Force }
$config | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $SonarConfigPath -Encoding utf8NoBOM
& $start @sonarArgs
