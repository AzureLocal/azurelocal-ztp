# Design and architecture

> How the zero-touch provisioning (ZTP) solution takes bare machines to Provisioned and Arc-connected machines with their management address on the management port: the stages and their gates, what runs where, how data moves, how a run resumes, and where ZTP ends.

The solution automates Microsoft's [simplified machine provisioning (preview)](https://learn.microsoft.com/azure/azure-local/deploy/simplified-machine-provisioning?view=azloc-2611) without a USB stick or anyone in the rack. The baseboard management controller (BMC) presents a virtual USB image to each machine. The maintenance environment writes its ownership voucher back into that image. The solution then claims the machines in Azure, waits for the OS install, puts each management address on the port with the management MAC, and sets back any BIOS values it changed for the install only.

For the operator steps, see the [Operator guide](../runbook/operator-guide.md). To run it from CI/CD, see [Running from a pipeline](../runbook/pipelines.md).

## The flow

![Azure Local ZTP: from infrastructure.yml to provisioned machines and the handoff](../diagrams/ztp-flow-to-handoff.png)

The diagram source is [`diagrams/ztp-flow-to-handoff.drawio`](https://github.com/AzureLocal/azurelocal-ztp/blob/main/docs/diagrams/ztp-flow-to-handoff.drawio). It has four lanes: the operator, the management host, Azure, and the machine with its BMC. The operator supplies one input, the infrastructure file. Then the operator runs one command: `Invoke-ZtpEnvironment.ps1 -InfrastructureFile <file>`, first as a plan, then with `-Execute`. The diagram shows every stage from Start to Handoff, including Device, Network and Restore, and ends where ZTP ends; OS configuration comes next.

The earlier diagram, [`diagrams/ztp-flow.drawio`](https://github.com/AzureLocal/azurelocal-ztp/blob/main/docs/diagrams/ztp-flow.drawio) ([PNG](../diagrams/ztp-flow.png)), is kept for history. It shows the Prepare stage and an earlier SBE step, before the SBE side-load became the last stage and a call to the toolkit.

## Entry point and layers

| Layer | Script | Role |
| --- | --- | --- |
| Entry point | `Invoke-ZtpEnvironment.ps1` | Reads and checks the infrastructure file. Writes the generated inputs (node list, orchestrator settings, Bicep parameters). Reads the BMC login, and the `edgeuser` password when the file names one, through azurelocal-toolkit's secret resolver (`keyvault://`, `env://`, `file://`, `command://`). Creates the resource group if it's missing. Runs the orchestrator. |
| Orchestrator | `Invoke-ZtpProvisioning.ps1` | Runs the eleven provisioning stages in order, Resolve to Handoff. Checks each stage's result. Records completed stages in a state file. |
| Stage scripts | `Get-ZtpBootstrapIso.ps1`, `New-ZtpVirtualUsbImage.ps1`, `Start-MaintenanceBoot.ps1`, `Set-ZtpBios.ps1`, `Mount-ZtpVirtualUsb.ps1`, `Publish-MaintenanceIso.ps1`, `Wait-ZtpBootstrapComplete.ps1`, `Wait-ZtpVoucher.ps1`, `Set-ZtpDeviceConfiguration.ps1`, `Invoke-ZtpAzureProvisioning.ps1`, `Wait-ZtpMachineReady.ps1`, `Set-ZtpManagementAddress.ps1`, `Restore-ZtpBios.ps1`, `New-ZtpHandoff.ps1`, `Convert-ZtpHandoffToClusterInputs.ps1` | Each stage's work. Each script can run alone and is a plan unless you pass `-Execute`. |
| OEM layer | `ZtpOem.Common.ps1`, `config/oem/<oem>.json` | The BMC layer only: the BMC kind, its manager and system IDs, the virtual-media slot, the log services and the signal patterns the Bootstrap watch reads, and how the Boot stage boots the USB-stick slot once on a BMC that offers no `Usb` override target (`bmc.usbBootOnce`). Picked by `hardware.vendor`; there is no built-in vendor. Adding an OEM is adding a file. The OEM files hold no SBE settings. |
| Template | `bicep/main.bicep` | Site, site configuration, role assignments and one edge machine per node, claimed with the vouchers. |

All scripts are in `scripts/simplified-provisioning/`. The orchestrator reference is [Orchestrator reference](../reference/orchestrator.md).

## Stages and gates

A stage starts only when the gate before it passes. A gate that fails, or times out, stops the run and names the reason.

| # | Stage | What it does | Gate before the next stage |
| --- | --- | --- | --- |
| 0 | Start | Checks the infrastructure file (schema 5 only; anything else is exit code 2) and stops if it's invalid. Writes the generated inputs. Reads the BMC login through the toolkit's secret resolver. Keys ZTP doesn't read are accepted. `hardware.sbe` is read by the last stage (SBE and drivers). | The infrastructure file is valid. |
| 1 | Resolve | Finds, downloads and hash-checks the maintenance ISO for the train named in `provisioning.simplified.maintenance_iso`. Its version, URL and SHA-256 go to the stage evidence. The SBE is not on the media; the last stage handles it. | A verified ISO exists. |
| 2 | Media | Builds one raw virtual-USB image per node from the ISO: GPT, one FAT32 partition labelled `CDROM`. | One image per node. |
| 3 | Boot | Sets each node's BIOS from `hardware.bios` with `bios_during_provisioning` merged over it (the temporary values win), and saves each changed attribute's original value once. Shares the images over SMB, read-write, to the BMC addresses only. Closes stale SMB handles. Inserts each node's image in the BMC's USB-stick slot, sets a one-time boot and resets the node. All nodes in parallel. | On iDRAC 7.30 the boot override must read `Once/Floppy` before the reset (the USB-stick slot boots as virtual floppy there; see [iDRAC quirks](../troubleshooting/index.md#idrac-quirks)). For 10 minutes after the reset, the iDRAC log must not show `OSE1002`, logged on the live runs as "C: boot completed" when the installed OS booted. |
| 4 | Bootstrap | Watches the BMC and the image until the maintenance environment writes its voucher back. | Every node reaches `ReadyForPortal`: a valid voucher, and the Azure prerequisites checked. |
| 5 | Vouchers | Reads each voucher from its image, checks the serial, replaces a spent local copy, ejects the media, removes the share. | One valid voucher per serial. |
| 6 | Device | In the maintenance environment, before the claim: sets each static management address on the port with the node's management MAC through the Configurator App's REST service (`https://<maintenance_address>:20001/BootstrapOobeService`, `SetArcBootstrapDeviceConfiguration`). A node without `maintenance_address` is found by a scan: every address of `networking.management.provisioning_dhcp_range` (default: the management subnet) is probed on TCP 20001, and the node is the responder whose `GetNetworkAdapters` lists its management MAC. The scan repeats until the node is found or 30 minutes pass. See [The Device stage](../reference/environment-file.md#the-device-stage) and [Appendix B](../appendix/configurator-app-api.md#how-ztp-uses-this-service). | Each static node reports the static configuration on its management adapter in the maintenance environment. |
| 7 | Azure | Checks prerequisites, builds the Bicep template, runs a what-if, then submits the claim. With `static_method: device` (the default) the site's network setting is Automatic and the claim carries no Manual adapter. Refuses to submit when a voucher is missing. | ARM accepted the deployment. |
| 8 | Ready | Waits for "Ready to cluster" on every node. A 404 or 409 on `jobs/ProvisionOs` before the service creates the job means "not there yet". If a `ProvisionOs` job fails, it re-PUTs `jobs/ProvisionOs` once with the edge machine's existing OS profile and user details. | Each node: lifecycle `Provisioned`, `ProvisionOs` succeeded, Arc `Connected`, mandatory extensions `Succeeded`. |
| 9 | Network | Verify-only, after the install. Reads Azure's per-NIC report (`edgeMachines/<node>/networkAdapters`), finds the management port by its MAC (the port the file gives role `management`; any card or slot) and compares it with the file, by mode: Mode A (`dhcp_reservation`) the reserved address; Modes B and C (`static`) the static address, which the OS install has normally reset to DHCP, so the node is recorded as `Deferred` to OS configuration; `dhcp` and `preconfigured` reported only. It sends and waits on no Microsoft job: `jobs/ApplyConfiguration` never started on two live runs (Dell AX-760, build 2610). `-ApplyThroughAzure` keeps that path as an opt-in. Each node's result (verified, and a reason naming the mode, the port, its MAC, what it has and what the file expects) goes to the state file for the handoff. | Every node has a result. Only a management MAC no adapter reports stops the stage (and with `-ApplyThroughAzure`, a static address not set). |
| 10 | Restore | Sets every `bios_during_provisioning` attribute back to `hardware.bios[key]` when the file gives one, otherwise to the original value Boot saved. PATCH with `OnReset`, restart through Redfish, wait until the BIOS reports the values. Then waits `RestoreSettleMinutes` (5) and runs the Ready watch and check again. Without `bios_during_provisioning` it does nothing and says so. | Each restarted node is `Connected` and ready to cluster again. |
| 11 | Handoff | Writes the handoff file and the cluster inputs with each machine's Arc machine name and `arcMachineResourceId`. | Both files written. |
| 12 | SBE and drivers | The last stage. It calls the azurelocal-toolkit (ZTP carries no copy of its code) to side-load the OEM SBE package into `C:\SBE` on each node and to install the network drivers. `hardware.sbe.delivery` picks the route: `winrm_copy` (the default), `node_pull`, or `skip` / `none` as an explicit opt-out; nothing is hardcoded. The network drivers are matched to each node's ports by PCI ID against the drivers in the SBE; a port with no driver there is reported (`Info`) and does not fail the node. The same toolkit code runs again as the OS configuration `Sbe` step, which checks the node first and copies the package only if it is missing. Full reference: [SBE and network drivers](../reference/stages/sbe-and-drivers.md). | Each node has the package and the drivers, or the route is `skip`. The result is in the handoff as `nodes[].sbeAndDrivers`. |

Stages 1 to 12 are the orchestrator. The calls each stage makes to Azure, the BMC and the maintenance environment are in [Appendix A: API reference](../appendix/api-reference.md#which-stage-makes-which-call). ZTP ends at the Handoff; see [Where ZTP ends](#where-ztp-ends).

### Why Restore exists

Some hardware must look different during the install than in production. Example: an Emulex Fibre Channel HBA presents a SAN LUN that the install could pick as a target. The infrastructure file then says:

```yaml
hardware:
  bios:
    Slot2: Enabled
    EmbNic1Nic2: Enabled
  bios_during_provisioning:
    Slot2: Disabled
```

Boot turns slot 2 off before the maintenance boot, so the LUN stays out of the install. Restore turns it back on after the Network stage, before the handoff. `nodes[].bios_during_provisioning` sets values for one node only.

## What runs where

| Where | What runs there |
| --- | --- |
| Management host | Every script, in PowerShell 7, elevated. It must be Windows because the Boot stage shares the images with Windows SMB, a local account and a Windows Firewall rule. It's the Redfish client to the BMCs, the REST client to the maintenance environment in the Device stage, and the ARM client to Azure. All media, vouchers, state and handoff files live on this host. |
| BMC | Mounts the node's image from the host's SMB share as a USB stick. Applies the BIOS settings, the one-time boot and the resets. Writes the event log the Boot gate reads. |
| Machine | Boots the maintenance environment from the virtual USB. It installs itself to the boot disk and writes the voucher back into the image. Its REST service takes the static management address in the Device stage. After the claim, it calls home and Azure installs the OS, the Arc agent and the extensions. The OS install does its own SBE discovery (the `ProvisionOs` job's `SBEDiscoveryDownload` step). |
| Azure | The site, site configuration, edge machines and role assignments from `bicep/main.bicep`. The device onboarding service, the `ProvisionOs` job, the per-NIC API, and Azure Arc. Key Vault holds the BMC login, the provisioning administrator password and, when you set one, the `edgeuser` password. |

### Network paths

| From | To | Port | Used by |
| --- | --- | --- | --- |
| Management host | Each BMC | TCP 443 (Redfish over HTTPS) | Boot, Bootstrap, Vouchers (eject), Restore |
| Each BMC | Management host | TCP 445 (SMB) | Boot: the BMC's SMB client connects out from its management IP to the host's share, then reads and writes the image. No inbound SMB port is needed on the BMC. |
| Management host | Each node's maintenance address, or every address of `provisioning_dhcp_range` | TCP 20001 (HTTPS, self-signed) | Device: the maintenance environment's REST service, before the claim. Without `maintenance_address`, the scan probes the range. See [Appendix B](../appendix/configurator-app-api.md#how-ztp-uses-this-service). |
| Management host | Azure, Microsoft download | TCP 443 | Every stage that reads or changes Azure, Network included (it changes the node's ports through Azure, not on the node); Resolve |
| Each node | Azure | TCP 443 (and 80) | Onboarding, OS download, Arc ([firewall requirements](https://learn.microsoft.com/azure/azure-local/concepts/firewall-requirements?view=azloc-2611)) |

The host needs inbound TCP 445 from the BMC addresses only. `Publish-MaintenanceIso.ps1` creates that Windows Firewall rule, scoped to the BMC addresses in the infrastructure file, plus any `-AllowedSourceAddress` you pass (the address the host sees after a translating firewall; both this rule and `os_configuration.remoting.allowed_source_cidrs` hold addresses as seen after any NAT on the path). It also creates a dedicated local account with Change access on the share (Read when it shares an ISO). The Vouchers stage removes the share, the rule and the account. ZTP's own stages make no WinRM connection to the nodes; with `hardware.sbe.delivery` `winrm_copy` the toolkit's call in the last stage does (TCP 5985, from the host that runs it).

## Data flow

| Data | Path | Where it's kept |
| --- | --- | --- |
| Maintenance ISO | Microsoft download link `https://aka.ms/aep/installeros/<YYMM>`, then the host cache, then one image per node, then the SMB share, then the BMC, then the machine. | `<media_path>/bootstrap/<version>/` with a trust-on-first-use manifest. Microsoft publishes no hash for this download; see [Bootstrap media](./bootstrap-media.md). Its version, URL and SHA-256 are in the Resolve stage's evidence. |
| Per-node image | Built on the host, shared to the BMC, written back by the machine. | `<media_path>/ztp-virtual-usb/ztp-usb-<node>.img` |
| Ownership voucher | The machine writes `\vouchers\<serial>\*.pem` into its own image. The host reads it after the eject and writes `<serial>.pem`. At claim time it's base64-encoded into a secure deployment parameter. It's never printed. | `<media_path>/vouchers/<serial>.pem`. Vouchers are one-time use. |
| BMC login | Key Vault, read into memory. | Never written. |
| `edgeuser` password | A secret reference (`provisioning.simplified.maintenance_password`), read into memory by the toolkit's resolver. Only its SHA-512 crypt hash goes into the images; the Device stage signs in with it. Without the secret ZTP stops (bench-only opt-in: the published default). | Key Vault |
| SMB share account | Generated with a random password for each publish, held in memory only, removed after the Vouchers stage. | Never written. |
| Provisioning administrator password | Must already exist as a Key Vault secret. The template passes only the secret's resource ID. Each edge machine's identity gets a constrained right to grant Key Vault Secrets User on the vault, so the OS install can read it. ZTP itself doesn't read it. | Key Vault |
| BIOS originals | Boot reads each attribute it changes and saves the value found, once per attribute and node. Restore sets temporary values back to it when `hardware.bios` gives no final value. | The state file (`biosOriginal`) and `<evidence_path>/bios-changes.jsonl` (phases `original`, `requested`, `applied`). |
| Management address result | The Network stage records per node whether the management port (the port with the management MAC) carries the infrastructure file's address, or why not, naming the mode (A Reserved, B Static with DHCP, C Static without management DHCP). | The state file (`stages.Network.data`), then the handoff. |
| The claim | One ARM deployment of `bicep/main.bicep` with the vouchers in memory. | Resource group deployment history |
| Handoff | Written at the end, schema 2. Holds only what Azure generated during ZTP: the site, the installed solution version (`solution.vsrVersion`), and per node the edge machine and Arc machine names and IDs, read from the edge machine after Ready, so it names the service-created `<device-id>-1` Arc machine. Also each node's `managementAddressVerified` and `managementAddressReason` from Network, `biosRestored` from Restore, `managementMode`, and `networkAdapters[]`: every port as Azure reports it after the install, matched by MAC to the file (roles, its name in the file, what the file expects). No ISO details or timestamps: those are in the state file and the event log. The run prints a table of the ports per node. | `<media_path>/ztp-state/<run>.ztp-handoff.json`, `<run>.ztp-cluster-inputs.yaml`, `<run>.arc-machine-names.json` |
| Events | One JSON line per state change and per stage. | `<evidence_path>/ztp-events.jsonl` |

`<media_path>` and `<evidence_path>` are `provisioning.simplified.media_path` and `evidence_path` of the infrastructure file, by default `%ProgramData%\AzureLocalZtp\<site>\media` and `\evidence`; `-MediaPath` and `-EvidencePath` of `Invoke-ZtpEnvironment.ps1` override them. Neither may be inside a git working tree. `<run>` is the node names of the run joined with `+`, for example `node-01+node-02`.

The entry point also writes three generated files inside the clone. They hold environment values, so keep them out of source control:

- `config/simplified-provisioning/nodes.json`
- `config/simplified-provisioning/ztp-provisioning.json`
- `scripts/simplified-provisioning/bicep/main.parameters.json`

## Idempotence and resume

- **State per set of nodes.** The orchestrator records each completed stage, with its evidence, in `<media_path>/ztp-state/<run>.ztp-provisioning.state.json`. Each set of nodes keeps its own state, so a run for `node-02` alone never disturbs a run for both nodes.
- **A rerun resumes.** Run the same command again with the same `-Node` list. The orchestrator starts at the first stage that didn't complete.
- **`-From <Stage>`** runs that stage and every later one, whatever the state file says. The stages you can name are `Resolve`, `Media`, `Boot`, `Bootstrap`, `Vouchers`, `Device`, `Azure`, `Ready`, `Network`, `Restore` and `Handoff`.
- **The Azure stage never re-PUTs an existing edge machine.** It claims only the nodes whose edge machine doesn't exist yet. If ARM already has every edge machine, Azure goes straight to Ready.
- **Images.** A run from the start, or `-From Resolve` or `-From Media`, rebuilds the images. That's a fresh provisioning.
- **BIOS.** Boot changes only the attributes that differ. It saves an attribute's original value the first time it changes it; a later Boot run reads the already-changed value and doesn't overwrite the saved one.
- **Device** reads the maintenance environment's adapters first and sends nothing when the management adapter is already static and right.
- **Network** reads each node's adapters first and sends no job to an adapter that already reports the right configuration. A rerun follows an unfinished job with the same target instead of sending another.
- **Restore** reads the BIOS first. A node whose BIOS already reports the final values isn't restarted.

Running from `Boot` or earlier reinstalls the machines. For a node that's already claimed, delete its edge machine in Azure first. See [Resume a stopped run](../runbook/operator-guide.md#resume-a-stopped-run).

## Parallelism

| Stage | How nodes run |
| --- | --- |
| Media | The first image is built. The others are byte copies. |
| Boot | One worker per node (`ForEach-Object -Parallel`). Each one sets its BIOS, mounts, resets and watches its own BMC. A failure on one node doesn't stop the others. The stage fails afterwards with every node's error. |
| Bootstrap, Vouchers, Ready | One polling loop over all nodes. |
| Device | One scan for all nodes without a maintenance address, probing every address of the range at once. |
| Azure | One deployment claims every node that has no edge machine yet. |
| Restore | One worker per node (`ForEach-Object -Parallel`), then one Ready watch over all nodes. |

## Where ZTP ends

ZTP ends at the Handoff. Each machine is **Provisioned** in Azure, **Arc-connected**, and has its management IP on the management NIC (found by MAC) as the infrastructure file says. The Arc machine names and IDs are in the handoff. The provisioned OS names the ports `Port0` to `Port6`, so later scripts must find NICs by MAC.

These steps are not ZTP:

| Not done | Notes |
| --- | --- |
| OS configuration | The static management address by MAC (Modes B and C: the OS install resets it), the SBE check-and-copy (the OS configuration `Sbe` step looks at the node first and copies the package only if it is missing; the package itself must already be on a share) and any drivers the last stage did not install, DHCP and the gateway off on the other NICs, DNS and time on the host, and the deployment admin. They come next, before Validate and Deploy: [Phase 03 OS Configuration](https://azurelocal.cloud/docs/implementation/04-cluster-deployment/phase-03-os-configuration/) (azurelocal-toolkit Phase 03), part of [Part 4 Cluster Deployment](https://azurelocal.cloud/docs/implementation/04-cluster-deployment/). |
| Active Directory preparation | Learn lists it as an on-site prerequisite of simplified machine provisioning ([prerequisites](https://learn.microsoft.com/azure/azure-local/deploy/simplified-machine-provisioning?view=azloc-2611#on-site-prerequisites)). |
| Cluster Validate and Deploy | Use the handoff's `arcMachineResourceId` values with the portal or the ARM template. See [What to hand to the cluster deployment](../runbook/operator-guide.md#what-to-hand-to-the-cluster-deployment) and [Phase 05 Cluster Deployment](https://azurelocal.cloud/docs/implementation/04-cluster-deployment/phase-05-cluster-deployment/). |
| Firmware updates | ZTP installs no firmware. The network drivers come from its last stage, through the toolkit. |
| Arc gateway | Supported by ZTP: `scenario.outbound_path` may be `arc_gateway`, `proxy_arc_gateway` or `private_path`. The gateway is named by `networking.outbound.arc_gateway.name` (and `.resource_group`, default the run's resource group); ZTP builds its resource ID at run time from the machines' subscription and sends it on each edge machine as `arcGatewayResourceId` (Bicep parameter `arc_gateway_resource_id`; Learn: Register Azure Local with Azure Arc using Arc gateway, 2506 and later). `proxy_arc_gateway` also sends the proxy; `private_path` uses `networking.outbound.private_path` (the Azure Firewall explicit proxy) as the proxy. (The Learn article on simplified machine provisioning still says Arc gateway isn't supported in the preview; that line is stale. Recheck it when Learn is updated.) A proxy is supported too: with `proxy`, the site connectivity is `Proxy` and the Device stage sends `networking.outbound.proxy.url` and `.bypass` to each maintenance environment (not yet proven live); with `direct`, it is `Public`. |
| Management VLAN and switch port | The switch port must carry the management VLAN untagged (native), with DHCP on it: the maintenance environment takes a DHCP lease and sends no VLAN tag. ZTP configures no switch port. The host that serves the ZTP files (the SMB share) must be on a path the site routes back to, so TCP 445 is reachable from the BMC subnet. ZTP passes `networking.management.vlan_id` to the Device stage and to the site's `Manual` setting. Learn says a management VLAN must be on the physical adapter before Arc registration ([management VLAN ID](https://learn.microsoft.com/azure/azure-local/plan/cloud-deployment-network-considerations?view=azloc-2611#management-vlan-id)). |

## Limits

- Simplified machine provisioning is in **preview**. Only the **East US** region supports the provisioning resources ([Learn](https://learn.microsoft.com/azure/azure-local/deploy/simplified-machine-provisioning?view=azloc-2611#azure-prerequisites)).
- Learn's validated hardware for this flow is Lenovo ThinkAgile MX650 V3 and V4, HPE ProLiant DL360 Gen11, and Dell AX-750 and AX-650 ([hardware prerequisites](https://learn.microsoft.com/azure/azure-local/deploy/simplified-machine-provisioning?view=azloc-2611#hardware-prerequisites)). The end-to-end flow here was **proven on Dell AX-760 / iDRAC 7.30**, which isn't on that list. It works, but Microsoft doesn't support it for this flow.
- The BMC handling is proven on Dell iDRAC only. `config/oem/` also has HPE, Lenovo and Supermicro definitions; their log patterns are unverified.
