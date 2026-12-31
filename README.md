# archlinux-repo

Dépôt pacman de **technomagniaque** pour Arch Linux et CachyOS. L'action
[Build](.github/workflows/build.yml) compile les paquets de `pkgs/` depuis
les dépôts GitHub de technomagniaque, les signe avec une clé GPG dédiée et
les publie dans la Release [`repo`](../../releases/tag/repo).

Elle tourne chaque jour à 18 h (heure de Toronto), à chaque changement de
`pkgs/` et à la demande (Actions → Build → Run workflow). Elle ne recompile
que les paquets dont la branche source ou le PKGBUILD a changé.

## Paquets

| Paquet | Source | Branche |
|---|---|---|
| cockpit-docker | technomagniaque/cockpit-docker | main |
| cockpit-dockermanager | technomagniaque/cockpit-dockermanager | main |
| cockpit-compose | technomagniaque/cockpit-compose | main |
| cockpit-sensors | technomagniaque/cockpit-sensors | main |
| cockpit-sensors-git | technomagniaque/cockpit-sensors | feat/capteurs-supplementaires |
| cockpit-rclone | technomagniaque/cockpit-rclone | main |
| snd-hdspe-dkms | technomagniaque/snd-hdspe | main |
| hdspeconf | technomagniaque/hdspeconf | main |
| dsone | technomagniaque/dsone | master |
| mygdoc | technomagniaque/mygdoc | main |
| magnitude-desktop-eti | technomagniaque/magnitude (fork de magnitudedev) | main |
| cockpit-zfs | technomagniaque/cockpit-zfs | feat/permissions-avancees |
| cockpit-file-sharing | technomagniaque/cockpit-file-sharing | feat/ksmbd |
| cockpit-scheduler | technomagniaque/cockpit-scheduler (fork de 45Drives) | main |
| opencode-mqtt | technomagniaque/opencode-mqtt (paquet d'essai) | feat/mqtt-agent |

`cockpit-sensors` et `cockpit-sensors-git` sont en conflit : un seul à la fois.
`cockpit-zfs` a besoin de `zfs-utils`, absent des dépôts officiels d'Arch (dépôt CachyOS ou archzfs).

`opencode-mqtt` prend la place du paquet officiel `opencode` et compile un commit précis, écrit dans son PKGBUILD.

`numa-place` et `cockpit-openscap` n'existent que dans le dépôt Debian.

`magnitude-desktop-eti` remplace `magnitude-desktop` et `magnitude-bin` : moteur compris
dans le paquet, mise à jour interne coupée (c'est pacman qui le met à jour).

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

3. `sudo pacman -Syu` puis, par exemple, `sudo pacman -S cockpit-sensors-git`.

## Ajouter un paquet

Créer `pkgs/<nom>/PKGBUILD` avec les variables `url` (dépôt GitHub, sans
`.git`) et `_branch` (branche suivie) : le script s'en sert pour savoir si la
source a changé.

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
