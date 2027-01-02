# malir

<img src="assets/logo.png" alt="malir icon" width="96">

A collection of scripts to simplify the install of [Malcolm][mal] for incident response (IR). The goal of this project is to have an installation of Malcolm with most tools installed, not a small and minimal installation.

## Installation

The installer requires Debian 13 on arm64, for example in a virtual machine on an Apple M1 or later. It stops on other systems. It's recommended to use a virtual machine.

Start by cloning the repository and entering it. If you don't have git installed start with **sudo apt install -y git**. The script assumes that the repo is checked out in your home directory.

    cd
    git clone https://github.com/reuteras/malir.git
    cd malir

Before the installation is finished you will have to reboot the computer one time (updated settings and group memberships). You have to rerun the **install.sh** script after logging out and rebooting the computer. The **install.sh** script will tell you when to logout and reboot. To start the process run the following command in the malir directory.

    ./install.sh

After the installation is finished you can optionally run the following command to install some additional tools. See the script for more information.

    ./tools.sh

Other scripts:

- api-query.sh - Lists user agents, DNS queries and more from an uploaded PCAP.
  See [Query the results](#query-the-results).
- clean.sh - Free disk space: Docker build cache, apt package cache, unused
  packages and old systemd journal logs. Shows the size of each and asks before
  cleaning it (`-y` cleans everything without asking). Docker images are kept.
  The installer offers to run it when the installation is done.
- download-test-pcaps.sh - Downloads some sample pcaps from
  [Malware-Traffic-Analysis.net][maw] to `~/Downloads/malir-pcaps`.
- generate-tor-exit-intel.sh - Generates a date-specific Zeek intelligence file
  containing Tor exit nodes.
- update.sh - Updates Zeek feeds. Must restart Malcolm afterwards.
- upgrade.sh - Upgrades Malcolm to the version in **install.sh**. See
  [Upgrade Malcolm](#upgrade-malcolm).

### Tor exit-node intelligence

After Malcolm has been installed, generate Tor exit-node intelligence for the
date represented by the investigation PCAP:

    ./generate-tor-exit-intel.sh YYYY-MM-DD

The script downloads the official monthly Tor Project CollecTor archive and
combines every exit-list snapshot for that day. It writes the deduplicated Zeek
intelligence file to `~/Malcolm/zeek/intel/Tor/` and records the source archive,
SHA-256 digest and item counts under `~/.config/malir/tor-exit-intel/`.

This script does not require Malcolm's containers to be rebuilt. Run it after
installation and before starting Malcolm or uploading the PCAP. If Malcolm is
already running, restart it before processing the PCAP so Zeek regenerates its
intelligence loader.

## Usage

The username is `admin` and the default password is `password`, which is meant for
quick tests. Change the password for production use, or if other computers can
reach the VM. Set `MALIR_ADMIN_PASSWORD` in the environment before you run
**install.sh** the first time to use another password from the start. It must have
at least 8 characters. To change the password of an existing installation:

1. Run `./scripts/auth_setup` in `~/Malcolm`.
2. Run `./install.sh` in `~/malir` to update NFA. It asks for the new password.
3. Restart Malcolm.

The Arkime secret is random on new installations. Set
`MALIR_ARKIME_PASSWORD_SECRET` to choose it.

[NFA][nfa] logs in with the same admin password. If you use another password than
the default, set `MALIR_ADMIN_PASSWORD` when rerunning **install.sh** after the
reboot too, otherwise the script asks for it.

### Upgrade Malcolm

A daily workflow opens a pull request when Malcolm or Alkeme has a new release.
After it is merged, take a snapshot of the VM and run the following commands to
upgrade an existing installation:

    cd ~/malir
    git pull
    ./upgrade.sh

The script stops Malcolm, checks out the new version, applies your settings and
malir's changes to it and rebuilds the containers. Passwords, certificates and
data are kept. If it is interrupted during the build, run **install.sh** to
continue. Start Malcolm again when it is done.

The old configuration is saved in `~/.config/malir/upgrades/`, readable only by
you since it contains passwords. Changes that you made yourself in files that are
part of Malcolm's Git repository are not applied to the new version. They are
saved in `local-changes.patch` in the same place.

### Releases

When a new Malcolm version is merged, a workflow publishes a [release][rel] of
malir with the same version number. Other changes, such as a new version of
Alkeme or NFA, don't make a release of their own.

### Update NFA

The NFA commit is pinned by the `resources/nfa` Git submodule. Dependabot checks
for new commits daily and its pull requests are merged automatically when the
checks pass. The submodule doesn't have to be checked out. To update an existing
installation, which also rebuilds the NFA image, run the following commands and
restart Malcolm:

    cd ~/malir
    git pull
    ./install.sh

### Start

Start Malcolm:

    cd ~/Malcolm
    ./scripts/start

To check when Logstash is up and running you can run the following command in a separate terminal.

    cd ~/Malcolm; clear; ./scripts/logs | grep "Pipelines running"

Some useful Malcolm links on 127.0.0.1:

- [Capture File and Log Archive Upload][lup]
- [Arkime sessions][las]
- [Dashboards][lda]
- [Extracted files][lef]
- [User admin][luf]
- [Host and Network Segment Name Mapping][lhn]

To upload files via command line connect to **sftp://USERNAME@localhost:8022/files/**.

### Query the results

**api-query.sh** counts the most common values in an uploaded PCAP with
[Malcolm's API][api]: user agents, DNS queries, TLS server names, JA4
fingerprints and Malcolm's severity tags. It only reads data.

    ./api-query.sh tags
    ./api-query.sh all -t case42
    ./api-query.sh dns -t case42 -f 2022-03-21T14:00:00Z -T 2022-03-21T15:00:00Z

Give every upload a unique tag in the upload form. Malcolm also creates tags from
the file name, but splits it at `,`, `-` and `_`. The file
`2022-03-21-traffic.pcap` gets the tags `2022`, `03`, `21` and `traffic`, which
other uploads can share.

The time is when the packets were captured, not when they were uploaded. Use `-j`
for JSON output and `-h` to see all options. The script uses
`MALIR_ADMIN_PASSWORD` or the default password, and asks for the password if it
was changed.

### Alkeme

The installer adds [Alkeme][alkeme], Arkime's terminal interface. After Malcolm
has started, connect through Malcolm's local nginx proxy with the configured
credentials:

    alkeme https://localhost/arkime --auth basic --user admin:password

## Solutions

### Docker build failures

Building Malcolm's containers often fails on the first try. The installer retries
the build automatically, cleaning Docker caches between attempts:

1. First attempt uses the existing build cache.
2. Before the second attempt, dangling build cache and dangling images are removed.
3. Before later attempts, all build cache and dangling images are removed.

Images that were built successfully are kept, so a retry only rebuilds what is
missing. The number of attempts defaults to 3 and can be changed with
`MALIR_BUILD_ATTEMPTS`:

    MALIR_BUILD_ATTEMPTS=5 ./install.sh

The output of each attempt is saved in `~/.config/malir/build-logs/`. If every
attempt fails, rerun **install.sh** to continue.

Malcolm's `scripts/build.sh` does not check the exit status of
`docker compose build`, so the installer runs it with
`resources/docker-build-status.sh` as `MALCOLM_CONTAINER_RUNTIME`. That script
passes every call through to `docker` and records the build's exit status.

### DNS problems during the build

The build uses the DNS servers of the VM. If lookups fail during the build, set
`MALIR_BUILD_DNS` to use another server. `/etc/resolv.conf` is restored after the
build:

    MALIR_BUILD_DNS=9.9.9.9 ./install.sh

Older versions of malir changed the DNS server to `8.8.8.8` permanently. Check
`/etc/resolv.conf` if you installed with one of them.

### GitHub API rate limits

The nginx documentation build (Jekyll) queries the GitHub API and can fail when
unauthenticated requests are rate limited. The installer passes a GitHub token
to Malcolm's build as a BuildKit secret, so it is not stored in the image
history or written to disk. The token is taken from, in order:

1. The `GITHUB_TOKEN` environment variable
2. `gh auth token` if the GitHub CLI is installed and logged in
3. A hidden prompt (press enter to skip)

A fine-grained token with no extra permissions is enough:

    export GITHUB_TOKEN="$(gh auth token)"
    ./install.sh

## Changes to files in Malcolm

Containers are built with `docker-compose-dev.yml` as the argument to `~/Malcolm/scripts/build.sh`. The following scripts are run that can change files in Malcolm:

- ~/Malcolm/scripts/install.py
- ~/Malcolm/scripts/control.py

Changed files:

- ~/Malcolm/config/arkime-secret.env - Add password for MaxMind
- ~/Malcolm/zeek/intel/Zeek-Intelligence-Feeds/main.zeek - Add feeds from Critical Path Security
- ~/Malcolm/nginx/nginx.conf - Add `nfa` to the proxy
- ~/Malcolm/arkime/etc/config.ini - Modify settings for Arkime
- ~/Malcolm/arkime/etc/config-local.ini - Add this file

### Test the changes

CI runs `ci/test-upgrade.sh`, which tests the upgrade from the previous Malcolm
release, and `ci/test-malcolm-patches.sh`, which makes these changes to a fresh clone
of the pinned Malcolm version, checks the Docker Compose files and starts the
pinned NFA commit. Only the NFA image is built. The scripts work in a temporary
directory, but need Docker and the packages listed in the workflow. Do not run
it on a computer where Malcolm is installed, since it replaces the NFA image.

CI also runs [bats](https://github.com/bats-core/bats-core) tests in `tests/`
for `ci/update-version.sh` and `generate-tor-exit-intel.sh`. They stub `gh` and
`curl`, so they are safe to run anywhere with GNU tools: `bats tests/`.

## Backlog

Ideas and planned improvements are tracked as [issues][iss]. The scope is to
improve the Malcolm installation inside an investigation VM. Case management, VM
creation and evidence handling are out of scope.

  [alkeme]: https://arkime.com/alkeme
  [api]: https://malcolm.fyi/docs/api.html
  [iss]: https://github.com/reuteras/malir/issues
  [las]: https://127.0.0.1/sessions
  [lda]: https://127.0.0.1/dashboards
  [lef]: https://127.0.0.1/extracted-files/
  [lhn]: https://127.0.0.1/name-map-ui/
  [luf]: https://127.0.0.1:488/
  [lup]: https://127.0.0.1/upload
  [mal]: https://github.com/idaholab/Malcolm
  [maw]: https://www.malware-traffic-analysis.net/
  [nfa]: https://github.com/reuteras/nfa
  [rel]: https://github.com/reuteras/malir/releases
