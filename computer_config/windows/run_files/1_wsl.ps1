param([switch]$Apply)

# Defaults to dry-run (no changes). Pass -Apply to execute.

$scriptPath_init = split-path -parent $MyInvocation.MyCommand.Definition
. "$(Join-Path -Path $scriptPath_init -ChildPath "..\general\defaults.ps1")"
# Source shared INI parser helper (DRY — replaces duplicate inline parsers)
. "$(Join-Path -Path $scriptPath_init -ChildPath "..\general\wsl\helpers\ini-parser.ps1")"

# Resolve template/current .wslconfig paths locally so this script also works
# when run standalone (previously these leaked in from main_init.ps1 scope).
$templatePath = Join-Path (Join-Path $scriptPath_init "..\general\wsl\config") ".wslconfig"
$wslconfigPath = Join-Path $env:USERPROFILE ".wslconfig"

# --- Live WSL status detection (no admin required) ---
function Test-WslInstalled {
    try {
        $status = wsl --status 2>&1
        return ($LASTEXITCODE -eq 0)
    } catch {
        return $false
    }
}

function Get-WslDefaultVersion {
    try {
        $lines = wsl --status 2>&1
        foreach ($line in $lines) {
            if ($line -match 'Default version:\s*(\d+)') { return [int]$matches[1] }
        }
    } catch {}
    return 0 # unknown
}

$wsl_installed = Test-WslInstalled
$wsl_has_distros = $false
$wsl_default_v2 = $false
$wsl_version_unknown = $true

if ($wsl_installed) {
    $distros = wsl -l --quiet 2>$null
    $wsl_has_distros = (-not [string]::IsNullOrWhiteSpace($distros))
    $ver = Get-WslDefaultVersion
    if ($ver -gt 0) {
        $wsl_default_v2 = ($ver -eq 2)
        $wsl_version_unknown = $false
    }
}

# --- Intent Summary (printed after detection, before admin check) ---
Write-Host "`n[1_wsl] Actions:" -ForegroundColor Cyan

Write-Host "    WSL status:" -ForegroundColor Cyan
if ($wsl_installed) {
    if ($wsl_has_distros) {
        Write-Host "      - $((wsl -l --quiet 2>$null) -join ', ')" -ForegroundColor Green
        Write-Host "        [WSL installed and registered]" -ForegroundColor DarkGray
    } else {
        Write-Host "        [NOT installed or no distros registered — needs install]" -ForegroundColor Yellow
        $pending++
    }
} else {
    Write-Host "        [NOT installed]" -ForegroundColor Red
    $pending++
}

Write-Host "`n    Actions:" -ForegroundColor Cyan
$pending = 0
$done = 0

# 1. Update WSL
Write-Host "      - Update WSL to latest version" -ForegroundColor White
$pending++

if ($wsl_installed) {
    if ($wsl_version_unknown) {
        Write-Host "        [version unknown — will check]" -ForegroundColor Yellow
    } elseif ($wsl_default_v2) {
        Write-Host "        [WSL v2 is already the default version — nothing to do]" -ForegroundColor DarkGray
        $done++
    } else {
        Write-Host "      - Set WSL v2 as default version" -ForegroundColor White
        $pending++
    }
}

# 4. Deploy/update .wslconfig
if (Test-Path $templatePath) {
    if (Test-Path $wslconfigPath) {
        Write-Host "      - Compare/update .wslconfig (memory, swap, CPU, networking)" -ForegroundColor White
        $pending++
    } else {
        Write-Host "      - Deploy new .wslconfig from template" -ForegroundColor White
        $pending++
    }
}

# 5. Check for user override config
$userOverridePath = Join-Path $env:USERPROFILE '.config\wsl\wsl.config.user.json'
if (Test-Path $userOverridePath) {
    Write-Host "      - Apply user override config from \$userOverridePath" -ForegroundColor Green
    Write-Host "        [found — will apply]" -ForegroundColor DarkGray
} else {
    Write-Host "      - Check for user override config (not found)" -ForegroundColor DarkGray
    Write-Host "        [none configured]" -ForegroundColor DarkGray
}

Write-Host "`n  Total pending actions: $($pending) of $($pending + $done)" -ForegroundColor Yellow

# Exit early unless -Apply is passed
if (-not $Apply.IsPresent) {
    Write-Host "`n  [DRY RUN] Would skip all above actions." -ForegroundColor Magenta
    exit 0
}

# --- Admin check (only needed when not in dry-run mode) ---
if (-not $is_admin_context) {
    Ensure-Admin -ScriptPath "$($scriptPath_init)\$($MyInvocation.MyCommand.Name)"
    exit
}

# --- WSL feature detection and install (idempotent) ---

