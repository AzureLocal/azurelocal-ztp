# Toolkit dependency

ZTP is not fully standalone. Several parts of it call code that lives in the [azurelocal-toolkit](https://github.com/AzureLocal/azurelocal-toolkit), the repository that also owns the `infrastructure.yml` schema 5 and its templates. ZTP carries no copy of that code. This page says which parts ZTP calls, what happens without them, and how to supply a toolkit clone.

## Where ZTP looks for the toolkit

One place, decided by `Get-ZtpToolkitRoot` in `ZtpEnvironment.Common.ps1`:

1. `$env:AZL_TOOLKIT_ROOT`, when it is set. When it is set, ZTP looks **only** there.
2. Otherwise a clone **next to the ZTP repository**: a folder named `azurelocal-toolkit` in the same parent folder as the ZTP repository folder (`<parent>\azurelocal-ztp` and `<parent>\azurelocal-toolkit`).

A "toolkit clone" is a plain checkout of the repository. ZTP reads files from it by path; nothing is installed, and no part of it is copied into ZTP's work directory.

## How to supply it

On a management host, clone it beside ZTP, or clone it anywhere and point the variable at it:

```powershell
# Beside the ZTP repository (found with no setting)
git clone https://github.com/AzureLocal/azurelocal-toolkit ../azurelocal-toolkit

# Anywhere else: set the variable in the session that runs ZTP
$env:AZL_TOOLKIT_ROOT = 'C:\tools\azurelocal-toolkit'
```

`AZL_TOOLKIT_ROOT` is the toolkit's root folder, the one that holds `scripts` and `config`. Set it in the session before you start the run, or in the pipeline's environment for the job. In a [pipeline](../runbook/pipelines.md), check the toolkit out on the runner as a second repository and set `AZL_TOOLKIT_ROOT` to its path. The infrastructure file does not name the toolkit.

Check what ZTP will find:

```powershell
$root = if ($env:AZL_TOOLKIT_ROOT) { $env:AZL_TOOLKIT_ROOT } else { Join-Path (Split-Path (Resolve-Path ./).Path -Parent) 'azurelocal-toolkit' }
'scripts/common/secrets/AzlSecret.psm1',
'scripts/common/infrastructure/AzlInfrastructure.psm1',
'scripts/common/redfish/AzlRedfishCore.psm1',
'scripts/common/infrastructure/AzlInfrastructureEdit.psm1',
'scripts/common/node-configuration/AzlNodeConfiguration.psm1',
'scripts/deploy/04-cluster-deployment/phase-03-os-configuration/Invoke-AzureLocalOsConfiguration.ps1' |
    ForEach-Object { '{0,-6} {1}' -f (Test-Path (Join-Path $root $_)), $_ }
```

Run it from the ZTP repository root; the fallback line assumes the repository folder sits beside the toolkit folder.

## What ZTP calls, and what happens without it

| Toolkit part (path in the toolkit) | Used by | When | Without the toolkit |
| --- | --- | --- | --- |
| **Secret resolver**, `scripts/common/secrets/AzlSecret.psm1` (`keyvault://`, `env://`, `file://`, `command://`) | `Invoke-ZtpEnvironment.ps1`: the BMC login (`hardware.bmc.username`, `.password`) and the maintenance password (`provisioning.simplified.maintenance_password`) | With `-Execute`. A plan reads no secret and does not need it. | The run stops with exit code 2: `The toolkit's secret resolver (scripts/common/secrets/AzlSecret.psm1) isn't found under <path>`. |
| **Redfish core**, `scripts/common/redfish/AzlRedfishCore.psm1` (`Resolve-AzlBmcCredential`, which loads the secret resolver) | The BMC tools: `Get-ZtpBmcJob.ps1`, `Get-ZtpBootSetting.ps1`, `Reset-ZtpBmc.ps1`, `Reset-ZtpBootSequence.ps1` | When the BMC login comes from the file's secret references. | Exit code 2 with a message to clone the toolkit, set `AZL_TOOLKIT_ROOT`, **or pass `-Credential`**. With `-Credential` the tool needs no toolkit. |
| **Handoff conversion**, `scripts/common/infrastructure/AzlInfrastructureEdit.psm1` | `Convert-ZtpHandoffToClusterInputs.ps1` | Only with `-InfrastructureFile`, to write `nodes[].arc_machine_name` and `deployment.solution_version` into the file | Without `-InfrastructureFile` the script prints the patch and needs no toolkit. With it, the script stops: `The toolkit's AzlInfrastructureEdit.psm1 ... isn't found`. |
| **The Sbe stage**, `scripts/common/node-configuration/AzlNodeConfiguration.psm1` (`Resolve-AzlSbeDeliveryRoute`) and `scripts/deploy/04-cluster-deployment/phase-03-os-configuration/Invoke-AzureLocalOsConfiguration.ps1` | `Invoke-ZtpSbeAndDrivers.ps1`, the last stage ([Sbe stage](../reference/stages/sbe-and-drivers.md)) | Every run that reaches the stage, plan or execute | The stage stops with exit code 2 and names both files. Everything before it is unaffected. Run the earlier stages and skip this one only by stopping before `Sbe`. |
| **Infrastructure validator**, `scripts/common/infrastructure/AzlInfrastructure.psm1` (`Test-AzlInfrastructure`) | `Invoke-ZtpEnvironment.ps1` and every script that reads the file | Always, when found | Optional. ZTP's own built-in checks run instead (the check names its validator as `built-in`), and the toolkit's rule IDs are not reported. |
| **Templates and schema**, `config/variables/examples/infrastructure.ztp.example.yml` and `infrastructure.example.yml`, `config/variables/schema/` | You, to start the infrastructure file | Before the first run | ZTP reads only a schema 5 file. A file in any other layout stops the run with exit code 2 and points at the toolkit's example. |

Scripts that read the infrastructure file but take no secret and call no toolkit code (for example `Test-ZtpArcMachines.ps1`) run without the toolkit.

## What this means

- **To plan a run** you need the file and, to get the toolkit's validator, the clone. A plan works without it, with ZTP's own checks.
- **To execute a run** you need a toolkit clone, for the secret resolver at the start and the Sbe stage at the end.
- **To run ZTP without a toolkit clone** you can only plan, run the BMC tools with `-Credential`, and run `Convert-ZtpHandoffToClusterInputs.ps1` without `-InfrastructureFile`. `Invoke-ZtpEnvironment.ps1 -Execute` has no other way to read a secret reference, and the Sbe stage has no other way to run. Keep a toolkit clone beside ZTP.
- **The toolkit publishes no release tag**, so there is no minimum number. The minimum for the Sbe stage is a feature: a toolkit whose `AzlNodeConfiguration.psm1` exports `Resolve-AzlSbeDeliveryRoute`, whose `Invoke-AzureLocalOsConfiguration.ps1` takes `-Step Sbe,Drivers`, and in which `hardware.sbe.delivery` defaults to `winrm_copy` when a package is configured. Use a current checkout of the toolkit's `main` branch.

See also: [Prerequisites](index.md#operator-host), [Infrastructure file reference](../reference/environment-file.md#secrets), [Orchestrator reference](../reference/orchestrator.md).
