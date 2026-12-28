<#
Phase 7 : crée un clone jetable et isolé de la distro WSL2 qui héberge le lab
("Ubuntu-24.04"), pour y faire les tests de mauvaises configurations
volontaires sans jamais toucher à l'environnement réel.

Équivalent WSL2 d'un snapshot de VM : export complet du filesystem de la
distro source vers un tar, puis import de ce tar sous un nouveau nom. Le tar
intermédiaire est supprimé après l'import (il double l'espace disque utilisé
sinon, pour aucun bénéfice une fois le clone importé).

Usage : .\scripts\wsl-clone-create.ps1
#>

$ErrorActionPreference = "Stop"

$SourceDistro = "Ubuntu-24.04"
$CloneName    = "secure-web-lab-test"
$InstallPath  = "C:\WSL\secure-web-lab-test"
$ExportDir    = "C:\WSL\exports"
$TarPath      = Join-Path $ExportDir "secure-web-lab-test.tar"

if ((wsl.exe -l -q) -contains $CloneName) {
    Write-Error "Le clone '$CloneName' existe déjà. Détruis-le d'abord avec wsl-clone-destroy.ps1 si tu veux repartir d'un état propre."
}

New-Item -ItemType Directory -Force -Path $InstallPath | Out-Null
New-Item -ItemType Directory -Force -Path $ExportDir | Out-Null

Write-Output "Export de '$SourceDistro' vers $TarPath ..."
wsl.exe --export $SourceDistro $TarPath
if ($LASTEXITCODE -ne 0) { Write-Error "Échec de l'export WSL (code $LASTEXITCODE)." }

Write-Output "Import sous le nom '$CloneName' ..."
wsl.exe --import $CloneName $InstallPath $TarPath --version 2
if ($LASTEXITCODE -ne 0) { Write-Error "Échec de l'import WSL (code $LASTEXITCODE)." }

Remove-Item $TarPath -Force

Write-Output "Clone '$CloneName' prêt. Démarrage et vérification des services ..."
wsl.exe -d $CloneName -- bash -lc "sleep 5; systemctl is-active nginx postgresql fail2ban vault elasticsearch logstash kibana filebeat"

Write-Output ""
Write-Output "Toutes les lignes ci-dessus doivent afficher 'active' (Elasticsearch peut"
Write-Output "passer par 'activating' quelques secondes). Sinon, voir security/README.md."
Write-Output ""
Write-Output "IMPORTANT : pour éviter tout conflit de port avec la vraie distro si les deux"
Write-Output "tournent en même temps, exécute toujours tes commandes de test DANS le clone"
Write-Output "via 'wsl.exe -d $CloneName -- ...' plutôt que via les ports Windows forwardés."
