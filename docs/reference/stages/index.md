# Stage reference

ZTP runs twelve stages, in this order. Each row gives the script behind the stage, what it needs and where its full description is. A stage starts only when the gate before it passes; resume a stopped run with `-From <stage>` ([Resume a stopped run](../../runbook/operator-guide.md#resume-a-stopped-run)).

| # | Stage | Script | Reference |
| --- | --- | --- | --- |
| 1 | Resolve | `Get-ZtpBootstrapIso.ps1` | [Bootstrap media](../../concepts/bootstrap-media.md) |
| 2 | Media | `New-ZtpVirtualUsbImage.ps1` | [Virtual USB and vouchers](../../concepts/virtual-usb-and-vouchers.md) |
| 3 | Boot | `Start-MaintenanceBoot.ps1` (`Set-ZtpBios.ps1`, `Publish-MaintenanceIso.ps1`, `Mount-ZtpVirtualUsb.ps1`) | [Virtual USB and vouchers](../../concepts/virtual-usb-and-vouchers.md); the [BMC to share check](../../prerequisites/bmc-to-share-check.md) before it |
| 4 | Bootstrap | `Wait-ZtpBootstrapComplete.ps1` | [The bootstrap watch](../orchestrator.md#the-bootstrap-watch) |
| 5 | Vouchers | `Wait-ZtpVoucher.ps1`, then `Publish-MaintenanceIso.ps1 -Remove` | [Virtual USB and vouchers](../../concepts/virtual-usb-and-vouchers.md) |
| 6 | Device | `Set-ZtpDeviceConfiguration.ps1` | [The Device stage](../environment-file.md#the-device-stage), [Appendix B](../../appendix/configurator-app-api.md) |
| 7 | Azure | `Invoke-ZtpAzureProvisioning.ps1` (Prereqs, Validate, Plan, Execute) | [Azure provisioning from vouchers](../../concepts/azure-provisioning.md) |
| 8 | Ready | `Invoke-ZtpAzureProvisioning.ps1 -Stage Watch`, `Test-ProvisionedMachines.ps1` | [Ready in detail](../../runbook/monitoring.md#ready-in-detail) |
| 9 | Network | `Set-ZtpManagementAddress.ps1` | [The Network stage](../environment-file.md#the-network-stage) |
| 10 | Restore | `Restore-ZtpBios.ps1` | [The Restore stage](../environment-file.md#the-restore-stage) |
| 11 | Handoff | `New-ZtpHandoff.ps1`, `Convert-ZtpHandoffToClusterInputs.ps1` | [Handoff schema](../handoff.md) |
| 12 | Sbe | `Invoke-ZtpSbeAndDrivers.ps1` | [SBE and network drivers](sbe-and-drivers.md) |

The gate after each stage, and what each stage does, are in [Design and architecture](../../concepts/architecture.md#stages-and-gates). The scripts, the stage controls, the state file and the events are in the [Orchestrator reference](../orchestrator.md). Every call a stage makes to Azure, a BMC or the maintenance environment is in [Appendix A: API reference](../../appendix/api-reference.md#which-stage-makes-which-call).

Every stage script's parameters are in the [Script parameter reference](../script-parameters.md); each script also runs on its own (a plan unless it gets `-Execute`), for example to repeat one stage or to use one outside a full run.

Only the Sbe stage has a page of its own so far. The other stages are described in the pages linked above.
