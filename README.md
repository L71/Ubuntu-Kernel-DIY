# Linux Upstream Kernel (.deb) Builder

Build a Linux kernel from the latest upstream **stable** release and
package it as an installable `.deb` for Debian and Ubuntu servers.

## Disclaimer

This is a proof-of-concept, created and tested in my home lab. The resulting packages seem to behave as intended but nothing has been extensively tested.

Built using Qwen3.6/4 and Claude Opus 5.6.

## Overview

The objective is to build a minimal but fully functional kernel for server use, with both monolithic and modular versions. The kernel should support:

- KVM guest/virtio + common PC desktop and server hardware, no wireless hardware support needed
- all common server IP protocols and use cases like firewalling, routing etc.
- containers (docker, podman, kubernetes) with all security features enabled
- Linux kernel security features, AppArmor, cgroups, namespaces and others
- the most common storage types and filesystems
- the latest Ubuntu LTS release (26.04) as the primary target, plus the latest Ubuntu non-LTS release and Debian 13.

The kernel builder has two versions: a shell script and an Ansible playbook.
They are equally supported and produce the same output. They both use the same
kernel config files.

Build host: A recent release of Debian (latest stable) or Ubuntu (latest LTS). The `dpkg-buildpackage` tooling and `debhelper` version must be compatible with the target Debian/Ubuntu release.


## Quick start

### 1. Build dependencies (install once, requires root)

You can install them manually:

```bash
sudo apt install build-essential flex bison libssl-dev libelf-dev bc \
  dpkg-dev debhelper fakeroot ccache rsync gpg libdw-dev curl jq xz-utils dwarves
```

Or let the build script do it:

```bash
sudo ./build-kernel.sh --install-deps
```

The Ansible playbook can do the same:

```bash
ansible-playbook -i ansible/inventory.yml ansible/playbook.yml -t install_deps
```

**Note:** `--install-deps` runs `sudo apt-get install` and then exits. The Ansible playbook when invoked with `-t install_deps` will also exit after installation. Neither of them will continue and build the kernel.


### 2. Build

```bash
./build-kernel.sh
```

This downloads the latest kernel from the `stable` branch, configures it using
`config/kernel.fragment`, compiles, and packages
it. Output lands in `out/modular/`.

