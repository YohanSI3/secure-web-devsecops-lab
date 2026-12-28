#!/usr/bin/env bash
# Installe ffuf (fuzzing HTTP léger) depuis le dépôt officiel Ubuntu --
# pas de dépôt tiers nécessaire. Voir Notes/pentest/ et security/README.md
# (Phase 7).
set -euo pipefail

FFUF_VERSION="2.1.0-1ubuntu0.24.04.3"
EXPECTED_CODENAME="noble"

codename="$(. /etc/os-release && echo "${VERSION_CODENAME:-unknown}")"
if [[ "$codename" != "$EXPECTED_CODENAME" ]]; then
  echo "ATTENTION: ce script cible Ubuntu ${EXPECTED_CODENAME} (24.04)." >&2
  echo "OS détecté: ${codename}. La version pinnée (${FFUF_VERSION}) risque" >&2
  echo "de ne pas être disponible dans vos dépôts apt. Poursuite quand même..." >&2
fi

sudo apt-get update
sudo apt-get install -y "ffuf=${FFUF_VERSION}"
sudo apt-mark hold ffuf

echo "--- Vérification ---"
ffuf -V
