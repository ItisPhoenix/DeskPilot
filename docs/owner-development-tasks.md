# Owner-authorized development tasks

## Implemented local workflow
Run from the owner's own Windows console after exiting DeskPilot through its tray:

    & .\scripts\invoke-development-task.ps1 -Project Charlie -Task TestAndBuild

The same script supports Project DeskPilot and Task Test, Build or TestAndBuild. The script selects the known project, validates the package identity, displays the scripts and manifest/lockfile hashes, requires a local RUN confirmation, stops on failed commands, checks the inputs again between steps, and for Charlie verifies a fresh installer and prints its hash. It does not install either application, create a remote task endpoint, change policy, or start the tunnel.

## Security boundary and limitations
Managed mode rejects npm launchers whose runtime/script cannot be validated; that is intentional. Do not globally allow npm or downgrade unseen verdicts. Package-manager lifecycle scripts and dependencies can execute arbitrary code.
The local runner refuses to proceed when DeskPilot or tunnel-client is running. This is an operational prerequisite, not a proof of isolation or local human identity. It does not sandbox package scripts, pin all source/dependency bytes, or prevent an independently restarted tunnel during a child process. Review source and dependencies before authorizing execution.
Remote npm remains restricted. A genuinely unattended development service would require a separate owner-controlled execution environment, with its own authentication, isolation and policy; it must not be a bypass of DeskPilot's current managed terminal.

## Evidence
Static PowerShell parser check: 0 errors. Both registered project roots have package-lock.json. The actual local build/test run of this new script has not been performed. The previously completed local update and Charlie build are separate evidence.
No deployment, commit, push, or active-policy change performed for this script.
