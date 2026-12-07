# ============================================================
# Shared INI Parser for .wslconfig and wsl.conf
# DRY helper — use in place of duplicated inline parsers.
# Both .wslconfig (Windows) and wsl.conf (WSL /etc/) use the same INI format.
# ============================================================

# --- Parse INI-style file into structured hashtable ---
function Parse-IniFile {
    param(
        [string]$FilePath,
        [bool]$AllowMissing = $false
    )

    if (-not (Test-Path $FilePath) -and $AllowMissing) { return @{} }
    if (-not (Test-Path $FilePath)) { return $null }

    $content = Get-Content $FilePath -ErrorAction SilentlyContinue
    if (-not $content) { return @{} }

    $result = @{}
    $currentSection = ""

    foreach ($line in $content) {
        $trimmed = $line.Trim()

        # Skip empty lines and pure comments
        if ([string]::IsNullOrWhiteSpace($trimmed) -or $trimmed.StartsWith('#')) { continue }

        # Detect section header [section]
        if ($trimmed -match '^\[(.+)\]$') {
            $currentSection = $matches[1]
            if (-not $result.ContainsKey($currentSection)) {
                $result[$currentSection] = @{}
            }
            continue
        }

        # Parse key=value (handles both "=" and ":" separators)
        if ($trimmed -match '^\s*(\S+)\s*[=:]\s*(.+)\s*$') {
            $key = $matches[1].Trim()
            $value = $matches[2].Trim()

            if (-not [string]::IsNullOrWhiteSpace($currentSection)) {
                if (-not $result.ContainsKey($currentSection)) {
                    $result[$currentSection] = @{}
                }
                # Preserve case-insensitive key lookup but store original casing
                $existingKeys = $result[$currentSection].PSObject.Properties.Name
                if ($existingKeys -contains $key) {
                    $result[$currentSection][$key] = $value  # Update existing
                } else {
                    $result[$currentSection].Add($key, $value)
                }
            } else {
                # Global key (no section)
                if (-not $result.ContainsKey('__global__')) { $result['__global__'] = @{} }
                $result['__global__'][$key] = $value
            }
        }
    }

    return $result
}

