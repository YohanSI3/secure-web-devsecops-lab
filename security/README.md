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

### Piège réel rencontré : `/mnt/c` n'est pas isolé par le clone

Découvert en préparant le scénario 3 (RBAC, voir plus bas). `wsl
--export`/`--import` ne clone que le filesystem **natif** de la distro
source (`/etc`, `/var`, `/usr`, les services et leurs données -- donc bien
la configuration Nginx et les données PostgreSQL/Vault, qui vivent toutes
là). Mais `/mnt/c/...` est le disque Windows **physiquement partagé** par
toutes les distros WSL2 -- ce n'est pas copié, c'est le même disque monté
deux fois. Ce dépôt git (donc `app/backend/src/...`) vit sur `/mnt/c`.

Conséquence concrète : éditer `/etc/nginx/...` ou
`/etc/postgresql/...` **depuis le clone** est bien isolé du vrai
`Ubuntu-24.04` (scénarios 1 et 2 ci-dessous). Éditer
`app/backend/src/routes/admin.js` en place ne l'aurait **pas** été -- un
process Node démarré depuis ce chemin partagé utilise le même code,
quelle que soit la distro qui l'a lancé. Pour le scénario 3, le backend
(sans `node_modules`) a donc été copié dans le filesystem natif du clone
(`~/scenario3-backend`, via `rsync --exclude node_modules`) puis réinstallé
(`npm install`) et lancé là, isolé du code réel sur `/mnt/c`.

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

## Outillage des scans non destructifs

Les trois outils ci-dessous sont disponibles directement dans les dépôts
officiels Ubuntu (`universe`/`noble-updates`) — pas de dépôt tiers
nécessaire, contrairement à Vault/Node.js (voir `apt-cache policy`, vérifié
réellement avant d'écrire les scripts). Chacun a son propre script
d'installation, version pinnée + `apt-mark hold`, même convention que
[`scripts/install-nginx.sh`](../scripts/install-nginx.sh) :

- [`scripts/install-lynis.sh`](../scripts/install-lynis.sh) — audit de
  hardening système (`lynis` 3.0.9-1).
- [`scripts/install-testssl.sh`](../scripts/install-testssl.sh) —
  vérification TLS (`testssl.sh` 3.2~rc3+dfsg-1).
- [`scripts/install-ffuf.sh`](../scripts/install-ffuf.sh) — fuzzing HTTP
  léger (`ffuf` 2.1.0-1ubuntu0.24.04.3).

### Bug réel rencontré : le binaire de `testssl.sh` ne s'appelle pas `testssl.sh`

La vérification post-install (`testssl.sh --version`) échouait avec
`command not found`, alors que l'installation apt elle-même s'était
terminée sans erreur (`testssl.sh set on hold.`). Cause réelle, confirmée
via `dpkg -L testssl.sh | grep bin` → `/usr/bin/testssl` : le paquet Ubuntu
nommé `testssl.sh` installe son binaire sous le nom **`testssl`** (sans le
`.sh`), contrairement au nom du paquet lui-même et au nom utilisé partout
dans la documentation amont du projet. Corrigé dans le script
(`testssl --version`), reconfirmé réel :

```
$ testssl --version
###########################################################
    testssl       3.2rc3 from https://testssl.sh/dev/
    (9248549 2026-12-28 18:36:51)
...
 Using "OpenSSL 3.0.13 30 Jan 2024 ..." [~101 ciphers]
 on DESKTOP-HLRG9IO:/usr/bin/openssl
```

### Vérification réelle de l'installation (2026-12-28, sur `Ubuntu-24.04`)

```
$ lynis show version
3.0.9

$ ffuf -V
ffuf version: 2.1.0-dev

$ testssl --version
testssl 3.2rc3 ...
```

## Audit Lynis (2026-12-28, sur `Ubuntu-24.04`)

```bash
sudo lynis audit system --quiet
sudo grep -E "hardening_index|warning|suggestion" /var/log/lynis-report.dat
```

**Indice de durcissement obtenu : 70/100.** La majorité des ~40 suggestions
relevées sont du bruit générique Debian/Ubuntu sans rapport avec ce projet
(installer `apt-listbugs`, activer la comptabilité système, bannière légale
sur `/etc/issue`...) — pas de valeur à les traiter une par une dans un lab.
Deux `warning[]` (plus sévères que les `suggestion[]`) et une suggestion
directement liée à ce projet ont été creusés en priorité :

- **`PKGS-7392` (warning) — paquets vulnérables détectés.** Voir
  investigation ci-dessous.
- **`NETW-2705` (warning) — aucun nameserver "responsive" trouvé.** Voir
  investigation ci-dessous.
- **`HTTP-6710` (suggestion) — "Disable weak protocol in nginx
  configuration".** Concerne directement la vraie config Nginx de ce
  projet (Phase 1/2, voir [`nginx/README.md`](../nginx/README.md)). Voir
  investigation ci-dessous.

Sortie brute complète conservée dans `/var/log/lynis-report.dat` sur la
machine de lab (pas commitée : spécifique à l'état du système au moment du
scan, pas un artefact de configuration du projet).

### `HTTP-6710` : faux positif confirmé empiriquement

Lynis signale `ssl_protocols TLSv1 TLSv1.1 TLSv1.2 TLSv1.3;` (ligne 34 de
`/etc/nginx/nginx.conf`, confirmé via `sudo nginx -T`) — mais c'est la
valeur par défaut livrée par le **paquet Ubuntu**, jamais touchée
volontairement (voir le commentaire déjà présent dans
[`nginx/conf.d/security.conf`](../nginx/conf.d/security.conf)), parce
qu'elle est systématiquement **remplacée** (`ssl_protocols` ne fusionne
pas, contrairement à la plupart des directives Nginx) par
[`nginx/snippets/tls-hardening.conf`](../nginx/snippets/tls-hardening.conf)
(`ssl_protocols TLSv1.2 TLSv1.3;`) dans chaque bloc `server` qui termine du
TLS (dev/prod/staging, confirmé : les trois `include
snippets/tls-hardening.conf;`).