if (-not (Test-WslInstalled)) {
    Write-Host "WSL is not installed. Install it via the Microsoft Store or run: wsl --install"
    Write-Host "https://aka.ms/wslstorepage"
    if ([Environment]::UserInteractive) { pause }
} else {
    Write-Host "WSL is already installed."

    # Check if any distro is registered
    $distros = (wsl -l --quiet 2>$null)
    if (-not $distros) {
        Write-Host "No WSL distributions found. Run: wsl --install"
        if ([Environment]::UserInteractive) { pause }
    } else {
        Write-Host ("Found WSL distros: {0}" -f ($distros -join ", "))
        Write-Host "WSL is ready to use."
    }
}

Write-Host "Ensuring latest WSL version..."
$wslUpdateError = $false
if (-not $Apply.IsPresent) {
    Write-Host "  [DRY RUN] Would run: wsl --update" -ForegroundColor Magenta
} else {
    wsl --update
    if (-not $?) {
        Write-Warning "Failed to update WSL — this may be normal on fresh installs."
        $wslUpdateError = $true
    }
}

# --- Ensure WSLv2 is default (idempotent) ---
Write-Host "Ensuring WSL v2 is the default..."
if (-not $wslUpdateError) {
    try {
        $statusLines = wsl --status 2>&1
        $versionLine = $statusLines | Where-Object { $_ -match "Default version:" }
        if ($versionLine) {
            $currentVersion = [int]::Parse(($versionLine -split ':')[1].Trim())
            Write-Host ("Current WSL default version: {0}" -f $currentVersion)
            if ($currentVersion -lt 2) {
                wsl --set-default-version 2
                Write-Host "Set default version to WSL v2."
            } else {
                Write-Host "WSL v2 is already the default."
            }
        }
    } catch {
        Write-Warning "Could not determine WSL version. Manually ensure v2: wsl --set-default-version 2"
    }
}

# --- Deploy .wslconfig with proper key-level merge (using shared INI parser) ---
if (-not $Apply.IsPresent) {
    if ((Test-Path $templatePath)) {
        Write-Host "[DRY RUN] Would deploy/update: `$wslconfigPath from template `$templatePath" -ForegroundColor Magenta
    } else {
        Write-Host "[DRY RUN] Template not found at: `$templatePath — .wslconfig would not be deployed." -ForegroundColor Magenta
    }
} else {
    if (Test-Path $templatePath) {
        # Parse both files into structured data
        $currentData = Parse-IniFile -FilePath $wslconfigPath -AllowMissing $true
        $templateData = Parse-IniFile -FilePath $templatePath -AllowMissing $false

        # Determine sections to merge from template
        $sectionsToMerge = [System.Collections.Generic.List[string]]::new()
        foreach ($section in $templateData.Keys) {
            if ($section -ne '__global__' -and $templateData[$section].PSObject.Properties.Count -gt 0) {
                [void]$sectionsToMerge.Add($section)
            }
        }

        if (-not (Test-Path $wslconfigPath)) {
            Write-Host "Creating .wslconfig from template..." -ForegroundColor Green
            Copy-Item -Path $templatePath -Destination $wslconfigPath
        } elseif ($sectionsToMerge.Count -gt 0) {
            Write-Host "Merging .wslconfig (key-level comparison)..." -ForegroundColor Cyan
            $merged = Merge-IniFile `
                -TemplatePath $templatePath `
                -TemplateData $templateData `
                -CurrentData $currentData `
                -SectionsToMerge $sectionsToMerge `
                -OutputPath $wslconfigPath `
                -DryRun:(-not $Apply.IsPresent)

            if (-not $merged) {
                Write-Host "  User opted out of auto-config — skipping .wslconfig updates." -ForegroundColor Yellow
            } else {
                Write-Host ".wslconfig merged successfully." -ForegroundColor Green
            }
        } else {
            Write-Host ".wslconfig is up to date (no mergeable sections found in template)." -ForegroundColor Gray
        }
    } else {
        Write-Warning ".wslconfig template not found at: $templatePath"
    }
}

# --- Check for user override config ---
$userOverridePath = Join-Path $env:USERPROFILE '.config\wsl\wsl.config.user.json'
if (Test-Path $userOverridePath) {
    Write-Host "`n[OVERRIDE] Found user override at $userOverridePath" -ForegroundColor Cyan
    try {
        $override = Get-Content $userOverridePath | ConvertFrom-Json
        if ($override.PSObject.Properties.Name -contains 'wsl2') {
            Write-Host "  wsl2 overrides found — NOT yet auto-merged (feature not implemented). Please merge into $wslconfigPath manually." -ForegroundColor Yellow
        }
    } catch {
        Write-Warning "Failed to parse user override: $_"
    }
} else {
    Write-Host "[OVERRIDE] No user override config found at $userOverridePath (optional)" -ForegroundColor DarkGray
}