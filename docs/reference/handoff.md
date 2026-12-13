# Handoff schema

The handoff is the file ZTP leaves for the next tool: `ztp-handoff.json`, written by `New-ZtpHandoff.ps1` in the Handoff stage, then extended by the last stage (Sbe). A second file, the cluster inputs, is derived from it by `Convert-ZtpHandoffToClusterInputs.ps1`. Both are in `<media_path>\ztp-state\` on a pipeline runner ([Running from a pipeline](../runbook/pipelines.md)).

## Handoff format

`New-ZtpHandoff.ps1` requires every machine to be ready to cluster. It writes the handoff JSON, schema version 2. It holds only what Azure generated during ZTP, never a value the infrastructure file already holds:

```json
{
  "schemaVersion": 2,
  "generatedUtc": "2026-11-07T12:00:00.0000000Z",
  "tool": "azurelocal-ztp",
  "subscriptionId": "00000000-0000-0000-0000-000000000000",
  "resourceGroup": "rg-iic-azl-01",
  "site": { "resourceId": "/subscriptions/.../providers/Microsoft.Edge/sites/iic-site-01", "name": "iic-site-01" },
  "solution": { "vsrVersion": "12.2611.1004.9" },
  "nodes": [ {
    "name": "node-01", "serial": "IICSN0001",
    "edgeMachineName": "node-01", "edgeMachineId": "/subscriptions/.../edgeMachines/node-01",
    "arcMachineName": "node-01", "arcMachineResourceId": "/subscriptions/.../Microsoft.HybridCompute/machines/node-01",
    "arcMachineResourceGroup": "rg-iic-azl-01", "ready": true,
    "managementAddressVerified": true, "managementAddressReason": null,
    "biosRestored": { "Slot2": "Enabled" },
    "virtualMedia": { "checked": true, "unmounted": true, "state": "Unmounted", "image": null },
    "sbeAndDrivers": { "route": "winrm_copy", "status": "Applied", "reason": "", "completedUtc": "2026-11-07T14:30:00.0000000Z", "by": "azurelocal-toolkit" }
  } ]
}
```

| Key | Contents |
| --- | --- |
| `schemaVersion`, `generatedUtc`, `tool` | `2`, the time the file was written, `azurelocal-ztp` |
| `subscriptionId`, `resourceGroup` | Where the edge machines are |
| `site` | `resourceId`, `name` |
| `solution.vsrVersion` | The solution build the machines actually installed. The infrastructure file may say `latest`. |
| `nodes[]` | `name`, `serial`, `edgeMachineName`, `edgeMachineId`, `arcMachineName`, `arcMachineResourceId`, `arcMachineResourceGroup`, `ready` |
| `nodes[].managementAddressVerified` | From the Network stage: `true` when the port with the management MAC carries the infrastructure file's address |
| `nodes[].managementAddressReason` | `null` when verified. Otherwise a plain-language reason naming the mode, the management port, its MAC, what it has and what the file expects, for example `Mode B (Static with DHCP): the management port Port1 (MAC 00:00:5e:00:53:aa) has DHCP 192.0.2.116 after the install; expected static 192.0.2.11; OS configuration sets it by MAC.`, or `no Network stage result for this node`. |
| `nodes[].biosRestored` | The attributes Restore set back, attribute to value. `{}` when none. |
| `nodes[].managementMode` | `mode` (`A` Reserved, `B` Static with DHCP, `C` Static without management DHCP, or `null`), `name`, `ipAssignment`. See [Management address modes](../prerequisites/index.md#management-address-modes). |
| `nodes[].virtualMedia` | Handoff stage, with the BMC login and `-Execute`: `checked`, `unmounted`, `state` (`Unmounted`, `StillMounted`, `Unknown` or `NotChecked`) and `image`. See [below](#nodes-virtualmedia). |
| `nodes[].sbeAndDrivers` | Added by the last stage (Sbe) after the handoff is written. See [below](#nodes-sbeanddrivers). |
| `nodes[].networkAdapters[]` | Every port as Azure reports it after the install: `name`, `macAddress`, `description`, `roles`, `fileName`, `isManagement`, `ipAssignment`, `ipAddress`, `prefix`, `subnetMask`, `gateway`, `expected`. |

Schema 1 also had `sbe`, `bootstrap`, `timestamps`, `connectivity` and a top-level `arcMachineResourceGroup`. Schema 2 drops them. The maintenance ISO's version, URL and SHA-256 are in the Resolve stage's evidence: the state file's `stages.Resolve.data` and the `StageCompleted` event, for example `maintenance ISO 10.2610.0.3061 (GA), SHA256 ..., from <url>`. Times are in the event log (`StageStarted` and `StageCompleted` per stage) and the state file (`stages.<name>.completed`).

A node whose management address isn't verified doesn't stop the handoff. `New-ZtpHandoff.ps1` warns `Management address not verified on: <node> (<reason>). OS configuration must fix it before Validate.`

`Convert-ZtpHandoffToClusterInputs.ps1` reads schema 2 and schema 1 and turns the handoff into the two values the cluster deployment reads from `infrastructure.yml`, `nodes[].arc_machine_name` and `deployment.solution_version`:

```yaml
nodes:
  - name: node-01
    arc_machine_name: node-01
  - name: node-02
    arc_machine_name: node-02