Lynis fait de l'analyse statique de texte, pas une résolution des
surcharges par portée de bloc — il voit la ligne `34` et la signale, sans
savoir qu'aucun `server` réel ne l'utilise telle quelle. Vérifié
empiriquement avec `testssl` (bien plus fiable ici : il observe ce que le
serveur négocie réellement, pas ce qu'un fichier de config affirme) :

```
$ testssl --protocols --ip=127.0.0.1 dev.secure-web-lab.local:8443
 SSLv2      not offered (OK)
 SSLv3      not offered (OK)
 TLS 1      not offered
 TLS 1.1    not offered
 TLS 1.2    offered (OK)
 TLS 1.3    offered (OK): final
```

**Conclusion : pas de remédiation nécessaire.** Leçon retenue : un scanner
de configuration statique peut signaler une directive théoriquement
risquée alors qu'elle est intégralement neutralisée par une portée plus
spécifique ailleurs — la vérification empirique (ce qui se négocie
réellement sur le réseau) prime sur l'analyse statique d'un fichier de
config pour conclure si un risque est réel.

### `NETW-2705` : limitation d'environnement WSL2 acceptée, pas une faille

```
$ cat /etc/resolv.conf
# This file was automatically generated by WSL. ...
nameserver 172.23.192.1

$ resolvectl status
Current DNS Server: 172.23.192.1
       DNS Servers: 172.23.192.1
```

Lynis veut deux nameservers "responsive" (redondance DNS, bonne pratique
pour un vrai serveur en production). Ici, `/etc/resolv.conf` est
**régénéré automatiquement par WSL2 à chaque démarrage** (commentaire du
fichier lui-même) et pointe vers une seule adresse : le proxy DNS du hôte
Windows (`172.23.192.1`), qui relaie ensuite vers les vrais résolveurs
configurés côté Windows. Il n'y a structurellement qu'un seul point
d'entrée DNS dans ce mode (WSL2 NAT par défaut, voir plus haut) — en
ajouter un second dans ce fichier n'aurait aucun effet durable (écrasé au
prochain démarrage de la distro sauf à désactiver la génération
automatique via `/etc/wsl.conf`, un changement d'environnement bien plus
lourd que ce que justifie une suggestion de redondance DNS sur un lab
personnel).

La résolution DNS fonctionne réellement avec ce nameserver unique :
confirmé implicitement par tous les `apt-get update` de cette session
(résolution de `archive.ubuntu.com`, `apt.releases.hashicorp.com`,
`artifacts.elastic.co`, `deb.nodesource.com`) et explicitement par
`ping -c 2 8.8.8.8` plus tôt. **Conclusion : limitation structurelle de
l'environnement WSL2, pas une vraie faiblesse de ce lab** — cohérent avec
le principe du projet de ne pas modifier un comportement pour satisfaire
un scanner quand ça casserait un fonctionnement réel par ailleurs (voir
CLAUDE.md).

### `PKGS-7392` : retard de patchs de sécurité réel, en partie dû aux `apt-mark hold` du projet

```
$ apt list --upgradable 2>/dev/null | grep -i security | wc -l
```

Une centaine de paquets ont un correctif de sécurité disponible mais non
appliqué, dont des composants directement utilisés par ce lab :
`nginx`/`nginx-common` (1.24.0-2ubuntu7.17 → .23), `openssl`/`libssl3t64`
(3.0.13-0ubuntu3.16 → .18), `postgresql-16`/`libpq5` (16.15 → 16.16),
`curl`, `sudo`, `rsyslog`.

`apt-mark showhold` confirme que **`nginx`, `nginx-common`, `postgresql`,
`postgresql-contrib`** (ainsi que `elasticsearch`, `filebeat`, `kibana`,
`logstash`, `nodejs`, `vault`, et les nouveaux `lynis`/`ffuf`/`testssl.sh`)
sont volontairement bloqués (`apt-mark hold`, voir chaque
`scripts/install-*.sh`) pour garantir une version reproductible entre
machines. **C'est un vrai compromis sécurité, pas un oubli** : épingler une
version pour la reproductibilité signifie explicitement renoncer à ses
correctifs de sécurité automatiques tant que la version pinnée n'est pas
mise à jour manuellement — `apt-get upgrade` seul ne touchera jamais un
paquet en hold.

**Remédiation distincte selon le paquet :**

- Pour les ~115 paquets **non tenus en hold** (bibliothèques système,
  `curl`, `sudo`, `rsyslog`, etc.) : `sudo apt-get upgrade` classique,
  aucun risque de reproductibilité puisque rien n'est pinné dessus.
