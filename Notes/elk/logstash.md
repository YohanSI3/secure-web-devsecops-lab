# Logstash

## Contexte

La couche d'ingestion/transformation de la stack ELK, entre les fichiers
de logs bruts et Elasticsearch (voir [`README.md`](README.md) pour sa
place dans la chaîne). Les choix concrets pour ce lab (config Filebeat,
filtre `grok`, compte Elasticsearch dédié, et une chaîne de cinq bugs
réels rencontrés en la mettant en service) sont dans
[`elk/README.md`](../../elk/README.md).

## Le pipeline : entrée, filtre, sortie

Logstash organise tout son travail en trois étapes successives,
configurées dans un seul fichier de pipeline :

- **input** — d'où viennent les données brutes (lire un fichier, écouter
  un port réseau, recevoir des événements d'un agent Beats comme
  Filebeat).
- **filter** — comment transformer chaque événement brut en document
  structuré : extraire des champs d'une ligne de texte, renommer,
  convertir un type, enrichir avec une donnée externe (résoudre une IP
  en pays, par exemple).
- **output** — où envoyer le résultat (typiquement Elasticsearch, mais
  Logstash peut aussi écrire vers un fichier, un autre système de
  messagerie, etc.).

Chaque événement traverse ce pipeline un par un ; plusieurs filtres
peuvent se chaîner dans l'ordre déclaré.

## Le filtre `grok` : extraire des champs d'une ligne de texte par motif

La plupart des logs (Nginx, fail2ban, PostgreSQL...) sont du texte libre
avec une structure implicite, pas du JSON déjà structuré. Le filtre
`grok` reconnaît cette structure via des motifs nommés réutilisables
(par exemple `%{IPORHOST:client_ip}` capture une adresse IP ou un nom
d'hôte dans le champ `client_ip`) — essentiellement des expressions
régulières prédéfinies et nommées, composables, plutôt que d'écrire une
regex complexe à la main pour chaque format de log. Une bibliothèque de
motifs standards existe pour les formats les plus courants (logs Apache,
syslog...), mais un format de log personnalisé (comme le format
`security_log` déjà utilisé pour Nginx dans ce lab, voir
[`Notes/nginx/journalisation/`](../nginx/journalisation/README.md))
demande généralement d'écrire son propre motif `grok`.

## Logstash vs Filebeat : pourquoi (et quand) combiner les deux

**Filebeat** (de la famille des *Beats*, agents légers développés par
Elastic) a un rôle plus étroit : surveiller des fichiers de logs et
expédier chaque nouvelle ligne vers une destination (Elasticsearch
directement, ou Logstash), sans transformation riche — une empreinte
mémoire/CPU bien plus faible que Logstash, pensée pour tourner sur de
nombreuses machines sans les charger. Logstash, lui, est la couche de
transformation plus complète (filtres `grok`, enrichissement,
agrégation d'événements multi-lignes) mais plus gourmande en
ressources.

Architecture courante qui en découle : **Filebeat installé sur chaque
machine qui produit des logs** (léger, juste lire et expédier),
**Logstash centralisé** qui reçoit de plusieurs Filebeat à la fois et
fait le travail de parsing lourd une seule fois, avant d'écrire dans
Elasticsearch. Sur un lab à une seule machine, cette séparation physique
n'apporte rien (tout tourne au même endroit) — mais le choix reste
pertinent pour isoler la configuration du parsing (dans Logstash) de la
simple collecte (Filebeat), ou pour utiliser directement Logstash en
entrée de fichier sans Filebeat du tout si la séparation ne sert à
rien dans ce contexte précis.

## Comment Kibana finit par "voir" fail2ban — sans jamais lui être connecté

Kibana ne se connecte **à aucun moment** à fail2ban, ni à aucune autre
source de logs — voir
[`kibana.md`](kibana.md#un-client-delasticsearch-pas-un-second-entrepôt-de-données) :
il ne parle qu'à Elasticsearch. Toute la "connexion" réelle à fail2ban se
joue entièrement en amont, dans Filebeat puis Logstash, avant qu'un seul
document n'existe dans Elasticsearch. Fil complet, avec fail2ban comme
exemple concret :

1. **Filebeat lit le fichier** (`/var/log/fail2ban.log`, un `input` de
   type `filestream` dédié à cette source) et **étiquette** chaque ligne
   qu'il expédie avec un champ personnalisé (`fields: {service:
   fail2ban}`) — un marqueur qui n'a rien à voir avec le contenu de la
   ligne elle-même, juste une étiquette "d'où ça vient", portée par
   chaque événement tout au long du reste du trajet.
2. **Logstash reçoit un flux unique**, mélangeant les événements de
   *toutes* les sources (Nginx, fail2ban, PostgreSQL, Vault — un seul
   port d'écoute `beats`, une seule configuration de pipeline). Sans
   cette étiquette, impossible de savoir quel filtre `grok` appliquer à
   quelle ligne : le bloc `filter` du pipeline teste cette étiquette
   (`if [fields][service] == "fail2ban" { ... }`) pour aiguiller chaque
   événement vers le motif `grok` qui correspond réellement à son format
   — un bloc `if` par source, dans le même fichier de pipeline, chacun
   ignorant superbement les événements des autres sources.
3. **Logstash écrit dans Elasticsearch** un document où l'étiquette
   d'origine est conservée (sous une forme ou une autre, selon comment le
   pipeline la recopie) à côté des champs extraits par `grok` propres à
   fail2ban (niveau, module, IP bannie...) — un document Elasticsearch
   parmi d'autres dans le même index, qui ne garde de son passage par
   fail2ban que ce que le pipeline a choisi d'en extraire.
4. **Kibana interroge cet index**, sans jamais savoir que fail2ban existe
   en tant que tel — il voit des documents avec un champ `service` valant
   `fail2ban` parmi d'autres valant `nginx`/`postgresql`/`vault`, et une
   requête comme `service: fail2ban` dans Discover ou un tableau de bord
   n'est rien de plus qu'un filtre sur ce champ, exactement comme pour
   n'importe quel autre champ du document.

Conséquence directe : ajouter une cinquième source de logs à ce lab ne
demanderait **aucune modification de Kibana** — seulement un nouvel
`input` Filebeat (avec sa propre étiquette) et un nouveau bloc `filter`
Logstash (avec son propre motif `grok`). Kibana n'a besoin que d'un champ
`service` cohérent dans les documents qu'il interroge ; il n'a jamais eu
besoin, et n'aura jamais besoin, de connaître la liste des sources en
amont.
