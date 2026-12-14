# Script parameter reference

> Every stage script in `scripts/simplified-provisioning/`, with every parameter, its type, whether it is required, its default and what it does. Generated from the scripts' own comment-based help, so it matches the code. Open a script's header for the same text.

Most operators run only `Invoke-ZtpEnvironment.ps1`, which reads the [infrastructure file](environment-file.md) and calls the orchestrator, which calls the stage scripts. The stage scripts are also usable on their own: each one is a plan unless it is given `-Execute`, takes its inputs as parameters and writes its result to the pipeline or to a file, so you can run one stage again, or use one outside a full run. Which stage uses which script is in the [Stage reference](stages/index.md); the orchestrator's stage controls and state file are in the [Orchestrator reference](orchestrator.md).

The three layers:

| Layer | Script | Reads | Writes |
| --- | --- | --- | --- |
| Entry point | `Invoke-ZtpEnvironment.ps1` | `infrastructure.yml` (schema 5) or its ZTP cut | The orchestrator's settings file and node list, then runs the orchestrator |
| Orchestrator | `Invoke-ZtpProvisioning.ps1` | A settings JSON (`-ConfigPath`), a node list (`-NodesFile`), the state file | The state file, `ztp-events.jsonl`, `ztp-handoff.json`, `ztp-cluster-inputs.yaml` |
| Stage scripts | The rest of this page | Their own parameters | The images, vouchers, BIOS and device change logs, Azure resources |

Credentials and passwords are never keys of a file: they come in as `PSCredential` or `SecureString` parameters.





## Contents

