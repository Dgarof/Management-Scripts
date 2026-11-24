# Blocage Zalo par Software Restriction Policies
# Déploiement Intune en contexte SYSTEM et PowerShell 64 bits

$ErrorActionPreference = "Stop"

$BaseKey = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Safer\CodeIdentifiers"
$PathRulesKey = Join-Path $BaseKey "0\Paths"

# Initialisation de SRP :
# DefaultLevel 0x40000 = Unrestricted
New-Item -Path $BaseKey -Force | Out-Null

New-ItemProperty `
    -Path $BaseKey `
    -Name "DefaultLevel" `
    -PropertyType DWord `
    -Value 0x40000 `
    -Force | Out-Null

New-ItemProperty `
    -Path $BaseKey `
    -Name "PolicyScope" `
    -PropertyType DWord `
    -Value 0 `
    -Force | Out-Null

New-ItemProperty `
    -Path $BaseKey `
    -Name "TransparentEnabled" `
    -PropertyType DWord `
    -Value 1 `
    -Force | Out-Null

New-ItemProperty `
    -Path $BaseKey `
    -Name "AuthenticodeEnabled" `
    -PropertyType DWord `
    -Value 0 `
    -Force | Out-Null

New-Item -Path $PathRulesKey -Force | Out-Null

# Chemins Zalo à bloquer
$ZaloPaths = @(
    "%USERPROFILE%\AppData\Local\Programs\Zalo\*",
    "%USERPROFILE%\AppData\Local\Zalo\*",
    "%APPDATA%\Zalo\*"
)

foreach ($ZaloPath in $ZaloPaths) {

    # GUID déterministe pour ne pas générer de doublons
    $Bytes = [System.Text.Encoding]::UTF8.GetBytes($ZaloPath)
    $Hash  = [System.Security.Cryptography.MD5]::Create().ComputeHash($Bytes)
    $Guid  = New-Object System.Guid (,$Hash)

    $RuleKey = Join-Path $PathRulesKey $Guid.ToString("B")

    New-Item -Path $RuleKey -Force | Out-Null

    New-ItemProperty `
        -Path $RuleKey `
        -Nameme "Description" `
        -PropertyType String `
        -Value "BLOCK - Zalo - $ZaloPath" `
        -Force | Out-Null

    New-ItemProperty `
        -Path $RuleKey `
        -Name "ItemData" `
        -PropertyType ExpandString `
        -Value $ZaloPath `
        -Force | Out-Null

    New-ItemProperty `
        -Path $RuleKey `
        -Name "SaferFlags" `
        -PropertyType DWord `
        -Value 0 `
        -Force | Out-Null
}

Write-Output "Les règles SRP de blocage de Zalo ont été créées."
exit 0