# SONiC Linux VS Image Builder

Automated build script for [SONiC](https://sonic-net.github.io/SONiC/) Virtual Switch (VS) images with [Zero Touch Provisioning (ZTP)](https://github.com/sonic-net/SONiC/blob/master/doc/ztp/ztp.md) enabled.

## Prerequisites

- **OS**: Linux (tested on Ubuntu)
- **Docker**: Installed and running (current user must have Docker access)
- **Git**: For cloning the SONiC build repository
- **Make**: GNU Make
- **uv**: Python package manager ([install guide](https://docs.astral.sh/uv/getting-started/installation/))
- **Disk**: ~300 GB free space
- **RAM**: 8 GB minimum recommended

## Quick Start

```bash
./build-sonic-vs.sh
```

This clones [sonic-buildimage](https://github.com/sonic-net/sonic-buildimage) on the `202505` branch, enables ZTP, and builds the VS image. The build takes several hours.

## Usage

```
Usage: build-sonic-vs.sh [OPTIONS]

Options:
  -d <dir>      Build directory (default: ./sonic-buildimage)
  -b <branch>   Git branch to build (default: 202505)
  -j <jobs>     Parallel build jobs (default: nproc)
  -h            Show this help message
```

### Examples

```bash
# Build with defaults
./build-sonic-vs.sh

# Use a different branch and build directory
./build-sonic-vs.sh -b 202411 -d /data/sonic-build

# Limit to 4 parallel jobs
./build-sonic-vs.sh -j 4
```

## What the Script Does

1. Checks prerequisites (git, docker, make, uv, disk space, RAM)
2. Loads the `overlay` kernel module if not already loaded
3. Creates a Python virtual environment and installs build dependencies (`jinjanator` for `j2` CLI)
4. Clones `sonic-buildimage` (or reuses an existing clone)
5. Patches `Makefile.work` to use `--network=host` for Docker builds (fixes DNS resolution issues with BuildKit)
6. Overrides default Azure mirrors with `deb.debian.org` for reliability
7. Runs `make init` and `make configure PLATFORM=vs` (Bookworm only, skips legacy Buster/Bullseye)
8. Enables ZTP in `rules/config` (disabled by default in SONiC)
9. Builds `target/sonic-vs.img.gz`

## Output

On success, the image is written to:

```
sonic-buildimage/target/sonic-vs.img.gz
```

## Notes

- The script is idempotent — it reuses an existing clone if present.
- Do not run the build as root; SONiC's build system does not support it. The only `sudo` usage is for `modprobe overlay`.
- ZTP enable logic handles three cases: uncommenting a commented-out line, no-op if already enabled, or appending if the setting is missing entirely.
