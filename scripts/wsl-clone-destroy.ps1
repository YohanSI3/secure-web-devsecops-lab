<#
Phase 7 : détruit le clone jetable créé par wsl-clone-create.ps1, une fois la
série de tests de mauvaises configurations terminée. Désenregistre la distro
WSL2 et supprime son disque (récupère l'espace disque, ~9 Go).

Usage : .\scripts\wsl-clone-destroy.ps1
#>

$ErrorActionPreference = "Stop"

$CloneName   = "secure-web-lab-test"
$InstallPath = "C:\WSL\secure-web-lab-test"

if (-not ((wsl.exe -l -q) -contains $CloneName)) {
    Write-Output "Le clone '$CloneName' n'existe pas (déjà détruit ?). Rien à faire."
    exit 0
}

wsl.exe --terminate $CloneName
wsl.exe --unregister $CloneName
if ($LASTEXITCODE -ne 0) { Write-Error "Échec du désenregistrement WSL (code $LASTEXITCODE)." }

if (Test-Path $InstallPath) {
    Remove-Item $InstallPath -Recurse -Force
}

Write-Output "Clone '$CloneName' détruit, disque récupéré."
