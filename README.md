BobHasAnewLinuxDistro
=====================

Bash installer driven by a JSON catalog.

* Engine: ``main.sh``
* Catalog: ``catalog.json`` (local; gitignored)
* Template: ``catalog.example.json``

Tested on Fedora Workstation x86_64. Debian/arch are detected;
mark RPM-only items with ``"distros": ["fedora"]``.

Quick start
-----------

* Clone::

      git clone https://github.com/bobbrent/BobHasAnewLinuxDistro.git
      cd BobHasAnewLinuxDistro
      cp catalog.example.json catalog.json
      bash main.sh

* Flags::

      bash main.sh --dry-run
      bash main.sh --all
      bash main.sh --category desktop
      bash main.sh --verify
      bash main.sh --self-test
      bash main.sh --list

* ``BOB_CATALOG`` — catalog path (default ``./catalog.json``)
* ``BOB_ROOT`` — logs/reports
  (default ``~/Downloads/Installers/BobHasAnewLinuxDistro``)

Remote install
--------------

* Catalog, then script::

      mkdir -p ~/bob-setup && cd ~/bob-setup
      wget -qO catalog.json \
        https://raw.githubusercontent.com/bobbrent/BobHasAnewLinuxDistro/master/catalog.example.json
      wget -qO main.sh \
        https://raw.githubusercontent.com/bobbrent/BobHasAnewLinuxDistro/master/main.sh
      bash main.sh

* Pipe::

      BOB_CATALOG="$PWD/catalog.json" wget -qO- \
        https://raw.githubusercontent.com/bobbrent/BobHasAnewLinuxDistro/master/main.sh | bash

Requirements
------------

* Non-root user (sudo as needed)
* ``python3``, package manager, ``wget`` or ``curl``
* x86_64
* Not Atomic/ostree

Catalog
-------

Required fields: ``category``, ``name``, ``method``, ``target``.  
Optional: ``extra``, ``alt``, ``distros``, ``targets``, ``archive``, ``post``.

* Example::

      {
        "version": "2.3.0",
        "items": [
          {
            "category": "base",
            "name": "Base tools",
            "method": "pkg",
            "target": "curl wget ca-certificates"
          },
          {
            "category": "desktop",
            "name": "Obsidian",
            "method": "flatpak",
            "target": "md.obsidian.Obsidian"
          }
        ]
      }

Methods
-------

* ``pkg`` — dnf / apt / pacman
* ``flatpak``, ``snap``
* ``repo``, ``repo_file``, ``rpm_url``
* ``script`` — upstream HTTPS installer
* ``node``, ``dotnet``, ``git``, ``composer``
* ``appimage``, ``archive``
* ``gnome`` — Shell extensions
* ``service`` — systemd
* ``manual`` — skipped

* ``distros`` — family filter
* ``targets`` — per-distro package names
* ``post`` — after install (also when already ``PRESENT``):
  managed ``files``, optional ``service``, optional ``script_file``
  (+ ``check`` for inventory/dry-run). Scripts live next to the catalog
  (no ``|`` in inline script bodies — use ``script_file``).

Examples
--------

* Flatpak::

      {
        "category": "development",
        "name": "GitHub Desktop",
        "method": "flatpak",
        "target": "io.github.shiftey.Desktop",
        "alt": "cmd:github-desktop"
      }

* RPM repo::

      {
        "category": "development",
        "name": "Visual Studio Code",
        "method": "repo",
        "target": "code",
        "extra": "code;https://packages.microsoft.com/yumrepos/vscode;https://packages.microsoft.com/keys/microsoft.asc",
        "distros": ["fedora"]
      }

* GNOME extension::

      {
        "category": "gnome",
        "name": "Dash to Dock",
        "method": "gnome",
        "target": "dash-to-dock@micxgx.gmail.com",
        "extra": "on"
      }

* Post-install config (idempotent file + service)::

      {
        "category": "network",
        "name": "Tor",
        "method": "pkg",
        "target": "tor",
        "post": {
          "files": [
            {
              "path": "/etc/tor/torrc",
              "mode": "0644",
              "content": "SocksPort 9050\\nRunAsDaemon 1\\n"
            }
          ],
          "service": {
            "unit": "tor.service",
            "scope": "system",
            "action": "enable-restart"
          }
        }
      }
