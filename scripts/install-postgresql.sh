#!/usr/bin/env bash
# Installe PostgreSQL depuis les dépôts officiels Ubuntu (contrairement à
# Node.js, PostgreSQL y est disponible à une version raisonnablement
# récente et maintenue -- pas besoin d'un dépôt tiers ici). Version
# résolue dynamiquement puis épinglée, même logique que
# scripts/install-nginx.sh mais sans version codée en dur (impossible à
# vérifier par avance sans accès à la machine cible au moment de l'écriture).
#
# Bug réel rencontré (Phase 7, scan Lynis) : une première version de ce
# script épinglait "postgresql"/"postgresql-contrib", les méta-paquets
# (`apt-cache depends postgresql` -> `Depends: postgresql-16`) -- pas le
# vrai paquet versionné qui porte le correctif de sécurité. Un `apt-mark
# hold` sur le méta-paquet ne bloque pas la mise à jour du moteur réel
# (`postgresql-16`), donc la reproductibilité annoncée par ce script était
# cassée : `postgresql-16` pouvait dériver silencieusement via un simple
# `apt-get upgrade` pendant que le script affichait "already the newest
# version" sur le méta-paquet. Voir security/README.md (Phase 7).
#
# Second bug réel rencontré en corrigeant le premier : "postgresql-contrib-16"
# n'est pas un paquet installable, c'est un paquet VIRTUEL fourni par
# postgresql-16 lui-même (`apt-cache depends postgresql-contrib` affichait
# `Depends: <postgresql-contrib-16>` -- les chevrons signalent justement un
# paquet virtuel, pas un nom de paquet concret). `apt-get install
# postgresql-contrib-16=<version>` échoue donc toujours. Les modules contrib
# sont déjà inclus dans postgresql-16 ; pas de paquet séparé à épingler.
set -euo pipefail

sudo apt-get update

CANDIDATE="$(apt-cache policy postgresql-16 | awk '/Candidate:/{print $2}')"
if [[ -z "$CANDIDATE" || "$CANDIDATE" == "(none)" ]]; then
  echo "Impossible de déterminer une version candidate pour 'postgresql-16'." >&2
  exit 1
fi

sudo apt-get install -y \
  "postgresql-16=${CANDIDATE}" \
  "postgresql-client-16=${CANDIDATE}" \
  postgresql postgresql-contrib
sudo apt-mark hold postgresql-16 postgresql-client-16
sudo apt-mark unhold postgresql postgresql-contrib 2>/dev/null || true

echo "--- Vérification ---"
sudo systemctl is-active postgresql
sudo -u postgres psql -c "SELECT version();"