- Pour les paquets **tenus en hold** (`nginx`, `postgresql`, etc.) : pas de
  mise à jour aveugle. Même discipline que pour les bumps de dépendances
  npm de ce projet (voir
  [`app/backend/README.md`](../app/backend/README.md)) — vérifier
  réellement ce que corrige la nouvelle version avant de re-pinner.

#### Ce que corrigent réellement les versions en attente (changelog Ubuntu réel, pas supposé)

**Nginx 1.24.0-2ubuntu7.17 → .23** (6 révisions de sécurité, 16 CVE) :
code exécutable à distance et dépassements de tas répétés sur plusieurs
versions (`CVE-2026-42533`, `CVE-2026-15176`, `CVE-2026-93479`,
`CVE-2026-123007`, `CVE-2026-123633`, `CVE-2026-141132`,
`CVE-2026-141138`), use-after-free dans le resolver, le proxy mail et le
traitement des sous-requêtes (`CVE-2026-97205`, `CVE-2026-113425`,
`CVE-2026-123634`, `CVE-2026-137663`), déni de service via une boucle
infinie, TLS 1.3 early data ou `try_files`+`alias`+captures de `map`
(`CVE-2026-118899`, `CVE-2026-132779`, `CVE-2026-125283`), validation
`ClientHello` insuffisante dans `stream ssl_preread`
(`CVE-2026-123640`), fuite mémoire en copiant des noms de longueur
variable (`CVE-2026-141133`). **Le plus pertinent pour ce projet :
`CVE-2026-97629`** — les clés de ticket de session SSL ne sont pas
synchronisées entre les workers Nginx, ce qui permet la falsification
d'une session déjà établie. Directement lié au choix fait dans
[`nginx/snippets/tls-hardening.conf`](../nginx/snippets/tls-hardening.conf)
(`ssl_session_tickets off;`, déjà désactivés pour une raison de forward
secrecy documentée dans `nginx/README.md` — donc cette vulnérabilité
précise **ne s'applique déjà pas** à la config réelle de ce lab, qui n'use
pas de tickets de session).

**PostgreSQL 16.15 → 16.16** (une publication amont, ~41 CVE, regroupées
par thème) : sécurité mémoire sur les types composites/rowtypes (18 CVE,
use-after-free/dépassements/confusion de type via `ALTER TYPE` concurrent,
`tsvector`/`ts_rank`, ou des `RECORD`) ; contournement de permissions/RLS
(10 CVE, visibilité de vues, `REASSIGN OWNED`, policies RLS, cibles de
réplication) ; injection via extensions (3 CVE, détournement de schéma
`CREATE EXTENSION`, FDW hors-limites) ; PL/Perl et PL/Tcl (6 CVE,
use-after-free/confusion de type) ; outils/contrib (5 CVE, `dblink`,
`dict_int`, `pg_dump`/`pg_restore`, `pg_basebackup`). Le contournement RLS
est le plus pertinent ici : ce projet utilise une authentification/autorisation
construite à la main (Phase 5, IAM) sans dépendre de politiques RLS
PostgreSQL pour l'isolation des données, donc ces CVE précis n'exposent pas
un contrôle de sécurité que ce lab utilise réellement — mais les CVE de
sécurité mémoire restent pertinents (n'importe quel accès SQL, y compris
applicatif légitime, passe par ce moteur).