- [Convert-ZtpHandoffToClusterInputs](#convert-ztphandofftoclusterinputs)
- [Get-ZtpBmcJob](#get-ztpbmcjob)
- [Get-ZtpBootSetting](#get-ztpbootsetting)
- [Get-ZtpBootstrapIso](#get-ztpbootstrapiso)
- [Get-ZtpOsImage](#get-ztposimage)
- [Invoke-ZtpAzureProvisioning](#invoke-ztpazureprovisioning)
- [Invoke-ZtpEnvironment](#invoke-ztpenvironment)
- [Invoke-ZtpPrepareMedia](#invoke-ztppreparemedia)
- [Invoke-ZtpProvisioning](#invoke-ztpprovisioning)
- [Invoke-ZtpSbeAndDrivers](#invoke-ztpsbeanddrivers)
- [Mount-ZtpVirtualUsb](#mount-ztpvirtualusb)
- [New-ZtpHandoff](#new-ztphandoff)
- [New-ZtpVirtualUsbImage](#new-ztpvirtualusbimage)
- [Publish-MaintenanceIso](#publish-maintenanceiso)
- [Read-ZtpVoucherFromImage](#read-ztpvoucherfromimage)
- [Reset-ZtpBmc](#reset-ztpbmc)
- [Reset-ZtpBootSequence](#reset-ztpbootsequence)
- [Restore-ZtpBios](#restore-ztpbios)
- [Set-ZtpBios](#set-ztpbios)
- [Set-ZtpDeviceConfiguration](#set-ztpdeviceconfiguration)
- [Set-ZtpManagementAddress](#set-ztpmanagementaddress)
- [Start-MaintenanceBoot](#start-maintenanceboot)
- [Start-ZtpMonitor](#start-ztpmonitor)
- [Test-ProvisionedMachines](#test-provisionedmachines)
- [Test-ZtpArcMachines](#test-ztparcmachines)
- [Update-ArcMachineNames](#update-arcmachinenames)
- [Wait-ZtpBootstrapComplete](#wait-ztpbootstrapcomplete)
- [Wait-ZtpMachineReady](#wait-ztpmachineready)
- [Wait-ZtpVoucher](#wait-ztpvoucher)

## Convert-ZtpHandoffToClusterInputs

Turns ztp-handoff.json into the change the cluster deployment needs in infrastructure.yml: nodes[].arc_machine_name and deployment.solution_version. Prints the change, and with -InfrastructureFile writes it into that file.

<details><summary>Full description</summary>

```text
The cluster deployment reads nodes[].arc_machine_name (to build the Arc node resource IDs, and in its pre-Deploy Arc-name
gate) and deployment.solution_version (the release to install) from infrastructure.yml. ZTP names each Arc machine after
its node unless the file says otherwise, and the handoff records the name Azure actually has (on the live runs
<device-id>-1), together with the build the maintenance image installed. This script is the one step that carries the
handoff into the file the next tools read.

Without -InfrastructureFile it only prints the patch (YAML by default, or JSON) and optionally writes it to -OutputPath:
no Azure, no hardware, no file other than -OutputPath is touched. With -InfrastructureFile it applies the patch with the
toolkit's AzlInfrastructureEdit module ($env:AZL_TOOLKIT_ROOT, else an azurelocal-toolkit clone next to this repository):
only those values change, comments, order and quoting stay. The new content is written to a temporary file in the same folder and
swapped in, so a failed write never leaves a half-written file. No backup is left next to the file by default (no stray
<file>.bak.* in a repository or working folder): with -BackupDirectory the previous file is copied there first, as
<file name>.<time>.bak. A file
without a deployment block gets one at the end. Nothing is written when a node of the handoff is not in the file or a key
cannot be set: the run stops and lists them. -WhatIf shows the change without writing it.

Reads handoff schema 2 (New-ZtpHandoff.ps1 now) and schema 1 (before ZTP ended at the Network stage); a schema 1 handoff's
sbe block is ignored: the SBE comes from hardware.sbe of the infrastructure file, which the last stage (Sbe) hands to the toolkit.
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-HandoffPath` | String | yes |  | ztp-handoff.json from New-ZtpHandoff.ps1. |
| `-Format` | String | no | `'Yaml'` | Yaml (default) or Json: the printed patch. |
| `-Only` | String[] | no |  | Emit and apply only these keys: nodes (nodes[].arc_machine_name) or deployment (deployment.solution_version). Default: both. |
| `-OutputPath` | String | no |  | Also write the printed patch here. |
| `-InfrastructureFile` | String | no |  | The infrastructure.yml to change. Without it nothing but the printed patch is produced. |
| `-BackupDirectory` | String | no |  | Optional folder (created when missing; keep it outside the repository, or in an ignored folder) that receives a copy of the infrastructure file as &lt;file name>.&lt;UTC time>.bak before it is changed. Without it no backup is written. Needs -InfrastructureFile. |

```powershell
./Convert-ZtpHandoffToClusterInputs.ps1 -HandoffPath ./ztp-handoff.json -InfrastructureFile ./infrastructure.yml
./Convert-ZtpHandoffToClusterInputs.ps1 -HandoffPath ./ztp-handoff.json -Only nodes
```

## Get-ZtpBmcJob

Lists the job queue of each node's BMC (read-only), optionally waiting until no job is active.

<details><summary>Full description</summary>

```text
For each node of the infrastructure file it reads the manager's job collection (<manager>/Jobs, the iDRAC job queue; else
the standard /redfish/v1/JobService/Jobs) and returns one row per job: Node, Bmc, JobId, Name, JobType, JobState,
PercentComplete, Message, StartTime, EndTime, Active. A job is active until its state is Completed,
CompletedWithErrors, Failed, RebootFailed, RebootCompleted, Cancelled or Exception. Use it to see the BIOS configuration
jobs the Boot and Restore stages (Set-ZtpBios.ps1, Restore-ZtpBios.ps1) or Reset-ZtpBootSequence.ps1 leave on a BMC.
Only GET requests (and the Redfish session) are sent; nothing changes.
Keys read: nodes[].name, nodes[].bmc.ip_address, hardware.bmc.username, .password, .verify_certificate.
Exit codes: 0 read; 1 a BMC could not be read, or -Wait ran out of time; 2 the file, a node or the login is missing or not
usable (nothing was sent to any BMC).
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-InfrastructureFile` | String | yes |  | The master infrastructure.yml (schema 5). Required: there is no default path. |
| `-NodeName` | String[] | no |  | Nodes to read (nodes[].name). Default: every node in the file. |
| `-Credential` | PSCredential | no |  | The BMC login. Without it the login is the secret references in hardware.bmc, read by the toolkit's resolver. Never asked. |
| `-JobState` | String[] | no |  | Return only jobs in these states (for example Running, Scheduled). |
| `-RecentMinutes` | Int32 | no | `0` | Return only jobs that started in the last N minutes (a job without a start time is kept). |
| `-Wait` | switch | no |  | Read again every -PollSeconds until no node has an active job, for at most -TimeoutMinutes. |
| `-PollSeconds` | Int32 | no | `30` | Seconds between reads with -Wait (default 30). |
| `-TimeoutMinutes` | Int32 | no | `60` | Longest wait with -Wait (default 60). When it runs out the last rows are returned and the exit code is 1. |

```powershell
./Get-ZtpBmcJob.ps1 -InfrastructureFile D:\ztp\infrastructure.yml -JobState Running, Scheduled
./Get-ZtpBmcJob.ps1 -InfrastructureFile D:\ztp\infrastructure.yml -NodeName iic-node-01 -RecentMinutes 30 -Wait
```

## Get-ZtpBootSetting

Reads each node's boot settings through its BMC (read-only): power state, boot mode, one-time boot override, boot order and boot options.

<details><summary>Full description</summary>

```text
Use it when a node didn't boot from its virtual USB image, before and after Reset-ZtpBootSequence.ps1, or to see an
override a stopped run left. Mount-ZtpVirtualUsb.ps1 -Action Status shows the image and the override only; this shows the
whole boot configuration. One row per node: Node, Bmc, PowerState, BootMode, OverrideEnabled, OverrideTarget, BootOrder,
Options (Id, DisplayName, Enabled, Reference, Stale), StaleCount, Error. An option is stale when the firmware shows it as
'Unavailable: ...' (a device that is gone). Only GET requests (and the Redfish session) are sent; nothing changes.
Keys read: nodes[].name, nodes[].bmc.ip_address, hardware.bmc.username, .password, .verify_certificate.
Exit codes: 0 read; 1 a BMC could not be read (its row carries the error); 2 the file, a node or the login is missing or
not usable (nothing was sent to any BMC).
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-InfrastructureFile` | String | yes |  | The master infrastructure.yml (schema 5). Required: there is no default path. |
| `-NodeName` | String[] | no |  | Nodes to read (nodes[].name). Default: every node in the file. |
| `-Credential` | PSCredential | no |  | The BMC login. Without it the login is the secret references in hardware.bmc, read by the toolkit's resolver. Never asked. |

```powershell
./Get-ZtpBootSetting.ps1 -InfrastructureFile D:\ztp\infrastructure.yml | Format-List
```

## Get-ZtpBootstrapIso

Resolves, downloads and verifies the newest Azure Local maintenance (bootstrap) ISO. Plan by default.

<details><summary>Full description</summary>

```text
Resolve: probes https://aka.ms/aep/installeros/<YYMM> (HEAD, no redirects) for the last -MonthsBack calendar months. A published
month redirects to a blob on a Microsoft download host; an unpublished month redirects to a search page and is ignored.
"Latest" is the highest published train whose month is 01..12 and not after the current calendar month (never the highest
string); preview trains (a month above 12) count only with -IncludePreview; -MaxTrain caps the train.
Download: the blob (a zip with usb_prep.exe, provision-os.iso and readme.txt, or for older trains the ISO itself) goes to
<CacheDirectory>/bootstrap/<version>/ with resume (<file>.partial plus an HTTP Range request) and progress; then the zip
structure is checked, provision-os.iso is extracted and checked for the ISO 9660 signature.
Integrity: Microsoft publishes no hash for this download. The first good download is recorded as a trust-on-first-use
manifest (bootstrap-manifest.json: version, url, sha256, size, downloadedUtc, isoPath, isoSha256, etag, lastModified). A later
run reuses the cached ISO only when its SHA256 still equals the manifest; a re-download of the same version whose SHA256
differs from the manifest is refused unless -RefreshTrust. This detects corruption, truncation and a changed publication; it
does not detect a poisoned first download (see docs/concepts/bootstrap-media.md).
Without -Execute the script only resolves (read-only HEAD requests) and prints what it would download and where.
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-Version` | String | no | `'latest'` | latest (default), a train (2610), a build (10.2610.0.3061) or an https download URL on a Microsoft download host. |
| `-CacheDirectory` | String | yes |  | Cache root. The download lands in &lt;CacheDirectory>/bootstrap/&lt;version>/. |
| `-IncludePreview` | switch | no |  | Also consider preview trains (month above 12). |
| `-MaxTrain` | String | no |  | Highest train to consider (for example 2609 to stay on the train of a given solution release). |
| `-MonthsBack` | Int32 | no | `24` | How many calendar months back to probe (default 24). |
| `-KeepArchive` | switch | no |  | Keep the downloaded zip after the ISO is extracted (default: delete it, the ISO and the manifest remain). |
| `-RefreshTrust` | switch | no |  | Accept a changed publication: re-download and replace the recorded hash. |
| `-Execute` | switch | no |  | Download and verify. Without it nothing is written. |

```powershell
./Get-ZtpBootstrapIso.ps1 -CacheDirectory D:\ZtpDownloads
(./Get-ZtpBootstrapIso.ps1 -CacheDirectory D:\ZtpDownloads -Execute).IsoPath
```

## Get-ZtpOsImage

Lists the Azure Local OS images simplified machine provisioning offers, or resolves one version (read-only).

<details><summary>Full description</summary>

```text
Reads Microsoft.AzureStackHCI/locations/<location>/osImages?solution-type=HCI (the portal's "software version" list) under
the current Az context. Without -Version every image is returned, newest first. With -Version one row is returned:
  latest          newest release build (12.YYMM with a calendar month; a preview build has a non-calendar month,
                  for example 12.26NN with NN above 12, and is skipped)
  latest-preview  newest of all, preview builds included
  <version>       an exact validated solution recipe version (12.2609.1003.7, the edge machine osProfile.vsrVersion)
                  or composed image version (12.2609.0.3009)
The edge machine takes VsrVersion. Nothing is changed.
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-SubscriptionId` | String | yes |  | Subscription the catalog is read in (the provisioning subscription). |
| `-Location` | String | yes |  | Provisioning region (preview: eastus). |
| `-Version` | String | no |  | latest, latest-preview or an exact version; omit to list. |
| `-ApiVersion` | String | no | `'2026-10-01'` | Microsoft.AzureStackHCI api-version (edgeMachines and osImages: 2026-10-01 or later). |

```powershell
./Get-ZtpOsImage.ps1 -SubscriptionId 00000000-0000-0000-0000-000000000000 -Location eastus
(./Get-ZtpOsImage.ps1 -SubscriptionId 00000000-0000-0000-0000-000000000000 -Location eastus -Version latest).VsrVersion
```

## Invoke-ZtpAzureProvisioning

Azure half of simplified machine provisioning: site, site configuration and edge machines from the ownership vouchers, then waits until every node is ready to cluster. Stages: Prereqs -> Validate -> Plan -> Execute -> Watch.

<details><summary>Full description</summary>

```text
Deploys bicep/main.bicep, a template equivalent to the one the Azure portal deploys (site, Microsoft.Edge configuration
with network, time, connectivity and security settings, configurationReference, Azure Local resource provider role, one
edgeMachines per node, the edge machine's constrained role delegations on the resource group and on the Key Vault).
Inputs: a parameters file (-ParameterFile, JSON in the ARM parameters format, see bicep/main.example.parameters.json, or a
.bicepparam compiled with az bicep build-params) plus the script parameters. The run adds only run-time values, in memory:
  ownership_vouchers  node -> base64 of the voucher .pem bytes (secure object; never written, never printed)
  os_version          validated solution recipe version resolved from osImages?solution-type=HCI (-OsVersion)
  create_site / create_configuration  false when the site / configuration already exists (-SiteMode Auto, the default)
  node_filter         nodes whose edge machine does not exist yet (an existing edge machine is never re-PUT)
Stages:
  Prereqs   az with Bicep, Az.Resources, Az.KeyVault.
  Validate  az bicep build of the template and a read of the parameters file.
  Plan      read-only: OS image, existing site/configuration/edge machines, voucher files, provisioning admin secret
            (by name), then ARM what-if. The default run stops here.
  Execute   with -Execute only: writes the provisioning admin secret into the vault when it is missing (from
            -AdminPassword, in memory), submits the deployment, then Watch.
  Watch     Wait-ZtpMachineReady.ps1 until every node is Provisioned and ready to cluster (-RetryProvisionOs with
            -Execute resubmits a failed jobs/ProvisionOs), then Update-ArcMachineNames.ps1 (rows; writes
            -ArcMachineNameMapPath with -Execute). Resumes an interrupted run; never submits the deployment.
Sign in first (Connect-AzAccount); the operator needs Contributor and Role Based Access Control Administrator (or Owner) on
the resource group. The Microsoft.DeviceOnboarding/AzureLocalZTP feature and the resource providers must be registered.
Preview: East US only. Proven end to end live (Dell AX-760, 2026-11): the scripted claim, and the single ProvisionOs
resubmit after a failed first install attempt.
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-Stage` | String | no | `'All'` | One stage, or All (Prereqs, Validate, Plan; Execute and Watch only with -Execute). |
| `-SubscriptionId` | String | yes |  | Subscription of the deployment (for example 00000000-0000-0000-0000-000000000000). |
| `-ResourceGroupName` | String | yes |  | Resource group of the site, configuration and edge machines (for example rg-iic-azl-01). |
| `-ParameterFile` | String | yes |  | Parameters file, see bicep/main.example.parameters.json. |
| `-VoucherPath` | String | yes |  | Folder with &lt;serial>.pem or &lt;serial>\*.pem per node (Read-ZtpVoucherFromImage.ps1 -OutputDirectory writes this layout). |
| `-OsVersion` | String | no | `'latest'` | latest, latest-preview, a validated solution recipe version or a composed image version. |
| `-SiteMode` | String | no | `'Auto'` | Auto (create only what is missing), Create (always PUT the site and configuration), Reuse (require both to exist). |
| `-Node` | String[] | no |  | Limit the run to these node names. |
| `-DeploymentName` | String | no | `'ztp-provisioning'` | Name of the resource group deployment. |
| `-AdminPassword` | SecureString | no |  | Provisioning administrator password; written to the Key Vault secret only when that secret is missing and only with -Execute. Never written to a file. |
| `-ApiVersion` | String | no | `'2026-10-01'` | Microsoft.AzureStackHCI api-version for the GETs and the poller (edgeMachines and jobs: 2026-10-01). |
| `-TimeoutMinutes` | Int32 | no | `180` | Watch budget. |
| `-PollIntervalSeconds` | Int32 | no | `60` | Watch poll interval. |
| `-RetryProvisionOs` | switch | no |  | Watch: resubmit a failed jobs/ProvisionOs once (needs -Execute). |
| `-ArcMachineNameMapPath` | String | no |  | Watch: JSON file that receives the node -> Arc machine name map (with -Execute). |
| `-Execute` | switch | no |  | Approval to change Azure (secret, deployment, ProvisionOs retry). Without it the run stops after Plan. |

```powershell
./Invoke-ZtpAzureProvisioning.ps1 -SubscriptionId 00000000-0000-0000-0000-000000000000 -ResourceGroupName rg-iic-azl-01 -ParameterFile ./bicep/main.parameters.json -VoucherPath D:\ZtpVouchers
./Invoke-ZtpAzureProvisioning.ps1 -SubscriptionId 00000000-0000-0000-0000-000000000000 -ResourceGroupName rg-iic-azl-01 -ParameterFile ./bicep/main.parameters.json -VoucherPath D:\ZtpVouchers -AdminPassword $adminPassword -ArcMachineNameMapPath ./arc-machine-names.json -Execute
./Invoke-ZtpAzureProvisioning.ps1 -Stage Watch -SubscriptionId 00000000-0000-0000-0000-000000000000 -ResourceGroupName rg-iic-azl-01 -ParameterFile ./bicep/main.parameters.json -VoucherPath D:\ZtpVouchers -RetryProvisionOs -Execute
```

## Invoke-ZtpEnvironment

One command from the infrastructure file to machines ready to join a cluster, for the nodes you name.

<details><summary>Full description</summary>

```text
Reads infrastructure.yml (azurelocal-toolkit schema 5, the only input), writes ZTP's settings, node list and Bicep
    parameters, creates the cluster resource group, reads the BMC login (and the maintenance password, when the file names
    one) through the toolkit's secret resolver, finds this server's address as the BMCs reach it, then runs
    Invoke-ZtpProvisioning.ps1. Before the claim, the Device stage (Set-ZtpDeviceConfiguration.ps1) sets each static
    management address on the port with the node's management MAC in the maintenance environment, through the Configurator
    App's REST service; a node without a maintenance address is found by scanning for the service and matching its MAC.
    With static_method device (the default) the site is Automatic and the claim carries no Manual adapter, so that static
    is the only one. A failed OS install is resubmitted once automatically. After Ready to cluster, the Network stage
    (Set-ZtpManagementAddress.ps1) checks each static management address on the port with the node's management MAC
    through Azure's per-NIC API and moves it there if needed. The Restore stage sets the BIOS values that were changed for
    the install only (bios_during_provisioning) back, restarts the node and waits until it is Connected again. ZTP ends
    at the Handoff: each machine is Provisioned in Azure and Arc-connected, with its management address on the management
    port. The last stage (Sbe) then calls the azurelocal-toolkit to side-load the OEM SBE into C:\SBE and install the network
    drivers (hardware.sbe.delivery: winrm_copy, node_pull or skip). The static management address by MAC, DHCP off on the
    other ports, DNS and time on the host, and the deployment admin are OS configuration (azurelocal-toolkit Phase 03), which
    comes next, before Validate and Deploy:
    https://azurelocal.cloud/docs/implementation/04-cluster-deployment/phase-03-os-configuration/. The provisioned OS
    names the ports Port0 to Port6, so find them by MAC there. The SBE settings (hardware.sbe) are read by the last stage, through the toolkit.

    Secrets: hardware.bmc.username and .password and provisioning.simplified.maintenance_password are secret references
    (keyvault://, env://, file:// or command://) read by the toolkit's one resolver, scripts/common/secrets/AzlSecret.psm1,
    found under $env:AZL_TOOLKIT_ROOT, else in an azurelocal-toolkit clone next to this repository. They stay SecureStrings
    and are never written. provisioning.simplified.admin.password is a keyvault:// reference that Azure reads itself.
    Nothing prompts.

    Without -Execute it writes the generated files and shows ZTP's plan. Nothing changes in Azure or on a node, and no
    secret is read.
    With -Execute it REINSTALLS the named nodes. Run it elevated, because it creates the share, a local account and a
    firewall rule. The signed-in account needs Owner, or Contributor and Role Based Access Control Administrator, on the
    resource group, and rights to delegate on the vault that holds the administrator secret.

    Exit codes: 0 done; 2 an input problem (a missing file, a file that isn't schema 5, the toolkit's secret resolver not
    found, a secret reference that can't be used); any other failure throws (exit code 1 under pwsh -File).
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-InfrastructureFile` | String | yes |  | The infrastructure file: the azurelocal-toolkit infrastructure.yml, schema 5 (_metadata.schema_version 5.x). Validated with the toolkit's module when the toolkit is found ($env:AZL_TOOLKIT_ROOT, else a clone next to this repository), and always with ZTP's own checks. Any other file stops the run with exit code 2. Start from the toolkit's config/variables/examples/infrastructure.example.yml or infrastructure.ztp.example.yml; docs/reference/environment-file.md lists the keys ZTP reads. |
| `-Node` | String[] | no |  | Nodes to provision (nodes[].name). Defaults to every node in the infrastructure file. |
| `-From` | String | no |  | Stage to resume from: Resolve, Media, Boot, Bootstrap, Vouchers, Device, Azure, Ready, Network, Restore or Handoff (each runs with every later one). |
| `-MediaPath` | String | no |  | Where the maintenance ISO, node images (about 4 GB each), vouchers and run state are kept. Overrides provisioning.simplified.media_path; without either, %ProgramData%\AzureLocalZtp\&lt;provisioning.simplified.site_name>\media. Refused inside a git working tree; created when missing. |
| `-EvidencePath` | String | no |  | Where the event log (ztp-events.jsonl, which monitors follow), the change logs and the run transcript go. Overrides provisioning.simplified.evidence_path; without either, %ProgramData%\AzureLocalZtp\&lt;provisioning.simplified.site_name>\evidence. Refused inside a git working tree; created when missing. |
| `-ValidatorPath` | String | no |  | An extra validator for the infrastructure file, run with -ConfigFile &lt;file> and expected to leave a non-zero exit code on failure. Optional, and only when given: no validator is looked for by default. The built-in check (and the toolkit's validator, when the toolkit is found) always runs first. |
| `-UseManagedIdentity` | switch | no |  | Sign in as the system-assigned managed identity of this host (-ManagedIdentityId picks a user-assigned one). Otherwise it uses the current Az sign-in, so a service principal signs in with Connect-AzAccount first. |
| `-AllowDefaultMaintenancePassword` | switch | no |  | Explicit opt-in for an isolated bench: with -Execute, continue although provisioning.simplified.maintenance_password isn't set, so the maintenance environment keeps Microsoft's published default password. Without it, a run that reaches the Media or Device stage and has no maintenance password stops with exit code 2 before anything changes. |
| `-ManagedIdentityId` | String | no |  | The client ID or the resource ID of a user-assigned managed identity attached to this host (Connect-AzAccount -Identity -AccountId). Implies -UseManagedIdentity. Without it, -UseManagedIdentity uses the host's system-assigned identity. A host with several managed identities needs it. A managed identity belongs to one tenant: it signs in only to the tenant of the host's subscription, so a host in another tenant cannot use its identity for the cluster's tenant (use a service principal there). |
| `-Execute` | switch | no |  | Make the changes. Without it this is a plan. |

```powershell
./Invoke-ZtpEnvironment.ps1 -InfrastructureFile ./infrastructure.yml
./Invoke-ZtpEnvironment.ps1 -InfrastructureFile ./infrastructure.yml -Node node-02 -Execute
```

## Invoke-ZtpPrepareMedia

Prepares everything the boot stage needs, driven only by the config file: newest maintenance ISO and one verified virtual USB image per node. Plan by default.

<details><summary>Full description</summary>

```text
1. Get-ZtpBootstrapIso.ps1  resolve the newest maintenance ISO, download with resume, verify (TOFU manifest).
  2. New-ZtpVirtualUsbImage.ps1  one raw GPT + FAT32 (CDROM) image per node from the ISO.
  3. Test-ZtpMediaImage       read-back check of every image (GPT, label, boot files).
Then it prints the plan or the result. Config keys are those of config/simplified-provisioning/ztp-provisioning.example.json
(NodesFile, BootstrapCacheDirectory, BootstrapVersion, IncludePreview, MaxBootstrapTrain, SourcePath, ImageDirectory,
ImageNamePrefix, RebuildImages); keys it does not use are ignored. No SBE on the media: the maintenance ISO has no slot for one; the
last stage (Sbe) side-loads it through the toolkit (see docs/concepts/bootstrap-media.md).
A parameter wins over the file. Without -Execute only read-only HEAD requests are made and nothing is written.
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-ConfigPath` | String | yes |  | JSON settings file (no secrets). |
| `-EdgeUserPassword` | SecureString | no |  | Optional password for the maintenance environment's edgeuser account (only its SHA-512 crypt hash enters the image). |
| `-StageScriptRoot` | String | no | `$PSScriptRoot` | Folder of the stage scripts (default: this folder). Tests point it at stubs. |
| `-Execute` | switch | no |  | Download, stage and build. |

```powershell
./Invoke-ZtpPrepareMedia.ps1 -ConfigPath ./ztp-provisioning.json
./Invoke-ZtpPrepareMedia.ps1 -ConfigPath ./ztp-provisioning.json -Execute
```

## Invoke-ZtpProvisioning

Zero-touch provisioning of Azure Local machines, end to end: Resolve -> Media -> Boot -> Bootstrap -> Vouchers -> Device -> Azure -> Ready -> Network -> Restore -> Handoff -> Sbe.

<details><summary>Full description</summary>

```text
One orchestrator over the stage scripts in this folder. Every input is a parameter, or a key of the same name in a JSON
settings file (-ConfigPath; see config/simplified-provisioning/ztp-provisioning.example.json). A parameter wins over the
file; nothing is hardcoded.
  Resolve   Get-ZtpBootstrapIso.ps1: finds, downloads and verifies the newest maintenance ISO into -BootstrapCacheDirectory;
            its version, URL and SHA256 go to the stage evidence. Runs only when -BootstrapCacheDirectory is set; otherwise
            -SourcePath must name the ISO and the stage is recorded as skipped. The SBE is not on the media: the last stage
            (Sbe) side-loads it. The OS install also discovers an SBE of its own (the ProvisionOs job's SBEDiscoveryDownload
            step), which does not replace the side-load.
  Media     New-ZtpVirtualUsbImage.ps1 -NodeName: one virtual-USB image per node (<ImageNamePrefix><node>.img in
            -ImageDirectory) from the maintenance ISO (-SourcePath), GPT with one FAT32 partition labelled CDROM.
  Boot      Start-MaintenanceBoot.ps1: sets each node's BIOS attributes from the node list's bios first (Set-ZtpBios.ps1:
            only what differs, applied at a reset, logged to bios-changes.jsonl beside -EventLogPath),
            shares the images read-write in place (one account, TCP 445 only from the BMCs),
            inserts each node's image on the BMC USB-stick slot read-write, proves the attach, sets a one-time boot to
            that slot and power-cycles every node at once (iDRAC 7.30: the RFS write attribute and the vFDD / Once-Floppy
            boot, see Mount-ZtpVirtualUsb.ps1). Needs -ConfirmNotClustered: the maintenance environment
            reinstalls the machine.
  Bootstrap Wait-ZtpBootstrapComplete.ps1: one read-only watch over Redfish power, boot and virtual-media state, the BMC log, the
            voucher in the image and the Azure prerequisites; structured events go to -EventLogPath (Mounted, Booting,
            MaintenanceEnvironmentRunning, VoucherWritten, ReadyForPortal). Every node must reach ReadyForPortal.
  Vouchers  Wait-ZtpVoucher.ps1: waits until the maintenance environment wrote \vouchers\<serial>\*.pem into each image,
            ejects the media, writes <serial>.pem into -VoucherDirectory. -VoucherFolder takes vouchers downloaded with
            the Configurator App instead (it only works if the USB export did not happen). Then the share, its firewall
            rule and account are removed (-KeepShare keeps them).
  Device    Set-ZtpDeviceConfiguration.ps1: in the maintenance environment, before the claim, sets each static management
            address on the port with the node's management MAC through the Configurator App's REST service
            (https://<maintenance address>:20001/BootstrapOobeService, edgeuser and -EdgeUserPassword, required with -Execute).
            A static node without a maintenance_address is found by scanning its maintenance_scan_range (else the management
            subnet) on TCP 20001 and matching its management MAC; dhcp and preconfigured nodes without one are skipped.
            Changes are logged to device-changes.jsonl beside -EventLogPath.
  Azure     Invoke-ZtpAzureProvisioning.ps1 stages Prereqs, Validate, Plan, Execute: site, site configuration and edge
            machines claimed with the vouchers. Refuses to submit when a voucher is missing.
  Ready     Invoke-ZtpAzureProvisioning.ps1 -Stage Watch: waits until every machine is ready to cluster and returns (or,
            with -ArcMachineNameMapPath, writes) each node's Arc machine name; then Test-ProvisionedMachines.ps1.
  Network   Set-ZtpManagementAddress.ps1, verify-only: reads each edge machine's networkAdapters report, finds the
            management port by MAC and compares it with the file (static: the address, Static; dhcp_reservation: the
            address, or any DHCP address without one; dhcp and preconfigured: reported only). Each node's result
            (managementAddressVerified and a reason) is recorded in the state file for the handoff. A static address the
            OS install reset to DHCP (it resets every port) is Deferred: OS configuration sets it by MAC. Nothing is
            changed and no Microsoft job is waited on. -ApplyThroughAzure (opt-in, unreliable: the job never started on two
            live runs) moves a static address through jobs/ApplyConfiguration instead, logs the changes to
            network-changes.jsonl beside -EventLogPath, and fails the stage when a static address isn't set.
  Restore   Restore-ZtpBios.ps1: sets each BIOS value changed for the install only (the node list's bios_restore, from
            bios_during_provisioning) back to hardware.bios or to the value the Boot stage saved in the state file before
            changing it; PATCH OnReset, restart through Redfish, wait until the BIOS reports them. Then, after
            -RestoreSettleMinutes, waits until every Arc machine is Connected and every edge machine still ready to cluster
            (the Ready stage's watch and check). Events: stage Restore, BiosRestoreStarted, BiosRestored, BiosRestoreFailed.
            Without bios_during_provisioning it is a no-op that says so.
  Handoff   New-ZtpHandoff.ps1 writes -HandoffPath (ztp-handoff.json: only what Azure generated during ZTP: edge machine
            and Arc machine names and IDs, the site, the installed solution version, each node's Network result and the BIOS
            values Restore set back); Convert-ZtpHandoffToClusterInputs.ps1 writes -ClusterInputsPath (the patch for
            infrastructure.yml: nodes[].arc_machine_name and deployment.solution_version; run it with -InfrastructureFile to
            apply it). Nothing is clustered here.
  Sbe       The last stage. Invoke-ZtpSbeAndDrivers.ps1 calls the azurelocal-toolkit (Invoke-AzureLocalOsConfiguration.ps1,
            steps Sbe and Drivers, with the handoff) to side-load the OEM SBE into C:\SBE on each node and install the network
            drivers. The route is the toolkit's own answer (Resolve-AzlSbeDeliveryRoute) to hardware.sbe.delivery of
            -InfrastructureFile: winrm_copy (default when a package is configured), node_pull, or skip/none (the stage is
            recorded as skipped). The vendor package must already be on the share (hardware.sbe.source_path). Without
            -Execute, and with -WhatIf, the toolkit runs in Plan mode and changes nothing.
ZTP ends here: each machine is Provisioned in Azure and Arc-connected, has the SBE and network drivers (unless the route is
skip), and the handoff says whether its management address is verified on the management port (by MAC). OS configuration (the
static management address by MAC, the SBE check, DHCP and the gateway off on the other ports, DNS and time, the deployment
admin) comes next, before Validate and Deploy: azurelocal-toolkit Phase 03, documented at
https://azurelocal.cloud/docs/implementation/04-cluster-deployment/phase-03-os-configuration/.
Plan by default: without -Execute the stage table and the command of every stage are printed, and the next stage shows its
own plan (Media, Boot, Device, Azure, Network, Restore and Sbe have a plan mode; Vouchers and Ready are waits). Nothing changes.
With -Execute each stage runs, its result is checked (an image per node, every node booted read-write, a valid voucher per
node, deployment accepted, every node ready and its Arc machine verified) and recorded in the state file; the next stage
starts only after that. A rerun resumes at the first stage that did not complete. -Stage runs one stage again; -From runs
a stage and every later one again; -ResetState forgets the recorded stages.
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-Stage` | String | no | `'All'` | One stage to run (again), or All (resume from the state file). |
| `-From` | String | no |  | Run this stage and every later stage, whatever the state file says. |
| `-ConfigPath` | String | no |  | JSON settings file whose keys are parameter names of this script (no secrets: credentials and passwords are parameters). |
| `-NodesFile` | String | no |  | Node list (name, service_tag, bmc_address); see config/simplified-provisioning/nodes.example.json. |
| `-NodeName` | String[] | no |  | Nodes to provision (default: every node in -NodesFile). |
| `-SourcePath` | String | no |  | Maintenance ISO from the Microsoft download, or a folder with its extracted contents. |
| `-BootstrapCacheDirectory` | String | no |  | Resolve: download cache of the maintenance ISO. Empty = no Resolve; -SourcePath must name the ISO. |
| `-BootstrapVersion` | String | no | `'latest'` | Resolve: latest (default), a train (2610), a build or a Microsoft download URL. |
| `-IncludePreview` | switch | no |  | Resolve: also consider preview trains. |
| `-MaxBootstrapTrain` | String | no |  | Resolve: highest train to consider. |
| `-Oem` | String | no |  | OEM definition in config/oem (config/oem/&lt;Oem>.json): the BMC log services and signals the Bootstrap watch reads, and how the Boot stage boots the USB-stick slot once (bmc.usbBootOnce). No default: the vendor is a deployment fact. Invoke-ZtpEnvironment.ps1 passes hardware.vendor of the infrastructure file; the Boot and Bootstrap stages stop without it. |
| `-EventLogPath` | String | no | `(Join-Path (Get-Location) 'ztp-events.jsonl')` | Bootstrap: JSON-lines event file (Sonar follows it). |
| `-BootstrapTimeoutMinutes` | Int32 | no | `120` | Bootstrap: overall budget. |
| `-BootstrapVoucherTimeoutMinutes` | Int32 | no | `90` | Bootstrap: budget until a valid voucher appears. |
| `-SkipAzureCheck` | switch | no |  | Bootstrap: do not check the Azure prerequisites (feature, providers, catalog). |
| `-Location` | String | no | `'eastus'` | Bootstrap: region of the catalog check (preview: eastus). |
| `-InfrastructureFile` | String | no |  | Sbe: the infrastructure.yml (schema 5); the toolkit reads hardware.sbe from it. Invoke-ZtpEnvironment.ps1 writes it into the settings file. |
| `-HandoffPath` | String | no | `(Join-Path (Get-Location) 'ztp-handoff.json')` | Handoff: ztp-handoff.json (also read by the Sbe stage). |
| `-ClusterInputsPath` | String | no | `(Join-Path (Get-Location) 'ztp-cluster-inputs.yaml')` | Handoff: the infrastructure.yml patch (nodes[].arc_machine_name, deployment.solution_version) for the cluster deployment (.yaml or .json). |
| `-ImageDirectory` | String | no |  | Folder of the per-node images; shared in place to the BMCs. |
| `-ImageNamePrefix` | String | no | `'ztp-usb-'` | Image file-name prefix. |
| `-ShareHost` | String | no |  | Address of this host as the BMCs reach it. |
| `-ShareName` | String | no | `'ztp-virtual-usb'` | SMB share of the images. |
| `-VoucherDirectory` | String | no |  | Where &lt;serial>.pem are written (Vouchers) and read (Azure). |
| `-VoucherFolder` | String | no |  | Fallback: folder with vouchers downloaded with the Configurator App. |
| `-VoucherWaitMinutes` | Int32 | no | `120` | Vouchers wait budget. |
| `-BmcCredential` | PSCredential | no |  | BMC account (Boot, Vouchers eject). |
| `-EdgeUserPassword` | SecureString | no |  | Optional password of the maintenance environment's edgeuser account (only its SHA-512 crypt hash enters the image). The Device stage signs in with it. Required with -Execute for the Media and Device stages: without it the run stops before any stage runs, because the maintenance environment would keep Microsoft's published default password. |
| `-AllowDefaultMaintenancePassword` | switch | no |  | Explicit opt-in (isolated bench only): with -Execute, run the Media and Device stages with no -EdgeUserPassword, so the maintenance environment keeps its published default password. |
| `-RfsWriteAttribute` | switch | no |  | Also set the iDRAC RFS WriteProtected attributes to Read Write before the insert. |
| `-ConfirmNotClustered` | switch | no |  | Required for the Boot stage with -Execute: confirms the machines carry no cluster to keep. |
| `-SkipCertificateCheck` | switch | no |  | Accept the BMCs' self-signed certificates. |
| `-RebuildImages` | switch | no |  | Media: replace existing image files (never after Boot: the images then hold the vouchers). |
| `-KeepShare` | switch | no |  | Vouchers: keep the read-write share, firewall rule and account. |
| `-SubscriptionId` | String | no |  | Azure subscription of the site and the edge machines. |
| `-ResourceGroupName` | String | no |  | Resource group of the site and the edge machines. |
| `-ParameterFile` | String | no |  | ARM parameters (.json) or .bicepparam for bicep/main.bicep; see bicep/main.example.parameters.json. |
| `-OsVersion` | String | no | `'latest'` | latest, latest-preview or a validated solution recipe version. |
| `-SiteMode` | String | no | `'Auto'` | Auto (create what is missing), Create, Reuse. |
| `-DeploymentName` | String | no | `'ztp-provisioning'` | ARM deployment name. |
| `-AdminPassword` | SecureString | no |  | Provisioning administrator password, written to the Key Vault only when its secret is missing. |
| `-RetryProvisionOs` | switch | no |  | Ready: resubmit a failed jobs/ProvisionOs once (with -Execute). |
| `-ArcMachineNameMapPath` | String | no |  | Ready: JSON file that receives node -> Arc machine name (with -Execute). |
| `-ReadyTimeoutMinutes` | Int32 | no | `180` | Ready: polling budget. |
| `-PollIntervalSeconds` | Int32 | no | `60` | Ready and Network: poll interval. |
| `-DeviceTimeoutMinutes` | Int32 | no | `30` | Device: how long the maintenance environment may take to report the static address. |
| `-NetworkTimeoutMinutes` | Int32 | no | `60` | Network with -ApplyThroughAzure: how long each ApplyConfiguration job may take, and then the adapter to report its result. |
| `-ApplyThroughAzure` | switch | no |  | Network: opt-in, unreliable. Move a static management address that isn't on the management port there through Azure's jobs/ApplyConfiguration, and fail the stage when it isn't set. On two live runs (Dell AX-760, build 2610) the job never started ("Job is not yet triggered as other jobs are still running") and Azure marked it Failed after about 35 minutes. Without it the stage only verifies, and OS configuration sets the address. |
| `-RestoreSettleMinutes` | Int32 | no | `5` | Restore: how long to wait after the BIOS restart before checking that the Arc machines are Connected again (an Arc machine reads Connected for a while after its host went down). The check then needs a new connection: the machine's LastStatusChange after the restart (Test-ProvisionedMachines.ps1 -ConnectedSince), repeated every -PollIntervalSeconds for up to -ReadyTimeoutMinutes. |
| `-BiosTimeoutMinutes` | Int32 | no | `30` | Boot and Restore: how long to wait for a node's BIOS to report the new values after the restart. |
| `-BootstrapStallMinutes` | Int32 | no | `0` | Bootstrap: how long the BMC may show no change before the watch reports a stall (default: the stage script's 20). |
| `-AdaptersTimeoutMinutes` | Nullable`1 | no |  | Network: how long to wait for each edge machine to report its network adapters, 0 to 240 minutes. 0 reads once and does not wait; leaving it unset keeps the stage script's 10. Invoke-ZtpEnvironment.ps1 always writes it (ztp.timeouts.adapters_minutes, default 10). |
| `-ImageSizeGB` | Int32 | no | `0` | Media: size of each virtual USB image in GiB (0 = the stage script's 4). |
| `-ShareAccountName` | String | no |  | Boot and Vouchers: the local account the BMCs sign in to the share with (default: the stage script's svc-ztp-media). |
| `-AllowedSourceAddress` | String[] | no | `@()` | Boot: extra addresses or subnets allowed to reach TCP 445 on this host beside the BMC addresses, as the host sees them after any address translation on the path (a hub firewall with source NAT). Default: none. |
| `-MaintenancePort` | Int32 | no | `0` | Device: TCP port of the maintenance environment's Configurator service (0 = the stage script's 20001). |
| `-MaintenanceUser` | String | no |  | Device: the Configurator service's user name (default: the stage script's edgeuser). |
| `-StatePath` | String | no | `(Join-Path (Get-Location) 'ztp-provisioning.state.json')` | Run state file (default ./ztp-provisioning.state.json). |
| `-ResetState` | switch | no |  | Forget the recorded stages before this run. |
| `-StageScriptRoot` | String | no | `$PSScriptRoot` | Folder of the stage scripts (default: this folder). Tests point it at stubs. |
| `-Execute` | switch | no |  | Change the machines, this host's share and Azure. Without it only the plan is shown. |

```powershell
./Invoke-ZtpProvisioning.ps1 -ConfigPath ./ztp-provisioning.json
./Invoke-ZtpProvisioning.ps1 -ConfigPath ./ztp-provisioning.json -BmcCredential $bmc -AdminPassword $admin -ConfirmNotClustered -SkipCertificateCheck -Execute
./Invoke-ZtpProvisioning.ps1 -ConfigPath ./ztp-provisioning.json -BmcCredential $bmc -Stage Vouchers -VoucherFolder D:\Downloads\vouchers -Execute
```

## Invoke-ZtpSbeAndDrivers

The last ZTP stage: side-loads the OEM SBE and installs the network drivers by calling the azurelocal-toolkit.

<details><summary>Full description</summary>

```text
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
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-InfrastructureFile` | String | yes |  | The infrastructure.yml (schema 5) of the run. |
| `-HandoffPath` | String | no |  | The ztp-handoff.json written by the Handoff stage. Optional for a plan. |
| `-Node` | String[] | no |  | Limit the call to these nodes. Default: every node of the file. |
| `-ReportDirectory` | String | no |  | Where the toolkit writes its plan and run reports. Default: the toolkit's own (a folder in the temp directory). |
| `-EventLogPath` | String | no |  | The toolkit's OS configuration event feed. Default: the toolkit's own. |
| `-Execute` | switch | no |  | Apply instead of plan. |

```powershell
./Invoke-ZtpSbeAndDrivers.ps1 -InfrastructureFile ./infrastructure.yml -HandoffPath ./ztp-handoff.json -WhatIf
```

## Mount-ZtpVirtualUsb

Inserts each node's maintenance virtual-USB image READ-WRITE on its iDRAC USB-stick slot, boots it once, ejects it, or shows its state.

<details><summary>Full description</summary>

```text
Mount: Redfish VirtualMedia.InsertMedia of //<ShareHost>/<ShareName>/<ImageNamePrefix><node>.img on the manager's
USB-stick (RemovableDisk) slot over CIFS with WriteProtected=false (with -RfsWriteAttribute, which iDRAC 7.30 needs, the
manager attribute RFS.<n>.WriteProtected = Read Write instead), then a read-back that proves the image is attached, then a
one-time boot to that slot (Usb where the BMC offers it; otherwise what the OEM definition's bmc.usbBootOnce says, for
iDRAC 7.30 in config/oem/dell.json ServerBoot.1.FirstBootDevice=vFDD plus the Once/Floppy override, confirmed before the
reset) and, with -Restart, a power-cycle (ForceRestart when on, On
when off). The image stays inserted after the maintenance environment installs itself on the boot disk: its setup
service writes the ownership voucher back to the one writable USB drive it finds (\vouchers\<serial>\), so the slot must
stay attached and writable until Wait-ZtpVoucher.ps1 sees the voucher.
Eject: VirtualMedia.EjectMedia on the USB-stick slot that holds this node's image (another image is left alone unless
-Force), so the image file is closed before Read-ZtpVoucherFromImage.ps1 opens it.
Status: Inserted, Image, WriteProtected, power state and boot override per node (read-only).

-RfsWriteAttribute additionally sets the iDRAC attributes RFS.<n>.WriteProtected to 'Read Write' before the insert
(restored to 'Read Only' on Eject), for firmware that ignores WriteProtected in InsertMedia (the 7.30 registry exposes
the attribute). The share needs change rights for the share account: Publish-MaintenanceIso.ps1 -ReadWrite.

BMC addresses come from the bmc_address of each node in -Nodes or -NodesFile (or -BmcAddress for one node); the BMC account is\n-Credential. The share credential is the in-memory PSCredential that Publish-MaintenanceIso.ps1 returns.\nWithout -Execute only the plan is printed and no session is opened (no BMC call, no credential needed).
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-NodeName` | String[] | yes |  | Node names (the names in -Nodes or -NodesFile; they select the per-node image &lt;ImageNamePrefix>&lt;node>.img). |
| `-Action` | String | no | `'Mount'` | Mount, Eject or Status. |
| `-ShareHost` | String | no |  | Address of the share host as the iDRACs reach it (Mount). |
| `-ShareName` | String | no | `'ztp-virtual-usb'` | SMB share that holds the per-node images. |
| `-ImageNamePrefix` | String | no | `'ztp-usb-'` | File-name prefix of the per-node images. |
| `-ShareCredential` | PSCredential | no |  | Share account credential (Publish-MaintenanceIso.ps1 Credential). Sent only in the InsertMedia body. |
| `-ReadOnly` | switch | no |  | Insert write-protected (the proven boot; the maintenance environment then cannot write the voucher back). |
| `-RfsWriteAttribute` | switch | no |  | Also set RFS.&lt;n>.WriteProtected = Read Write before the insert (Read Only again on Eject). |
| `-Restart` | switch | no |  | Power-cycle each node into the one-time USB boot after mounting. |
| `-ConfirmNotClustered` | switch | no |  | Confirms the restart cannot disrupt a cluster: the maintenance boot reinstalls the machine. |
| `-Force` | switch | no |  | Eject the USB-stick slot even when it holds another image. |
| `-Nodes` | Object[] | no |  | Node objects { name, bmc_address } (service_tag is not needed here). |
| `-NodesFile` | String | no |  | JSON (or YAML) node list, see config/simplified-provisioning/nodes.example.json. |
| `-BmcAddress` | String | no |  | One BMC address instead of the node list (exactly one -NodeName). |
| `-Credential` | PSCredential | no |  | BMC account (required with -Execute). |
| `-SkipCertificateCheck` | switch | no |  | Accept the BMC's self-signed certificate. |
| `-Oem` | String | no |  | OEM definition in config/oem (config/oem/&lt;Oem>.json; hardware.vendor of the infrastructure file). Its bmc.usbBootOnce says how to boot the USB-stick slot once on a BMC that offers no Usb override target. No default: without it such a BMC fails the mount before the restart. |
| `-Execute` | switch | no |  | Make the changes; without it only the plan is printed. |

```powershell
$share = ./Publish-MaintenanceIso.ps1 -IsoPath D:\ZtpVirtualUsb\ztp-usb-node-01.img -SharePath D:\ZtpVirtualUsb -ShareName ztp-virtual-usb -ShareHost 192.0.2.10 -AllowedBmcAddress 198.51.100.11 -ReadWrite -Execute
./Mount-ZtpVirtualUsb.ps1 -NodeName node-01 -NodesFile ./nodes.json -Credential $bmcCredential -ShareHost 192.0.2.10 -ShareName ztp-virtual-usb -ShareCredential $share.Credential -Restart -ConfirmNotClustered -SkipCertificateCheck -Execute
./Mount-ZtpVirtualUsb.ps1 -NodeName node-01 -BmcAddress 198.51.100.11 -Credential $bmcCredential -Action Eject -SkipCertificateCheck -Execute
```

## New-ZtpHandoff

Writes ztp-handoff.json: what Azure generated during ZTP, once every machine is ready to cluster. Plan by default.

<details><summary>Full description</summary>

```text
Reads (GET only) each edge machine and its ProvisionOs job, requires every machine to be ready to cluster, and records
only what Azure generated during ZTP, never a value the infrastructure file already holds:
  nodes[]   name, serial, edgeMachineName, edgeMachineId, arcMachineName, arcMachineResourceId, arcMachineResourceGroup,
            ready, and the Network stage's result: managementAddressVerified (true when the management port, the port
            with the management MAC, carries the infrastructure file's address) and managementAddressReason (why not, in
            plain language: the mode, the port, its MAC, what it has now and what the file expects; null when verified),
            biosRestored: the BIOS attributes the Restore stage set back (attribute -> value; empty when none),
            biosRestoreComplete (false when the node list expected attributes to be set back and Restore did not confirm
            every one) and biosNotRestored (those attribute names), so an unfinished restore is visible to the next tool,
            managementMode { mode (A, B, C or null), name, ipAssignment }: A Reserved (dhcp_reservation), B Static with
            DHCP, C Static without management DHCP; null without a node list, and
            networkAdapters[]: every port as Azure reports it after the install (edgeMachines/<node>/networkAdapters
            reportedProperties): name (the OS name), macAddress, description, roles and fileName (the file's port with
            that MAC; empty and null when the file doesn't list it), isManagement, ipAssignment (Dhcp, Static or
            none), ipAddress, prefix, subnetMask, gateway, and expected { ipAssignment, ipAddress } from the file.
            virtualMedia { checked, unmounted, state, image }: with -BmcCredential and -Execute the last thing the run does to a
            node's BMC: the USB-stick virtual media is ejected, read back, and the result is recorded here and as a
            MediaUnmounted (or MediaStillMounted) event; checked is false when no BMC login was given,
            The fields after biosRestored are additive: schemaVersion stays 2, and a reader of the earlier fields
            (Convert-ZtpHandoffToClusterInputs.ps1, the toolkit's Read-AzlHandoff) reads it unchanged.
  solution  vsrVersion: the solution build actually installed (the infrastructure file may say latest).
  subscriptionId, resourceGroup, site { resourceId, name }, schemaVersion (2), generatedUtc, tool.
The bootstrap ISO and timestamps aren't here: they are in the run's state file, stage evidence and event log. The ports'
addresses after the install are, because they are what OS configuration starts from. A short table per node (ports, MACs,
roles, address now, expected) is also printed.
Feed it to Convert-ZtpHandoffToClusterInputs.ps1 -InfrastructureFile to write nodes[].arc_machine_name and
deployment.solution_version into infrastructure.yml. The handoff holds Azure resource IDs of your subscription: keep it out of source control.
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-SubscriptionId` | String | yes |  | Subscription of the edge machines. |
| `-ResourceGroupName` | String | yes |  | Resource group of the edge machines. |
| `-NodeName` | String[] | yes |  | Edge machine names (the node host names). |
| `-Nodes` | Object[] | no |  | Node objects { name, service_tag, bmc_address } to record the serial numbers. |
| `-NodesFile` | String | no |  | Node list file for the serial numbers. |
| `-ManagementAddressCheck` | Object[] | no |  | The Network stage's result per node, as the orchestrator records it: { node, verified, reason } (hashtables or objects). A node without one is recorded as not verified. |
| `-RestoredBios` | IDictionary | no | `@{}` | Node name -> (BIOS attribute -> value) the Restore stage set back, as the orchestrator records it. |
| `-BmcCredential` | PSCredential | no |  | The BMC account. With it and -Execute, the virtual media is unmounted from every node (Mount-ZtpVirtualUsb.ps1 -Action Eject, which reads the slot back and stops if it still reports Inserted), read again (-Action Status) and reported in the handoff and the event log. Without it the handoff says virtualMedia.checked is false. |
| `-SkipCertificateCheck` | switch | no |  | Accept the BMC's self-signed certificate (passed to Mount-ZtpVirtualUsb.ps1). |
| `-ImageNamePrefix` | String | no | `'ztp-usb-'` | File-name prefix of the per-node images (the Media stage's). |
| `-EventLogPath` | String | no |  | The run's event file. When given, each node's media state is appended as an event a monitor can show. |
| `-HandoffPath` | String | no | `(Join-Path (Get-Location) 'ztp-handoff.json')` | Output file (default ./ztp-handoff.json). |
| `-ApiVersion` | String | no | `'2026-10-01'` | Microsoft.AzureStackHCI api-version for edgeMachines. |
| `-Execute` | switch | no |  | Write the file. Without it the content is returned and nothing is written. |

```powershell
./New-ZtpHandoff.ps1 -SubscriptionId 00000000-0000-0000-0000-000000000000 -ResourceGroupName rg-iic-azl-01 -NodeName node-01,node-02 -NodesFile ./nodes.json -Execute
```

## New-ZtpVirtualUsbImage

Builds the Azure Local maintenance-environment "USB drive" as a raw disk image (.img) for iDRAC virtual media, one per node.

<details><summary>Full description</summary>

```text
Microsoft's usb_prep.exe writes a USB stick as GPT with ONE FAT32 partition labelled CDROM (grub: search --label CDROM;
kernel: root=live:LABEL=CDROM) and copies the maintenance ISO's contents onto it. This script writes the same layout
into a file in pure PowerShell (no usb_prep.exe, no diskpart, no VHD), so the iDRAC can present it on its USB-stick
(RemovableDisk) slot. An ISO on the iDRAC CD slot failed in testing (sr0 medium errors); the USB-stick image boots.

One image per node: the maintenance environment writes the ownership voucher back into the media it booted from
(\vouchers\<serial>\*.pem), so each node needs its own file. With -NodeName the images are named
<ImageNamePrefix><node name>.img; the first is built and the others are byte copies.

With -EdgeUserPassword (a SecureString) the SHA-512 crypt hash is written to
prov_config\download\hash_password.txt (ASCII, no BOM, no newline). The installer copies prov_config/download to
/var/staging/roesetup/download/ and /usr/sbin/init_roe_custom.sh sets it as edgeuser's password; without it edgeuser
stays locked. The password itself is never written.

Without -Execute only the plan is printed. An ISO source is mounted read-only with Mount-DiskImage (run elevated), or
pass a folder that already holds the ISO's contents.
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-SourcePath` | String | yes |  | The maintenance-environment ISO (provision-os.iso from the Microsoft download) or a folder with its extracted contents. |
| `-OutputPath` | String | yes |  | The .img file to write (single image). |
| `-NodeName` | String[] | yes |  | Node names to build one image each for (for example node-01, node-02). |
| `-OutputDirectory` | String | yes |  | Folder for the per-node images (for example the folder Publish-MaintenanceIso.ps1 -ReadWrite shares). |
| `-ImageNamePrefix` | String | no | `'ztp-usb-'` | File-name prefix of the per-node images. |
| `-EdgeUserPassword` | SecureString | no |  | Password for the maintenance environment's edgeuser account (console and SSH access for troubleshooting). |
| `-SizeBytes` | Int64 | no | `4GB` | Image size (whole MiB). The maintenance ISO needs about 1 GiB; 4 GiB is the size that booted on Dell 16G servers. |
| `-ClusterSize` | Int32 | no | `4096` | FAT32 allocation unit in bytes. |
| `-VolumeLabel` | String | no | `'CDROM'` | FAT32 volume label; the maintenance boot looks for CDROM. |
| `-Force` | switch | no |  | Replace existing image files. |
| `-Execute` | switch | no |  | Build the images; without it only the plan is printed. |

```powershell
./New-ZtpVirtualUsbImage.ps1 -SourcePath D:\Media\roe\provision-os.iso -NodeName node-01,node-02 -OutputDirectory D:\ZtpVirtualUsb -EdgeUserPassword (Get-AzKeyVaultSecret -VaultName kv-iic-mgmt-01 -Name maintenance-password).SecretValue -Execute
(Invoke-ZtpEnvironment.ps1 passes the password it reads from provisioning.simplified.maintenance_password through the toolkit's resolver.)
./New-ZtpVirtualUsbImage.ps1 -SourcePath D:\Media\roe\extracted -OutputPath D:\ZtpVirtualUsb\ztp-usb.img -Execute
```

## Publish-MaintenanceIso

Publishes the maintenance-environment ISO on a read-only SMB share the iDRACs mount as virtual media, or removes it.

<details><summary>Full description</summary>

```text
Microsoft's documented route writes the maintenance ISO to a USB stick with usb_prep.exe. The no-USB route used here
mounts the same content as iDRAC virtual media, and Redfish InsertMedia can only read a network path. This script
stages the files for that (an ISO on the iDRAC CD slot failed in testing; use per-node .img files, see below):
  - copies the ISO into a dedicated folder and proves the copy has the source SHA-256;
  - creates or resets a dedicated local account with a new random password that lives only in this process and is
    returned as a PSCredential (never written to disk, a vault or a log; every publish rotates it);
  - shares the folder read-only to that account only (no Everyone, no write) with matching NTFS read rights;
  - opens TCP 445 inbound only from the listed BMC addresses.
The returned object carries the CIFS image path and credential that Mount-ZtpVirtualUsb.ps1 takes. -Remove takes the
share, firewall rule and account away again. Without -Execute only the plan is printed. Run elevated on the host whose
address the iDRACs reach.
Virtual USB (Mount-ZtpVirtualUsb.ps1): pass the per-node .img files and -ReadWrite. The maintenance environment writes the
ownership voucher back into the image, so the account gets change rights on the share and Modify on the folder (still
that one account only, still only from the listed BMC addresses). Files already in -SharePath are published in place
(no copy); their SHA-256 is still returned.
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-IsoPath` | String[] | yes |  | The maintenance-environment ISO from the Microsoft download (Azure Local > Get started > Try provisioning > View Downloads), or one or more raw USB images (.img) from New-ZtpVirtualUsbImage.ps1. |
| `-ShareHost` | String | yes |  | Address of this host as seen from the iDRACs (management address over the VPN). |
| `-AllowedBmcAddress` | String[] | yes |  | iDRAC addresses allowed to reach TCP 445 on this host. |
| `-AllowedSourceAddress` | String[] | no | `@()` | Extra addresses or subnets (for example 203.0.113.0/24) allowed to reach TCP 445, added to the rule beside the BMC addresses. Use it when the BMCs reach this host through a translating firewall (source NAT): the BMCs then arrive from the firewall's address, not their own, so list the address the host sees after the translation. Optional. |
| `-ShareName` | String | no | `'ztp-maintenance-media'` | SMB share name. |
| `-SharePath` | String | no | `(Join-Path $env:SystemDrive 'ZtpMaintenanceMedia')` | Local folder that backs the share. |
| `-AccountName` | String | no | `'svc-ztp-media'` | Local account the iDRACs use to read the share. |
| `-ReadWrite` | switch | no |  | Grant the share account change rights (share) and Modify (folder) so the iDRAC can mount a USB image read-write. |
| `-Remove` | switch | yes |  | Remove the share, firewall rule and account instead of publishing. |
| `-Execute` | switch | no |  | Make the changes; without it only the plan is printed. |

```powershell
./Publish-MaintenanceIso.ps1 -IsoPath D:\Media\roe\provision-os.iso -ShareHost 192.0.2.10 -AllowedBmcAddress 198.51.100.11,198.51.100.12 -Execute
```

## Read-ZtpVoucherFromImage

Reads the ownership vouchers the maintenance environment wrote back into the per-node virtual-USB images.

<details><summary>Full description</summary>

```text
The maintenance environment's setup service (ROESetup) stages its export under /var/staging/export/vouchers/<serial>
(vouchers/<guid> when the serial is unavailable) and, when exactly one writable USB drive is attached, copies that tree
to the root of the drive's first writable partition (mount -o rw,sync, then sync and umount). The voucher therefore
lands at \vouchers\<serial>\*.pem in the image, next to response.json and systeminfo.

This script opens each image READ-ONLY (pure PowerShell: GPT -> partition -> FAT32 boot sector -> FAT -> directory walk
with long file names), lists every *.pem it holds, maps each voucher to a node by its folder name (or, for a
vouchers\<guid> folder, by the serial inside the voucher), and validates it: one OWNERSHIP VOUCHER PEM block, base64
that decodes to a CBOR array of five items (FDO OwnershipVoucher), and the node's service tag present in the voucher.
When a folder holds several *.pem the newest is used (as the Configurator App does).

With -OutputDirectory each valid voucher is written as <serial>.pem (never over a different file unless -Force), the layout Invoke-ZtpAzureProvisioning.ps1 reads. The image is never modified; by default the open
fails while another process (the iDRAC's share session) holds the image, so eject the virtual media first
(Mount-ZtpVirtualUsb.ps1 -Action Eject). Voucher contents are never printed.
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-ImagePath` | String[] | yes |  | Image files to read. |
| `-NodeName` | String[] | yes |  | Node names whose per-node images (&lt;ImageNamePrefix>&lt;node>.img in -ImageDirectory) are read. |
| `-ImageDirectory` | String | yes |  | Folder that holds the per-node images (the share folder). |
| `-ImageNamePrefix` | String | no | `'ztp-usb-'` | File-name prefix of the per-node images. |
| `-Nodes` | Object[] | no |  | Node objects { name, service_tag } (the serial number / service tag maps a voucher to its node). |
| `-NodesFile` | String | no |  | JSON (or YAML) node list instead of -Nodes, see config/simplified-provisioning/nodes.example.json. |
| `-OutputDirectory` | String | no |  | Folder to write &lt;serial>.pem into; without it the vouchers are only listed and validated. |
| `-AllowOpenImage` | switch | no |  | Read even while another process holds the image open (a probe; the content may be mid-write). |
| `-ReportOnly` | switch | no |  | Return every row (including problems) instead of throwing when an expected voucher is missing or invalid. |
| `-Force` | switch | no |  | Replace an existing &lt;serial>.pem that differs. |

```powershell
./Read-ZtpVoucherFromImage.ps1 -NodeName node-01,node-02 -NodesFile ./nodes.json -ImageDirectory D:\ZtpVirtualUsb -OutputDirectory D:\ZtpVouchers
./Read-ZtpVoucherFromImage.ps1 -ImagePath D:\ZtpVirtualUsb\ztp-usb-node-01.img -NodesFile ./nodes.json -ReportOnly
```

## Reset-ZtpBmc

Restarts the management controller (BMC) of each node through Redfish (Manager.Reset). The host keeps running.

<details><summary>Full description</summary>

```text
For a BMC that stops answering, returns stale data, or keeps a virtual-media slot it can't eject during the Boot or
Bootstrap stage. It POSTs the manager's #Manager.Reset action (target from the manager resource) with -ResetType. The BMC
is unreachable for a few minutes (an iDRAC 2 to 3); the host and its operating system keep running, but a ZTP stage that
is reading the BMC at that time sees it fail, so stop the run first and resume it afterwards. A reset type the BMC doesn't
list in ResetType@Redfish.AllowableValues fails that node without a request.
With -WhatIf only the plan is printed: no credential is read and nothing is sent.
Keys read: nodes[].name, nodes[].bmc.ip_address, hardware.bmc.username, .password, .verify_certificate.
Exit codes: 0 done (or planned under -WhatIf); 1 a BMC could not be reset; 2 the file, a node or the login is missing or
not usable (nothing was sent to any BMC).
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-InfrastructureFile` | String | yes |  | The master infrastructure.yml (schema 5). Required: there is no default path. |
| `-NodeName` | String[] | no |  | Nodes whose BMC to reset (nodes[].name). Default: every node in the file. |
| `-Credential` | PSCredential | no |  | The BMC login. Without it the login is the secret references in hardware.bmc, read by the toolkit's resolver. Never asked. |
| `-ResetType` | String | no | `'GracefulRestart'` | GracefulRestart (default) or ForceRestart. |

```powershell
./Reset-ZtpBmc.ps1 -InfrastructureFile D:\ztp\infrastructure.yml -NodeName iic-node-02 -WhatIf
./Reset-ZtpBmc.ps1 -InfrastructureFile D:\ztp\infrastructure.yml -NodeName iic-node-02
```

## Reset-ZtpBootSequence

Resets the UEFI boot entries of each Dell node to the ones its hardware gives (BIOS attribute SysPrepClean), through the iDRAC's Redfish service.

<details><summary>Full description</summary>

```text
For a node whose boot list is cluttered with entries of an earlier install ('Unavailable: ...', old Windows Boot Manager
entries) before a ZTP run. Per node:
1. Clears the iDRAC job queue (DellJobService.DeleteJobQueue, JID_CLEARALL): the iDRAC refuses a BIOS change while
   another configuration job is pending.
2. Sets the BIOS attribute SysPrepClean (or BootSettings.SysPrepClean) to Yes on the Bios Settings resource.
3. Creates the BIOS configuration job that applies it at the next restart (POST <manager>/Jobs with TargetSettingsURI).
4. Clears a one-time boot override that is still set (BootSourceOverrideEnabled Once becomes Disabled; a Continuous
   override is left as it is).
5. Restarts the node (GracefulRestart when on, On when off), unless -NoRestart. During POST the BIOS removes every UEFI
   boot variable and builds the entries again from the hardware; SysPrepClean goes back to None by itself.
Nothing else changes: not the boot mode, other BIOS settings, storage, network or iDRAC settings. The node's operating
system loses its boot entry, so -ConfirmNotClustered is required: run it only on nodes ZTP will reinstall.
Dell iDRAC only (hardware.vendor Dell): SysPrepClean and the job queue are Dell's. Check the result with
Get-ZtpBootSetting.ps1 and the job with Get-ZtpBmcJob.ps1 a few minutes after the restart.
With -WhatIf only the plan is printed: no credential is read and nothing is sent.
Keys read: nodes[].name, nodes[].bmc.ip_address, hardware.vendor, hardware.bmc.username, .password, .verify_certificate.
Exit codes: 0 done (or planned under -WhatIf); 1 a node could not be reset (its row says which step); 2 the file, a node,
the vendor, the confirmation or the login is missing or not usable (nothing was sent to any BMC).
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-InfrastructureFile` | String | yes |  | The master infrastructure.yml (schema 5). Required: there is no default path. |
| `-NodeName` | String[] | no |  | Nodes to reset (nodes[].name). Default: every node in the file. |
| `-Credential` | PSCredential | no |  | The iDRAC login. Without it the login is the secret references in hardware.bmc, read by the toolkit's resolver. Never asked. |
| `-NoRestart` | switch | no |  | Stage SysPrepClean and its job but don't restart: the BIOS applies it at the next restart. |
| `-ConfirmNotClustered` | switch | no |  | Confirms the nodes carry no cluster or operating system to keep. Required unless -WhatIf. |

```powershell
./Reset-ZtpBootSequence.ps1 -InfrastructureFile D:\ztp\infrastructure.yml -NodeName iic-node-01 -WhatIf
./Reset-ZtpBootSequence.ps1 -InfrastructureFile D:\ztp\infrastructure.yml -NodeName iic-node-01 -ConfirmNotClustered
```

## Restore-ZtpBios

Sets back the BIOS values ZTP changed for the install only (bios_during_provisioning), after the Network stage and before the Handoff. The Restore stage.

<details><summary>Full description</summary>

```text
The Boot stage applies hardware.bios with hardware.bios_during_provisioning (and each node's own) merged over it, and
the run state keeps each attribute's value as found before Boot changed it. For every key of bios_during_provisioning,
this script sets the attribute to hardware.bios[key] when the file gives one, otherwise to that saved value. The node
list (Invoke-ZtpEnvironment.ps1 writes it) carries the plan per node as bios_restore: attribute -> final value, or ''
for the saved value.
Per node, through Set-ZtpBios.ps1: PATCH the Bios Settings resource with ApplyTime OnReset (only what differs), restart
the node through Redfish, wait until the BIOS reports the values. All nodes run at once. The orchestrator then waits until
the Arc machines report Connected again and the edge machines are still ready to cluster.
Result: one row per node { Node, Status, Restored, Changes, RestartedAt, Error }. Status is Restored (changed, node restarted;
RestartedAt is a UTC time at or before the restart), AlreadySet (the BIOS already held the values; no restart), NotNeeded, Planned
(no -Execute), Skipped (-WhatIf or declined) or Failed. Only Set-ZtpBios.ps1's Changed and AlreadySet count as success: no
result, or any other status, is a failure. When any node fails the script throws after all nodes finished; the error's
TargetObject is the rows of every node, so the caller sees which nodes were already restarted. A rerun leaves a node whose BIOS is
already right alone (AlreadySet, no restart).
Events (stage Restore, in -EventLogPath): BiosRestoreStarted, then BiosRestored or BiosRestoreFailed, per node. Each
change goes to -BiosLogPath (bios-changes.jsonl). Without -Execute it prints the plan (PLAN: lines). A node without
bios_restore is reported as NotNeeded; when no node has one, the stage is a no-op that says so.
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-NodeName` | String[] | yes |  | Nodes to restore. |
| `-Nodes` | Object[] | no |  | Node objects { name, bmc_address, bios_restore }. |
| `-NodesFile` | String | no |  | The node list (see config/simplified-provisioning/nodes.example.json). |
| `-Original` | Object | no | `@{}` | Node name -> (attribute -> value before Boot changed it), from the run state. A hashtable or a PSCustomObject (JSON run state read without -AsHashtable) is accepted. |
| `-Credential` | PSCredential | no |  | BMC account (required with -Execute when something is restored). |
| `-ConfirmNotClustered` | switch | no |  | Confirms the nodes carry no cluster to keep: applying the BIOS restarts them. This is an assertion, not a check: the repository has no cluster-membership check to enforce it with (nothing in ZTP clusters hardware, and the Boot stage does not test for a cluster either), so the precondition is documented in docs/reference/orchestrator.md. The nodes restart at the same time on purpose: that is only safe before a cluster exists. |
| `-SkipCertificateCheck` | switch | no |  | Accept the BMC's self-signed certificate. |
| `-BiosLogPath` | String | no |  | JSON-lines file each BIOS change is appended to. Optional. |
| `-EventLogPath` | String | no |  | The ZTP event file (stage Restore). Optional; written only with -Execute. |
| `-TimeoutMinutes` | Int32 | no | `30` | How long to wait for a node's BIOS to report the restored values after the restart. |
| `-Execute` | switch | no |  | Make the changes; without it only the plan is printed. |

```powershell
./Restore-ZtpBios.ps1 -NodeName node-01 -NodesFile ./nodes.json -Original @{ 'node-01' = @{ Slot2 = 'Enabled' } }
```

## Set-ZtpBios

Sets a node's BIOS attributes through its BMC's Redfish service before the maintenance boot, idempotently.

<details><summary>Full description</summary>

```text
1. Reads the Bios resource of the computer system and compares every attribute in -Attributes with its current value.
   An attribute the BIOS doesn't have stops the run before anything changes. Nothing to change: done.
2. PATCHes only the attributes that differ to the Bios Settings resource (the @Redfish.Settings object, normally
   .../Bios/Settings) with @Redfish.SettingsApplyTime ApplyTime OnReset. Values the BIOS already holds as pending are not
   sent again.
3. Applies them: powers the node on (On) when it is off, otherwise restarts it (ForceRestart). A BIOS change only takes
   effect at a reset, and the Boot stage reinstalls the machine anyway, so -ConfirmNotClustered is required.
4. Waits until the Bios resource reports every value, then reads it once more.
Every change is appended to -ChangeLogPath (JSON lines: time, node, BMC, attribute, before, after, phase original (the
value found, before the first change), requested and applied). The result's Original holds every requested attribute's
value as found, which the orchestrator keeps in its run state for the Restore stage. Without -Execute it prints the plan: with -Credential, the current values and what would change; without it,
the values it would set. Dell examples: Slot2 Disabled (turns off the card in PCIe slot 2), EmbNic1Nic2 Enabled (the
embedded LOM ports when they show as DisabledOs).
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-NodeName` | String | yes |  | The node, for messages and the change log. |
| `-BmcAddress` | String | yes |  | Its BMC. |
| `-Attributes` | IDictionary | yes |  | Attribute name -> value (strings), for example @{ Slot2 = 'Disabled'; EmbNic1Nic2 = 'Enabled' }. |
| `-Reason` | IDictionary | no |  | Attribute name -> why ZTP chose it, for the attributes it derived from the inventory (a slot label and the vendor). Only used in the message when the BIOS has no such attribute. |
| `-Credential` | PSCredential | no |  | BMC account (required with -Execute). |
| `-ChangeLogPath` | String | no |  | JSON-lines file every change is appended to. Optional. |
| `-TimeoutMinutes` | Int32 | no | `30` | How long to wait for the BIOS to report the new values after the reset. 0 checks once. |
| `-PollSeconds` | Int32 | no | `30` | How often to read the BIOS while waiting. |
| `-ConfirmNotClustered` | switch | no |  | Confirms the node carries no cluster to keep: applying the settings restarts it. |
| `-SkipCertificateCheck` | switch | no |  | Accept the BMC's self-signed certificate. |
| `-Execute` | switch | no |  | Make the changes; without it only the plan is printed. |

```powershell
./Set-ZtpBios.ps1 -NodeName node-01 -BmcAddress 198.51.100.11 -Attributes @{ Slot2 = 'Disabled' } -Credential $bmc -SkipCertificateCheck
./Set-ZtpBios.ps1 -NodeName node-01 -BmcAddress 198.51.100.11 -Attributes @{ Slot2 = 'Disabled' } -Credential $bmc -ConfirmNotClustered -SkipCertificateCheck -Execute
```

## Set-ZtpDeviceConfiguration

Sets each node's static management address on the port with its management MAC in the maintenance environment, before the Azure claim. The Device stage, between Vouchers and Azure.

<details><summary>Full description</summary>

```text
The maintenance environment runs the Configurator App's REST service (BootstrapOobeService, CoreWCF WebHttp, JSON,
Basic auth) at https://<maintenance address>:20001/BootstrapOobeService/<Operation>. This script uses it the way the
Configurator App does, so the address is on the right port before the OS install instead of on the first ready port.
With static_method device (the default of Invoke-ZtpEnvironment.ps1) this is the only static the node gets: the site is
Automatic and the claim carries no Manual adapter.
Finding the maintenance environment: the node list's maintenance_address when it has one. Otherwise the script scans for
it: every address of the node's maintenance_scan_range (start-end; Invoke-ZtpEnvironment.ps1 writes it from
network_intents.management.provisioning_dhcp_range), else of the management subnet (the parameters file's ip_address and
subnet_mask), is probed on TCP -Port in parallel; each one that answers is asked GET GetNetworkAdapters, and the node is
the one whose adapters include its management MAC. The scan repeats every -PollIntervalSeconds until every node is found
or -TimeoutMinutes passes (the node may still be booting); a plan scans once. Each node of the maintenance environment
takes a DHCP lease on every port, so it answers on several addresses; one not on the management port is preferred.
Verified live (Dell AX-760, 2026-11-07, maintenance environment on DHCP with no reservation): found by MAC in a .100-.250
scan. The probes run in batches of 256 sockets and every client is disposed; the sweep repeats until the deadline.
The scan needs dotted-quad IPv4 addresses and a contiguous mask; a /31 or /32 management subnet isn't supported for it (set
maintenance_address or provisioning_dhcp_range). Run it only on an isolated provisioning network (see Credentials below).
Per node:
1. GET GetNetworkAdapters (verified live: HTTP 200, { NetworkAdapters: [ { MacAddress, Name, EnableDhcp, IpAddress,
   Gateway, SubnetMask, DnsAddressArray, VlanId, ... } ] }, MACs as 12 lower-case hex digits) and finds the adapter with
   the management MAC of the parameters file (separators and case don't matter). No match stops the node, listing the
   MACs found.
2. static: an adapter that already reports EnableDhcp false with the address, mask, gateway, DNS and VLAN is left
   alone. Otherwise POST SetArcBootstrapDeviceConfiguration with { Network: { NetworkAdapters: [ { MacAddress (12
   lower-case hex digits, as GetNetworkAdapters reports it), EnableDhcp false, IpAddress, SubnetMask, Gateway,
   DnsAddressArray, VlanId 0 } ] } }. Verified live (2026-11-07): the response and the status report NetworkConfig
   Succeeded, and GetNetworkAdapters then reads the static address back on the management port (an onboard LOM there). No HostName is sent (the claim sets
   the host name; the verified request had none). Another adapter that already holds the target address statically stops
   the node before anything is sent (the message names the port, its MAC and the address): releasing another port isn't a
   request shape verified live, so ZTP never sends it. That is a known limit.
3. Polls GET GetArcBootstrapDeviceConfigurationStatus (verified live: { Response: { Name: Bootstrap, Status,
   DetailedResponse: [ { Name: NetworkConfig | RemoteConfig | WebProxy | TimeServer | HostName, Status } ] }, Version };
   a Status that reads Failed stops the node) and GET GetNetworkAdapters until the management adapter reports the static
   configuration, or -TimeoutMinutes passes. When the management port is the one the maintenance address is on, the
   service answers on the new address afterwards, so both are tried. A read-back counts only when its adapter list holds
   the management MAC: the old DHCP lease is free once the static applies and another device could take it, so a response
   without the MAC is ignored, and the status is read only from an address that passed that check.
Before anything is sent, two nodes with the same static ip_address, or an ip_address inside a node's explicit
maintenance_scan_range (the DHCP pool would lease it out), stop the run.
Credentials: the script signs in as edgeuser with the maintenance environment's default password (Password1, documented by
Learn, or the one the image was built with) over TLS with the certificate check skipped, to every host that answers on TCP
20001 in the scan range. The maintenance environment can't be certificate-pinned, so a device that imitates the service could
receive that password. Scan only an isolated provisioning network and keep maintenance_scan_range to the DHCP pool.
dhcp, dhcp_reservation and preconfigured nodes are only reported, and only when the node list gives their maintenance
address; they aren't scanned for.
The service's certificate is self-signed by the maintenance environment and there is no CA to check it against, so this
script, and only this script's calls, skip the certificate check. The password is the edgeuser password the image was
built with (-EdgeUserPassword of the Media stage). With -Execute and no password the script stops, unless -AllowDefaultPassword is given.
Without -Execute only reads: it prints what it would do (PLAN: lines) and returns one row per node. With -Execute each
change is appended to -ChangeLogPath (JSON lines) and the progress goes to -EventLogPath (stage Device).
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-ParameterFile` | String | yes |  | The parameters file of bicep/main.bicep (JSON, or a .bicepparam compiled with az bicep build-params): each node's management block (ip_assignment, mac_address, ip_address, subnet_mask, gateway, dns_servers, vlan_id). |
| `-NodesFile` | String | yes |  | The node list (see config/simplified-provisioning/nodes.example.json): maintenance_address per node, the address the maintenance environment has on its provisioning port (the address its console shows), or maintenance_scan_range (start-end) to scan when the address isn't known in advance. With neither, the management subnet is scanned. |
| `-Node` | String[] | no |  | Nodes to handle (default: every node in the parameters file). |
| `-EdgeUserPassword` | SecureString | no |  | The edgeuser password of the maintenance environment (provisioning.simplified.maintenance_password). With -Execute it is required: the script refuses to sign in with Microsoft's published default. |
| `-AllowDefaultPassword` | switch | no |  | Explicit opt-in, with -Execute and no -EdgeUserPassword only: sign in with the maintenance environment's published default password (Password1) anyway. Only for an isolated bench; it works for anyone who reaches TCP 20001. The default password is never printed or logged. |
| `-Port` | Int32 | no | `20001` | The REST service port. |
| `-UserName` | String | no | `'edgeuser'` | The maintenance environment's local user (default edgeuser, as Microsoft documents). Its password is -EdgeUserPassword. |
| `-TimeoutMinutes` | Int32 | no | `30` | How long to scan for a maintenance environment without an address, and then to wait for the configuration to show on the management adapter. 0 checks once. |
| `-PollIntervalSeconds` | Int32 | no | `15` | How often to scan again, and to read the status and the adapters while waiting. |
| `-RequestTimeoutSeconds` | Int32 | no | `30` | Timeout of one REST call. |
| `-ProbeTimeoutMilliseconds` | Int32 | no | `500` | How long one TCP probe of the scan waits for a connection. |
| `-EventLogPath` | String | no |  | The ZTP event file (JSON lines, stage Device). Optional; written only with -Execute. |
| `-ChangeLogPath` | String | no |  | JSON-lines file every change is appended to (the run's evidence folder: device-changes.jsonl). Optional. |
| `-Execute` | switch | no |  | Change the maintenance environment. Without it only the plan is printed. |

```powershell
./Set-ZtpDeviceConfiguration.ps1 -ParameterFile ./bicep/main.parameters.json -NodesFile ../../config/simplified-provisioning/nodes.json
./Set-ZtpDeviceConfiguration.ps1 -ParameterFile ./bicep/main.parameters.json -NodesFile ../../config/simplified-provisioning/nodes.json -EdgeUserPassword $edge -ChangeLogPath D:\ZtpEvidence\device-changes.jsonl -Execute
```

## Set-ZtpManagementAddress

Checks each node's management address on the adapter with the node's management MAC, through Azure's per-NIC report, after the OS install. The Network stage, between Ready and Handoff. Verify-only by default.

<details><summary>Full description</summary>

```text
Per node, it lists edgeMachines/<node>/networkAdapters and finds the management port: the adapter whose reported
macAddress is the MAC of the port the file gives role management (any make or slot: an onboard LOM, a PCIe or ConnectX
port, a converged port; separators and case don't matter). No match stops the node, listing the MACs found. Then it
compares what that port reports with the parameters file's management block, by mode (docs/prerequisites/index.md):
  Mode A, Reserved (dhcp_reservation)    verified when the port has ip_address, or, without one in the file, any address.
  Mode B, Static with DHCP (static)      verified when the port reports Static with ip_address and no other port has it.
  Mode C, Static without management DHCP (static, management_dhcp false)   the same check.
                    In Modes B and C the OS install resets every port, so after ZTP the management port normally has a
                    DHCP address (B) or none (C). The row is then Deferred: OS configuration (azurelocal-toolkit,
                    Set-AzureLocalNodeConfiguration.ps1, Network step) sets the static by MAC over Arc Run Command. The
                    reason says so, for example "Mode B (Static with DHCP): the management port Port1 (MAC
                    00:00:5e:00:53:aa) has DHCP 192.0.2.116 after the install; expected static 192.0.2.11; OS
                    configuration sets it by MAC."
  dhcp, preconfigured  reported only: verified when the port has ip_address; never changed.
Each row carries Verified and Reason (null when verified), which the orchestrator records in the state file and the
handoff (managementAddressVerified, managementAddressReason). Nothing is changed and no job is sent or waited on.
Why verify-only: the Device stage sets a static address by MAC in the maintenance environment, and that works, but
Microsoft's OS install then resets every port to DHCP (the maintenance environment's network settings don't carry into the
OS; Dell AX-760, build 2610, 2026-11-07). Fixing it through Azure's jobs/ApplyConfiguration proved unreliable: on two
separate runs the job never started ("Job is not yet triggered as other jobs are still running") and Azure marked it
Failed after about 35 minutes. OS configuration runs next anyway, and sets the address by MAC.
-ApplyThroughAzure keeps the old fix, for static nodes only (unreliable, see above): when another adapter reports the
node's management address, that adapter is set to Dhcp first (jobs/ApplyConfiguration) and the run waits until it no
longer reports it; then the management adapter gets ApplyConfiguration Static with the address, the mask, the gateway, the
DNS servers, the VLAN and interfaceState up. An adapter already right is left alone. Each job is followed until it succeeds
or fails, or -TimeoutMinutes passes, and a job that doesn't succeed fails the node.
Without -Execute only reads and prints PLAN: lines; with -Execute the result goes to -EventLogPath (stage Network), which
monitors follow, and with -ApplyThroughAzure each change is appended to -ChangeLogPath (JSON lines: time, node, adapter,
MAC, action, before, after, phase, job status).
Sign in first (Connect-AzAccount). The edge machine is named after the node, as bicep/main.bicep names it.
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-SubscriptionId` | String | yes |  | Subscription of the edge machines (for example 00000000-0000-0000-0000-000000000000). |
| `-ResourceGroupName` | String | yes |  | Resource group of the edge machines (for example rg-iic-azl-01). |
| `-ParameterFile` | String | yes |  | The parameters file of bicep/main.bicep (JSON, or a .bicepparam compiled with az bicep build-params). Each node's management block gives ip_assignment, mac_address, ip_address, subnet_mask, gateway, dns_servers and vlan_id; Invoke-ZtpEnvironment.ps1 writes it from the infrastructure file. A node without one is reported and left alone. |
| `-Node` | String[] | no |  | Nodes to handle (default: every node in the parameters file). |
| `-ApiVersion` | String | no | `'2026-10-01'` | Microsoft.AzureStackHCI api-version of edgeMachines/networkAdapters and their jobs. |
| `-TimeoutMinutes` | Int32 | no | `60` | -ApplyThroughAzure: how long to wait for each ApplyConfiguration job, and then for the adapter to report the result. 0 checks once. |
| `-PollIntervalSeconds` | Int32 | no | `30` | -ApplyThroughAzure: how often to read a job or the adapters while waiting. |
| `-AdaptersTimeoutMinutes` | Double | no | `10` | How long to wait, per node, for the edge machine to report its network adapters (the management MAC in the list) before the management port is judged. The list can still be empty right after Ready. While it waits, an info event says so; when the budget is spent without the adapters, the node is not verified ("adapters never reported within N minutes", a Warning event), and the Handoff stage reads the adapters again. 0 reads once. |
| `-EventLogPath` | String | no |  | The ZTP event file (JSON lines, stage Network). Optional; written only with -Execute. |
| `-ChangeLogPath` | String | no |  | -ApplyThroughAzure: JSON-lines file every change is appended to (the run's evidence folder: network-changes.jsonl). |
| `-ApplyThroughAzure` | switch | no |  | Opt-in, unreliable: move a static address that isn't on the management port there through Azure's jobs/ApplyConfiguration, and wait for the jobs. Without it (the default) the stage only verifies. |
| `-Execute` | switch | no |  | Record the result in -EventLogPath; with -ApplyThroughAzure, also change the adapters. Without it only the plan is printed. |

```powershell
./Set-ZtpManagementAddress.ps1 -SubscriptionId 00000000-0000-0000-0000-000000000000 -ResourceGroupName rg-iic-azl-01 -ParameterFile ./bicep/main.parameters.json
./Set-ZtpManagementAddress.ps1 -SubscriptionId 00000000-0000-0000-0000-000000000000 -ResourceGroupName rg-iic-azl-01 -ParameterFile ./bicep/main.parameters.json -EventLogPath D:\ZtpEvidence\ztp-events.jsonl -Execute
./Set-ZtpManagementAddress.ps1 -SubscriptionId 00000000-0000-0000-0000-000000000000 -ResourceGroupName rg-iic-azl-01 -ParameterFile ./bicep/main.parameters.json -Node node-01 -ChangeLogPath D:\ZtpEvidence\network-changes.jsonl -ApplyThroughAzure -Execute
```

## Start-MaintenanceBoot

Boots the nodes into the Azure Local maintenance environment from per-node virtual-USB images over BMC virtual media (simplified machine provisioning, device preparation).

<details><summary>Full description</summary>

```text
One run in one process, because the share credential lives only in memory.
  1. Publish-MaintenanceIso.ps1 -ReadWrite shares the per-node images New-ZtpVirtualUsbImage.ps1 built in -ImageDirectory
     (in place, no copy), change rights for one generated account, TCP 445 only from the nodes' BMC addresses;
  2. For a node whose list entry has bios (attribute -> value), Set-ZtpBios.ps1 sets those BIOS attributes over Redfish
     first: it changes only those that differ, applies them with a power-on or restart and waits until the BIOS reports
     them, logging each change to -BiosLogPath. A node whose BIOS already matches isn't restarted for it. Each row's
     BiosOriginal holds the values found before any change, which the Restore stage sets temporary values back to.
  3. Mount-ZtpVirtualUsb.ps1 inserts each node's image on its USB-stick slot read-write, proves the attach, sets a
     one-time boot to that slot and, with -Restart, power-cycles the node. Every node runs in its own worker, at once. Leave the media inserted:
     Wait-ZtpVoucher.ps1 waits for the voucher in the image, ejects it and extracts <serial>.pem.
BMC addresses come from the bmc_address of each node (-Nodes or -NodesFile); the BMC account is -Credential. When done,
eject the media and remove the share (Publish-MaintenanceIso.ps1 -Remove -ShareName <name>). Without -Execute only the
plan is printed (no share, no BMC call). Run elevated (a share, a local account and a firewall rule are created).
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-ImageDirectory` | String | yes |  | Folder with the per-node virtual-USB images (&lt;ImageNamePrefix>&lt;node>.img); it becomes the read-write share. |
| `-ImageNamePrefix` | String | no | `'ztp-usb-'` | File-name prefix of the per-node images. |
| `-ShareName` | String | no | `'ztp-virtual-usb'` | SMB share for the per-node images. |
| `-AccountName` | String | no |  | The local account the BMCs sign in to the share with (default: Publish-MaintenanceIso.ps1's svc-ztp-media). Passed on to Publish-MaintenanceIso.ps1. |
| `-AllowedSourceAddress` | String[] | no | `@()` | Passed to Publish-MaintenanceIso.ps1: extra addresses or subnets allowed to reach TCP 445 beside the BMC addresses, for BMCs that reach this host through a translating firewall. Optional. |
| `-ReadOnlyMedia` | switch | no |  | Share and insert the images read-only (boots, but the maintenance environment cannot write the voucher back). |
| `-RfsWriteAttribute` | switch | no |  | Passed to Mount-ZtpVirtualUsb.ps1: also set the iDRAC RFS.&lt;n>.WriteProtected attributes to Read Write. |
| `-ShareHost` | String | yes |  | Address of this host as the BMCs reach it (for example 192.0.2.10). |
| `-NodeName` | String[] | yes |  | Nodes to boot (names in -Nodes or -NodesFile). |
| `-Nodes` | Object[] | no |  | Node objects { name, bmc_address }. |
| `-NodesFile` | String | no |  | JSON (or YAML) node list, see config/simplified-provisioning/nodes.example.json. |
| `-Credential` | PSCredential | no |  | BMC account (required with -Execute). |
| `-Restart` | switch | no |  | Restart each node into the one-time boot after mounting. |
| `-ConfirmNotClustered` | switch | no |  | Confirms the nodes carry no cluster to keep: the maintenance setup reinstalls the machine. |
| `-SkipCertificateCheck` | switch | no |  | Accept the BMC's self-signed certificate. |
| `-BiosLogPath` | String | no |  | JSON-lines file each BIOS change is appended to (the run's evidence folder). Optional. |
| `-BiosTimeoutMinutes` | Int32 | no | `30` | How long to wait for a node's BIOS to report its new values after the reset. |
| `-Oem` | String | no |  | Passed to Mount-ZtpVirtualUsb.ps1: the OEM definition in config/oem (hardware.vendor) whose bmc.usbBootOnce boots the USB-stick slot once on a BMC without a Usb override target. No default. |
| `-Execute` | switch | no |  | Make the changes; without it only the plan is printed. |

```powershell
./Start-MaintenanceBoot.ps1 -ImageDirectory D:\ZtpVirtualUsb -ShareHost 192.0.2.10 -NodeName node-01,node-02 -NodesFile ./nodes.json
./Start-MaintenanceBoot.ps1 -ImageDirectory D:\ZtpVirtualUsb -ShareHost 192.0.2.10 -NodeName node-01,node-02 -NodesFile ./nodes.json -Credential $bmcCredential -Restart -ConfirmNotClustered -SkipCertificateCheck -Execute
```

## Start-ZtpMonitor

Follows the ZTP provisioning: by default it prints how to watch the event file of the bootstrap watch and, as an option, the AzureLocal Sonar command. With -MonitorWith Sonar it builds a Sonar config and starts Sonar. Plan by default.

<details><summary>Full description</summary>

```text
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
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-IdentityModel` | String | no | `'ActiveDirectory'` | The identity model written into the generated Sonar config (identityModel): ActiveDirectory (default) or LocalIdentity. Only used with -MonitorWith Sonar. |
| `-MonitorWith` | String | no | `'None'` | None (default): print how to follow the event file, and the Sonar command when -SonarPath is given. Sonar: build the config and, with -Execute, start Sonar (needs -SonarPath, -SubscriptionId, -ResourceGroupName and -NodesFile). |
| `-SonarPath` | String | no |  | Folder of the Sonar repository (contains Start-AzlSonar.ps1). Only for Sonar: -MonitorWith Sonar, or to print the Sonar command. |
| `-SubscriptionId` | String | no |  | Subscription of the resource group the edge machines are created in. |
| `-ResourceGroupName` | String | no |  | Resource group of the edge machines. |
| `-NodesFile` | String | no |  | Node list (name, service_tag, bmc_address; optional management_ip is used as the node address). |
| `-NodeName` | String[] | no |  | Nodes to follow (default: all). |
| `-EventLogPath` | String | no | `(Join-Path (Get-Location) 'ztp-events.jsonl')` | The event file of Wait-ZtpBootstrapComplete.ps1 (default ./ztp-events.jsonl). |
| `-ClusterName` | String | no | `'ztp-provisioning'` | Label Sonar shows (default ztp-provisioning). |
| `-SonarConfigPath` | String | no | `(Join-Path (Get-Location) 'ztp-sonar.config.json')` | Where the generated Sonar config is written (default ./ztp-sonar.config.json). |
| `-Port` | Int32 | no | `8642` | Local port of the Sonar page. |
| `-Credential` | PSCredential | no |  | The node log account for Sonar's log tailer, handed to Start-AzlSonar.ps1 -Credential (credential.source parameter). With it Sonar does not wait at a prompt, so a run with no console works. Without -Credential the source is prompt (the default), unless -CredentialSource says otherwise. |
| `-CredentialSource` | String | no |  | prompt (asked at start; the default), parameter (-Credential; chosen automatically when -Credential is given) or keyvault (-CredentialVault, -UsernameSecret and -PasswordSecret, names only; Sonar reads them with the signed-in Azure account and needs Az.KeyVault). The log account is only used once the deployment starts (Validate and Deploy); following the provisioning needs no node account, so on an unattended run give one of the two non-prompt sources. |
| `-CredentialVault` | String | no |  | keyvault source: the name of the Key Vault that holds the log account. A name, never a value. |
| `-UsernameSecret` | String | no |  | keyvault source: the name of the secret that holds the user name. |
| `-PasswordSecret` | String | no |  | keyvault source: the name of the secret that holds the password. |
| `-NoBrowser` | switch | no |  | Do not open the browser. |
| `-Record` | String | no |  | Also record the run to this file (replayable with Start-AzlSonar.ps1 -Replay). |
| `-Execute` | switch | no |  | With -MonitorWith Sonar: write the config and start Sonar. Without it the config and the command are printed. Has no effect with -MonitorWith None. |

```powershell
./Start-ZtpMonitor.ps1 -EventLogPath ./ztp-events.jsonl
./Start-ZtpMonitor.ps1 -MonitorWith Sonar -SonarPath D:\git\azurelocal-sonar -SubscriptionId 00000000-0000-0000-0000-000000000000 -ResourceGroupName rg-iic-azl-01 -NodesFile ./nodes.json -Execute
```

## Test-ProvisionedMachines

Checks that the provisioned Arc machines are ready to cluster (read-only).

<details><summary>Full description</summary>

```text
Each expected machine must exist, be Connected and carry the mandatory Arc extensions of simplified machine provisioning
(AzureEdgeDeviceManagement, AzureEdgeLifecycleManager, AzureEdgeRemoteSupport, AzureEdgeTelemetryAndDiagnostics) in
provisioning state Succeeded. Another Arc machine in the group is reported as 'other machine in the group' and doesn't fail
the check, because nodes can be provisioned one run at a time into the same group; -StrictGroup makes it fail. With
-PassThru the rows are returned even when a check fails; otherwise the script throws.
Simplified provisioning names the Arc machine <device-id>-1: pass the values of nodes[].arc_machine_name (written into
infrastructure.yml by Convert-ZtpHandoffToClusterInputs.ps1 from each edge machine's arcMachineResourceId), not the host names.
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-SubscriptionId` | String | yes |  | Azure Local landing-zone subscription ID. |
| `-ResourceGroupName` | String | yes |  | Resource group that holds the Arc machines. |
| `-ExpectedMachineName` | String[] | yes |  | Expected Arc machine names. |
| `-RequiredExtension` | String[] | no | `(computed)` | Arc extensions that must be Succeeded on every machine. |
| `-ConnectedSince` | Hashtable | no | `@{}` | Optional. Machine name -> UTC time (hashtable). For the machines named, Connected only counts as a new observation: the machine's LastStatusChange (when Arc last changed its status, so a Connected after a Disconnected) must be at or after the time. A machine that reads Connected with an older LastStatusChange, or with none, is reported as not yet seen connecting again. The Restore stage passes the BIOS restart time, because an Arc machine keeps reading Connected for a while after its host went down. Machines not named are checked as before. |
| `-PassThru` | switch | no |  | Return the rows even when a check fails. |
| `-StrictGroup` | switch | no |  | Fail when the group holds any Arc machine that isn't expected. |

## Test-ZtpArcMachines

Read-only verification of the Arc machines of a ZTP run, driven by the infrastructure file. Exits non-zero on any failure.

<details><summary>Full description</summary>

```text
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
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-InfrastructureFile` | String | yes |  | The infrastructure.yml (schema 5) of the run. |
| `-Node` | String[] | no |  | Limit the check to these nodes. Default: every node of the file. |
| `-ExpectedOsSku` | String | no | `'Azure Stack HCI'` | The osSku the Arc machine must report. Default: Azure Stack HCI. |
| `-ApiVersion` | String | no | `'2026-10-01'` | API version of the Microsoft.AzureStackHCI edge machines. |
| `-UseManagedIdentity` | switch | no |  | Sign in as the host's managed identity (Connect-AzAccount -Identity). |
| `-ManagedIdentityId` | String | no |  | Client ID or resource ID of a user-assigned managed identity. Implies -UseManagedIdentity. |
| `-PassThru` | switch | no |  | Return the rows even when a check fails (the script still throws after the rows are built unless this is set). |

```powershell
./Test-ZtpArcMachines.ps1 -InfrastructureFile ./infrastructure.yml
```

## Update-ArcMachineNames

Reads each node's Arc machine name from its edge machine and returns the node -> Arc machine name map; optionally writes it to a JSON file.

<details><summary>Full description</summary>

```text
Simplified machine provisioning names the Arc machine <device-id>-1, not the host name, so cluster deployment must use the
edge machine's arcMachineResourceId (or this map), never the host name. This script reads
edgeMachines/<node> properties.arcMachineResourceId (read-only GET) for every node and returns one row per node
{ Node, Lifecycle, Current, ArcMachineName, ArcResourceGroup, ArcMachineResourceId, Change }.
Without -MapPath only the rows are returned. With -MapPath (a JSON file { "node-01": "<arc machine name>", ... }) the rows
are compared with the file's current content; with -Execute the file is written (existing entries of other nodes are kept).
A node that is not Provisioned is refused unless -AllowNotReady: while the maintenance environment runs, the edge machine
points at a temporary maintenance Arc machine that is replaced.
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-SubscriptionId` | String | yes |  | Subscription of the edge machines. |
| `-ResourceGroupName` | String | yes |  | Resource group of the edge machines. |
| `-NodeName` | String[] | yes |  | Node names (= edge machine names). |
| `-MapPath` | String | no |  | JSON file that holds the node -> Arc machine name map (for example D:\ZtpState\arc-machine-names.json). |
| `-ApiVersion` | String | no | `'2026-10-01'` | edgeMachines api-version. |
| `-AllowNotReady` | switch | no |  | Accept an edge machine whose lifecycle is not Provisioned. |
| `-Execute` | switch | no |  | Write -MapPath; without it only the rows are returned. |

```powershell
./Update-ArcMachineNames.ps1 -SubscriptionId 00000000-0000-0000-0000-000000000000 -ResourceGroupName rg-iic-azl-01 -NodeName node-01, node-02
./Update-ArcMachineNames.ps1 -SubscriptionId 00000000-0000-0000-0000-000000000000 -ResourceGroupName rg-iic-azl-01 -NodeName node-01, node-02 -MapPath ./arc-machine-names.json -Execute
```

## Wait-ZtpBootstrapComplete

Watches nodes booted from the virtual USB until each one's bootstrap is done and a valid voucher is ready to claim in Azure. One polling loop, clear states, structured events. Read-only: GET requests and image reads only.

<details><summary>Full description</summary>

```text
States per node: NotStarted -> Mounted -> Booting -> MaintenanceEnvironmentRunning -> VoucherWritten -> ReadyForPortal.
Failure states: MediaRejected (image not inserted, another image in the slot, or inserted write-protected), VoucherMissing
(no valid voucher within -VoucherTimeoutMinutes), Failed. Every transition is one JSON line in -EventLogPath:
{ timestamp, node, state, evidence, nextAction, level, stage }.
Signals, all without a credential on the node:
  Redfish (read only)  virtual media inserted and write-protection, power state, the one-time boot override being consumed,
                       power transitions after that, and BMC log entries matching the OEM patterns (config/oem/<oem>.json).
  Image read-back      \vouchers\<serial>\*.pem in the read-write image, validated (the decisive signal).
  Configurator App     -VoucherFolder replaces the BMC and image signals with a folder of downloaded vouchers.
  Azure (read only)    feature Microsoft.DeviceOnboarding/AzureLocalZTP, resource providers and the OS image catalog
                       (-SubscriptionId, -Location). Learn documents no Azure-side signal that a device is waiting to be
                       claimed: a device is unknown to Azure until its voucher is submitted, so ReadyForPortal means
                       "voucher in hand and Azure prerequisites verified", not "Azure saw the device".
The Booting and MaintenanceEnvironmentRunning signals are weak and unverified on hardware; a node is never failed for
missing them (a stall only emits a warning event). Only the voucher deadline fails a node.
Polling starts at -PollSeconds and backs off by 1.5x up to -MaxPollSeconds while nothing changes.
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-RfsWriteAttribute` | switch | no |  | Set when the images were attached with Mount-ZtpVirtualUsb.ps1 -RfsWriteAttribute (iDRAC 7.30). With it, a write-protected reading of the attached image is tolerated; without it, that reading rejects the node as MediaRejected. |
| `-NodeName` | String[] | yes |  | Nodes to watch. |
| `-Nodes` | Object[] | no |  | Node objects { name, service_tag, bmc_address }. |
| `-NodesFile` | String | no |  | Node list file (see config/simplified-provisioning/nodes.example.json). |
| `-ImageDirectory` | String | no |  | Folder of the per-node images (the ones mounted on the BMCs). |
| `-ImageNamePrefix` | String | no | `'ztp-usb-'` | Image file-name prefix. |
| `-Oem` | String | yes |  | OEM definition in config/oem (config/oem/&lt;Oem>.json), from hardware.vendor of the infrastructure file. Required: there is no built-in vendor. |
| `-Credential` | PSCredential | no |  | BMC account (read-only use here). Not needed with -VoucherFolder. |
| `-VoucherFolder` | String | no |  | Configurator App voucher folder (fallback; replaces the BMC and image signals). |
| `-SubscriptionId` | String | no |  | Subscription for the Azure prerequisite check. |
| `-Location` | String | no | `'eastus'` | Provisioning region for the catalog check (preview: eastus). |
| `-SkipAzureCheck` | switch | no |  | Do not check Azure; a valid voucher alone reaches ReadyForPortal (the event says so). |
| `-SkipCertificateCheck` | switch | no |  | Accept the BMCs' self-signed certificates. |
| `-ImageBuiltAt` | Hashtable | no |  | Per node (hashtable node -> UTC time): when this run's Media stage built the node's image. Invoke-ZtpProvisioning.ps1 passes it from the state file (stages.Media.data.images.&lt;node>.builtAt). With -ResetAt it is the baseline for the voucher: a valid voucher already in the image when this watch starts is this run's if the image was built and the node reset in this run (a fast node writes it while the Boot stage is still watching the BMC). Without both, a voucher found before the node is seen booting is flagged as possibly left by an earlier run and is not accepted until the node is seen booting. |
| `-ResetAt` | Hashtable | no |  | Per node (hashtable node -> UTC time): when this run's Boot stage reset the node onto the image (stages.Boot.data.resetAt.&lt;node>). |
| `-ImageEmptyAtBuild` | Hashtable | no |  | Per node (hashtable node -> $true/$false): whether the Media stage found the node's voucher slot empty when it read the image right after building it (stages.Media.data.images.&lt;node>.voucherEmptyAtBuild). $true is the strong baseline: with the build and reset times, a voucher in the image is this run's, and the image file's mtime is not used. A node with no entry (an older state file) falls back to the mtime check and the event says the baseline is weak. |
| `-EventLogPath` | String | no | `(Join-Path (Get-Location) 'ztp-events.jsonl')` | JSON-lines event file (default ./ztp-events.jsonl). |
| `-TimeoutMinutes` | Int32 | no | `120` | Overall budget. |
| `-VoucherTimeoutMinutes` | Int32 | no | `90` | Budget from the start until a valid voucher appears (Learn: setup takes up to 30 minutes with two reboots). |
| `-StallMinutes` | Int32 | no | `20` | Minutes in Mounted, Booting or MaintenanceEnvironmentRunning without change before a warning event. |
| `-PollSeconds` | Int32 | no | `15` | First poll interval in seconds (default 15); backs off by 1.5 times while nothing changes. |
| `-MaxPollSeconds` | Int32 | no | `120` | Longest poll interval in seconds (default 120). Must not be below -PollSeconds. |
| `-Execute` | switch | no |  | Run the watch. Without it only the plan is printed. |

```powershell
./Wait-ZtpBootstrapComplete.ps1 -NodeName node-01,node-02 -NodesFile ./nodes.json -ImageDirectory D:\ZtpVirtualUsb -Credential $bmc -SkipCertificateCheck -SubscriptionId 00000000-0000-0000-0000-000000000000 -Location eastus -Execute
```

## Wait-ZtpMachineReady

Waits until every edge machine is Provisioned and ready to cluster; prints each lifecycle stage and ProvisionOs job step.

<details><summary>Full description</summary>

```text
Polls Microsoft.AzureStackHCI/edgeMachines/<node> and edgeMachines/<node>/jobs/ProvisionOs (read-only GETs) for every
node. Each change of the lifecycle status, of a lifecycle stage or sub-stage (ProvisionMachine: RegisterMachine,
ArcEnableMaintenanceEnvironment, InstallExtensions; InstallOs: Initialize, DownloadOs, PrepareOs, RebootOs,
InstallExtensions, Finalize) and of a job step is printed once with its start and end time. Lifecycle seen on a live
run: Creating -> AwaitingConnection -> Provisioning -> ReadyForOs -> InstallingOs -> Provisioned.

A node is ready to cluster when its lifecycle is Provisioned, the ProvisionOs job reports DeploymentSuccess, the edge
machine is Connected with an arcMachineResourceId, and the mandatory Arc extensions AzureEdgeDeviceManagement,
AzureEdgeLifecycleManager, AzureEdgeRemoteSupport and AzureEdgeTelemetryAndDiagnostics are Succeeded.

A failed lifecycle, stage, job or step is terminal. With -RetryProvisionOs the job is resubmitted the way Microsoft's
troubleshooting article does it (re-PUT of jobs/ProvisionOs with the edge machine's osProfile and userDetails, target
HCI), at most -MaxRetryCount times per node and only with -Execute; without -Execute the retry is printed, not sent.
The script returns the status rows only when every node is ready; otherwise it throws (non-zero exit), also on timeout.
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-SubscriptionId` | String | yes |  | Subscription of the edge machines. |
| `-ResourceGroupName` | String | yes |  | Resource group of the edge machines. |
| `-EdgeMachineName` | String[] | yes |  | Edge machine names (the node names). |
| `-ApiVersion` | String | no | `'2026-10-01'` | edgeMachines api-version (2026-10-01 is the first that has edgeMachines and jobs). |
| `-TimeoutMinutes` | Int32 | no | `180` | Overall polling budget (the live run took about 60 minutes per node from claim to Provisioned). |
| `-PollIntervalSeconds` | Int32 | no | `60` | Seconds between polls. |
| `-RetryProvisionOs` | switch | no |  | Resubmit jobs/ProvisionOs once a node fails (needs -Execute to send). |
| `-MaxRetryCount` | Int32 | no | `1` | Resubmissions per node. |
| `-AdminSecretResourceId` | String | no | `''` | Key Vault secret ARM ID for the retry body when the edge machine does not return userDetails.secretLocation. |
| `-Execute` | switch | no |  | Allow the ProvisionOs re-PUT. Polling itself is read-only. |

```powershell
./Wait-ZtpMachineReady.ps1 -SubscriptionId 00000000-0000-0000-0000-000000000000 -ResourceGroupName rg-iic-azl-01 -EdgeMachineName node-01, node-02
./Wait-ZtpMachineReady.ps1 -SubscriptionId 00000000-0000-0000-0000-000000000000 -ResourceGroupName rg-iic-azl-01 -EdgeMachineName node-01 -RetryProvisionOs -Execute
```

## Wait-ZtpVoucher

Waits until the maintenance environment has written each node's ownership voucher into its virtual-USB image, then ejects the media and extracts the vouchers as &lt;serial>.pem; or takes vouchers obtained manually with the Configurator App.

<details><summary>Full description</summary>

```text
Image mode: polls the share-side image of every node (<ImageDirectory>\<ImageNamePrefix><node>.img) read-only, shared
with the iDRAC's open handle, until \vouchers\<service tag>\*.pem holds a complete, valid ownership voucher, or until
-TimeoutMinutes. For each node that is ready it ejects the virtual media (Mount-ZtpVirtualUsb.ps1 -Action Eject, with
-Execute) so the iDRAC closes the file, then reads the image exclusively with Read-ZtpVoucherFromImage.ps1 and writes
<OutputDirectory>\<serial>.pem. Without -Execute nothing is ejected (the plan line is printed) and the final read shares
the image with the iDRAC.

Folder mode (-VoucherFolder): the fallback when read-back fails. Accepts the vouchers downloaded with the Configurator
App (<serial>.pem or <serial>\*.pem per node), validates them the same way and copies them to <OutputDirectory>\<serial>.pem,
so the chain continues with the same files.
```

</details>

| Parameter | Type | Required | Default | What it does |
| --- | --- | --- | --- | --- |
| `-NodeName` | String[] | yes |  | Node names. |
| `-ImageDirectory` | String | yes |  | Local folder that holds the per-node images (the folder behind the read-write share). |
| `-VoucherFolder` | String | yes |  | Folder with vouchers obtained manually (fallback; no polling). |
| `-OutputDirectory` | String | yes |  | Where &lt;serial>.pem is written. |
| `-ImageNamePrefix` | String | no | `'ztp-usb-'` | File-name prefix of the per-node images. |
| `-TimeoutMinutes` | Int32 | no | `120` | Upper bound for the wait (0 = one poll). The maintenance environment installs itself in about 20 to 30 minutes. |
| `-PollSeconds` | Int32 | no | `60` | Interval between polls. |
| `-Nodes` | Object[] | no |  | Node objects { name, service_tag, bmc_address }. |
| `-NodesFile` | String | no |  | JSON (or YAML) node list instead of -Nodes, see config/simplified-provisioning/nodes.example.json. |
| `-Credential` | PSCredential | no |  | BMC account, passed to Mount-ZtpVirtualUsb.ps1 for the eject (required with -Execute in image mode). |
| `-SkipCertificateCheck` | switch | no |  | Passed to Mount-ZtpVirtualUsb.ps1 for the eject. |
| `-Force` | switch | no |  | Replace an existing, different &lt;serial>.pem. |
| `-Execute` | switch | no |  | Eject the virtual media of each ready node before the final read; without it only the plan line is printed. |

```powershell
./Wait-ZtpVoucher.ps1 -NodeName node-01,node-02 -ImageDirectory D:\ZtpVirtualUsb -NodesFile ./nodes.json -Credential $bmcCredential -OutputDirectory D:\ZtpVouchers -SkipCertificateCheck -Execute
./Wait-ZtpVoucher.ps1 -NodeName node-01,node-02 -VoucherFolder D:\Downloads\vouchers -OutputDirectory D:\ZtpVouchers
```
