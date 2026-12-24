param(
    [string[]]$ScanPaths = @(
        "$env:ProgramFiles\Tencent\WeChat",
        "${env:ProgramFiles(x86)}\Tencent\WeChat",
        "$env:LOCALAPPDATA\Tencent\WeChat",
        "$env:LOCALAPPDATA\Programs\WeChat",
        "$env:APPDATA\Tencent\WeChat",
        "$env:APPDATA\Tencent\xwechat",
        "$env:ProgramFiles\Tencent\Weixin",
        "${env:ProgramFiles(x86)}\Tencent\Weixin"
    ),

    [string]$BaseXml = "$PSScriptRoot\WDAC_WeChat_Hash_Enforcement.xml",
    [string]$OutputXml = "$PSScriptRoot\WDAC_WeChat_Hash_Enforcement.xml",
    [string]$OutputCip = "$PSScriptRoot\WDAC_WeChat_Hash_Enforcement.cip"
)

$ErrorActionPreference = "Stop"

if (-not (Get-Command New-CIPolicy -ErrorAction SilentlyContinue)) {
    throw "The ConfigCI module is not available. Run this script on Windows with the WDAC tools."
}

if (-not (Test-Path -LiteralPath $BaseXml)) {
    throw "Base WDAC XML not found: $BaseXml"
}

$allScanPaths = @($ScanPaths)

foreach ($profile in Get-ChildItem -Path "$env:SystemDrive\Users" -Directory -ErrorAction SilentlyContinue) {
    $allScanPaths += @(
        Join-Path $profile.FullName "AppData\Roaming\Tencent\WeChat"
        Join-Path $profile.FullName "AppData\Local\Tencent\WeChat"
        Join-Path $profile.FullName "AppData\Local\Programs\WeChat"
    )

    foreach ($root in @(
        (Join-Path $profile.FullName "AppData\Roaming\Tencent"),
        (Join-Path $profile.FullName "AppData\Local\Tencent")
    )) {
        if (Test-Path -LiteralPath $root) {
            $allScanPaths += @(
                Get-ChildItem -Path $root -Directory -Recurse -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -match 'WeChat|Weixin' } |
                    Select-Object -ExpandProperty FullName
            )
        }
    }
}

$allScanPaths += @(
    Get-CimInstance -ClassName Win32_Process -ErrorAction SilentlyContinue |
        Where-Object {
            $_.ExecutablePath -and (
                $_.ExecutablePath -match '\\(WeChat|Tencent|Weixin)' -or
                $_.Name -match '^(WeChat|Weixin)'
            )
        } |
        ForEach-Object {
            Split-Path -Path $_.ExecutablePath -Parent
        }
)

$existingPaths = @(
    $allScanPaths |
        ForEach-Object {
            [Environment]::ExpandEnvironmentVariables($_)
        } |
        Where-Object {
            Test-Path -LiteralPath $_
        } |
        Select-Object -Unique
)

if ($existingPaths.Count -eq 0) {
    throw "No WeChat installation folders found in ScanPaths."
}

$temporaryPolicies = foreach ($scanPath in $existingPaths) {
    $hashPolicy = Join-Path $env:TEMP ("WeChatHash_{0}.xml" -f ([guid]::NewGuid().ToString("N")))

    New-CIPolicy `
        -FilePath $hashPolicy `
        -Level Hash `
        -Deny `
        -ScanPath $scanPath `
        -NoShadowCopy `
        -ErrorAction Stop

    $hashPolicy
}

$policyPaths = @($BaseXml) + $temporaryPolicies

Merge-CIPolicy `
    -OutputFilePath $OutputXml `
    -PolicyPaths $policyPaths `
    -ErrorAction Stop

[xml]$outputPolicy = Get-Content -LiteralPath $OutputXml -Raw
$versionNode = $outputPolicy.SiPolicy.VersionEx
$versionParts = $versionNode.Split(".")
if ($versionParts.Count -ne 4) {
    throw "Invalid WDAC policy version: $versionNode"
}
$revision = [int]$versionParts[3] + 1
$versionParts[3] = $revision.ToString()
$outputPolicy.SiPolicy.VersionEx = $versionParts -join "."
$outputPolicy.Save($OutputXml)

ConvertFrom-CIPolicy `
    -XmlFilePath $OutputXml `
    -BinaryFilePath $OutputCip `
    -ErrorAction Stop

Write-Output "Generated $OutputXml"
Write-Output "Generated $OutputCip"

Write-Output "Scanned folders:"
$existingPaths | ForEach-Object { Write-Output $_ }

foreach ($temporaryPolicy in $temporaryPolicies) {
    if (Test-Path -LiteralPath $temporaryPolicy) {
        Remove-Item -LiteralPath $temporaryPolicy -Force -ErrorAction SilentlyContinue
    }
}