deployment:
  solution_version: 12.2611.1004.9
```

Without `-InfrastructureFile` it prints this patch only. With `-InfrastructureFile ./infrastructure.yml` it writes the values into the file through the toolkit's `AzlInfrastructureEdit` module (`$env:AZL_TOOLKIT_ROOT`, else a clone next to this repository): only those values change, comments and order stay, the file is swapped in through a temporary file in the same folder (a failed write leaves it as it was), no backup is left beside it unless you pass `-BackupDirectory <folder>` (then the previous file is copied there as `infrastructure.yml.<time>.bak`), a file without a `deployment` block gets one, and nothing is written when a node of the handoff is not in the file (`-WhatIf` previews). The ARM deployment plan then reads `nodes[].arc_machine_name` from the file.

The Arc machine names are the ones Azure reports on the edge machine after Ready. On the live runs the service named them `<device-id>-1`, not after the host; see [Arc machine names](../troubleshooting/index.md#arc-machine-names). `-Only` takes `nodes` and `deployment`. A schema 1 handoff's `sbe` block is ignored. The handoff holds Azure resource IDs; keep it out of source control.

### `nodes[].virtualMedia`

The last thing the Handoff stage does to a node's BMC: with the BMC login and `-Execute`, it ejects the USB-stick virtual media (`Mount-ZtpVirtualUsb.ps1 -Action Eject`), reads the slot back and records it here, and appends a `MediaUnmounted` or `MediaStillMounted` event.

| Field | Contents |
| --- | --- |
| `checked` | `true` when the BMC was asked, `false` without the BMC login |
| `unmounted` | `true` or `false` when checked, otherwise `null` |
| `state` | `Unmounted`, `StillMounted`, `Unknown` (the BMC gave no answer for the node) or `NotChecked` |
| `image` | The image still mounted, for `StillMounted`; otherwise `null` |

A failure here never loses the handoff; it is recorded and warned about.

### `nodes[].sbeAndDrivers`

The last stage, [SBE and network drivers](stages/sbe-and-drivers.md), records that its step ran for the node. The stage rewrites the handoff file after the toolkit call, so the field is absent in a handoff the stage has not touched (for example one written by a run that stopped before `Sbe`), and absent for a node that was not in the run.

| Field | Contents |
| --- | --- |
| `route` | `winrm_copy` or `node_pull`; empty when the stage was skipped |
| `status` | `Applied` (the toolkit ran in Apply mode), `Planned` (Plan mode: the stage script run without `-Execute`, or with `-WhatIf`) or `Skipped` |
| `reason` | Empty unless `Skipped`; then why (for example, `hardware.sbe.delivery is 'skip': no SBE side-load and no drivers from it.`) |
| `completedUtc` | When the stage recorded it, ISO 8601 UTC |
| `by` | `azurelocal-toolkit` |

One value per run: every node of the run gets the same `route`, `status` and `reason`. It says the step ran, not which port got which driver; that is in the toolkit's report (`Info` for a port with no driver in the SBE). The same data is in the `SbeAndDrivers<Status>` event. The schema stays 2: the fields after `biosRestored` are additive, and a reader of the earlier fields (`Convert-ZtpHandoffToClusterInputs.ps1`, the toolkit's `Read-AzlHandoff`) reads it unchanged.
