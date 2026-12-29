# rasputin-openwrt-firewall

[![Release](https://github.com/geekdojo/rasputin-openwrt-firewall/actions/workflows/release.yml/badge.svg)](https://github.com/geekdojo/rasputin-openwrt-firewall/actions/workflows/release.yml)
[![Latest](https://img.shields.io/github/v/release/geekdojo/rasputin-openwrt-firewall?label=release)](https://github.com/geekdojo/rasputin-openwrt-firewall/releases)
[![License: AGPL-3.0](https://img.shields.io/badge/license-AGPL--3.0-E8590C.svg)](LICENSE)

The firewall of **Rasputin** — an open-source homelab cluster system: a small
fleet of nodes (Raspberry Pi or Intel N100) plus a dedicated firewall node,
managed from one web UI, with atomic A/B OS updates that roll back on
failure. Opinionated where you want guidance, open where you want control,
and built to work in the first hour.

> **Want to run Rasputin, not build it?** Flashable images and a four-step
> quickstart live at
> [rasputin.geekdojo.com/download](https://rasputin.geekdojo.com/download/).

This repo builds the OpenWrt-based firewall image for the Rasputin **Node N**
(Intel N100 + dual 2.5GbE Intel i226-V). One repo, one SKU
(`rasputin-fw-n100`): OpenWrt **ImageBuilder** produces the rootfs (minutes,
not hours), and a genimage post-process re-lays it out into an **A/B disk**
with the same GRUB-boot-counter rollback contract as the compute nodes.

> **Status: beta.** Rasputin is in its commodity-hardware proof phase.
> Starting with 2026.12.1, you can update to newer stable releases without
> reflashing. Read the release notes before you update: if a release requires
> installing another one first, they will say so.

Rasputin is a modular, node-based homelab system; the system-level overview
lives in
[ARCHITECTURE.md](https://github.com/geekdojo/rasputin-control-plane/blob/main/ARCHITECTURE.md)
in the `rasputin-control-plane` repo. The compute and controlplane nodes run
the Buildroot-based [`rasputin-os`](https://github.com/geekdojo/rasputin-os)
image — different toolchain, different update mechanism, same statically
linked `rasputin-agent` binary on both.

The firewall is deliberately x86-only: a Raspberry Pi can't be this node
(one PCIe lane, 5 W PCIe budget, single 1GbE PHY).

## What the image is

- **OpenWrt 25.12 x86/64**, built with ImageBuilder from `packages.txt` + the
  `files/` overlay. Reference hardware: CWWK x86-p5-n100.
- **A/B slots + GRUB boot counter.** `scripts/assemble-ab-image.sh` extracts
  the kernel and rootfs squashfs from ImageBuilder's combined-EFI output,
  appends the kernel to the rootfs under `/boot`, builds a GRUB EFI with the
  `loadenv`/`test` modules the boot counter needs and the `squash4` reader
  that boots each slot's kernel from its own squashfs, and assembles a GPT
  disk: ESP + two rootfs slots + a shared `rootfs_data` partition. `/overlay` (all OpenWrt config) lives on the shared partition
  via extroot, so **configuration survives a slot switch**, and the data
  partition grows to fill the disk on first boot.
- **Updates ride the control plane's normal update saga.** The OTA artifact
  is a bare rootfs squashfs; the agent's OpenWrt A/B backend writes it to the
  inactive slot, flips the GRUB environment, reboots, and the control plane
  commits on a role-aware health check (nftables ruleset + DNS up) or rolls
  back. RAUC itself isn't used here — it isn't in the OpenWrt feeds — but the
  bootloader contract is byte-for-byte the compute image's. *Honest gap:*
  cryptographic signature verification of the OTA rootfs is not wired yet;
  transport integrity currently comes from SHA verification over the
  encrypted mesh.
- **IDS: snort3 in tap mode, detection-only.** Snort3 Community Rules are
  hash-pinned and baked at build time (`scripts/fetch-snort-rules.sh`);
  alerts flow through the agent to the control plane UI and log store. Tap
  mode leaves the kernel's forwarding fast path (flow offloading)
  undisturbed. **An N100 cannot do inline IPS at 1 Gbps line rate**, so we
  ship detection-only rather than pretend otherwise.
- **Declarative config from the control plane.** The agent applies intent
  (port forwards, rules, VPN peers) via ubus/UCI, reports a state hash, and
  out-of-band edits are detected — not clobbered. SSH is **key-only from
  first boot** (password auth is disabled unconditionally) and **the image
  bakes no SSH key — the build pipeline cannot inject one**. Supply your own
  via `RASPUTIN_SSH_AUTHORIZED_KEY` in `seed.env` (apply-seed writes it to
  `/etc/dropbear/authorized_keys`); with no key, LuCI and the local console
  remain. Our own bench firewalls are provisioned exactly the same way.
  Published releases up to and including `2026.07.1-dev.55` baked a
  disclosed geekdojo support key — the first no-vendor-key firewall release
  is anything newer (see
  [the releases](https://github.com/geekdojo/rasputin-openwrt-firewall/releases)).
- **IPv6 is disabled by design** — the whole Rasputin stack is IPv4-only for
  now.

## Layout

```
.github/workflows/release.yml         validate → ImageBuilder build → A/B
                                      assemble → QEMU/OVMF smoke → sign → release
.github/workflows/canary.yml          scheduled build canary (catches upstream drift)
scripts/init-imagebuilder.sh          download + verify the pinned OpenWrt ImageBuilder
scripts/assemble-ab-image.sh          combined-efi image → A/B GPT disk + .rootfs OTA artifact
scripts/fetch-snort-rules.sh          hash-pinned snort3 ruleset fetch from the org mirror
                                      (run before build)
scripts/rasputin-snort-rules-freshness.sh
                                      pre-flight gate: upstream ruleset vs the pin
scripts/rasputin-snort-rules-check.sh  do the baked rules parse under the image's Snort?
scripts/rasputin-release-tag-guard.sh a tag build needs a green pre-flight on its commit
packages.txt                          package list passed to `make image`
agent-version.txt                     pinned rasputin-agent release version
image/genimage.cfg, image/grub.cfg    A/B disk layout + boot-counter GRUB config
files/                                overlay applied to every image:
├── etc/rasputin/                     seed template, trust anchors
├── etc/init.d/rasputin-agent         procd service
├── etc/init.d/rasputin-tailscale     procd service for tailscaled, with
│                                     SSL_CERT_FILE pointed at the Mesh CA
├── etc/init.d/rasputin-dhcp-auto     LAN DHCP role: the recorded deployment
│                                     mode, else a first-boot probe
├── etc/uci-defaults/                 one-shot first-boot seed (WAN/LAN ports,
│                                     flow offload, agent enablement)
└── usr/lib/rasputin/apply-seed       seed.env → UCI sync, re-runnable
```

`files/usr/bin/rasputin-agent` is **not committed** — CI fetches the release
binary pinned in `agent-version.txt` from
[`rasputin-control-plane`](https://github.com/geekdojo/rasputin-control-plane)
releases.

## Quick start (dev)

> **Host OS:** ImageBuilder needs Linux. On a Mac, build inside a Linux
> VM/container or use the CI workflow (~5–10 min per build).

```sh
git clone https://github.com/geekdojo/rasputin-openwrt-firewall
cd rasputin-openwrt-firewall
./scripts/init-imagebuilder.sh        # downloads the pinned OpenWrt ImageBuilder

# Fetch the pinned agent release binary into the overlay:
mkdir -p files/usr/bin
gh release download "v$(cat agent-version.txt)" \
  --repo geekdojo/rasputin-control-plane \
  --pattern "rasputin-agent-$(cat agent-version.txt)-linux-amd64.tar.gz" --dir /tmp
tar -xzf /tmp/rasputin-agent-*-linux-amd64.tar.gz -C files/usr/bin
chmod +x files/usr/bin/rasputin-agent

# Baked IDS rules:
./scripts/fetch-snort-rules.sh

# Build the OpenWrt image:
cd imagebuilder
make image PROFILE=generic \
  PACKAGES="$(tr '\n' ' ' < ../packages.txt)" \
  FILES="$(realpath ../files)" \
  EXTRA_IMAGE_NAME=rasputin
cd ..

# The pinned 2026.10.3 shared kernel and FAT modules, verified against the
# root CA (needs GH_TOKEN for the download):
./scripts/fetch-legacy-boot.sh rasputin-root-ca.pem legacy-boot

# Re-layout into the A/B disk + OTA artifact:
gunzip -k imagebuilder/bin/targets/x86/64/openwrt-*-rasputin-*-combined-efi.img.gz
./scripts/assemble-ab-image.sh imagebuilder/bin/targets/x86/64/openwrt-*-combined-efi.img <version> legacy-boot
# → ab-out/rasputin-fw-n100-<ver>-ab.img.gz   (flash this)
# → ab-out/rasputin-fw-n100-<ver>.rootfs      (OTA artifact)
```

## Provisioning a flashed node

**Fresh flash (no credentials on the box yet):** after writing the image,
the disk's second partition is a small FAT volume labeled `RASPUTIN-FW` —
mount it on your laptop and drop the enrollment file (`seed.env` or
`rasputin-seed.env`) at its root, then boot. First boot stages it to
`/etc/rasputin/seed.env` and applies it. This is the only way onto a fresh
box over the network: the image ships with no SSH key and password auth
disabled, so there is nothing to scp *to* until the seed lands your key.

**Already-running box** (previously seeded with your key): edit
`/etc/rasputin/seed.env` over SSH, or push a new one with `scp -O`.

```sh
RASPUTIN_NODE_ROLE=firewall
RASPUTIN_NODE_ID=fw-1                 # required; the id the control plane assigned (the token is bound to it)
RASPUTIN_NATS_URL=nats://rasputin.local:4222
RASPUTIN_CP_JOIN_TOKEN=...            # minted by the controlplane
RASPUTIN_SSH_AUTHORIZED_KEY="ssh-ed25519 AAAA... you@laptop"  # optional; quote it — your SSH key
RASPUTIN_BUS_PIN=sha256/...           # the controlplane's bus key pin; unquoted
```

Every seed must carry `RASPUTIN_NODE_ID`: the control plane assigns it and
binds the join token to it, and the box never makes one up. A seed with a NATS
URL or join token but no node id makes `apply-seed` stop and apply nothing, with
the reason in `logread`. The Add-node flow and `rasputin-provision` always
write it.

`apply-seed` puts the join token in one owner-only file,
`/etc/rasputin/join.token` (mode 0600, kept across `sysupgrade` with the rest
of `/etc/rasputin/`), and `/etc/config/rasputin` carries only its path as
`rasputin.main.join_token_file`. The agent is handed that path and re-reads the
file on every connect attempt, so a token that is rotated or re-minted is
picked up on the next reconnect rather than the next restart. A box seeded
before this has the token as `rasputin.main.join_token`; the agent's init
script moves it into the file on its next start.

`RASPUTIN_BUS_PIN` makes the agent dial the bus over TLS and accept only the
controlplane key it names. It is public, the controlplane puts it in every
seed it makes, and it must be copied exactly (`sha256/` plus 44 characters of
base64 ending in `=`): a malformed pin makes `apply-seed` stop and apply
nothing, with the reason in `logread`. The bus accepts only TLS, so a seed
with no pin line leaves the agent on the pin file an earlier agent saved
(`/etc/rasputin/agent-state/bus/pin`); with no pin anywhere the agent refuses
to dial, logs one FATAL entry naming each source and the fix, and exits, and
the box cannot join. `RASPUTIN_BUS_KEY` (the bus
*private* key) belongs only in the controlplane's own seed; a firewall ignores
it, logs a warning and blanks it. The full contract is
[`docs/bus-tls-contract.md`](https://github.com/geekdojo/rasputin-control-plane/blob/main/docs/bus-tls-contract.md)
in rasputin-control-plane.

On first boot the uci-defaults one-shots harden SSH to key-only, stage the
seed from the `RASPUTIN-FW` FAT partition (if present), assign WAN/LAN ports
(eth1 = WAN, eth0 = LAN on the reference hardware), enable nftables flow
offload, start the agent, and sync the seed into UCI. Re-run
`/usr/lib/rasputin/apply-seed` any time the seed changes. With no seed yet
(no node id, NATS URL or join token) `apply-seed` writes nothing and the
agent does not start; it never runs without a node id. Enrollment is
normally driven from the control plane's Add-node flow.

## Releases

CI builds, boot-smokes the A/B disk under QEMU/OVMF (the boot-counter menu
itself is part of the smoke), signs, and publishes to GitHub Releases.
Versioning is CalVer (`YYYY.MM.MICRO`, `-dev.N` for prereleases), on the
same version line as the sibling repos.

## Contributing

Issues and discussion are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md)
for the PR flow and the CLA (signing is automatic on your first PR).

## AI-assisted development

This project is developed by a human maintainer working with AI coding assistants;
AI-assisted commits carry `Co-Authored-By` trailers naming the model. Approach,
accountability, and provenance: [AI_DISCLOSURE.md](AI_DISCLOSURE.md).

## License

[AGPL-3.0](LICENSE) — this covers the build tooling, scripts, and
configuration in this repository. The OpenWrt distribution and the upstream
packages the image assembles retain their own licenses.
