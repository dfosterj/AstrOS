# Builds AstrOS inside a container, for hosts that can't run mkosi directly (e.g. macOS).

set shell := ["bash", "-euo", "pipefail", "-c"]

# architecture to build for: arm64 or x86-64, defaults to the one of this machine
target := if arch() == "aarch64" { "arm64" } else { "x86-64" }

# name of the build container and of the volume with its sources, caches and signing keys
container := "astros-build"

packages := "git python3 openssl pacman archlinux-keyring zstd libseccomp util-linux"
mkosi := "../tools/mkosi/bin/mkosi"
in_system := "docker exec -w /work/AstrOS/system " + container + " sh -euc"
in_installer := "docker exec -w /work/AstrOS/installer " + container + " sh -euc"

# list all recipes
default:
    @just --list

# build everything and write the installer to mkosi.output/
build: system installer export

# create the build container (privileged, mkosi needs to create namespaces and mounts)
container:
    docker container inspect {{ container }} >/dev/null 2>&1 || docker run -d --name {{ container }} --privileged -v {{ container }}:/work fedora:43 sleep infinity
    docker start {{ container }}
    docker exec {{ container }} sh -c 'rpm -q --quiet {{ packages }} || dnf -y install {{ packages }}'

# copy the current commit into the container
source: container
    @[ -z "$(git status --porcelain)" ] || echo "warning: uncommitted changes are not part of the build" >&2
    git bundle create - HEAD | docker exec -i {{ container }} sh -c 'cat > /work/source.bundle'
    docker exec -w /work {{ container }} sh -euc 'git init -q AstrOS; cd AstrOS; git fetch -q ../source.bundle HEAD; git checkout -q -f --detach FETCH_HEAD; git submodule update --init --recursive'

# create signing keys for local builds, existing ones are kept
keys: source
    {{ in_system }} '[ -f mkosi.key ] || {{ mkosi }} genkey'
    {{ in_system }} '[ -f mkosi.pcr.key ] || openssl req -new -x509 -newkey rsa:2048 -nodes -days 730 -subj "/CN=AstrOS local PCR" -keyout mkosi.pcr.key -out mkosi.pcr.crt'

# build the system image
system: keys
    {{ in_system }} 'rm -rf mkosi.output; {{ mkosi }} -f -B --architecture={{ target }}'

# build the installer from the last system image
installer:
    {{ in_installer }} 'cp ../system/mkosi.version .; unzstd -fo mkosi.extra/images/AstrOS.raw ../system/mkosi.output/AstrOS_$(cat mkosi.version)_{{ target }}.raw.zst'
    {{ in_installer }} 'cd mkosi.extra/images; sha256sum AstrOS.raw > AstrOS.raw.sha256'
    {{ in_installer }} 'rm -rf mkosi.output; {{ mkosi }} -f --architecture={{ target }}'

# write the last installer to mkosi.output/
export:
    mkdir -p mkosi.output
    {{ in_installer }} 'unzstd -c mkosi.output/AstrOS-installer_$(cat mkosi.version)_{{ target }}.raw.zst' > mkosi.output/AstrOS-installer_{{ target }}.raw
    @ls -lh mkosi.output/AstrOS-installer_{{ target }}.raw

# open a shell in the build container
shell:
    docker exec -it -w /work/AstrOS {{ container }} bash

# delete the build container with its caches and signing keys
[confirm("Delete the build container, its caches and its signing keys? [y/N]")]
clean:
    docker rm -f {{ container }}
    docker volume rm {{ container }}
