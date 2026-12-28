#!/usr/bin/env bash
# Installe Lynis (audit de hardening système) depuis le dépôt officiel
# Ubuntu (universe) -- pas de dépôt tiers nécessaire, contrairement à
# Vault/Node.js. Voir Notes/pentest/ et security/README.md (Phase 7).
set -euo pipefail

LYNIS_VERSION="3.0.9-1"
EXPECTED_CODENAME="noble"

codename="$(. /etc/os-release && echo "${VERSION_CODENAME:-unknown}")"
if [[ "$codename" != "$EXPECTED_CODENAME" ]]; then
  echo "ATTENTION: ce script cible Ubuntu ${EXPECTED_CODENAME} (24.04)." >&2
  echo "OS détecté: ${codename}. La version pinnée (${LYNIS_VERSION}) risque" >&2
  echo "de ne pas être disponible dans vos dépôts apt. Poursuite quand même..." >&2
fi

sudo apt-get update
sudo apt-get install -y "lynis=${LYNIS_VERSION}"
sudo apt-mark hold lynis

echo "--- Vérification ---"
lynis show version