# --- Write INI file from template, preserving comments + applying key-level merge ---
function Merge-IniFile {
    param(
        [string]$TemplatePath,
        [hashtable]$TemplateData,
        [hashtable]$CurrentData,
        [string[]]$SectionsToMerge = @('wsl2'),
        [switch]$DryRun = $false,
        [string]$OutputPath = "",       # For .wslconfig: write to disk; for wsl.conf: returns string
        [bool]$IsWslConf = $false       # true when merging into WSL distro (/etc/wsl.conf)
    )

    $templateLines = Get-Content $TemplatePath -ErrorAction SilentlyContinue
    if (-not $templateLines) { throw "Template file not found at: $TemplatePath" }

    # Parse which keys the template actually has per section
    $templateKeysBySection = @{}
    foreach ($sectionName in $SectionsToMerge) {
        if (-not $TemplateData.ContainsKey($sectionName)) { continue }
        $keys = New-Object System.Collections.ArrayList
        foreach ($k in $TemplateData[$sectionName].PSObject.Properties.Name) {
            [void]$keys.Add($k)
        }
        $templateKeysBySection[$sectionName] = $keys
    }

    # Rebuild the file section by section
    $outputLines = New-Object System.Collections.ArrayList
    $currentOutputSection = ""
    $inSectionToMerge = @{}
    $skipKeySection   = @{}   # per-item skips: { 'section' = @{ 'key' = $true } }
    $skipSectionNames = @()    # accumulated section names to skip

    foreach ($line in $templateLines) {
        $trimmed = $line.Trim()

        # Check for user opt-out marker. NOTE: only match lines where the marker
        # is the entire comment (no leading text) — an earlier looser pattern
        # false-positived on documentation comments like
        # "#   # AUTO_CONFIG=MANUAL  → skip entire file".
        if ($trimmed -imatch '^#+\s*AUTO_CONFIG\s*=\s*(MANUAL|OFF|DISABLED)\s*$') {
            Write-Host "  ⏭ Skipping INI config (user opted out via marker)" -ForegroundColor Yellow
            return $false
        }

        # --- Section header: record it and check skip list ---
        if ($trimmed -match '^\[(.+)\]$') {
            $currentOutputSection = $matches[1]
            $inSectionToMerge[$currentOutputSection] = $templateKeysBySection.ContainsKey($currentOutputSection)

            # If this section was previously marked for skip, disable it regardless of marker position
            if ($currentOutputSection -iin $skipSectionNames) {
                $inSectionToMerge[$currentOutputSection] = $false
            }

            [void]$outputLines.Add("[$currentOutputSection]")
            continue
        }

        # Check for per-item or per-section skip marker:
        #   # SKIP_SECTION=<section>            → skip entire section
        #   # SKIP_SECTION=<section>.<key>       → skip specific key in section
        if ($trimmed -imatch '^#\s*SKIP_SECTION\s*=\s*(\S+)\s*$') {
            $skipTarget = $matches[1].Trim()
            if ($skipTarget -contains '.') {
                $parts = $skipTarget -split '\.'
                $keySection = $parts[0].Trim()
                $keyName    = $parts[1].Trim()
                if (-not $skipKeySection.ContainsKey($keySection)) {
                    $skipKeySection[$keySection] = @{}
                }
                $skipKeySection[$keySection][$keyName] = $true
                Write-Host "  ⏭ Skipped per-item: [$keySection] $keyName" -ForegroundColor DarkYellow
            } else {
                $skipSectionNames += , $skipTarget
                Write-Host "  ⏭ Marking section for skip: [$skipTarget]" -ForegroundColor Yellow
            }
            continue
        }

        # Skip empty lines and comments (preserve them as-is)
        if ([string]::IsNullOrWhiteSpace($trimmed) -or $trimmed.StartsWith('#')) {
            [void]$outputLines.Add($line)
            continue
        }

        # Parse key=value
        if ($trimmed -match '^\s*(\S+)\s*[=:]\s*(.+)\s*$') {
            $key = $matches[1].Trim()
            $value = $matches[2].Trim()

            if ($inSectionToMerge.ContainsKey($currentOutputSection) -and $inSectionToMerge[$currentOutputSection]) {
                # Check for per-key skip
                if (-not [string]::IsNullOrWhiteSpace($currentOutputSection) -and $skipKeySection.ContainsKey($currentOutputSection)) {
                    if ($skipKeySection[$currentOutputSection].PSObject.Properties.Name | Where-Object { $_ -ieq $key }) {
                        Write-Host "  ⏭ Skipping per-item skip: [$currentOutputSection] $key" -ForegroundColor DarkYellow
                        [void]$outputLines.Add($line)
                        continue
                    }
                }

                # Check if current user has this key set to a different value
                if (-not [string]::IsNullOrWhiteSpace($currentOutputSection) -and $CurrentData.ContainsKey($currentOutputSection)) {
                    $userValue = $null
                    $hasKey = $CurrentData[$currentOutputSection].PSObject.Properties.Name | Where-Object { $_ -ieq $key }
                    if ($hasKey) {
                        $userValue = $CurrentData[$currentOutputSection][$hasKey]
                    }

                    if ($userValue -and $userValue -ne $value) {
                        Write-Host "  🔄 Updating [$currentOutputSection] `${key}: '$value' → '$userValue' (kept user value)" -ForegroundColor DarkYellow
                        [void]$outputLines.Add("  ${key} = ${userValue}")
                        continue
                    } elseif ($hasKey) {
                        # Same value — keep as-is
                    } else {
                        # Key missing from user config — add it
                        Write-Host "  ➕ Adding [$currentOutputSection] $key = '$value'" -ForegroundColor Green
                        [void]$outputLines.Add("  ${key} = ${value}")
                        continue
                    }
                }
            }
        }

        # Default: keep the original line
        [void]$outputLines.Add($line)
    }

    $mergedContent = $outputLines -join "`n"

    if ($IsWslConf) {
        return $mergedContent  # Return string for WSL distro write
    } else {
        # Write to .wslconfig file on Windows side — UTF-8 without BOM
        # (Out-File -Encoding utf8 emits a BOM on Windows PowerShell 5.1,
        # which has caused WSL parse complaints historically).
        if (-not $DryRun) {
            [System.IO.File]::WriteAllText($OutputPath, $mergedContent, [System.Text.UTF8Encoding]::new($false))
        }
        return $true
    }
}
