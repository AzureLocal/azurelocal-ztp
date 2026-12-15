# azurelocal-ztp

> Zero-touch provisioning for Azure Local. Automates Microsoft's [simplified machine provisioning (preview)](https://learn.microsoft.com/azure/azure-local/deploy/simplified-machine-provisioning?view=azloc-2611) end to end, from bare machines to provisioned, Arc-connected nodes, with no USB stick and no one in the rack.

## What it does

You supply one infrastructure file, the `infrastructure.yml` of azurelocal-toolkit (schema 5) that every Azure Local tool reads. One command then:

1. Downloads and checks the maintenance ISO, and builds one virtual USB image per node.
2. Sets the BIOS values the file names, and boots each node from its image over the BMC (Redfish virtual media, USB-stick slot), all nodes in parallel.
3. Reads each node's ownership voucher back from its image.
4. Sets each static management address on the port with the node's management MAC, in the maintenance environment, before the claim.
5. Claims the machines in Azure with a Bicep template, waits for "Ready to cluster", and resubmits a failed OS install once.
6. Checks each management address on the management port through Azure, and moves it there if the install put it elsewhere.
7. Sets back any BIOS value that was changed for the install only, and waits until each machine is Connected again.
8. Writes a handoff with each machine's Arc machine name and `arcMachineResourceId`.
9. As its last stage, side-loads the OEM Solution Builder Extension (SBE) and installs the network drivers by calling the azurelocal-toolkit (`hardware.sbe.delivery` picks the route).

The stages are Resolve, Media, Boot, Bootstrap, Vouchers, Device, Azure, Ready, Network, Restore and Handoff, then the last stage, SBE and drivers. ZTP uses the azurelocal-toolkit and carries no copy of its code: the toolkit is found under `AZL_TOOLKIT_ROOT`, else in a clone next to this repository. Each stage starts only when the gate before it passes, and a rerun resumes where the last run stopped.

