#!/usr/bin/env bash
# Installe testssl.sh (vérification TLS) depuis le dépôt officiel Ubuntu
# (universe) -- pas de dépôt tiers nécessaire. Voir Notes/pentest/ et
# security/README.md (Phase 7).
set -euo pipefail

TESTSSL_VERSION="3.2~rc3+dfsg-1"
EXPECTED_CODENAME="noble"

codename="$(. /etc/os-release && echo "${VERSION_CODENAME:-unknown}")"
if [[ "$codename" != "$EXPECTED_CODENAME" ]]; then
  echo "ATTENTION: ce script cible Ubuntu ${EXPECTED_CODENAME} (24.04)." >&2
  echo "OS détecté: ${codename}. La version pinnée (${TESTSSL_VERSION}) risque" >&2
  echo "de ne pas être disponible dans vos dépôts apt. Poursuite quand même..." >&2
fi

sudo apt-get update
sudo apt-get install -y "testssl.sh=${TESTSSL_VERSION}"
sudo apt-mark hold testssl.sh

echo "--- Vérification ---"
# Le paquet s'appelle "testssl.sh" mais installe le binaire sous le nom
# "testssl" (sans le ".sh") -- bug réel rencontré, confirmé via
# `dpkg -L testssl.sh | grep bin` -> /usr/bin/testssl.
testssl --version