**Décision : re-pinner `nginx` et `postgresql` à ces versions patchées**
(pas de raison de rester sciemment derrière 16 + 41 CVE connus, même si
aucun n'affecte un contrôle de sécurité que ce lab utilise activement) —
voir la vérification réelle ci-dessous.

### Remédiation appliquée : re-pin réel de `nginx` et `postgresql`

`NGINX_VERSION` mis à jour vers `1.24.0-2ubuntu7.23` dans
[`scripts/install-nginx.sh`](../scripts/install-nginx.sh).
[`scripts/install-nginx.sh`](../scripts/install-nginx.sh) ré-exécuté après
`sudo apt-mark unhold nginx nginx-common` : mise à jour réelle confirmée,
toujours actif.

```
$ nginx -v
nginx version: nginx/1.24.0 (Ubuntu)   # paquet 1.24.0-2ubuntu7.23
$ systemctl is-active nginx
active
```

#### Deux bugs réels rencontrés en corrigeant `postgresql`, pas juste exécuté aveuglément

La première tentative (`apt-mark unhold postgresql postgresql-contrib`
puis ré-exécution de `install-postgresql.sh` tel quel) a échoué
silencieusement : le script affichait `postgresql is already the newest
version`, alors que `postgresql-16` (le vrai moteur) restait en 16.15.
Cause réelle : `postgresql`/`postgresql-contrib` sont des **méta-paquets**
(`apt-cache depends postgresql` → `Depends: postgresql-16`) sans version
propre significative — les épingler ne pinne ni ne vérifie rien sur le
vrai paquet versionné. Corrigé en ciblant `postgresql-16` directement pour
la résolution de version et le `hold`.

Deuxième bug découvert en corrigeant le premier : `postgresql-contrib-16`,
ajouté par analogie avec `postgresql-16`/`postgresql-client-16`, n'est
**pas un paquet installable** — c'est un paquet virtuel fourni par
`postgresql-16` lui-même (`apt-cache depends postgresql-contrib` affichait
`Depends: <postgresql-contrib-16>`, les chevrons signalant justement un
paquet virtuel). `apt-get install postgresql-contrib-16=<version>` échoue
toujours avec "Version ... was not found". Retiré de la liste
d'installation explicite — les modules contrib sont déjà inclus dans
`postgresql-16`.

[`scripts/install-postgresql.sh`](../scripts/install-postgresql.sh)
cible maintenant `postgresql-16`/`postgresql-client-16` (hold réel),
installe en plus les méta-paquets `postgresql`/`postgresql-contrib` sans
les tenir en hold (ils n'ont rien à pinner). Vérification réelle après
correction :

```
$ psql --version
psql (PostgreSQL) 16.16 (Ubuntu 16.16-0ubuntu0.24.04.1)
$ apt-mark showhold | grep postgresql
postgresql-16
postgresql-client-16
```

**`PKGS-7392` : les deux composants directement utilisés par ce lab sont
désormais à jour.** Les ~115 autres paquets système en attente de patch
(non tenus en hold par ce projet) restent un `sudo apt-get upgrade`
classique à la discrétion de l'utilisateur, hors du périmètre de ce qui
est géré par les scripts de ce dépôt.

## Vérification TLS complète (`testssl`, 2026-12-28, endpoint dev `:8443`)

```bash
testssl --full --ip=127.0.0.1 dev.secure-web-lab.local:8443
```

**Résultat global : propre.** Protocoles (TLS 1.2/1.3 seulement, confirmé
plus haut), suites de chiffrement (FS forte, AEAD uniquement), et les 15
vulnérabilités historiques testées (Heartbleed, CCS, Ticketbleed, ROBOT,
CRIME, POODLE, SWEET32, FREAK, DROWN, LOGJAM, BEAST, LUCKY13, Winshock,
RC4, renégociation) toutes `not vulnerable (OK)`. En-têtes de sécurité
tous présents (HSTS avec `preload`+`includeSubDomains`, CSP,
`X-Frame-Options`, `X-Content-Type-Options`, `Permissions-Policy`,
`Referrer-Policy`) — recoupe directement l'item "tests d'exposition
d'en-têtes" de cette phase pour les pages servies par Nginx.

Deux points soulevés, creusés avant de conclure :

### "Chain of trust NOT ok" → note "T" : faux positif, confirmé en ajoutant la CA du lab à la confiance de `testssl`

Premier passage : note capée à "T" à cause de "Chain of trust NOT ok
(chain incomplete)". Cause réelle : `testssl` valide la chaîne contre son
propre magasin de confiance par défaut (navigateurs publics), qui ne
connaît évidemment pas la CA privée de ce lab (`.tls/ca/`, auto-signée,
jamais destinée à être publique) — **pas** un problème de fichier de
certificat mal construit côté Nginx. Confirmé en refournissant la CA du
lab explicitement à `testssl` (option `--add-ca`, qui ajoute un magasin de
confiance supplémentaire pour le test) :

```
$ testssl --full --add-ca <chemin>/ca.crt --ip=127.0.0.1 dev.secure-web-lab.local:8443
 Chain of trust               Ok
 Overall Grade                A+
```

**Conclusion : pas de remédiation nécessaire** — exactement le même type
de leçon que pour `HTTP-6710` (Lynis) plus haut : un outil générique
signale par défaut ce qu'une CA privée, délibérément hors des magasins de
confiance publics, ne peut pas satisfaire — vérifier la cause réelle avant
de "corriger" quoi que ce soit.

### BREACH : compression gzip active par défaut, risque jugé non applicable à ce lab

```
BREACH (CVE-2013-3587)    potentially NOT ok, "gzip" HTTP compression detected.
                          Can be ignored for static pages or if no secrets in the page
```

Comme pour `ssl_protocols` plus tôt, `gzip on;` vient du `nginx.conf` par
défaut du paquet Ubuntu, jamais désactivé par ce projet (confirmé via
`sudo nginx -T | grep gzip` -- `gzip_types` n'est **pas** personnalisé,
donc seul le type par défaut de Nginx, `text/html`, est compressé ; les
réponses JSON de l'API backend ne le sont pas). BREACH exige qu'une page
compressée **reflète à la fois une entrée contrôlée par l'attaquant et un
secret** (ex. un jeton CSRF visible dans le HTML à côté d'un paramètre de
requête reflété) — ce backend ne reflète aucun secret dans une page HTML
(sessions gérées par cookie, jamais réinjectées dans le corps d'une
réponse). **Conclusion : risque théorique, pas d'endpoint identifié qui le
rend exploitable sur ce lab** — accepté sans modification de `gzip`,
plutôt que de désactiver un comportement HTTP standard sans bénéfice réel
(cohérent avec le principe du projet de garder le lab réaliste, voir
CLAUDE.md).

### Incident réel : perte de la clé privée de la CA en nettoyant un checkout en double

En cherchant `ca.crt` pour le `--add-ca` ci-dessus, trouvé uniquement à
`/home/yoyo/secure-web-devsecops-lab/.tls/ca/ca.crt` -- un chemin sur le
filesystem natif WSL2 (ext4), **différent** du chemin utilisé pour toutes
les commandes de cette session
(`/mnt/c/Users/cayo0/Documents/Projets_Cyber/secure-web-devsecops-lab`,
le montage NTFS). Il s'agissait d'un checkout dupliqué, abandonné depuis
le 10/09 (dernier commit `git log` à cette date, `git status` propre).
Décision prise avec l'utilisateur de le supprimer.

**Erreur réelle commise** : la vérification "rien à perdre" s'est limitée
à `git status` (propre) avant suppression, sans tenir compte du fait que
`.tls/` est **ignoré par git** (`.gitignore`) -- un fichier ignoré
n'apparaît jamais comme "changement non commité", qu'il soit unique et
irremplaçable ou non. La CA privée réellement utilisée pour signer les
certificats serveur déployés (`/etc/nginx/ssl/*/server.crt`) vivait dans
ce checkout-là, pas dans celui édité dans cette session -- confirmé après
coup : régénérer `ca.crt` à partir de la clé du *mauvais* checkout
produisait un certificat dont le sujet correspondait textuellement à
l'émetteur attendu, mais dont la clé ne correspondait pas (`openssl
verify` → `unable to get local issuer certificate` sur les 3
environnements). La clé privée originale de cette CA est donc perdue
définitivement (jamais commitée, aucune sauvegarde).

**Impact réel, évalué avant de paniquer** : nul sur le fonctionnement
TLS lui-même (les certificats serveur déployés restent valides et
fonctionnels pour tout client qui ne cherche pas spécifiquement à les
valider contre une CA locale précise -- navigateur avec exception,
`curl -k`, etc.). Impact réel limité à deux capacités : vérifier les
certificats existants contre une CA qu'on détient encore, et en émettre
de nouveaux signés par la même CA qu'avant.

**Remédiation réelle appliquée** : ré-émission des 3 certificats serveur
(dev/staging/prod) avec la CA régénérée (clé du bon checkout, cohérente
cette fois), déploiement, rechargement Nginx :

```bash
./scripts/generate-server-cert.sh dev
./scripts/generate-server-cert.sh staging
./scripts/generate-server-cert.sh prod
./scripts/deploy-tls-cert.sh dev
./scripts/deploy-tls-cert.sh staging
./scripts/deploy-tls-cert.sh prod
sudo systemctl reload nginx
```

Vérifié réellement après coup -- chaîne de confiance cohérente sur les
3 environnements, et `testssl` repasse à "Chain of trust: Ok" / grade A+ :

```
$ openssl verify -CAfile .tls/ca/ca.crt /etc/nginx/ssl/dev/server.crt
/etc/nginx/ssl/dev/server.crt: OK
$ openssl verify -CAfile .tls/ca/ca.crt /etc/nginx/ssl/staging/server.crt
/etc/nginx/ssl/staging/server.crt: OK
$ openssl verify -CAfile .tls/ca/ca.crt /etc/nginx/ssl/prod/server.crt
/etc/nginx/ssl/prod/server.crt: OK

$ testssl --quiet --add-ca .tls/ca/ca.crt --ip=127.0.0.1 dev.secure-web-lab.local:8443
 Chain of trust               Ok
 Overall Grade                A+
```

**Leçon retenue** : avant de supprimer un répertoire qui ressemble à un
doublon obsolète, vérifier aussi les fichiers *ignorés* par git dedans
(`git status --ignored`, pas juste `git status`), surtout pour tout ce
qui touche à du matériel cryptographique privé -- un répertoire
git-propre n'est pas forcément un répertoire sans rien d'unique à
l'intérieur.

## Fuzzing léger (`ffuf`)

Avant de fuzzer : constat que `location /` sert un document root
totalement plat (`index.html`, `error.html`, `style.css`, aucun
sous-dossier), donc `autoindex on;` (actif seulement en dev,
intentionnel depuis la Phase 1, `prod`/`staging` sont déjà `off`) est
inerte en pratique aujourd'hui mais listerait le contenu du premier
sous-dossier ajouté sans `index.html` -- commentaire ajouté dans
[`nginx/sites-available/secure-web-lab-dev.conf`](../nginx/sites-available/secure-web-lab-dev.conf)
pour que ce choix reste explicite plutôt qu'un oubli silencieux.

Wordlist : pas de `seclists` dans les dépôts Ubuntu (vérifié : "Unable to
locate package"). [`scripts/install-dirb.sh`](../scripts/install-dirb.sh)
installe `dirb` uniquement pour sa wordlist embarquée
(`/usr/share/dirb/wordlists/common.txt`, 4614 entrées) -- pas pour
l'outil `dirb` lui-même (ce projet utilise `ffuf`).

Calibrage du débit : `limit_req zone=lab rate=10r/s burst=20 nodelay`
(général) et la jail `nginx-404-flood` (10 × 404 en 5 min → ban 1h, voir
[`fail2ban/jail.local`](../fail2ban/jail.local)) imposent de fuzzer
lentement pour ne pas noyer le résultat dans des 503, ou se faire
bannir pendant un test légitime. Ciblage via `127.0.0.1` (comme pour
`testssl` plus haut) : déjà confirmé exempté de fail2ban (`ignoreself`,
voir Phase 6) -- pas de risque de ban, mais le rate-limiting Nginx
s'applique quand même à cette IP, d'où le débit volontairement réduit
(`-rate` sous 10r/s).

### Bug d'outillage : `ffuf` 2.1.0 n'a ni `-resolve` ni `-k`/insecure

Confirmé via `ffuf -h` complet : pas d'option pour router une requête
vers une IP arbitraire en gardant le nom d'hôte (contrairement à `curl
--resolve`/`testssl --ip`), et pas de flag pour ignorer la validation du
certificat TLS (contrairement à `curl -k`). Contournement pour le nom
d'hôte : `-u https://127.0.0.1:8443/FUZZ -H "Host: dev.secure-web-lab.local"`
(le routage Nginx par `server_name` se fait sur l'en-tête `Host`, pas sur
l'IP de connexion). Pour la validation TLS : ajout de la CA du lab au
magasin de confiance système (`update-ca-certificates`), plutôt qu'un
contournement ponctuel -- bénéficie à tout futur outil sans option
"insecure" dédiée, pas seulement `ffuf`.

### Résultats réels (2026-12-28, endpoint dev `:8443`, 4614 entrées, `-rate 5`)

**Site statique (`/FUZZ`)** : 3 correspondances seulement -- racine (200),
`index.html` (200, identique à la racine), `api` (301, redirection vers
`/api/`). Aucun fichier caché, backup, ou chemin inattendu trouvé.

**API (`/api/FUZZ`)**, après un faux départ instructif : premier passage,
tout remontait `502` (bibliothèque Node du backend pas démarrée dans
cette session de travail -- confirmé via `ps aux | grep node` ne montrant
que le process Node interne de Kibana, puis `npm start` échouant
immédiatement avec `Vault is sealed`, Vault se scelle à chaque redémarrage
faute d'auto-unseal configuré pour ce lab, voir `vault/README.md`).
Aspect positif noté au passage : pendant cette panne, Nginx renvoyait la
même erreur générique `502` sur tous les chemins sans distinction --
aucune fuite d'information sur l'existence ou non d'une route pendant que
l'upstream est indisponible. Une fois Vault descellé et le backend relancé
(sortie réelle : `{"status":"ok","db":"ok"}`), second passage propre :
seul `health`/`Health` remonte en `200` (la vraie route `GET /health`,
`ffuf` ne différencie pas la casse du chemin ici). Aucune route cachée
(`auth`, `admin`, `debug`, `test`, etc. tous absents du résultat, 404
filtrés). **Conclusion : surface d'API conforme à ce qui est documenté
dans le code, rien d'exposé en plus.**

## Tests d'exposition d'en-têtes côté application

`testssl` avait déjà confirmé des en-têtes propres sur le site statique
(servi uniquement par Nginx). Reste à vérifier les réponses qui passent
par **les deux** couches (Nginx reverse proxy + `helmet()` côté Express) :
`/api/`.

**Misconfig réelle trouvée** : `curl -D -` sur `/api/health` à travers
Nginx a montré 4 en-têtes de sécurité posés **en double avec des valeurs
contradictoires** -- `Content-Security-Policy`, `Strict-Transport-Security`,
`X-Frame-Options` (`SAMEORIGIN` côté `helmet()` vs `DENY` côté Nginx),
`Referrer-Policy` (`no-referrer` côté `helmet()` vs
`strict-origin-when-cross-origin` côté Nginx). Cause : `helmet()` sans
option (actif depuis le début de ce backend) et
[`nginx/snippets/security-headers.conf`](../nginx/snippets/security-headers.conf)
(posé au niveau `server`, donc sur toute `location` y compris `/api/`)
n'avaient jamais été comparés tête-à-tête sur une vraie réponse proxyfiée.

**Impact** : comportement de navigateur non garanti cohérent face à deux
valeurs contradictoires pour le même en-tête (et pour CSP spécifiquement,
la spec impose une intersection des directives entre les deux politiques
présentes, pas le choix d'une seule) -- ambiguïté qui ne devrait jamais
exister pour un en-tête de sécurité.

**Remédiation appliquée** : `contentSecurityPolicy`, `hsts`,
`frameguard`, `referrerPolicy` désactivés dans l'appel `helmet()`
([`app/backend/src/index.js`](../app/backend/src/index.js)), Nginx
devenant la source unique pour ces 4-là (il couvre déjà le site statique
et les trois environnements de façon uniforme, contrairement à `helmet`
qui ne voit que ce process Node). Détail complet, y compris le diagnostic
et la sortie `curl` avant/après, dans
[`app/backend/README.md`](../app/backend/README.md). Revérifié réellement
après correctif : plus aucun doublon contradictoire sur `/api/health`
(seul `X-Content-Type-Options: nosniff` reste dupliqué, mais avec la même
valeur des deux côtés -- doublon inoffensif, laissé tel quel).

## Tests de mauvaises configurations volontaires (clone jetable)

Trois scénarios, menés dans `secure-web-lab-test` le 2026-12-28, chacun
appliqué puis revérifié puis reverté avant de passer au suivant. Format
misconfig → impact → remédiation (voir
[`Notes/pentest/README.md`](../Notes/pentest/README.md) pour le
raisonnement général).

### Scénario 1 — TLS affaibli (réactivation de TLSv1/TLSv1.1)

**Misconfig appliquée** : dans le clone,
`ssl_protocols TLSv1.2 TLSv1.3;` → `ssl_protocols TLSv1 TLSv1.1 TLSv1.2
TLSv1.3;` dans `/etc/nginx/snippets/tls-hardening.conf` (déployé, pas le
fichier source du dépôt). Changement confirmé pris en compte : `nginx -t`
OK, `systemctl reload nginx` OK, PIDs des workers renouvelés après coup.

**Impact réel : aucun**, vérifié plutôt que supposé. `testssl --protocols`
montrait toujours `TLS 1 not offered` / `TLS 1.1 not offered` malgré la
config Nginx changée. Creusé plus loin avec `openssl s_client -tls1_1`
**directement**, sans passer par Nginx :

```
$ echo | openssl s_client -tls1_1 -connect 127.0.0.1:8443
...error:0A0000BF:SSL routines:tls_setup_handshake:no protocols available
```

La bibliothèque OpenSSL de ce système (Ubuntu 24.04, OpenSSL 3.0.13) ne
sait tout simplement plus faire de handshake TLS 1.0/1.1 **du tout**,
indépendamment de ce que demande Nginx. `/etc/ssl/openssl.cnf` vérifié :
aucune directive `MinProtocol`/`CipherString`/`@SECLEVEL` qui
expliquerait ça au niveau config -- la restriction est donc plus profonde
(compile-time ou politique par défaut du *provider*), mécanisme exact non
élucidé, mais le constat empirique est solide : ce n'est pas une
protection Nginx qui a neutralisé la mauvaise config, c'est une couche
indépendante, en dessous.

**Remédiation** : aucune nécessaire sur ce point précis (déjà protégé
structurellement par l'OS), mais revert quand même fait par hygiène avant
de passer au scénario suivant (`sed` retour à `TLSv1.2 TLSv1.3;`, `nginx
-t` + reload, `grep` de confirmation).

**Leçon** : la configuration applicative n'est pas la seule ligne de
défense -- un défaut de l'OS/de la bibliothèque sous-jacente peut
neutraliser une mauvaise config côté application. Ne jamais supposer
qu'une mauvaise config est exploitable sans la vérifier empiriquement
(dans un sens comme dans l'autre).

### Scénario 2 — PostgreSQL, authentification `trust`

**Misconfig appliquée** : dans `/etc/postgresql/16/main/pg_hba.conf` du
clone, la ligne `host secure_web_lab +secure_web_lab_app 127.0.0.1/32
scram-sha-256` → `... trust`.

**Impact réel : confirmé**, connexion sans mot de passe **et** avec un
mot de passe délibérément faux, toutes deux acceptées :

```
$ psql "postgresql://secure_web_lab_app@127.0.0.1:5432/secure_web_lab" -c "select current_user, now();"
    current_user    |             now
--------------------+------------------------------
 secure_web_lab_app | 2026-12-28 23:11:20.79522+01

$ PGPASSWORD=n_importe_quoi psql "postgresql://secure_web_lab_app@127.0.0.1:5432/secure_web_lab" -c "select current_user;"
    current_user
--------------------
 secure_web_lab_app
```

`trust` ignore complètement l'authentification pour les connexions
correspondant à la ligne -- exactement le comportement attendu pour ce
mode, documenté comme dangereux par PostgreSQL lui-même.

**Anomalie réelle rencontrée, non entièrement résolue** : la sauvegarde
du fichier (`pg_hba.conf.bak-scenario2`), prise *avant* le `sed` qui a
fait le changement, contenait déjà `trust` au moment de la restaurer --
alors que `diff`/`ls -la` confirmaient que la sauvegarde et le fichier
live étaient identiques après restauration, et que `SHOW hba_file;`
confirmait que PostgreSQL lit bien ce fichier-là. Hypothèse d'un export
WSL2 déjà corrompu écartée : vérifié directement sur le vrai
`Ubuntu-24.04` (arrêté mais interrogeable via `wsl -d Ubuntu-24.04`), qui
montre bien `scram-sha-256` sur cette ligne, intact. La cause exacte de
cette incohérence dans le clone n'a pas été identifiée avec certitude --
documentée honnêtement comme telle plutôt que supposée. Sans incidence
pratique : l'environnement réel n'a jamais été concerné, et le revert
final a été fait directement par `sed` vers la valeur connue-correcte
plutôt qu'en se fiant à cette sauvegarde douteuse (supprimée ensuite).

**Remédiation** : revert direct (`sed trust → scram-sha-256`), `systemctl
reload postgresql`, reconfirmé : le mot de passe faux échoue de nouveau
(`password authentication failed`).

### Scénario 3 — Bypass RBAC sur `/admin/ping`

**Erreur réelle de méthode, découverte après coup** : ce scénario devait
suivre le même principe que les deux précédents -- backend copié dans le
filesystem natif du **clone** (voir piège `/mnt/c` plus haut, même
raisonnement : éditer `app/backend/src/routes/admin.js` en place sur
`/mnt/c` n'aurait isolé personne). Il a en réalité tourné sur le **vrai**
`Ubuntu-24.04` : confirmé après coup via `$WSL_DISTRO_NAME` dans le
terminal utilisé, et via la présence réelle d'un utilisateur de test
(`scenario3@test.local`, id 6) dans la vraie base `secure_web_lab` et
d'un dossier `~/scenario3-backend` sur le vrai filesystem natif. Cause :
le distro avait été reconfirmé explicitement avant le scénario 2
(`secure-web-lab-test`), mais pas réexplicitement juste avant les
commandes de préparation du scénario 3 -- continuité de terminal
supposée à tort d'un scénario à l'autre.

Préparation faite malgré tout (sur le mauvais environnement) : backend
copié dans `~/scenario3-backend`, relancé avec ses propres dépendances
(`npm install`, y compris l'approbation du script d'installation natif de
`bcrypt`, bloqué par défaut depuis une version récente de npm --
`allowScripts`), Vault redescellé séparément (scellé à son propre
démarrage, comme toute instance Vault sans auto-unseal).

Détail retenu en cours de route, pas spécifique au bypass RBAC lui-même :
tester le login en HTTP direct sur le port du backend (en contournant
Nginx) renvoyait `200` sans jamais poser de cookie de session. Cause :
`cookie.secure: true` côté `express-session`
([`app/backend/src/index.js`](../app/backend/src/index.js)) combiné à
`trust proxy` -- Express ne pose un cookie "secure" que s'il croit la
connexion chiffrée, ce qu'il déduit de l'en-tête `X-Forwarded-Proto` posé
par Nginx. Sans passer par Nginx, pas de cet en-tête, donc pas de cookie.
Comportement voulu, pas un bug -- a simplement obligé à tester via le
vhost HTTPS `dev.secure-web-lab.local:8443` (avec la CA du lab) plutôt
qu'en direct sur le port Node.

**Baseline confirmée avant la misconfig** :
- requête non authentifiée sur `/api/admin/ping` → `401`.
- requête authentifiée avec un compte de rôle `user` (créé pour le test,
  `scenario3@test.local`, jetable) → `403`.

**Misconfig appliquée** : dans la copie du backend uniquement
(`~/scenario3-backend/src/routes/admin.js` -- jamais dans le dépôt réel
sur `/mnt/c`), `requireRole('admin')` commenté :

```js
router.get('/ping', requireAuth, /* requireRole('admin'), */ (req, res) => {
```

**Impact réel : confirmé**, avec la même session (rôle `user`, non-admin)
qui échouait en `403` juste avant :

```
$ curl ... https://dev.secure-web-lab.local:8443/api/admin/ping
{"pong":true,"role":"user"}
HTTP_CODE:200
```

N'importe quel compte authentifié, sans distinction de rôle, obtient
alors une réponse réservée aux admins -- bypass RBAC complet sur cette
route (dans la copie testée -- le vrai
[`app/backend/src/routes/admin.js`](../app/backend/src/routes/admin.js)
sur `/mnt/c` n'a, lui, jamais été modifié : aucun contrôle RBAC n'a donc
réellement été désactivé sur le code déployé).

**Remédiation appliquée** : `requireRole('admin')` décommenté dans la
copie, backend relancé, reconfirmé avec la même session : retour à
`403`. Puis, pour l'erreur de méthode elle-même : compte de test et sa
session supprimés de la vraie base (`DELETE` ciblé sur
`scenario3@test.local` et sa ligne `session`), dossier
`~/scenario3-backend` supprimé du vrai filesystem -- absence des deux
revérifiée après coup.

**Leçon retenue** : revérifier `$WSL_DISTRO_NAME` immédiatement avant
*chaque* bloc de commandes destiné au clone, pas seulement une fois par
session -- une continuité de terminal supposée entre deux scénarios
n'est pas une garantie, surtout avec plusieurs onglets/panneaux de
terminal ouverts en parallèle.

**Incident mineur, sans rapport avec le bypass lui-même** : en cherchant
le compte applicatif réel pour préparer ce scénario, le contenu de
`app/backend/.env` a été affiché dans la conversation, exposant en clair
le mot de passe PostgreSQL de `secure_web_lab_app` et les
`VAULT_ROLE_ID`/`VAULT_SECRET_ID` de l'AppRole backend (valeurs réelles,
signalées explicitement sur le moment, jamais réécrites dans un fichier
commité).

**Rotation réelle effectuée** (sur le vrai `Ubuntu-24.04`, le jour même) :
nouveau mot de passe PostgreSQL pour `secure_web_lab_app` (`ALTER ROLE`,
`app/backend/.env` mis à jour en conséquence), nouveau `secret_id`
AppRole (`vault write -f auth/approle/role/secure-web-lab-backend/secret-id`)
puis l'ancien accessor détruit explicitement
(`secret-id-accessor/destroy`, `secret_id_num_uses=0` signifiant qu'il
n'expire jamais tout seul -- voir
[`vault/README.md#approle--authentification-du-backend-sans-jamais-le-jeton-racine`](../vault/README.md#approle--authentification-du-backend-sans-jamais-le-jeton-racine)).
Les deux anciennes valeurs, réutilisées volontairement après rotation
pour vérifier qu'elles échouent bien, confirment la rotation réelle :

```
$ PGPASSWORD=<ancien mot de passe> psql "postgresql://secure_web_lab_app@127.0.0.1:5432/secure_web_lab" -c "select 1;"
FATAL:  password authentication failed for user "secure_web_lab_app"

$ curl .../v1/auth/approle/login -d '{"role_id":"...","secret_id":"<ancien secret_id>"}'
{"errors":["invalid role or secret ID"]}
```

Backend réel redémarré après coup pour repartir sur les nouvelles valeurs
plutôt que de laisser le process déjà en cours risquer un échec de
renouvellement silencieux à l'expiration de son jeton Vault (TTL 15 min
/ max 1h). Confirmé sain après redémarrage (`{"status":"ok","db":"ok"}`).

## Fin de la série de tests destructifs

Les 3 scénarios ci-dessus ont chacun été revertés et revérifiés avant de
passer au suivant -- le clone est reparti dans un état équivalent à son
état de départ. Conformément au cycle de vie décrit plus haut, il est
détruit (`scripts/wsl-clone-destroy.ps1`) une fois cette série terminée,
plutôt que gardé entre deux sessions de tests.
