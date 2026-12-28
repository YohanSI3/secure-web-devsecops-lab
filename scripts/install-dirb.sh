#!/usr/bin/env bash
# Installe dirb depuis le dépôt officiel Ubuntu -- pas pour l'outil dirb
# lui-même (ce projet utilise ffuf pour le fuzzing, voir
# scripts/install-ffuf.sh), mais pour les wordlists qu'il embarque
# (/usr/share/dirb/wordlists/), notamment common.txt. seclists n'est pas
# disponible dans les dépôts Ubuntu officiels (vérifié : apt-cache policy
# seclists -> "Unable to locate package"). Voir Notes/pentest/ et
# security/README.md (Phase 7).
set -euo pipefail

DIRB_VERSION="2.22+dfsg-5build2"
EXPECTED_CODENAME="noble"

codename="$(. /etc/os-release && echo "${VERSION_CODENAME:-unknown}")"
if [[ "$codename" != "$EXPECTED_CODENAME" ]]; then
  echo "ATTENTION: ce script cible Ubuntu ${EXPECTED_CODENAME} (24.04)." >&2
  echo "OS détecté: ${codename}. La version pinnée (${DIRB_VERSION}) risque" >&2
  echo "de ne pas être disponible dans vos dépôts apt. Poursuite quand même..." >&2
fi

sudo apt-get update
sudo apt-get install -y "dirb=${DIRB_VERSION}"
sudo apt-mark hold dirb

echo "--- Vérification ---"
dpkg -L dirb | grep wordlists/common.txt
wc -l /usr/share/dirb/wordlists/common.txt
