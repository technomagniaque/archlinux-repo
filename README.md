# archlinux-repo

Dépôt pacman de **technomagniaque** pour Arch Linux et CachyOS. L'action
[Build](.github/workflows/build.yml) compile les paquets de `pkgs/` depuis
les dépôts GitHub de technomagniaque, les signe avec une clé GPG dédiée et
les publie dans la Release [`repo`](../../releases/tag/repo) (`technomagniaque`),
ainsi qu'une déclinaison compilée pour `x86-64-v3` dans la Release
[`repo-v3`](../../releases/tag/repo-v3) (`technomagniaque-v3`, même clé).

Elle tourne chaque jour à 18 h (heure de Toronto), à chaque changement de
`pkgs/` et à la demande (Actions → Build → Run workflow). Elle ne recompile
que les paquets dont la branche source ou le PKGBUILD a changé. Un échec du
dépôt `technomagniaque-v3` ne bloque jamais le dépôt principal.

## Paquets

| Paquet | Remplace | v3 | Source | Branche |
|---|---|---|---|---|
| `cockpit-docker-eti` | `cockpit-docker` | non | technomagniaque/cockpit-docker | main |
| `cockpit-dockermanager-eti` | `cockpit-dockermanager` | non | technomagniaque/cockpit-dockermanager | main |
| `cockpit-compose-eti` | `cockpit-compose` | non | technomagniaque/cockpit-compose | main |
| `cockpit-sensors-eti` | `cockpit-sensors` | non | technomagniaque/cockpit-sensors | main |
| `cockpit-sensors-git-eti` | `cockpit-sensors-git` | non | technomagniaque/cockpit-sensors | feat/capteurs-supplementaires |
| `cockpit-rclone-eti` | `cockpit-rclone` | non | technomagniaque/cockpit-rclone | main |
| `snd-hdspe-dkms-eti` | `snd-hdspe-dkms` | non | technomagniaque/snd-hdspe | main |
| `hdspeconf-eti` | `hdspeconf` | non | technomagniaque/hdspeconf | main |
| `dsone-eti` | `dsone` | oui | technomagniaque/dsone | master |
| `mygdoc-eti` | `mygdoc` | non | technomagniaque/mygdoc | main |
| `magnitude-desktop-eti` | — | non | technomagniaque/magnitude (fork de magnitudedev) | main |
| `cockpit-zfs-eti` | `cockpit-zfs` | non | technomagniaque/cockpit-zfs | feat/permissions-avancees |
| `cockpit-file-sharing-eti` | `cockpit-file-sharing` | non | technomagniaque/cockpit-file-sharing | feat/ksmbd |
| `cockpit-scheduler-eti` | `cockpit-scheduler` | non | technomagniaque/cockpit-scheduler (fork de 45Drives) | main |
| `opencode-mqtt` | — | non | technomagniaque/opencode-mqtt (paquet d'essai) | feat/mqtt-agent |
| `opencode-mqtt-desktop-eti` | — | oui | technomagniaque/opencode-mqtt (paquet Desktop) | feat/desktop-mqtt-menus |

### Notes importantes

- **Convention `-eti`** : les paquets du dépôt portent le suffixe `-eti` (avec `provides`, `conflicts` et `replaces` de leur ancien nom) afin d'éviter toute confusion avec les dépôts officiels ou l'AUR. `opencode-mqtt` et `opencode-mqtt-desktop-eti` gardent leur logique de nom existante.
- **`cockpit-docker-eti` vs `extra/cockpit-docker`** : `cockpit-docker` existe dans le dépôt officiel `extra` d'Arch Linux. Comme `cockpit-docker-eti` déclare `replaces=('cockpit-docker')` :
  - si `[technomagniaque]` est déclaré **à la fin** de `/etc/pacman.conf` (après `[extra]`), `pacman -Syu` conserve `extra/cockpit-docker` ; pour passer à ce fork, lancer une fois `sudo pacman -S cockpit-docker-eti` ;
  - si `[technomagniaque]` est déclaré **avant `[extra]`**, `pacman -Syu` proposera de remplacer `extra/cockpit-docker` par `cockpit-docker-eti` (ajouter `IgnorePkg = cockpit-docker-eti` si vous préférez la version d'`extra`).
- **`cockpit-sensors-eti` et `cockpit-sensors-git-eti`** sont en conflit (un seul à la fois). `cockpit-sensors-git-eti` ne remplace jamais `cockpit-sensors`.
- **`cockpit-zfs-eti`** a besoin de `zfs-utils`, absent des dépôts officiels d'Arch (dépôt CachyOS ou archzfs).
- **Migration depuis l'ancien `cockpit-scheduler`** : lors du remplacement unique `cockpit-scheduler` → `cockpit-scheduler-eti`, le script de retrait de l'ancien paquet supprime `/etc/45drives/houston/scheduler/cloud-sync-client-creds.json` et `/opt/45drives/houston/scheduler/scheduler.conf`. Sauvegarder ces deux fichiers avant la mise à jour s'ils ont été personnalisés. Pour `cockpit-zfs`, pacman conserve tout fichier `backup` modifié sous forme de `.pacsave`.
- **`opencode-mqtt`** prend la place du paquet officiel `opencode` et compile un commit précis écrit dans son PKGBUILD.
- **`magnitude-desktop-eti`** remplace `magnitude-desktop` et `magnitude-bin` : moteur compris dans le paquet, mise à jour interne coupée (c'est pacman qui le met à jour). Son moteur d'inférence Rust sélectionne déjà ses noyaux SIMD à l'exécution (`X86V2`/`X86V3`/`X86V4` + JIT Cranelift) ; il n'est donc pas dupliqué en `v3`.
- **Périmètre `technomagniaque-v3`** : réservé aux paquets avec code compilé qui bénéficient d'une cible `x86-64-v3` (fichiers marqueurs `.v3`). Les modules Cockpit (web), `mygdoc-eti` (Electron système) et `snd-hdspe-dkms-eti` (compilé sur la machine par DKMS) restent `any`. `hdspeconf-eti` (interface wxWidgets/ALSA) et `opencode-mqtt` (Bun 1.4.4 livrant le même binaire dans ses archives `baseline` et standard) ne sont pas dupliqués.
- `numa-place` et `cockpit-openscap` n'existent que dans le dépôt Debian.

Le dépôt jumeau pour Debian 13 est
[debian-repo](https://github.com/technomagniaque/debian-repo).

## Utilisation

1. Faire confiance à la clé de signature (une fois par machine) :

   ```sh
   curl -sSfL -o /tmp/technomagniaque.asc \
       https://github.com/technomagniaque/archlinux-repo/releases/download/repo/technomagniaque.asc
   gpg --show-keys --with-fingerprint /tmp/technomagniaque.asc   # vérifier l'empreinte
   sudo pacman-key --add /tmp/technomagniaque.asc
   sudo pacman-key --lsign-key <EMPREINTE>
   ```

2. Ajouter le dépôt à la fin de `/etc/pacman.conf` :

   ```ini
   [technomagniaque]
   SigLevel = Required
   Server = https://github.com/technomagniaque/archlinux-repo/releases/download/repo
   ```

   Sur une machine compatible **x86-64-v3** (ex. CachyOS où `Architecture = auto` accepte déjà `x86_64_v3`, ou Arch Linux avec `Architecture = x86_64 x86_64_v3` dans `[options]`), ajouter `[technomagniaque-v3]` **juste avant** `[technomagniaque]` (même clé de signature) :

   ```ini
   [technomagniaque-v3]
   SigLevel = Required
   Server = https://github.com/technomagniaque/archlinux-repo/releases/download/repo-v3

   [technomagniaque]
   SigLevel = Required
   Server = https://github.com/technomagniaque/archlinux-repo/releases/download/repo
   ```

3. `sudo pacman -Syu` puis, par exemple, `sudo pacman -S cockpit-sensors-git-eti`.
   Si un paquet `x86_64` est déjà installé à la même version qu'en `v3`, forcer la bascule une fois avec `sudo pacman -S technomagniaque-v3/<paquet>` (sinon il basculera à la mise à jour suivante).

## Ajouter un paquet

Créer `pkgs/<nom>/PKGBUILD` avec les variables `url` (dépôt GitHub, sans
`.git`) et `_branch` (branche suivie) : le script s'en sert pour savoir si la
source a changé. Ajouter un fichier vide `pkgs/<nom>/.v3` et déclarer
`arch=('x86_64' 'x86_64_v3')` pour le compiler aussi dans `technomagniaque-v3`.

### Paquets lourds

Un fichier vide `pkgs/<nom>/.lourd` sort le paquet de l'action Build : l'action
[Paquets lourds](.github/workflows/lourds.yml) le compile à part, chaque nuit,
puis le signe et le publie. Son échec ou sa durée ne touchent pas les autres.

### Si la base manque ou est abîmée

Le script s'arrête sans rien envoyer ni effacer. Lancer alors l'action
[Build](.github/workflows/build.yml) à la main avec « Réparer la base » : elle
vérifie la signature de tous les paquets publiés et refait la base avec la
version la plus récente de chacun, sans rien compiler ni retirer.

### Essayer sans publier

Pousser une branche `essai/<nom>` : l'action [Essai](.github/workflows/essai.yml)
compile `pkgs/<nom>`, l'installe et le retire dans un Arch neuf, et dépose le
paquet **non signé** en artefact (7 jours). Elle n'a ni clé de signature ni droit
d'écriture : elle ne peut rien publier.