**The result:** each machine is **Provisioned** in Azure and **Arc-connected**, and the handoff says, per node and per port, whether the management port (found by MAC) has the address the infrastructure file gives. With **Mode A** (DHCP plus a reservation, recommended) it does. With a static address (Modes B and C) it doesn't yet: Microsoft's OS install resets every port, and OS configuration sets the static afterwards. The nodes are ready for OS configuration, not yet for Validate. See [Management address modes](docs/prerequisites/index.md#management-address-modes). See [What's next: OS configuration](#whats-next-os-configuration).

![Azure Local ZTP flow, from start to handoff](docs/diagrams/ztp-flow-to-handoff.png)

## Where ZTP fits: the whole flow

ZTP is one step of the Azure Local route. Each step starts only when the one before it is done and checked.

```text
Planning -> Hardware discovery -> ZTP -> OS configuration -> PRE-CLUSTER VERIFICATION GATE -> ARM Validate -> ARM Deploy -> day 2
```

| # | Step | Tool | What it does | Page |
| --- | --- | --- | --- | --- |
| 0 | Planning (optional) | [Surveyor](https://azurelocal.cloud/azurelocal-surveyor/) sizes the cluster; [Trailwright](https://azurelocal.cloud/azurelocal-trailwright/) turns the sizing handoff and your answers into the `infrastructure.yml` | A draft of the file this repo reads. Check it with the toolkit's `Test-InfrastructureFile.ps1` first. A planner cannot know the machines' MAC addresses, so a file written by Trailwright (`_metadata.scope: trailwright`) may leave them out; they come from discovery (step 1) or from you, and ZTP needs them (it finds the management port by MAC) | [Trailwright](https://azurelocal.cloud/azurelocal-trailwright/) |
| 1 | Hardware discovery (optional, Dell only in this phase) | azurelocal-toolkit `Invoke-HardwareDiscovery.ps1`, then `Update-InfrastructureYml-FromDiscovery.ps1` | Reads each machine's BMC over Redfish. The update script previews, and with `-Apply` writes, the serial numbers and port MACs into the entries of the infrastructure file that already name those ports | [Discovery](https://github.com/AzureLocal/azurelocal-toolkit/blob/main/docs/hardware-discovery.md) |
| 2 | **ZTP** (this repo) | `Invoke-ZtpEnvironment.ps1` | Installs the OS from Azure by simplified machine provisioning and registers every machine with Azure Arc. Ends at the handoff | This page |
| 3 | OS configuration | azurelocal-toolkit `Invoke-AzureLocalOsConfiguration.ps1` | Static management address by MAC, DHCP off on the other ports, DNS, time, deployment admin, domain join, storage preparation. The SBE package must already be on a share (below); its `Sbe` step checks each node first and copies the package only if it is missing (`hardware.sbe.delivery`) | [OS configuration](https://github.com/AzureLocal/azurelocal-toolkit/blob/main/docs/os-configuration-and-arm-deployment.md) |
| 4 | **Pre-cluster verification gate** | azurelocal-toolkit and the Sonar Verification monitor | A read-only check that every machine is ready for a cluster. The ARM run refuses to go on without a passing, current result of it for the same infrastructure file. **In main** | [Pre-cluster verification](https://github.com/AzureLocal/azurelocal-toolkit/blob/main/docs/pre-cluster-verification.md) |
| 5 | ARM Validate | azurelocal-toolkit `Invoke-AzureLocalArmDeployment.ps1 -Mode Validate` | Submits the deployment in validate mode and reports each validation step | [ARM deployment guide](https://github.com/AzureLocal/azurelocal-toolkit/blob/main/docs/arm-deployment-guide.md) |
| 6 | ARM Deploy | the same script, `-Mode Deploy` | Creates the cluster. A separate, explicit run that needs a successful Validate | Same |
| 7 | Day 2 | the toolkit's post-deployment, operations and update tasks | Logical networks, monitoring, backup, updates | [Part 4: Cluster Deployment](https://azurelocal.cloud/docs/implementation/04-cluster-deployment/) |

[Sonar](https://github.com/AzureLocal/azurelocal-sonar) watches steps 2 to 6 read only; start it beside any of them.

**What ZTP reads and writes.**

| Direction | What | Name |
| --- | --- | --- |
| In | The environment file | `infrastructure.yml` (schema 5), `-InfrastructureFile` on `Invoke-ZtpEnvironment.ps1`: the full file, or its ZTP cut (`config/variables/examples/infrastructure.ztp.example.yml`). Read by `Read-ZtpInfrastructure` (`ZtpEnvironment.Common.ps1`) and checked with the toolkit's validator |
| Out | The handoff | `ztp-handoff.json` (schema 2) from `New-ZtpHandoff.ps1`: per node the edge and Arc machine names and IDs, `managementAddressVerified`, `managementMode`, `biosRestored`, `networkAdapters[]` |
| Out | The events | `ztp-events.jsonl` in `provisioning.simplified.evidence_path`: what Sonar's ZTP monitor follows |
| Out (into the file) | The Arc machine names and the installed release | `Convert-ZtpHandoffToClusterInputs.ps1 -InfrastructureFile` writes `nodes[].arc_machine_name` and `deployment.solution_version` |

**Pre-cluster verification gate.** It sits between OS configuration and ARM Validate. It is not part of ZTP and ZTP does not call it. It is in azurelocal-toolkit (`Invoke-AzureLocalPreClusterVerification.ps1`, [the checks it makes](https://github.com/AzureLocal/azurelocal-toolkit/blob/main/docs/pre-cluster-verification.md)), and Sonar's `-Monitor Verification` follows its events. The gate takes the OS configuration report as input (`-OsConfigurationReport`), so run OS configuration first; the handoff's `managementAddressVerified` is what tells you ZTP left each management port at the address the file gives.

**The SBE package is a requirement, and it comes before OS configuration.** Download your hardware vendor's Solution Builder Extension (SBE) package for your model and the Azure Local version you deploy. It is a requirement: you need it to update the cluster, and the toolkit reads it from a share and checks it before the cluster is created. The SBE must be ready before ZTP's last stage, OS configuration and ARM Validate and Deploy. The side-load is not off by default: it happens in two places, both from the toolkit, ZTP's last stage and the OS configuration `Sbe` step, which checks the node first and copies the package only if it is missing. `hardware.sbe.delivery` picks the route.

- **In the file.** `hardware.sbe.source_path` is the share or folder that holds the three files as the vendor delivers them: `SBE_Discovery_<Vendor>.xml`, `SBE_<Vendor>_<Family>_<Version>.xml` and `SBE_<Vendor>_<Family>_<Version>.zip`. `hardware.sbe.requirement` is `required`, or `not_applicable` with `hardware.sbe.not_applicable_reason`; `hardware.sbe.source_username` and `hardware.sbe.source_password` (a Key Vault reference) are the read account if the automation's own account cannot read the share; `hardware.sbe.package_sha256` and `hardware.sbe.package_size_bytes` are optional pins. The master registry in azurelocal-toolkit defines these keys.
- **What the toolkit checks.** The pre-cluster verification gate runs SB-001 to SB-006, all blocking: configured, share reachable, three files present, hashes unmodified, the hardware model is in the package's own supported models (a 17G-Intel package fails on AX-760 nodes; the right one is 16G-45n0c-Intel 5.0.2609.1611), and the version is validated for the target solution version. The first cluster update reuses the same share (`Add-SolutionUpdate`, then `Start-SolutionUpdate`). See [the toolkit's SBE section](https://github.com/AzureLocal/azurelocal-toolkit/blob/main/docs/os-configuration-and-arm-deployment.md#sbe-the-oems-solution-builder-extension).
- **The route is `hardware.sbe.delivery`.** `winrm_copy` is the default, `node_pull` is selectable (each node downloads from `hardware.sbe.node_pull_url`), and `skip` is an explicit opt-out. Nothing is hardcoded. Both places use the same setting, and a node that already has the package is not copied to again.
- **Vendors differ.** Dell AX and MC is a login-gated download, side-loaded unless the cluster has Dell support credentials; HPE is the Standard SBE from HPE's licence portal on some Gen11 models and the Minimal SBE plus a Windows Admin Center extension on others; Lenovo ThinkAgile MX Premier downloads and stages it automatically; DataON has an SBE on S2D6, S2D7, AZS6 and AZS7 and otherwise a Windows Admin Center extension; hardware older than 2311.2, and Validated Nodes, may have no SBE. This comes from Microsoft Learn 2611 (the vendor table is unchanged from 2610) and vendor pages and is not yet verified cell by cell: see [Solution Builder Extension updates for Azure Local](https://learn.microsoft.com/en-us/azure/azure-local/update/solution-builder-extension?view=azloc-2611).

ZTP does not carry SBE code: its last stage calls the toolkit's, and the toolkit does the copy. The OS install also discovers an SBE of its own, which does not replace the side-load.

## Status

| Item | State |
| --- | --- |
| Microsoft feature | Preview. Provisioning resources in **East US** only. Arc gateway is supported by ZTP. |
| End-to-end flow | **Proven on Dell AX-760 / iDRAC 7.30**: two nodes, Azure Local build `12.2690.1003.15`, maintenance image `10.2610.0.3063` (the live runs were on the 2610 train). **Not yet run on 2611** (12.2611.1004.9, OS 26100.33822): the 2611 statements in these docs come from Microsoft Learn, not from a run. |
| Microsoft support | AX-760 isn't on Learn's [validated hardware list](https://learn.microsoft.com/azure/azure-local/deploy/simplified-machine-provisioning?view=azloc-2611#hardware-prerequisites) for this flow (Dell AX-650 and AX-750, Lenovo ThinkAgile MX650 V3 and V4, HPE ProLiant DL360 Gen11). It works, but Microsoft doesn't support it. |
| Other OEMs | BMC handling is proven on Dell iDRAC only. |
| Scope | Ends at the handoff: provisioned, Arc-connected nodes with the management address on the management NIC. OS configuration, Active Directory preparation, Validate and Deploy are separate. |

## Prerequisites at a glance

The full list, with who checks what, is on the [Prerequisites](docs/prerequisites/index.md) page. It follows [Microsoft Learn, simplified machine provisioning (preview), train 2611](https://learn.microsoft.com/azure/azure-local/deploy/simplified-machine-provisioning?view=azloc-2611).

| Need | Detail |
| --- | --- |
| PowerShell | PowerShell 7.0 or later, in an elevated session on Windows. Every script has `#Requires -Version 7.0`. Windows PowerShell 5.1 cannot run it. |
| Modules and tools | `powershell-yaml`; `Az.Accounts`, `Az.Resources`, `Az.KeyVault`, `Az.ConnectedMachine` (the code states no minimum versions); the Azure CLI with Bicep (`az bicep install`); an [azurelocal-toolkit](https://github.com/AzureLocal/azurelocal-toolkit) clone, found through `AZL_TOOLKIT_ROOT` or next to this repository: its validator checks the infrastructure file, and its secret resolver (`scripts/common/secrets/AzlSecret.psm1`) reads every secret reference (an `-Execute` run without it stops with exit code 2). Pester 5.9.1 only to run the tests. |
| Operating system | A Windows management host (the SMB share, the local account and the firewall rule are Windows features). It must reach the BMCs, the provisioning network and the internet, and stay up for the run (1.5 to 2 hours for two nodes). |
| Azure feature and resource providers | The feature `Microsoft.DeviceOnboarding/AzureLocalZTP` is registered, and these resource providers are registered in the subscription: `Microsoft.HybridCompute`, `Microsoft.AzureStackHCI`, `Microsoft.DeviceOnboarding`, `Microsoft.Edge`, `Microsoft.GuestConfiguration`, `Microsoft.HybridConnectivity`, `Microsoft.KeyVault`, `Microsoft.ManagedIdentity`, `Microsoft.PolicyInsights`, `Microsoft.Storage`, `Microsoft.Insights`. |
| Region | In the preview only **East US** supports the provisioning resources (the site and the edge machines). The resource group can be in another region. |
| Permissions | Owner, or Contributor and Role Based Access Control Administrator, on the resource group; Reader on the subscription; Key Vault Secrets User on each vault a `keyvault://` reference names. |
| Ownership vouchers | One small `.pem` file per machine, named after its serial number. The maintenance environment writes it to `\vouchers\<serial>\`. ZTP reads it back from the node's virtual USB image over the BMC (no USB stick, no one at the machine), checks that it holds the node's serial number, and claims the machine with it. Treat a voucher as a credential: keep the vouchers folder out of git. |
| Hardware | A BMC with Redfish over HTTPS (TCP 443) and virtual media on the USB-stick slot. Secure Boot and TPM on. Learn's validated list: Dell AX-650 and AX-750, Lenovo ThinkAgile MX650 V3 and V4, HPE ProLiant DL360 Gen11. The flow is proven on Dell AX-760 with iDRAC 7.30 (not on Learn's list). |
| SBE package | Your hardware vendor's Solution Builder Extension package, downloaded before you start and available on a share the toolkit can read (`hardware.sbe.source_path`). A requirement: it must be ready before ZTP's last stage (the side-load, which calls the toolkit), OS configuration and ARM Validate. You need it to update the cluster, and the toolkit checks it (SB-001 to SB-006). `hardware.sbe.delivery` (`winrm_copy` default, `node_pull`, or `skip` as an explicit opt-out) picks how it reaches the nodes. Vendors differ; see the SBE paragraph above and [Prerequisites](docs/prerequisites/index.md#the-sbe-package). |
| Credentials | Only secret references in the file, read by the toolkit's resolver (`keyvault://` by default, or `env://`, `file://`, `command://`): the BMC login, the provisioning admin password (at least 12 characters with lower and upper case, a digit and a special character) and, optionally, the `edgeuser` password of the maintenance environment. The provisioning admin password is a `keyvault://` reference (Azure reads it). The Key Vault uses the Azure RBAC permission model. |
| Network and ports | Host to each BMC TCP 443; each BMC to the host TCP 445 (SMB); host to the provisioning network TCP 20001; host to the internet TCP 443; the machines to Azure TCP 443 and 80 with no HTTPS inspection. Arc gateway is supported by ZTP (the machines then reach Azure through the gateway URL, not the full endpoint list). Switch ports: the management VLAN is untagged (native) on each node's port, with DHCP on it. The host that serves the ZTP files must be on a path the site routes back to: TCP 445 reachable from the BMC subnet. |

## Quickstart

Check the [Prerequisites](docs/prerequisites/index.md) first. Then, on a Windows management host that reaches the BMCs, in an elevated PowerShell 7 session:

```powershell
git clone https://github.com/AzureLocal/azurelocal-ztp.git
cd azurelocal-ztp

# 1. Copy a toolkit template outside the repo and fill it in (no secrets: secret references only, read by the
#    toolkit's resolver; set AZL_TOOLKIT_ROOT to the toolkit clone, or clone it next to this repository).
#    ZTP only: infrastructure.ztp.example.yml. ZTP, then OS configuration and deployment: infrastructure.example.yml.
Copy-Item <azurelocal-toolkit>\config\variables\examples\infrastructure.ztp.example.yml D:\ztp\infrastructure.yml

# 2. Plan: changes nothing in Azure, on the BMCs or on the nodes, and needs no Azure sign-in, no Az context and no
#    local adapter: it prints the plan from the file. The address of media_share.host_adapter and the Azure Local resource
#    provider object ID are looked up when -Execute runs (or set media_share.host and
#    azure.hci_resource_provider_object_id to see them in the plan).
./scripts/simplified-provisioning/Invoke-ZtpEnvironment.ps1 -InfrastructureFile D:\ztp\infrastructure.yml

# 3. Execute: REINSTALLS the nodes; rerun the same command to resume. Sign in to Azure first (a service principal signs in
#    with Connect-AzAccount -ServicePrincipal in the same session, federated credential first).
Connect-AzAccount -Tenant <tenant-id>
./scripts/simplified-provisioning/Invoke-ZtpEnvironment.ps1 -InfrastructureFile D:\ztp\infrastructure.yml -Execute
```

Which template to start from:

| You use | Start from |
| --- | --- |
| ZTP only, with nothing automated after it | The toolkit's ZTP-only template, [`infrastructure.ztp.example.yml`](https://github.com/AzureLocal/azurelocal-toolkit/blob/main/config/variables/examples/infrastructure.ztp.example.yml) |
| ZTP, then OS configuration and cluster deployment | The full template, [`infrastructure.example.yml`](https://github.com/AzureLocal/azurelocal-toolkit/blob/main/config/variables/examples/infrastructure.example.yml) |

Read the [Operator guide](docs/runbook/operator-guide.md) before you run it.

### Things to know before you run it

- **Static management address by MAC, before the claim.** `networking.management.static_method` is `device` (the default) or `site`. With `device`, the Device stage sets the address on the management port in the maintenance environment, the site's network setting is **Automatic**, and the claim carries no `Manual` adapter. `site` keeps the earlier path (site `Manual` over `site_ip_range`) for environments without the Device stage. The OS install resets every port to DHCP afterwards, so the Network stage only verifies, and OS configuration sets the static again by MAC.
- **No maintenance address needed.** Without `maintenance_address`, the Device stage scans `networking.management.provisioning_dhcp_range` (default: the management subnet, at most 4096 addresses) on TCP 20001 and finds each node by its management MAC.
- **Restore stage.** `hardware.bios_during_provisioning` holds BIOS values for the install only. Boot applies them; Restore sets them back to `hardware.bios` (or the value saved before Boot), restarts the node, and waits until it's Connected again. Without the key, Restore does nothing.
- **Network stage: verify-only.** It reads Azure's per-NIC report, finds the management port by MAC, and records `managementAddressVerified` with a reason that names the mode, the port, its MAC, what it has and what the file expects. It never sends or waits on a Microsoft job: `jobs/ApplyConfiguration` never started on two live runs. `-ApplyThroughAzure` keeps that path as an opt-in, documented as unreliable. Right after Ready the machine can still list no adapters, so the stage waits for the management MAC for up to `timeouts.adapters_minutes` (default 10; 0 reads once). If it never appears the node is not verified (`ManagementAdaptersNeverReported`, a Warning), and the Handoff stage reads the adapters again after Restore and fills in the per-port detail and the verdict.
- **Handoff schema 2.** The handoff carries what Azure generated: the site, the installed `solution.vsrVersion`, and per node the edge and Arc machine names and IDs, `managementAddressVerified`, `managementMode`, `biosRestored` and `networkAdapters[]` (every port as Azure reports it after the install, matched by MAC to the file). It no longer carries `sbe`, `bootstrap`, `timestamps`, `connectivity` or a top-level `arcMachineResourceGroup`.
- **The plan warns about a static design.** With `networking.management.use_dhcp: false` and `networking.management.provisioning_network` left at its default, the plan says that ZTP assumes DHCP on the management network while the machines are provisioned. Set `provisioning_network` to `static` (and give each node a provisioning port on DHCP), or to `dhcp` to say so. The plan also says whether BMC certificate checking is on (`hardware.bmc.verify_certificate`).
- **The handoff goes into the file.** `Convert-ZtpHandoffToClusterInputs.ps1 -HandoffPath <ztp-handoff.json> -InfrastructureFile <infrastructure.yml>` writes `nodes[].arc_machine_name` and `deployment.solution_version` into the environment file (the keys the cluster deployment reads) through the toolkit's `AzlInfrastructureEdit` module, written through a temporary file so a failed write leaves the file as it was; no backup is left beside it unless you pass `-BackupDirectory <folder>`; comments and order stay. Without `-InfrastructureFile` it only prints the change; `-WhatIf` previews it.
- **The SBE side-load is the last ZTP stage, and it calls the toolkit.** ZTP carries no SBE or driver code of its own. The vendor SBE package must be ready on a share first (see above). The stage and the OS configuration `Sbe` step both use `hardware.sbe.delivery` (`winrm_copy` default, `node_pull`, or `skip` as an explicit opt-out), and OS configuration checks the node first, copying only if the package is missing.

## What's next: OS configuration

ZTP's own stages don't set a static management address after the install, set up OEM drivers beyond the last stage's network drivers, turn DHCP and the gateway off on the other NICs, set DNS or time on the host, or create the deployment admin. Those happen in OS configuration, [azurelocal-toolkit Phase 03: OS Configuration](https://azurelocal.cloud/docs/implementation/04-cluster-deployment/phase-03-os-configuration/), before Validate and Deploy. The toolkit's `Set-AzureLocalNodeConfiguration.ps1` does them over Arc Run Command, finding every port by MAC.

**The management address after ZTP, by mode** ([Management address modes](docs/prerequisites/index.md#management-address-modes)):

| Mode | `ip_assignment` | The management port after ZTP | OS configuration |
| --- | --- | --- | --- |
| A, Reserved (recommended) | `dhcp_reservation` | Its reserved address, from DHCP | Verifies it, leaves DHCP on |
| B, Static with DHCP | `static` | A DHCP address: the OS install reset the static the Device stage set | Sets the static by MAC |
| C, Static without management DHCP | `static` | No address; Arc reaches the node over the provisioning port | Sets the static by MAC over Arc |

Modes B and C are supported, but the static address isn't in place when ZTP finishes: Microsoft's OS install resets the ports, and Microsoft's post-install per-NIC API (`jobs/ApplyConfiguration`) didn't run in our tests. Run OS configuration after ZTP.

| Step | Page |
| --- | --- |
| Set the static management address by MAC (Modes B and C; the handoff says which nodes need it) | [Task 03: Static IP](https://azurelocal.cloud/docs/implementation/04-cluster-deployment/phase-03-os-configuration/task-03-configure-static-ip-address) |
| Turn DHCP off on the other NICs | [Task 04: Disable DHCP on all adapters](https://azurelocal.cloud/docs/implementation/04-cluster-deployment/phase-03-os-configuration/task-04-disable-dhcp-on-management-adapter) |
| Set DNS | [Task 05: DNS](https://azurelocal.cloud/docs/implementation/04-cluster-deployment/phase-03-os-configuration/task-05-configure-dns-servers) |
| Set time | [Task 07: NTP](https://azurelocal.cloud/docs/implementation/04-cluster-deployment/phase-03-os-configuration/task-07-configure-time-synchronization-ntp) |
| Disable unused NICs | [Task 09: Disable unused adapters](https://azurelocal.cloud/docs/implementation/04-cluster-deployment/phase-03-os-configuration/task-09-disable-unused-network-adapters) |
| All steps in one script | [Task 15: Combined script](https://azurelocal.cloud/docs/implementation/04-cluster-deployment/phase-03-os-configuration/task-15-complete-combined-script-all-steps) |
| Verify the phase | [Task 16: Verification](https://azurelocal.cloud/docs/implementation/04-cluster-deployment/phase-03-os-configuration/task-16-phase03-verification) |

OEM drivers, the SBE check-and-copy and the deployment admin are part of [Phase 03](https://azurelocal.cloud/docs/implementation/04-cluster-deployment/phase-03-os-configuration/) too. Then cluster deployment continues with [Phase 05: Cluster Deployment](https://azurelocal.cloud/docs/implementation/04-cluster-deployment/phase-05-cluster-deployment/). The whole sequence is in [Part 4: Cluster Deployment](https://azurelocal.cloud/docs/implementation/04-cluster-deployment/).

**Find NICs by MAC.** ZTP-built nodes run Microsoft's provisioned OS, which names the NICs `Port0` to `Port6`. OS configuration scripts must find each NIC by its MAC, not by name.

## Documentation

| Page | What it covers |
| --- | --- |
| [Prerequisites](docs/prerequisites/index.md) | What to have in place before the first run |
| [Design and architecture](docs/concepts/architecture.md) | Stages and gates, what runs where, data flow, resume, parallelism, limits |
| [Operator guide](docs/runbook/operator-guide.md) | Prerequisites, inputs, plan and execute runs, watching, resume, the handoff, what's next |
| [Monitoring a run](docs/runbook/monitoring.md) | What each stage checks, the event file, Sonar, reading what you see |
| [Master infrastructure.yml (schema 5)](docs/reference/infrastructure-schema-5.md) | How ZTP reads the master file every Azure Local tool reads, key by key |
| [Infrastructure file reference](docs/reference/environment-file.md) | Every key of the infrastructure file ZTP reads, and how secrets are read |
| [Running from a pipeline](docs/runbook/pipelines.md) | Self-hosted runner, identity, secrets, approval; examples for Azure DevOps, GitHub Actions and GitLab CI |
| [Troubleshooting and known issues](docs/troubleshooting/index.md) | 5901 and the resubmit, registration delay, iDRAC quirks, Arc names, node state after install |
| [Orchestrator reference](docs/reference/orchestrator.md) | Driving Invoke-ZtpProvisioning.ps1 directly; events and handoff format |
| [Script parameter reference](docs/reference/script-parameters.md) | Every stage script's parameters, types and defaults; running one stage on its own |
| [Bootstrap media](docs/concepts/bootstrap-media.md) | How the maintenance ISO is found and checked, and how the SBE side-load is wired to the toolkit |
| [Redfish virtual USB and vouchers](docs/concepts/virtual-usb-and-vouchers.md) | The virtual USB boot and voucher read-back, script by script |
| [Azure provisioning from vouchers](docs/concepts/azure-provisioning.md) | The Bicep template, the claim and the wait for ready |
| [Appendices](docs/appendix/index.md) | Reference for the interfaces ZTP uses, with evidence labels |
| [A. API reference](docs/appendix/api-reference.md) | Every Azure Resource Manager and Redfish call ZTP makes, which stage makes it, and what else is possible |
| [B. The Configurator app API](docs/appendix/configurator-app-api.md) | The maintenance environment's REST service on TCP 20001: all 45 operations, the three ZTP calls, authentication, and what is not possible |

The docs site is built with VitePress from `docs/`:

```powershell
cd docs
npm install
npm run docs:dev
```

## Repository layout

```text
.
├── docs/                          # VitePress documentation; diagrams/ holds the draw.io flow chart and its PNG
├── examples/                      # Pipeline examples (placeholders only); the infrastructure file example is the toolkit's
├── scripts/
│   └── simplified-provisioning/   # Entry point, orchestrator, stage scripts, BMC tools, Bicep
├── config/
│   ├── oem/                       # OEM definitions: BMC kind, log services and signal patterns
│   └── simplified-provisioning/   # Example and schema of the orchestrator inputs (generated files are git-ignored)
└── tests/simplified-provisioning/ # Pester 5 tests with recorded fixtures (no hardware, no Azure)
```

Run the tests with Pester 5.9.1: `Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests`.

**BMC tools.** Besides the stages, `scripts/simplified-provisioning/` has four tools for the BMCs ZTP drives: `Get-ZtpBmcJob.ps1` (the job queue), `Get-ZtpBootSetting.ps1` (boot order, override and options), `Reset-ZtpBmc.ps1` (restart the BMC) and `Reset-ZtpBootSequence.ps1` (Dell: rebuild the UEFI boot entries). Like every script here they take `-InfrastructureFile`, never prompt, and take the BMC login from `-Credential` or from the file's `hardware.bmc` secret references. See [scripts/README.md](scripts/README.md).

The earlier configuration layer (`scripts/common`, `scripts/tools`, `scripts/examples`, `environment.yaml` and `cluster-config.md`) is retired; [scripts/README.md](scripts/README.md#what-replaced-the-older-scripts) says what does each of its jobs now.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). This repo follows the org-wide [AzureLocal standards](https://azurelocal.cloud/standards/); see [STANDARDS.md](STANDARDS.md).

## License

[MIT](LICENSE).
