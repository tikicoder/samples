$scriptPath_init_general = split-path -parent $MyInvocation.MyCommand.Definition
. "$(Join-Path -Path $scriptPath_init_general -ChildPath "..\..\..\general\defaults.ps1")"

$general_defaults.main_distro = "Ubuntu"

# --- kind resource defaults (override pattern mirrors defaults.json wsl_auto) ---
# The Windows host layer detects these; the bash layer (run_files/1_init.sh)
# reads the generated ~/.local/config/kind-config.env and bakes the values into
# the kind cluster config at create time. Override per-machine by editing the
# wsl_auto.kind block in windows/general/defaults.json.
if (-not $general_defaults.wsl_auto) { $general_defaults.wsl_auto = @{} }
if (-not $general_defaults.wsl_auto.kind) {
    $general_defaults.wsl_auto.kind = @{
        memory_gb               = "auto_75_percent" # RAM reserved for the kind cluster
        cpu_cores               = "auto_all_but_one" # CPUs reserved for the kind cluster
        kubelet_resource_margin = $true
    }
}