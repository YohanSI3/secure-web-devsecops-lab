# Phase 7 — Tests de sécurité en environnement maîtrisé

Voir [`Notes/pentest/README.md`](../Notes/pentest/README.md) pour le
contexte général (pourquoi isoler les tests destructifs, comment ça se fait
en pratique). Ce document explique ce qui a été mis en place concrètement
dans ce dépôt.

## Contexte

Le lab complet (Nginx, PostgreSQL, Vault, fail2ban, ELK) tourne dans une
seule distribution WSL2 (`Ubuntu-24.04`, confirmé via
`systemctl is-active nginx postgresql fail2ban vault elasticsearch logstash
kibana filebeat` → `active` sur les 8 services). Phase 7 distingue :

- les scans/vérifications **non destructifs** (audit de configuration,
  TLS, en-têtes, fuzzing léger) : exécutés directement sur `Ubuntu-24.04`,
  comme on scannerait un environnement réel ;
- les tests de **mauvaises configurations volontaires** : exécutés sur un
  clone jetable, jamais sur `Ubuntu-24.04` directement.

## Isolation : clone jetable de la distro WSL2

Pas de VM dédiée dans ce projet (le lab tourne dans WSL2, pas dans
VMware/VirtualBox), donc pas de snapshot de VM au sens classique du terme.
L'équivalent WSL2 d'un snapshot est `wsl --export` (copie complète du
filesystem de la distro vers un tar) suivi de `wsl --import` (recrée une
distro indépendante à partir de ce tar, sous un nom différent).

### Scripts

- [`scripts/wsl-clone-create.ps1`](../scripts/wsl-clone-create.ps1) — crée
  le clone `secure-web-lab-test` à partir de `Ubuntu-24.04`, vérifie que les
  8 services reviennent `active`.
- [`scripts/wsl-clone-destroy.ps1`](../scripts/wsl-clone-destroy.ps1) —
  désenregistre le clone et récupère l'espace disque.

Ce sont des scripts **PowerShell**, pas bash comme le reste de
`scripts/` : `wsl --export`/`--import` sont des commandes de l'hôte Windows
qui gèrent les distributions WSL2 elles-mêmes, pas des commandes qui
tournent dans une distro Linux — il n'y a donc pas de sens à les écrire en
bash.

### Vérification réelle (2026-12-28)

```
PS> wsl.exe --export Ubuntu-24.04 C:\WSL\exports\secure-web-lab-test.tar
Exit code: 0 — durée : 2 min 30 s — taille : 9 172 633 600 octets (~9,17 Go)

PS> wsl.exe --import secure-web-lab-test C:\WSL\secure-web-lab-test C:\WSL\exports\secure-web-lab-test.tar --version 2
Exit code: 0 — durée : ~50 s

PS> wsl.exe -d secure-web-lab-test -- bash -lc "sleep 5; systemctl is-active nginx postgresql fail2ban vault elasticsearch logstash kibana filebeat"
active
active
active
active
activating   # Elasticsearch, JVM encore en warmup — devient 'active' ~15-20s après
active
active
active
```

Le tar intermédiaire (9,17 Go) est supprimé après l'import : il double
l'espace disque utilisé pour aucun bénéfice une fois le clone importé (il
peut être regénéré à tout moment via `wsl-clone-create.ps1`).

### Piège réel rencontré : conflit de port potentiel entre les deux distros

Pas de fichier `.wslconfig` dans ce projet (confirmé absent :
`Test-Path "$env:USERPROFILE\.wslconfig"` → `False`), donc WSL2 tourne en
mode réseau NAT par défaut, pas en mode "mirrored". En mode NAT, chaque
distro a son propre espace réseau, mais le transfert de port vers
`localhost` côté Windows est fait indépendamment pour chaque distro — si
`Ubuntu-24.04` et `secure-web-lab-test` tournent **en même temps** et
exposent toutes les deux un service sur le même port (ex. Nginx sur 8443,
le backend sur 3000), il y a un risque réel de conflit sur `localhost`
côté Windows.

Solution retenue : ne jamais piloter les tests via les ports Windows
forwardés quand le clone est utilisé. Toujours exécuter les commandes de
test **à l'intérieur** du clone via `wsl.exe -d secure-web-lab-test --
...` (ex. `curl http://127.0.0.1:3000/health` lancé depuis une commande
`wsl -d secure-web-lab-test`) — le trafic reste alors dans l'espace réseau
du clone, sans jamais passer par le transfert de port Windows, donc sans
conflit possible avec l'original.

## Cycle de vie pour une session de tests destructifs

```powershell
.\scripts\wsl-clone-create.ps1     # avant de commencer une série de tests
# ... tests de mauvaises configurations, menés via wsl -d secure-web-lab-test -- ...
.\scripts\wsl-clone-destroy.ps1    # une fois la série terminée, récupère ~9 Go
```

Le clone n'est pas gardé en permanence : il est recréé à la demande pour
chaque session de tests destructifs, à partir de l'état réel courant de
`Ubuntu-24.04`, puis détruit — pas de dérive entre un clone gardé longtemps
et l'évolution du vrai lab.

## À venir dans cette phase

- Scans de configuration (Lynis) et vérification TLS (`testssl.sh`) sur
  `Ubuntu-24.04` directement.
- Tests d'exposition d'en-têtes et fuzzing léger sur les endpoints de
  l'application.
- Tests de mauvaises configurations volontaires sur le clone, documentés
  selon le format misconfig → impact → remédiation (voir
  [`Notes/pentest/README.md`](../Notes/pentest/README.md)).
