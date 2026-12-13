# The SBE and network driver stage

This page is the design of ZTP's last stage, **Sbe**. ZTP carries no SBE or driver code of its own: the stage calls the azurelocal-toolkit. ZTP adds the variables it reads, the up-front package check, the call and the events, and states the toolkit it needs.

## What the stage does

ZTP ends at the Handoff, with every machine Provisioned in Azure and Arc-connected. The last stage then runs the toolkit's OS configuration entry point for two steps only, `Sbe` and `Drivers`:

```text
Invoke-AzureLocalOsConfiguration.ps1 -InfrastructureFile <file> -HandoffPath <handoff> -Step Sbe,Drivers -Mode Plan|Apply
```

`Invoke-ZtpSbeAndDrivers.ps1` makes the call. It runs in `Plan` mode without `-Execute` (and with `-WhatIf`), and in `Apply` mode with `-Execute`. The SBE side-load is not an off-by-default option. It happens in two places, both from the toolkit: this stage, and the SBE step of OS configuration. The toolkit checks each node first and copies the package only when it is missing, so the second place finds the package already there and copies nothing.

## The variables

Nothing is hardcoded. The stage reads `hardware.sbe` of the infrastructure file through the toolkit's own helper, `Resolve-AzlSbeDeliveryRoute`:

| Key | Meaning |
| --- | --- |
| `hardware.sbe.source_path` (or `bundle_path`) | The share or folder that holds the three files as the vendor delivers them. You download it before you start. |
| `hardware.sbe.requirement` | `required`, or `not_applicable` with `not_applicable_reason`. |
| `hardware.sbe.delivery` | The route: `winrm_copy` (the default when a package path is set; the toolkit copies over WinRM, TCP 5985, from the host that runs it), `node_pull` (each node downloads from `hardware.sbe.node_pull_url`), or `skip` / `none` (an explicit opt-out; the stage ends as Skipped). |
| `hardware.sbe.source_username`, `source_password`, `package_sha256`, `package_size_bytes` | The read account (a secret reference) and optional pins. |

## The package check

The package is checked up front, on the node first. The toolkit's Plan reads each node and reports whether the right SBE is already in `C:\SBE`. The side-load happens only if the package is missing. A route that asks for the side-load while no usable package was loaded is reported as Blocked, with the reason (for example, set `hardware.sbe.bundle_path` to the folder), and the toolkit's call ends non-zero, which stops the stage with that message. A route of `skip` or `none`, no package path, or `requirement: not_applicable` makes the stage end as Skipped, with the reason in the stage evidence.

## Which network drivers are installed

One rule, read from the toolkit's node payload and its Drivers step:

1. **Read each node's ports.** From the node itself: every adapter's PnP device ID, `PCI\VEN_xxxx&DEV_xxxx`. The handoff names the ports (MAC, name); no hardware discovery run is needed.
2. **Read what the SBE carries.** The toolkit opens the SBE zip and reads the `.inf` files under the OEM's driver folders (`driverPaths` of the toolkit's `config/oem/<vendor>.json`, for example the network folder of the Dell package), collecting the PCI IDs and `DriverVer` of each.
3. **Match, and install only matches.** A port is matched to a driver when the driver's INF lists the port's PCI ID. The highest driver version wins. A port whose driver is already the same version, or newer than the SBE's, is left alone.
4. **A port with no driver in the SBE is reported, not failed.** The toolkit records an `Info` item, "none in the SBE for <PCI ID>; the inbox driver stays", and the node continues. ZTP shows it in the stage output and does not fail the node.
5. **A restart may be needed.** The toolkit restarts the node once, at the end of its apply, when `pnputil` asks for it (exit code 3010).

ZTP holds no copy of any of this. The rule lives in the toolkit (`AzlNodePayload.psm1`, `AzlNodeConfiguration.psm1`).

## What you supply, and what ZTP supplies

You supply the minimum: the SBE package on a share (`hardware.sbe.source_path`) and the OEM (`hardware.vendor`, which picks the toolkit's OEM definition). Everything else comes from the node, the handoff and the toolkit. The delivery route is `hardware.sbe.delivery`: `winrm_copy` by default, `node_pull` selectable.

## Events

The toolkit writes its own OS configuration event feed (`-EventLogPath`, default the toolkit's), which Sonar reads. ZTP records the stage in its state file and in the run log with the route and the result (`Planned`, `Applied` or `Skipped`). A non-zero exit code of the toolkit stops the stage, with the toolkit's report named in the message.

## The dependency, and its minimum

The last stage needs an azurelocal-toolkit clone: `AZL_TOOLKIT_ROOT`, or a clone next to this repository. Without it the stage stops with exit code 2 and names the two files it needs. The toolkit publishes no release tag, so the minimum is a feature, not a number: a toolkit whose `scripts/common/node-configuration/AzlNodeConfiguration.psm1` exports `Resolve-AzlSbeDeliveryRoute`, whose `scripts/deploy/04-cluster-deployment/phase-03-os-configuration/Invoke-AzureLocalOsConfiguration.ps1` takes `-Step Sbe,Drivers`, and in which `hardware.sbe.delivery` defaults to `winrm_copy`. The toolkit's own change log records the default under its Unreleased section.

## Standalone

This replaces the earlier direction that ZTP carries its own SBE and driver code. ZTP does not carry a copy of the toolkit's code (owner rule). The stage is the one place ZTP needs the toolkit for something it runs; the file check, the secret resolver and the toolkit's validator already used it. A run with `delivery: skip` or no package path needs the toolkit's validator and resolver only.

See also: [The SBE package](prerequisites.md#the-sbe-package), [Architecture](architecture.md), [Infrastructure file reference](environment-file.md).
