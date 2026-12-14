# Stage reference: SBE and network drivers (Sbe)

The **Sbe** stage is ZTP's last stage. It runs after the Handoff, when every machine is Provisioned in Azure and Arc-connected. It puts the hardware vendor's Solution Builder Extension (SBE) package into `C:\SBE` on each node and installs the network drivers that package carries. It is **on by default** whenever the infrastructure file names an SBE package.

ZTP carries no SBE or driver code of its own. The stage calls the azurelocal-toolkit, so a toolkit clone is required for it ([Toolkit dependency](../../prerequisites/toolkit.md)).

On this page: [What the stage does](#what-the-stage-does), [Switching it on and off](#switching-it-on-and-off), [The variables](#the-variables), [The two routes](#the-two-routes), [Which network drivers are installed](#which-network-drivers-are-installed), [Running it](#running-it), [What it reports](#what-it-reports), [When it fails](#when-it-fails), [Why it exists](#why-it-exists).

## What the stage does

`Invoke-ZtpSbeAndDrivers.ps1` makes one call to the toolkit's OS configuration entry point, for two of its steps only:

```text
Invoke-AzureLocalOsConfiguration.ps1 -InfrastructureFile <file> -HandoffPath <handoff> -Step Sbe,Drivers -Mode Plan|Apply [-Node <names>]
```

In order, the toolkit:

1. Reads each node and compares `C:\SBE` with the package: the three files as the vendor delivers them, each present with a matching SHA-256.
2. **Sbe step.** Copies a file only when it is missing or its hash differs ([the route](#the-two-routes)). Files already there are left alone, so a rerun, or the OS configuration `Sbe` step later in the toolkit, copies nothing again.
3. **Drivers step.** Reads each node's network ports, reads the network drivers inside the SBE zip, and installs the matching ones with `pnputil` ([Which network drivers are installed](#which-network-drivers-are-installed)).
4. Restarts a node once, at the end of the apply, if a driver install asked for it (`pnputil` exit code 3010).

The stage runs in `Plan` mode without `-Execute` (and with `-WhatIf`): the toolkit reads the nodes and reports what it would copy, and changes nothing. With `-Execute` it runs in `Apply` mode. Which drivers would be installed cannot be known before the package is on the node, so a plan made before the first apply shows the Drivers step as `Skipped: Decided after the SBE is on the node.` The apply reads the node again after the copy and decides then.

The SBE is not on the maintenance media (the maintenance ISO has no slot for it), and the OS install's own SBE discovery step does not replace this side-load.

## Switching it on and off

There is no separate flag for the stage. It is switched by the `hardware.sbe` keys, and the answer comes from the toolkit's own function, `Resolve-AzlSbeDeliveryRoute`, so ZTP and the toolkit never disagree:

| What the file says | Result |
| --- | --- |
| `hardware.sbe.source_path` (or `bundle_path`) is set, `hardware.sbe.delivery` is not set, `hardware.sbe.requirement` is not `not_applicable` | **On**, route `winrm_copy` (the default) |
| `hardware.sbe.delivery: winrm_copy` | **On**, route `winrm_copy` |
| `hardware.sbe.delivery: node_pull` | **On**, route `node_pull` |
| `hardware.sbe.delivery: skip` or `none` | **Off**. The stage ends as `Skipped`, with the reason in its evidence. The toolkit's entry point is not called. |
| `hardware.sbe.delivery` set to any other non-empty value | **Off**, the same as `skip`: it is not a route, and the reason names the value |
| `delivery` not set, and no `source_path` or `bundle_path` | **Off**: no package, nothing to side-load |
| `delivery` not set, and `hardware.sbe.requirement: not_applicable` | **Off** |

An explicit `winrm_copy` or `node_pull` wins over `requirement: not_applicable`; only an unset `delivery` is decided by it. The network drivers have no switch of their own: they come out of the SBE, so they follow it. When no SBE is configured, the toolkit's Drivers step reports `Skipped: no SBE configured`.

The stage still needs the toolkit to work out the answer, so a missing toolkit stops it with exit code 2 even when the answer would have been `skip`.

## The variables

Nothing is hardcoded in ZTP. The route, the share, the pull address and the credentials are keys of the [infrastructure file](../environment-file.md#hardware), read by the toolkit.

| Key | Meaning |
| --- | --- |
| `hardware.vendor` | Picks the toolkit's OEM definition, `config/oem/<vendor>.json` in the toolkit, which holds `sbe.driverPaths` ([Which network drivers are installed](#which-network-drivers-are-installed)). |
| `hardware.sbe.source_path` (or `bundle_path`) | The share or folder that holds the three files as the vendor delivers them. You download the package before you start. |
| `hardware.sbe.requirement` | `required`, or `not_applicable` with `hardware.sbe.not_applicable_reason`. |
| `hardware.sbe.delivery` | `winrm_copy`, `node_pull`, `skip` or `none` (table above). |
| `hardware.sbe.node_pull_url` | For `node_pull`: the folder the nodes download from, an `https://` (or `http://`) folder address or a UNC folder. Each file is requested as `<folder>/<file name>`. |
| `hardware.sbe.source_username`, `hardware.sbe.source_password` | A read account for the share, as secret references, only when the account that runs the stage cannot read the share. |
| `hardware.sbe.package_sha256`, `hardware.sbe.package_size_bytes` | Optional pins. |

The minimum you supply is the package on a share (`hardware.sbe.source_path`) and the OEM (`hardware.vendor`). The older settings-file keys `SbeModel`, `SbeFamily`, `SbeSolutionVersion` and `SbePackagePath` are ignored, with a note ([SBE settings are ignored](../../troubleshooting/index.md#sbe-settings-are-ignored)).

## The two routes

| Route | How the package reaches `C:\SBE` | Needs |
| --- | --- | --- |
| `winrm_copy` (default) | The toolkit copies each file in chunks over a WinRM session from the host that runs the stage, then checks the SHA-256 on the node. | The host reaches each node on TCP 5985 and can read `hardware.sbe.source_path` |
| `node_pull` | Each node downloads each file from `hardware.sbe.node_pull_url` and checks the SHA-256. | Each node reaches the URL. With `node_pull` and an empty `node_pull_url`, the toolkit reports `Blocked`. |

The check comes first on both routes: only a missing or different file is copied.

## Which network drivers are installed

This is the toolkit's rule, read from `AzlNodePayload.psm1` (the read on the node) and `AzlNodeConfiguration.psm1` (the plan). ZTP holds no copy of it. You supply nothing beyond the SBE package and `hardware.vendor`: no hardware discovery run and no driver list.

1. **The ports are read from the node.** For every physical adapter (`Get-NetAdapter -Physical`) the toolkit takes the PnP device ID, keeps its PCI part, `PCI\VEN_xxxx&DEV_xxxx` (vendor and device), and records the installed driver version. The adapters are found by MAC; their names are not used.
2. **The drivers are read from the SBE zip.** The toolkit opens the SBE zip on the node and reads every `.inf` inside the OEM's network driver folders, the `sbe.driverPaths` of `config/oem/<vendor>.json` in the toolkit. From each INF it collects the `PCI\VEN_xxxx&DEV_xxxx` IDs that match a port on this node, and the `DriverVer` version.
3. **A port is matched to an INF when the INF lists the port's PCI ID.** If several INFs match, the highest version wins.
4. **Only matches are installed, and only when they are newer.** The same version, or a newer driver already on the node, is left alone (reported as OK, or `Newer than the SBE; left alone.`). An INF that serves several ports is installed once. The install is `pnputil /add-driver <inf> /install` from a temporary folder that is deleted afterwards; the driver store keeps its own copy.
5. **A port with no driver in the SBE is reported, not failed.** The plan item is `Info`: `none in the SBE for PCI\VEN_xxxx&DEV_xxxx`, `The inbox driver stays.` The node carries on and the stage does not fail. A port that reports no PCI ID (a virtual or USB adapter) is not listed at all.
6. **One restart at the end.** If `pnputil` returns 3010 for any driver, the node is restarted once, after every other step of the apply.

What an OEM definition holds decides how much this does:

| OEM file in the toolkit | `sbe.driverPaths` | Effect |
| --- | --- | --- |
| `dell.json` | `DriversGE/Network` | Network drivers are matched and installed from that folder of the Dell SBE zip |
| `hpe.json`, `lenovo.json`, `dataon.json` | empty (marked unverified in the toolkit) | No driver folder is searched, so every port is reported as having no driver in the SBE and keeps the inbox driver. The package is still copied. |

This was read from the toolkit as it stood when this page was written; check the toolkit's current OEM files before you rely on it for a vendor other than Dell.

### Why the drivers matter

Microsoft Learn says "Inbox drivers are not supported for use with Azure Local", and that an adapter uses an inbox driver when its `DriverProvider` is Microsoft ([Host network requirements, driver requirements](https://learn.microsoft.com/azure/azure-local/concepts/host-network-requirements?view=azloc-2611#driver-requirements)). Learn also says to copy the SBE to each machine, only if the hardware partner provides one, and to place its content at `C:\SBE` so that deployment detects it ([Install the operating system, install drivers and firmware](https://learn.microsoft.com/azure/azure-local/deploy/deployment-install-os?view=azloc-2611#install-drivers-and-firmware)).

Check a node yourself after the stage:

```powershell
Get-NetAdapter -Physical | Select-Object Name, MacAddress, InterfaceDescription, DriverProvider, DriverVersion, DriverDate
Get-ChildItem C:\SBE
```

A `DriverProvider` of `Microsoft` on a port the SBE has no driver for is the expected outcome of rule 5. Install the OEM's driver for that port by the OEM's own steps.

## Running it

In a normal run the orchestrator calls the stage last, with `-Execute`. To run only this stage:

```powershell
# Plan: the toolkit reads the nodes and changes nothing
./Invoke-ZtpEnvironment.ps1 -InfrastructureFile ./infrastructure.yml -From Sbe
# Apply
./Invoke-ZtpEnvironment.ps1 -InfrastructureFile ./infrastructure.yml -From Sbe -Execute
# The stage script alone
./Invoke-ZtpSbeAndDrivers.ps1 -InfrastructureFile ./infrastructure.yml -HandoffPath ./ztp-handoff.json -WhatIf
./Invoke-ZtpSbeAndDrivers.ps1 -InfrastructureFile ./infrastructure.yml -HandoffPath ./ztp-handoff.json -Execute
```

`-Node` limits the call to some nodes. `-ReportDirectory` and `-EventLogPath` of the stage script set where the toolkit writes its reports and its own event feed (the defaults are the toolkit's). The orchestrator passes the file, the nodes and the handoff only. The handoff is optional for a plan, but a path you pass must exist, or the script stops with `Handoff file not found`.

## What it reports

| Where | What |
| --- | --- |
| Stage output object | `Route`, `Mode` (`Plan`, `Apply` or `None`), `Status` (`Planned`, `Applied` or `Skipped`), `Reason`, `Command`, `ExitCode`. `Planned` is the stage script run without `-Execute`, or with `-WhatIf`. |
| Run log and state file | The stage's evidence: `SBE side-loaded and network drivers installed through the toolkit, route <route>`, or `skipped: <reason>`. |
| Event file | One `SbeAndDrivers<Status>` event per node (`SbeAndDriversApplied`, `SbeAndDriversPlanned` or `SbeAndDriversSkipped`), besides the stage's own `StageStarted`, `StageCompleted` and `StageFailed` ([Every state the scripts write](../../runbook/monitoring.md#every-state-the-scripts-write)). |
| Handoff | `nodes[].sbeAndDrivers`: `route`, `status`, `reason`, `completedUtc`, `by` (`azurelocal-toolkit`). Written for each node of the run, and only when the handoff file exists. See [Handoff](../handoff.md#nodes-sbeanddrivers). |
| The toolkit's report | Per node and per port: what was copied, which driver was installed, which ports have none in the SBE. It is in the toolkit's report directory. |

The handoff records that the step ran, by which route and with what status. Which port got which driver is in the toolkit's report, not in the ZTP handoff.

## When it fails

- **The toolkit is not found.** The stage stops with exit code 2 and names the two files it needs. See [Toolkit dependency](../../prerequisites/toolkit.md).
- **A route was asked for but no usable package was loaded.** The toolkit reports `Blocked` with the reason (for example, set `hardware.sbe.bundle_path` to the folder with the OEM's SBE files), and its call ends non-zero.
- **The toolkit's call ends non-zero.** The stage throws `SBE and drivers: the toolkit's Invoke-AzureLocalOsConfiguration.ps1 (Sbe, Drivers; route <route>; <mode>) ended with exit code <n>. See its report and the output above.` The run stops there. The earlier stages are complete and the handoff is written. Fix the cause and resume with `-From Sbe`.
- **A port with no driver in the SBE** is not a failure ([rule 5](#which-network-drivers-are-installed)).
- **The package files are not on the share.** Fix `hardware.sbe.source_path` and the read account. The toolkit's pre-cluster verification also checks the package (SB-001 to SB-006).

## Why it exists

ZTP used to end at the Handoff and leave the SBE and the network drivers to OS configuration. The stage makes that step ZTP's last step, behind the `hardware.sbe` switches, so a ZTP-only user gets nodes that already have the SBE and the OEM network drivers. The toolkit's OS configuration `Sbe` step does the same check later, so running both is safe: it copies nothing the node already has.

See also: [The SBE package (prerequisites)](../../prerequisites/index.md#the-sbe-package), [Stage reference](index.md), [Architecture](../../concepts/architecture.md), [Infrastructure file reference](../environment-file.md).