This builds a conventional modular kernel. For the same feature set with
everything built in, use `./build-kernel.sh --monolithic` — see
[Modular or monolithic](#modular-or-monolithic).

### 3. Install on a target

```bash
scp out/modular/linux-image-*.deb <target>:
ssh <target> 'sudo apt install ./linux-image-*.deb'
ssh <target> 'sudo reboot'
```

## build-kernel.sh usage

```
./build-kernel.sh [OPTIONS]

Options:
  --branch <stable|longterm|mainline>   Kernel branch to track  (default: stable)
  --version <X.Y.Z>                     Pin to a specific version (overrides --branch)
  --modular                             Build drivers as modules (default)
  --monolithic                          Build everything into the kernel, no modules
  --localversion <SUFFIX>               LOCALVERSION suffix (default: -kernel.org,
                                        or -kernel.org-monolithic with --monolithic)
  --jobs <N>                            Parallel make jobs (default: nproc)
  --install-deps                        Install build dependencies via apt
  --clean                               Clean build dir before building
  --dry-run                             Resolve version and exit
  --help                                Show this message
```

## Configuration

### config/kernel.fragment

This is the **single source of truth** for which features the kernel has. It is
merged on top of `defconfig` via `scripts/kconfig/merge_config.sh`. The default
modular build uses it as-is; the monolithic build converts it first
(see [Modular or monolithic](#modular-or-monolithic)).

Key settings:

- `CONFIG_MODULES=y` — drivers are modules (`=m`); the monolithic build changes
  this to `n` and builds everything in
- `CONFIG_LOCALVERSION_AUTO=n` — deterministic package naming (LOCALVERSION is
  set via `--localversion`)
- **Containers**: overlayfs, cgroup v2, CPU limits (`CFS_BANDWIDTH`), memory
  limits (`MEMCG`), I/O limits (`BLK_DEV_THROTTLING`), PSI, BPF/JIT with BTF,
  namespaces, bridge/veth/macvlan/ipvlan, ipset and IPVS for Kubernetes
- **Security**: AppArmor (Ubuntu default), Yama, Landlock, Lockdown and BPF
  LSM — all enabled at boot via `CONFIG_LSM`; SELinux explicitly disabled
  (`CONFIG_SECURITY_SELINUX=n`) so AppArmor remains the sole default LSM;
  hardened usercopy, FORTIFY_SOURCE, init-on-alloc/free, shuffle-page allocator
- **Firewalling**: full netfilter/nftables (IPv4+IPv6) + iptables-legacy compat
  for UFW; conntrack + NAT + flow offload
- **Networking**: WireGuard + IPsec (IPv4+IPv6) + VXLAN + GENEVE + IPIP + TUN;
  NIC bonding + 802.1Q VLAN; BBR congestion control; socket monitoring via the
  netlink SOCK_DIAG interface (`ss`, `ss -K`); server NIC drivers for Mellanox
  ConnectX-3/4+, Broadcom NetXtreme II/C/E and Emulex OneConnect
- **Storage**: LVM thin provisioning, MD RAID (0/1/10/456), NVMe, AHCI SATA
  (Marvell + modern controllers), VirtIO block; hardware RAID/SAS controllers
  (MegaRAID/PERC, LSI SAS, HPE Smart Array, Adaptec), Intel VMD, iSCSI and
  NVMe/TCP initiators; ext4, XFS, Btrfs, NFS and SMB clients; squashfs with XZ
  decompression (required for Ubuntu snap packages, which are XZ-compressed squashfs)
- **KVM guest**: virtio-net/blk/pci/console/balloon, memory hotplug, virtio-rng
- **KVM host**: Intel VT-x and AMD-V, vhost-net/vsock, macvtap and VFIO PCI
  passthrough (on Intel, passthrough needs `intel_iommu=on` at boot)
- **Physical-server**: IPMI (in-band KCS/SMIC, poweroff, watchdog), Intel, AMD
  and QEMU i6300esb hardware watchdogs, TPM 2.0 (CRB/TIS), ECC memory reporting (AMD64, Xeon Scalable generations)
- **Performance**: Transparent HugePages, CPU frequency scaling (Intel P-state /
  AMD P-state), CPU mitigations, performance governor
- **No wireless**: `CONFIG_WLAN=n` / `CONFIG_WIRELESS=n` — servers don't need
  it, and the WLAN menu's `default y` would otherwise drag the whole wireless
  stack in

### Modular or monolithic

| | Modular (default) | Monolithic |
|---|---|---|
| Build | `./build-kernel.sh` | `./build-kernel.sh --monolithic` |
| Playbook | (default) | `-e modular=false` |
| Fragment | `kernel.fragment` as-is | `kernel.fragment` with `=m` changed to `=y` |
| Kernel name | `<ver>-kernel.org` | `<ver>-kernel.org-monolithic` |
| Output | `out/modular/` | `out/monolithic/` |
| Initramfs | **required** | optional |
| Extra package | `linux-headers` (only needed for DKMS) | — |

Both kernels are built from `config/kernel.fragment`, so they have the same
features. To add or remove one, edit that file only:

- `=m` — the normal choice for drivers, filesystems and protocols
- `=y` — options that only offer y/n, and what must always be built in
- `=n` — options `defconfig` would otherwise enable

For the monolithic kernel, `scripts/make-monolithic.sh` writes a converted copy to
the build directory: `=m` becomes `=y`, `CONFIG_MODULES` becomes `n` and the
`CONFIG_MODULE_*` options are dropped. Line numbers stay the same as in
`kernel.fragment`.

Both kernels can be installed side by side and selected in grub. Differences to
expect with the modular one:

- Some modules are not loaded automatically. Kubernetes hosts, for example, need
  `br_netfilter` in `/etc/modules-load.d/` (Docker loads it itself).
- In-kernel assembly of old 0.90-metadata RAID arrays (`MD_AUTODETECT`) is not
  available; `mdadm` assembles arrays from the initramfs instead.
- Modules are compressed with xz, not zstd. Ubuntu 26.10 builds its initramfs
  with dracut, where `modprobe` is BusyBox and cannot unpack zstd; the boot then
  stops in emergency mode with `unknown filesystem type 'ext4'`.
- Modules are signed with a key generated in the build tree. Unsigned modules
  still load, but taint the kernel.

### Maintaining the fragment across kernel bumps

After each kernel version bump (e.g. 7.3 → 7.4):

1. Rebuild with the new version
2. Boot on your target hardware
3. Compare `dmesg` / `lspci` / `lsblk` against the running distro kernel
4. Add any missing drivers to `config/kernel.fragment`
5. Rebuild and re-test

The fragment is intentionally kept small — only what your hardware needs.

`olddefconfig` silently drops or overrides fragment lines whose symbols were
renamed or removed, have unmet dependencies, or are selected by something else.
Both `build-kernel.sh` and the playbook therefore run `scripts/check-config.sh`
before compiling, and stop with a list of the affected lines. To run it alone:

```bash
# modular
scripts/check-config.sh config/kernel.fragment src/linux-<ver>/..build-modular/.config
# monolithic: check against the converted copy
scripts/check-config.sh src/linux-<ver>/..build/monolithic.fragment \
  src/linux-<ver>/..build/.config
```

A failure on `CONFIG_DEBUG_INFO_BTF` usually means `pahole` (package `dwarves`)
is missing on the build host.

## Ansible automation

`ansible/playbook.yml` builds the kernel on the build host (localhost).
All build steps are performed directly by Ansible tasks (version resolution,
download, GPG verification, config, compilation, packaging) — no callout to
`build-kernel.sh`. The standalone `build-kernel.sh` is kept for reference and
compatibility. Both build paths are equally supported and produce the same
output.

```bash
# Install dependencies (needed once, this task will run installations as root):
ansible-playbook -i ansible/inventory.yml ansible/playbook.yml -t install_deps

# Full build:
ansible-playbook -i ansible/inventory.yml ansible/playbook.yml

# Dry run — resolve version, download tarball, verify signature:
ansible-playbook -i ansible/inventory.yml ansible/playbook.yml -t check

# Override variables:
ansible-playbook -i ansible/inventory.yml ansible/playbook.yml \
  -e kernel_branch=longterm
ansible-playbook -i ansible/inventory.yml ansible/playbook.yml \
  -e kernel_version=7.4.0
ansible-playbook -i ansible/inventory.yml ansible/playbook.yml \
  -e clean_build=true

# Monolithic kernel:
ansible-playbook -i ansible/inventory.yml ansible/playbook.yml \
  -e modular=false
```

### Setup

1. Install ansible in a venv (e.g. `python3 -m venv ansible-venv && source ansible-venv/bin/activate`)
2. Install build dependencies on the build host
3. Customize `ansible/vars/main.yml` if needed

### Variables (`ansible/vars/main.yml`)

| Variable | Default | Description |
|---|---|---|
| `kernel_branch` | `stable` | Branch to track (`stable`, `longterm`, `mainline`) |
| `kernel_version` | `""` | Pinned version (overrides `kernel_branch`) |
| `modular` | `true` | build drivers as modules; `false` builds the monolithic kernel |
| `localversion` | `-kernel.org` | LOCALVERSION suffix; `-kernel.org-monolithic` when `modular=false` |
| `num_jobs` | `nproc` | parallel make jobs (auto-detected on playbook run) |
| `clean_build` | `false` | remove source tree before extracting |

## Architecture

### Build pipeline (playbook)

```
playbook.yml
  ├─ Resolve latest version from kernel.org/releases.json
  ├─ Download tarball + .tar.sign into cache/
  ├─ GPG verify signature (mandatory; keys/kernel-release-signing.asc)
  ├─ Extract to src/linux-<ver>/
  ├─ defconfig → merge config fragment → olddefconfig
  │    (monolithic: scripts/make-monolithic.sh converts the fragment first)
  ├─ scripts/check-config.sh — stop if any fragment line did not take effect
  ├─ make -jN all
  └─ make bindeb-pkg → out/<variant>/ (linux-image deb, linux-headers deb
     if modular, linux-libc-dev deb, linux-upstream .buildinfo + .changes)
```

### Package contents

`make bindeb-pkg` produces these files in `out/modular/` (or `out/monolithic/`):

| File | Purpose |
|---|---|
| `linux-image-<ver><localver>_<ver>-1_amd64.deb` | Kernel image + boot files (see below) |
| `linux-headers-<ver><localver>_<ver>-1_amd64.deb` | Headers for building extra modules, e.g. DKMS (modular only) |
| `linux-libc-dev_<ver>-1_amd64.deb` | Kernel UAPI headers (`/usr/include/linux/`, `/usr/include/asm/`) |
| `linux-upstream_<ver>-1_amd64.buildinfo` / `.changes` | Package metadata (not a runtime package) |

The `linux-image-<ver><localver>` `.deb` installs:

| File | Purpose |
|---|---|
| `/boot/vmlinuz-<ver>` | Kernel image |
| `/boot/System.map-<ver>` | Kernel symbol map |
| `/boot/config-<ver>` | Build-time kernel config |
| `/lib/modules/<ver>/` | Kernel modules and their metadata (monolithic: only `modules.builtin`) |

`linux-libc-dev` ships the kernel's userspace API (UAPI) headers — useful for
compiling userspace programs or kernel modules against this exact kernel version.
It is harmless on production servers and adds ~1.5 MB. To skip it, remove the
`linux-libc-dev*.deb` files from the output directory after the build.

The `.deb`'s postinst only `run-parts` over the *target's* hook directories
(`/etc/kernel/postinst.d` and `/usr/share/kernel/postinst.d`); the package
itself ships no hooks. What happens at install time therefore depends on hook
packages installed on the target:

- `initramfs-tools` (Ubuntu's default) ships an initramfs hook, so an
  `/boot/initrd.img-<ver>` is generated at install time
- `grub2-common` ships `zz-update-grub`, so the grub entry is updated

On a minimal target with neither package, nothing is regenerated — you must run
`update-initramfs` / `update-grub` manually. The modular kernel does not boot
without an initramfs.

### Kernel vs distro

- The `.deb` has **no runtime Depends** on distro packages, so it installs on
  any Debian-based system without conflicts
- The existing distro kernel is **not removed** — the new entry appears in
  grub alongside it (grub sorts by version, new kernel boots first)
- Rollback: select the old kernel from the grub menu, or `apt remove
  linux-image-<ver>`

## Known issues

This section documents feature gaps, removed kernel options, and configuration
notes relevant to the current build (7.3 stable, Ubuntu 26.04 targets).

### Kernel config options UFW depends on (7.3 stable)

Options that matter for UFW on Ubuntu 26.04 or 26.10 targets:

- **IPv6 routing-header match (`-m rt`)** — used by UFW's `before6.rules`. The
  symbol is `CONFIG_IP6_NF_MATCH_RT` (there is no `NETFILTER_XT_MATCH_RT`), and
  it is enabled in the fragment.

- **Hop-limit match (`-m hl`)** — enabled via `CONFIG_NETFILTER_XT_MATCH_HL`.
  It works with `iptables-nft` without module support, so `before6.rules` needs
  no edits for it.

- **`CONFIG_NF_TABLES_IPV4` / `CONFIG_NF_TABLES_IPV6`** — these nftables
  table backends have no default value in Kconfig and are not set in the x86
  defconfig. Without them, `nf_tables` is compiled but cannot create tables
  for either IP family.

  **Fix:** Set both to `=y` in the config fragment (done in this repo).

**Fallback for UFW:** if IPv6 rules still fail to load, `IPV6=no` in
`/etc/default/ufw` avoids them. UFW documents that this drops all IPv6 traffic
except loopback, so only use it on hosts that don't need IPv6.

### kexec / kdump

This kernel enables `CONFIG_KEXEC=y` and `CONFIG_CRASH_DUMP=y` (the default
x86_64 defconfig has kexec disabled). With these enabled:

- `kexec -l --initrd=/boot/initrd.img --append="..." --exec` can fast-reboot
- `kdump`/`kdump-tools` can capture crash dumps via the kexec'd kernel
- Rollback: if you don't need kexec, set `CONFIG_KEXEC=n` and `CONFIG_CRASH_DUMP=n`
  in the fragment and rebuild.

### AppArmor

`CONFIG_SECURITY_APPARMOR=y` is built in (Ubuntu's default LSM). If your targets
run SELinux-only (RHEL-style), you can drop AppArmor and Yama from the fragment.
Landlock (`CONFIG_SECURITY_LANDLOCK=y`) is also built in — it enables seccomp-like
filesystem sandboxing for unprivileged processes.

### Ubuntu-only AppArmor features

Ubuntu patches extra AppArmor features into its own kernels. They are not in the
kernel.org source, so no config option can enable them. This affects both the
modular and the monolithic kernel.

- **Unprivileged user namespace restriction** (on by default since Ubuntu 24.04):
  programs without an AppArmor profile are not restricted when ordinary users
  create user namespaces. That exposes more kernel code to local users, which
  matters mostly on hosts with untrusted users or code. Each boot logs this
  harmless message:

  ```
  Couldn't write '1' to 'kernel/apparmor_restrict_unprivileged_userns', ignoring: No such file or directory
  ```

  AppArmor profiles still work, and can deny user namespace creation to the
  programs they cover.

  **Workaround:** `user.max_user_namespaces = 0` in `/etc/sysctl.d/` disables user
  namespaces entirely, also for root. Do not use it with rootless Podman/Docker,
  Docker `userns-remap` or Kubernetes pods with user namespaces. It can also
  affect systemd services that use `PrivateUsers=`, so test it first.

- **Snap network rules**: snapd reports `apparmor is enabled but some kernel
  features are missing: network`, so network rules for snaps may not be fully
  enforced.

### MLX4 debug output

`CONFIG_MLX4_DEBUG=y` cannot be turned off from the fragment: its Kconfig prompt
is gated behind `CONFIG_EXPERT` (which is off), so Kconfig falls back to
`default y`. Forcing it off would require `CONFIG_EXPERT=y`, which drops
`CONFIG_LPC_ICH` and weakens KASLR (`RANDOMIZE_MEMORY_PHYSICAL_PADDING`
0xa → 0x1) — a disproportionate trade, so the verbose debug output stays.

## Notes

- **UEFI boot**: The kernel installs to `/boot/` correctly, but the EFI boot
  entry must be created separately (`efibootmgr` or manual EFI binary copy) if
  the target uses UEFI. The `grub-pc` installer used by `apt install` on cloud
  VMs only configures BIOS mode.
- **Secure Boot**: This build produces an unsigned kernel. It requires Secure
  Boot to be disabled on the target.
- **Build time**: ~15-30 minutes on a 4-core host (kernel compilation only;
  packaging is sequential). ccache speeds up repeated builds.
- **Cache**: `cache/` keeps one tarball and its signature per kernel version and a
  small `releases-<ver>.json` snapshot per version (provenance: which releases
  list produced which version). Old cache entries are safe to delete.
