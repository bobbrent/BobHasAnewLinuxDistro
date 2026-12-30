#!/usr/bin/env bash
#
# main.sh - BobHasAnewLinuxDistro installer engine
#
# Copyright (C) 2026 Bob
#
# Catalog-driven package installer. main.sh is the engine;
# catalog.json (local) lists what to install. See catalog.example.json.
#
set -uo pipefail
umask 077
APP=BobHasAnewLinuxDistro
VERSION=2.3.3
ROOT="${BOB_ROOT:-$HOME/Downloads/Installers/$APP}"
INSTALLERS="$ROOT/installers"; LOGS="$ROOT/logs"; REPORTS="$ROOT/reports"; CACHE="$ROOT/cache"
export PATH="$HOME/.local/bin:$PATH"
DRY=0; COLOR=0; USE_SUDO=0
[[ -t 1 && ${TERM:-dumb} != dumb && ! -v NO_COLOR ]] && COLOR=1
C_RESET='' C_GREEN='' C_RED='' C_YELLOW='' C_CYAN='' C_BLUE='' C_DIM='' C_BOLD=''
if (( COLOR )); then
    C_RESET=$'\e[0m'; C_GREEN=$'\e[92m'; C_RED=$'\e[91m'; C_YELLOW=$'\e[93m'
    C_CYAN=$'\e[96m'; C_BLUE=$'\e[94m'; C_DIM=$'\e[2m'; C_BOLD=$'\e[1m'
fi
ROWS=(); DOWNLOADS=(); DETAIL=''; GNOME_MAJOR=''; GNOME_BACKUP=''; FNM_READY=0; DOTNET_READY=0
FLATPAK_READY=0; SNAP_READY=0; RESTART_NEEDED=0
LOG=''; REPORT=''
LIVE=0; TTY=/dev/tty; UI_LINES=(); HEADER_META=''; PROGRESS_TAG=''; UI_TRIM=1
DISTRO_FAMILY=''; PKG_BIN=''
MENU_MODES=(); MENU_LABELS=()

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
CATALOG_FILE="${BOB_CATALOG:-$SCRIPT_DIR/catalog.json}"
CATALOG=()

#
# Live TUI: paint into /dev/tty so stdout can stay on the log file.
#
ui_paint() {
    (( LIVE )) || return 0
    local rows cols max n start=0 line left right pad
    local -a view=()
    rows=$(stty size <"$TTY" 2>/dev/null | awk '{print $1}')
    cols=$(stty size <"$TTY" 2>/dev/null | awk '{print $2}')
    rows=${rows:-24}; cols=${cols:-80}
    max=$((rows - 10))
    (( max < 8 )) && max=8
    n=${#UI_LINES[@]}
    if (( UI_TRIM && n > max )); then start=$((n - max)); view=("${UI_LINES[@]:$start}"); else view=("${UI_LINES[@]}"); fi
    left="  v$VERSION"
    right=$HEADER_META
    pad=$(( cols - ${#left} - ${#right} ))
    (( pad < 2 )) && pad=2
    {
        printf '\033[H\033[2J\033[3J'
        printf '%s%s' "$C_CYAN" "$C_BOLD"
        cat <<'ART'
  ____        _     _   _                 _   _
 | __ )  ___ | |__ | | | | __ _ ___  __ _| \ | | _____      __
 |  _ \ / _ \| '_ \| |_| |/ _` / __|/ _` |  \| |/ _ \ \ /\ / /
 | |_) | (_) | |_) |  _  | (_| \__ \ (_| | |\  |  __/\ V  V /
 |____/ \___/|_.__/|_| |_|\__,_|___/\__,_|_| \_|\___| \_/\_/
                 LINUX DISTRO
ART
        printf '%s%s%s%s%*s%s%s%s\n' "$C_RESET" "$C_BLUE" "$left" "$C_RESET" "$pad" '' "$C_DIM" "$right" "$C_RESET"
        printf '%s------------------------------------------------------------%s\n' "$C_DIM" "$C_RESET"
        for line in "${view[@]}"; do printf '%s\n' "$line"; done
    } >"$TTY"
}
ui_line() {
    local line=$1
    printf '%s\n' "$line"
    if (( LIVE )); then UI_LINES+=("$line"); ui_paint; fi
}

#
# Distro family + package manager from /etc/os-release.
#
detect_distro() {
    local id like
    DISTRO_FAMILY=''; PKG_BIN=''
    [[ -r /etc/os-release ]] || return 1
    id=$(. /etc/os-release; printf '%s' "$ID")
    like=$(. /etc/os-release; printf '%s' "${ID_LIKE:-}")
    case " $like $id " in
        *' fedora '*|*' rhel '*|*' centos '*|*' rocky '*|*' alma '*) DISTRO_FAMILY=fedora; PKG_BIN=dnf;;
        *' debian '*|*' ubuntu '*) DISTRO_FAMILY=debian; PKG_BIN=apt-get;;
        *' arch '*) DISTRO_FAMILY=arch; PKG_BIN=pacman;;
        *)
            case $id in
                fedora|rhel|centos|rocky|almalinux) DISTRO_FAMILY=fedora; PKG_BIN=dnf;;
                debian|ubuntu|linuxmint|pop) DISTRO_FAMILY=debian; PKG_BIN=apt-get;;
                arch|manjaro|endeavouros) DISTRO_FAMILY=arch; PKG_BIN=pacman;;
                *) return 1;;
            esac
            ;;
    esac
    [[ -n $DISTRO_FAMILY && -n $PKG_BIN ]]
}

#
# Load catalog.json into CATALOG[] pipe-rows, filtered by distro family.
#
load_catalog() {
    local file=${1:-$CATALOG_FILE}
    [[ -f $file ]] || { echo "Missing catalog: $file" >&2; return 1; }
    [[ -n $DISTRO_FAMILY ]] || { echo 'Distro not detected.' >&2; return 1; }
    mapfile -t CATALOG < <(DISTRO_FAMILY="$DISTRO_FAMILY" python3 - "$file" <<'PY'
import json, os, re, sys
path = sys.argv[1]
family = os.environ["DISTRO_FAMILY"]
try:
    data = json.load(open(path, encoding="utf-8"))
except (OSError, ValueError) as e:
    print(f"Invalid JSON: {e}", file=sys.stderr)
    sys.exit(1)
items = data.get("items") if isinstance(data, dict) else data
if not isinstance(items, list) or not items:
    print("Empty or malformed catalog", file=sys.stderr)
    sys.exit(1)
required = ("category", "name", "method")
out_count = 0
for i, it in enumerate(items, 1):
    if not isinstance(it, dict):
        print(f"Item {i}: invalid object", file=sys.stderr)
        sys.exit(1)
    for key in required:
        val = it.get(key)
        if not isinstance(val, str) or not val or "|" in val:
            print(f"Item {i}: invalid field {key}", file=sys.stderr)
            sys.exit(1)
    distros = it.get("distros")
    if distros is not None:
        if not isinstance(distros, list) or not all(isinstance(x, str) for x in distros):
            print(f"Item {i}: invalid distros", file=sys.stderr)
            sys.exit(1)
        if family not in distros:
            continue
    method = it["method"]
    known = {
        "pkg", "dnf", "flatpak", "snap", "repo", "repo_file", "rpm_url",
        "script", "node", "dotnet", "git", "composer", "archive", "appimage",
        "service", "gnome", "manual",
    }
    if method not in known:
        print(f"Item {i}: unknown method: {method}", file=sys.stderr)
        sys.exit(1)
    if method == "dnf":
        method = "pkg"
    target = it.get("target", "") or ""
    targets = it.get("targets")
    if targets is not None:
        if not isinstance(targets, dict) or not all(isinstance(k, str) and isinstance(v, str) for k, v in targets.items()):
            print(f"Item {i}: invalid targets", file=sys.stderr)
            sys.exit(1)
        if family in targets:
            target = targets[family]
        elif not target:
            continue
    extra = it.get("extra", "") or ""
    alt = it.get("alt", "") or ""
    archive = it.get("archive")
    if archive is not None:
        if not isinstance(archive, dict):
            print(f"Item {i}: invalid archive", file=sys.stderr)
            sys.exit(1)
        for key in ("page", "file_regex", "url_template", "binary", "id"):
            if not isinstance(archive.get(key), str) or not archive[key]:
                print(f"Item {i}: archive.{key} required", file=sys.stderr)
                sys.exit(1)
        extra = json.dumps(archive, ensure_ascii=False, separators=(",", ":"))
        if "|" in extra:
            print(f"Item {i}: archive must not contain |", file=sys.stderr)
            sys.exit(1)
    post = it.get("post")
    post_json = ""
    if post is not None:
        if not isinstance(post, dict):
            print(f"Item {i}: invalid post", file=sys.stderr)
            sys.exit(1)
        files = post.get("files")
        service = post.get("service")
        script_file = post.get("script_file")
        check = post.get("check")
        if files is None and service is None and script_file is None:
            print(f"Item {i}: post requires files, service, and/or script_file", file=sys.stderr)
            sys.exit(1)
        if script_file is not None:
            if not isinstance(script_file, str) or not script_file or "|" in script_file:
                print(f"Item {i}: invalid post.script_file", file=sys.stderr)
                sys.exit(1)
            if script_file.startswith("/") or ".." in script_file.split("/"):
                print(f"Item {i}: post.script_file must be relative", file=sys.stderr)
                sys.exit(1)
            if not re.fullmatch(r"[A-Za-z0-9._/-]+", script_file):
                print(f"Item {i}: post.script_file invalid chars", file=sys.stderr)
                sys.exit(1)
            script_path = os.path.join(os.path.dirname(path), script_file)
            if not os.path.isfile(script_path):
                print(f"Item {i}: post.script_file missing: {script_file}", file=sys.stderr)
                sys.exit(1)
        if check is not None:
            if not isinstance(check, str) or not check or "|" in check:
                print(f"Item {i}: invalid post.check", file=sys.stderr)
                sys.exit(1)
        if files is not None:
            if not isinstance(files, list) or not files:
                print(f"Item {i}: invalid post.files", file=sys.stderr)
                sys.exit(1)
            for j, f in enumerate(files, 1):
                if not isinstance(f, dict):
                    print(f"Item {i}: post.files[{j}] invalid", file=sys.stderr)
                    sys.exit(1)
                path = f.get("path")
                content = f.get("content")
                mode = f.get("mode", "0644")
                if not isinstance(path, str) or not path.startswith("/") or "|" in path:
                    print(f"Item {i}: post.files[{j}].path invalid", file=sys.stderr)
                    sys.exit(1)
                if not isinstance(content, str) or not content:
                    print(f"Item {i}: post.files[{j}].content required", file=sys.stderr)
                    sys.exit(1)
                if not isinstance(mode, str) or not re.fullmatch(r"0?[0-7]{3}", mode):
                    print(f"Item {i}: post.files[{j}].mode invalid", file=sys.stderr)
                    sys.exit(1)
        if service is not None:
            if not isinstance(service, dict):
                print(f"Item {i}: invalid post.service", file=sys.stderr)
                sys.exit(1)
            unit = service.get("unit")
            scope = service.get("scope", "system")
            action = service.get("action", "enable-restart")
            if not isinstance(unit, str) or not unit or "|" in unit:
                print(f"Item {i}: post.service.unit invalid", file=sys.stderr)
                sys.exit(1)
            if scope not in ("system", "user"):
                print(f"Item {i}: post.service.scope invalid", file=sys.stderr)
                sys.exit(1)
            if action not in ("enable-restart", "enable-now"):
                print(f"Item {i}: post.service.action invalid", file=sys.stderr)
                sys.exit(1)
        post_json = json.dumps(post, ensure_ascii=False, separators=(",", ":"))
        if "|" in post_json:
            print(f"Item {i}: post must not contain |", file=sys.stderr)
            sys.exit(1)
    if not isinstance(target, str) or not isinstance(extra, str) or not isinstance(alt, str):
        print(f"Item {i}: invalid string fields", file=sys.stderr)
        sys.exit(1)
    if method != "manual" and not target:
        print(f"Item {i}: target required", file=sys.stderr)
        sys.exit(1)
    print("|".join([it["category"], it["name"], method, target, extra, alt, post_json]))
    out_count += 1
if out_count == 0:
    print("No items for this distro", file=sys.stderr)
    sys.exit(1)
PY
    ) || return 1
    ((${#CATALOG[@]} > 0)) || { echo 'Empty catalog.' >&2; return 1; }
}

header() {
    if (( LIVE )); then ui_paint; return; fi
    printf '\n%s%s' "$C_CYAN" "$C_BOLD"
    cat <<'ART'
  ____        _     _   _                 _   _
 | __ )  ___ | |__ | | | | __ _ ___  __ _| \ | | _____      __
 |  _ \ / _ \| '_ \| |_| |/ _` / __|/ _` |  \| |/ _ \ \ /\ / /
 | |_) | (_) | |_) |  _  | (_| \__ \ (_| | |\  |  __/\ V  V /
 |____/ \___/|_.__/|_| |_|\__,_|___/\__,_|_| \_|\___| \_/\_/
                 LINUX DISTRO
ART
    printf '%s%s  v%s%s' "$C_RESET" "$C_BLUE" "$VERSION" "$C_RESET"
    [[ -n $HEADER_META ]] && printf '%s  %s%s' "$C_DIM" "$HEADER_META" "$C_RESET"
    printf '\n%s------------------------------------------------------------%s\n' "$C_DIM" "$C_RESET"
}
section() {
    local line
    printf -v line '\n%s%s== %s ==%s' "$C_BOLD" "$C_CYAN" "$*" "$C_RESET"
    if (( LIVE )); then printf -v line '%s%s== %s ==%s' "$C_BOLD" "$C_CYAN" "$*" "$C_RESET"; ui_line "$line"; else printf '%s\n' "$line"; fi
}
note() {
    local line
    printf -v line '%s[INFO]%s %s' "$C_BLUE" "$C_RESET" "$*"
    if (( LIVE )); then ui_line "$line"; else printf '%s\n' "$line"; fi
}
#
# Result row + on-screen status line. States: PRESENT INSTALLED OK
# ERROR SKIPPED ACTIVATE WARN MISSING PLANNED.
#
record() {
    local state=$1 name=$2 detail=${3:-} color line
    case $state in
        PRESENT|INSTALLED|OK) color=$C_GREEN;; ERROR) color=$C_RED;;
        SKIPPED|ACTIVATE|WARN|MISSING) color=$C_YELLOW;; *) color=$C_CYAN;;
    esac
    detail=${detail//$'\r'/ }; detail=${detail//$'\n'/; }; detail=${detail//$'\t'/ }
    ROWS+=("$state"$'\t'"$name"$'\t'"$detail")
    printf -v line '%s%s%-13s%s %s%s' "$PROGRESS_TAG" "$color" "[$state]" "$C_RESET" "$name" "${detail:+ - $detail}"
    PROGRESS_TAG=''
    if (( LIVE )); then ui_line "$line"; else printf '%s\n' "$line"; fi
}
root() {
    if (( ! USE_SUDO )); then sudo -v || return 1; USE_SUDO=1; fi
        ( umask 022; sudo "$@" )
}
fetch() {
    local url=$1 file=$2 tmp rc=1
    [[ $url == https://* ]] || return 1
    tmp=$(mktemp "$INSTALLERS/.download.XXXXXX") || return 1
    note "Downloading: $file"
    if (( LIVE )) && [[ -w $TTY ]]; then
        # Progress meter on the live TTY — silent curl looks hung on multi‑GB archives.
        if curl --proto '=https' --proto-redir '=https' -fL --retry 3 --connect-timeout 15 --max-time 900 \
            --progress-meter "$url" -o "$tmp" 2>"$TTY" && [[ -s $tmp ]] && mv -f -- "$tmp" "$INSTALLERS/$file"; then
            rc=0
        fi
    else
        if curl --proto '=https' --proto-redir '=https' -fLsS --retry 3 --connect-timeout 15 --max-time 900 \
            "$url" -o "$tmp" && [[ -s $tmp ]] && mv -f -- "$tmp" "$INSTALLERS/$file"; then
            rc=0
        fi
    fi
    if (( rc == 0 )); then
        DOWNLOADS+=("$file <- $url"); note "Downloaded: $file"; return 0
    fi
    rm -f -- "$tmp"; return 1
}
fetch_text() { curl --proto '=https' --proto-redir '=https' -fLsS --retry 2 --connect-timeout 15 --max-time 60 "$@"; }
add_path() {
    local path=$1 line
    [[ $path == "$HOME/"* ]] || return 1
    printf -v line 'export PATH=%q:"$PATH"' "$path"
    touch "$HOME/.bashrc" || return 1
    grep -Fxq -- "$line" "$HOME/.bashrc" || grep -Fq -- "export PATH=\"$path:\$PATH\"" "$HOME/.bashrc" || printf '\n# Bob PATH\n%s\n' "$line" >> "$HOME/.bashrc" || return 1
    case ":$PATH:" in *":$path:"*) ;; *) export PATH="$path:$PATH";; esac
}
rpm_provider() {
    local p=$1 out format='%{NAME} %{VERSION}-%{RELEASE}\n'
    out=$(rpm -q --qf "$format" -- "$p" 2>/dev/null) ||
        out=$(rpm -q --whatprovides --qf "$format" -- "$p" 2>/dev/null) || return 1
    [[ -n $out ]] || return 1
    printf '%s\n' "$out"
}
rpm_version() {
    local p out result='' ; local -a packages
    read -ra packages <<< "$1"
    for p in "${packages[@]}"; do
        out=$(rpm_provider "$p") || return 1
        result+="${result:+; }$out"
    done
    [[ -n $result ]] || return 1; printf '%s\n' "$result"
}
pkg_provider() {
    local p=$1 out
    case $DISTRO_FAMILY in
        fedora) rpm_provider "$p";; 
        debian)
            out=$(dpkg-query -W -f='${Package} ${Version}\n' -- "$p" 2>/dev/null) || return 1
            [[ -n $out ]] || return 1; printf '%s\n' "$out"
            ;;
        arch)
            out=$(pacman -Q -- "$p" 2>/dev/null) || return 1
            [[ -n $out ]] || return 1; printf '%s\n' "$out"
            ;;
        *) return 1;;
    esac
}
pkg_version() {
    local p out result=''; local -a packages
    read -ra packages <<< "$1"
    for p in "${packages[@]}"; do
        out=$(pkg_provider "$p") || return 1
        result+="${result:+; }$out"
    done
    [[ -n $result ]] || return 1; printf '%s\n' "$result"
}
flatpak_version() {
    command -v flatpak >/dev/null || return 1
    local scope out
    for scope in --user --system; do
        if flatpak info "$scope" "$1" >/dev/null 2>&1; then
            out=$(flatpak info "$scope" --show-version "$1" 2>/dev/null || true)
            printf 'Flatpak %s %s\n' "${scope#--}" "${out:-installed}"; return 0
        fi
    done
    return 1
}
snap_version() {
    command -v snap >/dev/null || return 1
    local out
    out=$(timeout 12 snap list "$1" 2>/dev/null) || return 1
    awk 'NR==2 {print "Snap " $2; found=1} END {exit !found}' <<< "$out"
}
command_version() {
    local path version=''
    path=$(command -v "$1" 2>/dev/null) || return 1
    version=$(timeout 12 "$path" --version 2>/dev/null | tr -d '\r' | head -n 1) || true
    version=${version//$'\n'/ }
    printf '%s%s\n' "$path" "${version:+ ($version)}"
}
probe_any() {
    local spec=$1 p kind value out; local -a probes
    IFS=',' read -ra probes <<< "$spec"
    for p in "${probes[@]}"; do
        kind=${p%%:*}; value=${p#*:}
        case $kind in
            rpm) out=$(rpm_version "$value") && { printf '%s\n' "$out"; return 0; };;
            flatpak) out=$(flatpak_version "$value") && { printf '%s\n' "$out"; return 0; };;
            snap) out=$(snap_version "$value") && { printf '%s\n' "$out"; return 0; };;
            cmd) out=$(command_version "$value") && { printf '%s\n' "$out"; return 0; };;
        esac
    done
    return 1
}
fnm_env() {
    command -v fnm >/dev/null || return 1
    local env; env=$(fnm env --shell bash) || return 1
    eval "$env" || return 1
    fnm use default >/dev/null 2>&1 || true
    FNM_READY=1
}
node_lts_version() {
    local expr='process.release.lts ? process.version + " LTS (" + process.release.lts + ")" : ""' out
    if command -v node >/dev/null && command -v npm >/dev/null; then
        out=$(node -p "$expr" 2>/dev/null) && [[ -n $out ]] && { printf '%s\n' "$out"; return 0; }
    fi
    command -v fnm >/dev/null || return 1
    out=$(fnm exec --using=default node -p "$expr" 2>/dev/null) || return 1
    [[ -n $out ]] && fnm exec --using=default npm --version >/dev/null 2>&1 || return 1
    printf '%s\n' "$out"
}
dotnet_version() {
    local channel=$1 bin out
    for bin in "$HOME/.dotnet/dotnet" /usr/bin/dotnet "$(command -v dotnet 2>/dev/null || true)"; do
        [[ -x $bin ]] || continue
        out=$("$bin" --list-sdks 2>/dev/null | awk -v p="$channel." 'index($1,p)==1')
        [[ -n $out ]] && { printf '%s\n' "$out"; return 0; }
    done
    return 1
}
composer_version() { composer global show "$1" --no-interaction --no-ansi 2>/dev/null | awk '/^versions[[:space:]]*:/ {print; found=1} END {exit !found}'; }
ext_metadata() {
    local uuid=$1 base
    for base in "${XDG_DATA_HOME:-$HOME/.local/share}" /usr/local/share /usr/share; do
        [[ -f $base/gnome-shell/extensions/$uuid/metadata.json ]] && { printf '%s\n' "$base/gnome-shell/extensions/$uuid/metadata.json"; return 0; }
    done
    return 1
}
ext_version() {
    local file; file=$(ext_metadata "$1") || return 1
    python3 -c 'import json,sys; j=json.load(open(sys.argv[1])); assert j["uuid"]==sys.argv[2]; print("version",j.get("version-name",j.get("version","?")))' "$file" "$1" 2>/dev/null
}
service_status() {
    local scope=$1 unit=$2; local -a args=()
    [[ $scope == user ]] && args+=(--user)
    systemctl "${args[@]}" is-enabled --quiet "$unit" 2>/dev/null && systemctl "${args[@]}" is-active --quiet "$unit" 2>/dev/null && printf 'active\n'
}
#
# Probe whether a catalog item is already present.
#
detect() {
    local method=$1 target=$2 extra=$3 alt=$4
    case $method in
        pkg|dnf) pkg_version "$target" && return 0;;
        repo|repo_file) [[ $DISTRO_FAMILY == fedora ]] || return 1; rpm_version "$target" && return 0;;
        flatpak) flatpak_version "$target" && return 0;;
        snap) snap_version "$target" && return 0;;
        rpm_url) [[ $DISTRO_FAMILY == fedora ]] || return 1; rpm_version "$target" && return 0;;
        script|archive|appimage) probe_any "$target" && return 0;;
        node) node_lts_version && return 0;;
        dotnet) dotnet_version "$target" && return 0;;
        git) command_version "$target" && return 0;;
        composer) composer_version "$target" && return 0;;
        gnome) ext_version "$target" && return 0;;
        service) service_status "$extra" "$target" && return 0;;
    esac
    [[ -n $alt ]] && probe_any "$alt"
}
#
# Install methods. Return 0 success, 10 already present, 20 skip/unavailable.
#
install_pkg() {
    local p; local -a packages missing=()
    read -ra packages <<< "$1"
    for p in "${packages[@]}"; do pkg_provider "$p" >/dev/null || missing+=("$p"); done
    ((${#missing[@]}==0)) && return 0
    case $DISTRO_FAMILY in
        fedora) root dnf install -y "${missing[@]}";;
        debian) root apt-get update -y && root DEBIAN_FRONTEND=noninteractive apt-get install -y "${missing[@]}";;
        arch) root pacman -Sy --noconfirm --needed "${missing[@]}";;
        *) return 1;;
    esac
}
install_dnf() { install_pkg "$@"; }
repo_enabled() { root dnf repolist --enabled 2>/dev/null | awk -v id="$1" '$1==id {found=1} END {exit !found}'; }
ensure_repo() {
    local id=$1 base=$2 key=$3 tmp
    repo_enabled "$id" && return 0
        if grep -Fqx "[$id]" /etc/yum.repos.d/*.repo 2>/dev/null; then
        note "Repository $id present but disabled"; return 1
    fi
    [[ $id =~ ^[A-Za-z0-9._-]+$ && $base == https://* && $key == https://* ]] || return 1
    tmp=$(mktemp "$CACHE/repo.XXXXXX") || return 1
    printf '[%s]\nname=%s\nbaseurl=%s\nenabled=1\ngpgcheck=1\nrepo_gpgcheck=1\ngpgkey=%s\n' "$id" "$id" "$base" "$key" > "$tmp"
    root install -m 0644 "$tmp" "/etc/yum.repos.d/bob-$id.repo"; local rc=$?
    rm -f -- "$tmp"; return "$rc"
}
install_repo() {
    [[ $DISTRO_FAMILY == fedora ]] || { DETAIL='repo method is RPM-only'; return 20; }
    local id base key; IFS=';' read -r id base key <<< "$2"
    ensure_repo "$id" "$base" "$key" && install_pkg "$1"
}
install_repo_file() {
    [[ $DISTRO_FAMILY == fedora ]] || { DETAIL='repo_file method is RPM-only'; return 20; }
    local id url; IFS=';' read -r id url <<< "$2"
    if ! repo_enabled "$id"; then
        install_pkg dnf-plugins-core || return 1
        if grep -Fqx "[$id]" /etc/yum.repos.d/*.repo 2>/dev/null; then
            note "Repository $id present but disabled"; return 1
        fi
        root dnf config-manager addrepo "--from-repofile=$url" || return 1
    fi
    install_pkg "$1"
}
ensure_flatpak() {
    (( FLATPAK_READY )) && return 0
    install_pkg flatpak || return 1
    root flatpak remote-add --system --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo || return 1
    FLATPAK_READY=1
}
install_flatpak() { ensure_flatpak && root flatpak install --system -y --noninteractive flathub "$1"; }
ensure_snap() {
    (( SNAP_READY )) && return 0
    install_pkg snapd || return 1
    root systemctl enable --now snapd.socket || return 1
    root timeout 120 snap wait system seed.loaded || return 1
    SNAP_READY=1
}
install_snap() {
    local -a opts=(); read -ra opts <<< "$2"
    ensure_snap || return 1
    if [[ " $2 " == *' --classic '* && ! -e /snap && ! -L /snap ]]; then
        root ln -s /var/lib/snapd/snap /snap || return 1
    fi
    root snap install "$1" "${opts[@]}"
}
install_script() {
    local url file scope; IFS=';' read -r url file scope <<< "$2"
    fetch "$url" "$file" || return 1
    bash -n "$INSTALLERS/$file" || return 1
    if [[ $scope == root ]]; then root bash "$INSTALLERS/$file"; else bash "$INSTALLERS/$file" && add_path "$HOME/.local/bin"; fi
}
install_rpm_url() {
    [[ $DISTRO_FAMILY == fedora ]] || { DETAIL='rpm_url method is RPM-only'; return 20; }
    local url file key gpgcheck actual
    IFS=';' read -r url file key gpgcheck <<< "$2"
    [[ -n $gpgcheck ]] || gpgcheck=1
    [[ $gpgcheck == 0 || $gpgcheck == 1 ]] || return 1
    fetch "$url" "$file" || return 1
    actual=$(rpm -qp --qf '%{NAME}' "$INSTALLERS/$file" 2>/dev/null) || return 1
    [[ $actual == "$1" ]] || return 1
    if [[ -n $key ]]; then
        fetch "$key" "$1-signing-key.asc" || return 1
        root rpm --import "$INSTALLERS/$1-signing-key.asc" || return 1
    fi
    root dnf install -y --setopt="localpkg_gpgcheck=$gpgcheck" "$INSTALLERS/$file"
}
install_node() {
    if ! command -v fnm >/dev/null; then
        fetch "$1" fnm-install.sh && bash -n "$INSTALLERS/fnm-install.sh" && bash "$INSTALLERS/fnm-install.sh" --skip-shell || return 1
    fi
    export PATH="$HOME/.local/share/fnm:$PATH"
    fnm_env || return 1
    fnm install --lts && fnm default lts-latest && fnm use default || return 1
    local marker='# Bob FNM initialization'
    touch "$HOME/.bashrc" || return 1
    if ! grep -Fxq "$marker" "$HOME/.bashrc"; then
        cat >> "$HOME/.bashrc" <<'FNM'
# Bob FNM initialization
export PATH="$HOME/.local/share/fnm:$PATH"
if command -v fnm >/dev/null 2>&1; then eval "$(fnm env --use-on-cd --shell bash)"; fi
FNM
    fi
}
install_dotnet() {
    local channel=$1 url=$2
    if (( ! DOTNET_READY )); then
        fetch "$url" dotnet-install.sh && bash -n "$INSTALLERS/dotnet-install.sh" || return 1
        DOTNET_READY=1
    fi
    bash "$INSTALLERS/dotnet-install.sh" --channel "$channel" --install-dir "$HOME/.dotnet" || return 1
    add_path "$HOME/.dotnet" || return 1
    grep -Eq '^export DOTNET_ROOT=' "$HOME/.bashrc" || printf '\nexport DOTNET_ROOT="$HOME/.dotnet"\n' >> "$HOME/.bashrc"
    export DOTNET_ROOT="$HOME/.dotnet"
}
install_git() {
    local url branch relative bin dir; IFS=';' read -r url branch relative bin <<< "$2"
    dir="$HOME/$relative"
    install_pkg git || return 1
    mkdir -p "$(dirname "$dir")" || return 1
    if [[ -d $dir ]]; then
        [[ -x $dir/$bin/$1 ]] || { note "Directory already exists: $dir"; return 1; }
    else
        git clone --depth 1 --branch "$branch" "$url" "$dir" || return 1
    fi
    add_path "$dir/$bin"
}
install_composer() {
    local bin
    install_pkg composer || return 1
    composer global require "$1" --no-interaction || return 1
    bin=$(composer global config bin-dir --absolute 2>/dev/null) || return 1
    add_path "$bin"
}
install_archive() {
    local cfg page file_regex url_template binary_name app_id desktop_name categories
    local page_html url file sha stage binary dest version major
    cfg=$2
    [[ $cfg == \{* ]] || { DETAIL='archive requires a JSON object in the catalog'; return 1; }
    eval "$(python3 - "$cfg" <<'PY'
import json, shlex, sys
c = json.loads(sys.argv[1])
for k, env in (
    ("page", "page"),
    ("file_regex", "file_regex"),
    ("url_template", "url_template"),
    ("binary", "binary_name"),
    ("id", "app_id"),
    ("desktop_name", "desktop_name"),
    ("categories", "categories"),
):
    val = c.get(k, "")
    if k == "desktop_name" and not val:
        val = c.get("id", "")
    if k == "categories" and not val:
        val = "Utility;"
    print(f"{env}={shlex.quote(val)}")
PY
)" || return 1
    [[ -n $page && -n $file_regex && -n $url_template && -n $binary_name && -n $app_id ]] || return 1
    page_html=$(fetch_text "$page") || return 1
    file=$(printf '%s' "$page_html" | python3 -c 'import re,sys; p=re.compile(sys.argv[1]); m=p.search(sys.stdin.read());
print(m.group(0) if m else ""); sys.exit(0 if m else 1)' "$file_regex") || return 1
    [[ -n $file ]] || return 1
    sha=$(python3 - "$file" <<'SHA_PY' 3<<< "$page_html"
import html, os, re, sys
file = sys.argv[1]
with os.fdopen(3) as f:
    s = f.read()
patterns = (
    re.compile(r"sha256sum\s+" + re.escape(file) + r"\s*<[^>]*>\s*([0-9a-f]{64})", re.I),
    re.compile(re.escape(file) + r"[^0-9a-fA-F]{1,200}([0-9a-f]{64})", re.I),
)
for p in patterns:
    m = p.search(s)
    if m:
        print(m.group(1))
        raise SystemExit(0)
plain = html.unescape(re.sub(r"<[^>]+>", " ", s))
plain = re.sub(r"\s+", " ", plain)
for p in (
    re.compile(r"sha256sum\s+" + re.escape(file) + r"\s+([a-fA-F0-9]{64})", re.I),
    # Table rows: filename, size (e.g. 1.6 GB), then sha — size digits break [^0-9a-f].
    re.compile(re.escape(file) + r".{0,80}?([a-fA-F0-9]{64})"),
):
    m = p.search(plain)
    if m:
        print(m.group(1))
        raise SystemExit(0)
print("")
SHA_PY
)
    [[ $sha =~ ^[a-fA-F0-9]{64}$ ]] || { note 'SHA256 not found'; return 1; }
    version=$(python3 -c 'import re,sys; m=re.search(r"(\d+(?:[._]\d+)*)", sys.argv[1]); print(m.group(1).replace(".","") if m else "")' "$file")
    [[ -n $version ]] || version=unknown
    major=${version:0:1}
    url=$(python3 - "$file" <<'URL_PY' 3<<< "$page_html"
import html, os, re, sys
file = sys.argv[1]
with os.fdopen(3) as f:
    s = f.read()
m = re.search(r"https://[^\s\"'<>]+" + re.escape(file), s)
print(html.unescape(m.group(0)) if m else "")
URL_PY
)
    if [[ -z $url ]]; then
        url=${url_template//\{file\}/$file}
        url=${url//\{version\}/$version}
        url=${url//\{major\}/$major}
    fi
    [[ $url == https://* ]] || { note 'Archive URL not found'; return 1; }
    fetch "$url" "$file" || return 1
    printf '%s  %s\n' "$sha" "$INSTALLERS/$file" | sha256sum -c - || return 1
    stage=$(mktemp -d "$CACHE/archive.XXXXXX") || return 1
    case $file in
        *.tar.xz) tar -xJf "$INSTALLERS/$file" -C "$stage" || { rm -rf -- "$stage"; return 1; };;
        *.tar.gz|*.tgz) tar -xzf "$INSTALLERS/$file" -C "$stage" || { rm -rf -- "$stage"; return 1; };;
        *.tar.bz2) tar -xjf "$INSTALLERS/$file" -C "$stage" || { rm -rf -- "$stage"; return 1; };;
        *.zip) unzip -q "$INSTALLERS/$file" -d "$stage" || { rm -rf -- "$stage"; return 1; };;
        *) rm -rf -- "$stage"; DETAIL='unsupported archive format'; return 1;;
    esac
    binary=$(find "$stage" -type f -name "$binary_name" -perm /111 -print -quit)
    if [[ -z $binary ]]; then rm -rf -- "$stage"; return 1; fi
    dest="$HOME/.local/opt/$app_id-$version"
    mkdir -p "$HOME/.local/opt" "$HOME/.local/bin" "$HOME/.local/share/applications" || return 1
    [[ ! -e $dest ]] || { note "Directory already exists: $dest"; rm -rf -- "$stage"; return 1; }
    mv -- "$stage" "$dest" || return 1
    binary="$dest/${binary#"$stage/"}"
    ln -sfn "$binary" "$HOME/.local/bin/$app_id" || return 1
    add_path "$HOME/.local/bin" || true
    write_desktop "$desktop_name" "$app_id" "$HOME/.local/bin/$app_id" "$categories"
}
write_desktop() {
    local name=$1 id=$2 binary=$3 categories=$4
    mkdir -p "$HOME/.local/share/applications" || return 1
        binary=${binary//\\/\\\\}; binary=${binary//\"/\\\"}; binary=${binary//\%/%%}; binary=${binary//\$/\\\$}; binary=${binary//\`/\\\`}
    printf '[Desktop Entry]\nName=%s\nExec="%s"\nType=Application\nTerminal=false\nCategories=%s\n' "$name" "$binary" "$categories" > "$HOME/.local/share/applications/$id.desktop"
}
install_appimage() {
    local repo regex id name category json url dest asset; IFS=';' read -r repo regex id name category <<< "$2"
    json=$(fetch_text "https://api.github.com/repos/$repo/releases/latest") || return 1
    url=$(python3 - "$regex" "$repo" 3<<< "$json" <<'APPIMAGE_PY'
import json, re, sys, os
try:
    pattern = re.compile(sys.argv[1], re.I)
    with os.fdopen(3) as f:
        release = json.load(f)
    if release.get("prerelease") or release.get("draft"):
        sys.exit(20)
    assets = [a["browser_download_url"] for a in release["assets"] if pattern.search(a["name"])]
    if not assets:
        sys.exit(20)
    if len(assets) != 1:
        print("Ambiguous AppImage asset", file=sys.stderr)
        sys.exit(1)
    print(assets[0])
except (ValueError, KeyError, TypeError, re.error) as e:
    print(f"Invalid release: {e}", file=sys.stderr)
    sys.exit(1)
APPIMAGE_PY
    ); local rc=$?
    if (( rc == 20 )); then DETAIL='No stable x86_64 AppImage'; return 20; fi
    (( rc == 0 )) || return 1
    [[ $url == "https://github.com/$repo/releases/download/"* ]] || { DETAIL='Unexpected asset URL'; return 1; }
    asset=${url##*/}; fetch "$url" "$asset" || return 1
        python3 -c 'import sys; h=open(sys.argv[1],"rb").read(12); sys.exit(not (h[:4]==b"\x7fELF" and h[8:10]==b"AI"))' "$INSTALLERS/$asset" || return 1
    category="${category%;};"
    dest="$HOME/.local/bin/$id"; mkdir -p "$HOME/.local/bin" || return 1
    install -m 0755 "$INSTALLERS/$asset" "$dest" && write_desktop "$name" "$id" "$dest" "$category"
}
install_service() {
    if [[ $2 == user ]]; then systemctl --user enable --now "$1"; else root systemctl enable --now "$1"; fi
}

#
# GNOME Shell extensions: backup, install from extensions.gnome.org, enable.
#
get_gnome_major() {
    [[ -n $GNOME_MAJOR ]] && return 0
    GNOME_MAJOR=$(gnome-shell --version 2>/dev/null | sed -nE 's/.*GNOME Shell ([0-9]+).*/\1/p')
    [[ $GNOME_MAJOR =~ ^[0-9]+$ ]]
}
backup_gnome() {
    local dest; dest=$(mktemp -d "$ROOT/gnome-backup-$(date +%Y%m%d-%H%M%S)-XXXX") || return 1
    command -v dconf >/dev/null && dconf dump /org/gnome/ > "$dest/gnome-settings.ini" || { record ERROR 'Backup GNOME' "$dest"; return 1; }
    gnome-extensions list --enabled > "$dest/enabled-extensions.txt" 2>/dev/null || true
    GNOME_BACKUP=$dest; record OK 'Backup GNOME' "$dest"
}
ext_compatible() {
    local file; file=$(ext_metadata "$1") || return 1
    python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); sys.exit(not (m.get("uuid")==sys.argv[2] and sys.argv[3] in m.get("shell-version",[])))' "$file" "$1" "$GNOME_MAJOR" 2>/dev/null
}
validate_extension_zip() {
    python3 - "$@" <<'EXT_PY'
import json, sys, zipfile
try:
    with zipfile.ZipFile(sys.argv[1]) as z:
        m = json.loads(z.read("metadata.json"))
    if m.get("uuid") != sys.argv[2]:
        print("UUID mismatch")
        sys.exit(1)
    versions = m.get("shell-version")
    if not isinstance(versions, list) or not versions or not all(isinstance(v, str) for v in versions):
        print("Invalid shell-version")
        sys.exit(1)
    if sys.argv[3] not in versions:
        print(f"Incompatible with GNOME {sys.argv[3]} ({", ".join(versions)})")
        sys.exit(20)
    print("OK")
except (OSError, ValueError, KeyError, TypeError, AttributeError, zipfile.BadZipFile) as e:
    print(f"Invalid ZIP: {e}")
    sys.exit(1)
EXT_PY
}
install_extension() {
    local uuid=$1 state=$2 info path file metadata
    get_gnome_major || { DETAIL='GNOME Shell not detected'; return 20; }
    command -v gnome-extensions >/dev/null || { DETAIL='gnome-extensions unavailable'; return 20; }
    if [[ -n $(ext_metadata "$uuid") ]]; then
        ext_compatible "$uuid" || { DETAIL="Present but incompatible with GNOME $GNOME_MAJOR"; return 20; }
        DETAIL="$(ext_version "$uuid")"; return 10
    fi
    info=$(fetch_text --get --data-urlencode "uuid=$uuid" --data-urlencode "shell_version=$GNOME_MAJOR" https://extensions.gnome.org/extension-info/) || { DETAIL='GNOME API unreachable'; return 1; }
    path=$(python3 -c 'import json,sys; j=json.load(sys.stdin); assert j.get("uuid")==sys.argv[1]; print(j.get("download_url") or "")' "$uuid" <<< "$info") || { DETAIL='Invalid API response'; return 1; }
    if [[ -z $path ]]; then DETAIL="No version compatible with GNOME $GNOME_MAJOR"; return 20; fi
    [[ $path == /download-extension/* || $path == /extension-data/* ]] || { DETAIL='Unexpected download URL'; return 1; }
    file="$uuid-gnome$GNOME_MAJOR.zip"; fetch "https://extensions.gnome.org$path" "$file" || return 1
            local rc
    metadata=$(validate_extension_zip "$INSTALLERS/$file" "$uuid" "$GNOME_MAJOR"); rc=$?
    if (( rc != 0 )); then DETAIL="$metadata"; return "$rc"; fi
    gnome-extensions install "$INSTALLERS/$file" || return 1
    ext_compatible "$uuid" || { DETAIL='Install not verified'; return 1; }
    DETAIL="$(ext_version "$uuid")"; return 0
}
activate_extension() {
    local uuid=$1 desired=$2
        if [[ $desired == off ]]; then
        local enabled_off new_off
        enabled_off=$(gsettings get org.gnome.shell enabled-extensions 2>/dev/null) || return 1
        new_off=$(python3 -c 'import ast,sys; a=ast.literal_eval(sys.argv[1].removeprefix("@as ")); print(repr([x for x in a if x!=sys.argv[2]]))' "$enabled_off" "$uuid") || return 1
        if gnome-extensions list --enabled 2>/dev/null | grep -Fxq "$uuid"; then
            gnome-extensions disable "$uuid" || return 1
        elif [[ $enabled_off != "$new_off" && $enabled_off != '@as []' ]]; then
            gsettings set org.gnome.shell enabled-extensions "$new_off" || return 1
        fi
        return 0
    fi
    if [[ $(gsettings get org.gnome.shell disable-user-extensions 2>/dev/null || true) == true ]]; then
        note 'User extensions disabled in GNOME'
        return 1
    fi
    if gnome-extensions list --enabled 2>/dev/null | grep -Fxq "$uuid"; then return 0; fi
    gnome-extensions enable "$uuid" 2>/dev/null && return 0
            local enabled disabled new_enabled new_disabled
    enabled=$(gsettings get org.gnome.shell enabled-extensions 2>/dev/null) || return 1
    disabled=$(gsettings get org.gnome.shell disabled-extensions 2>/dev/null) || return 1
    new_enabled=$(python3 -c 'import ast,sys; a=ast.literal_eval(sys.argv[1].removeprefix("@as ")); u=sys.argv[2]; print(repr(a+[u] if u not in a else a))' "$enabled" "$uuid") || return 1
    new_disabled=$(python3 -c 'import ast,sys; a=ast.literal_eval(sys.argv[1].removeprefix("@as ")); print(repr([x for x in a if x!=sys.argv[2]]))' "$disabled" "$uuid") || return 1
    gsettings set org.gnome.shell disabled-extensions "$new_disabled" && gsettings set org.gnome.shell enabled-extensions "$new_enabled" || return 1
    RESTART_NEEDED=1; return 2
}
process_extension() {
    local name=$1 uuid=$2 desired=$3 rc state detail
    if [[ -z $GNOME_BACKUP ]]; then backup_gnome || { record SKIPPED "$name" 'Backup failed'; return; }; fi
    DETAIL=''; install_extension "$uuid" "$desired"; rc=$?; detail=$DETAIL
    case $rc in 0) state=INSTALLED;; 10) state=PRESENT;; 20) record SKIPPED "$name" "$detail"; return;; *) record ERROR "$name" "${detail:-install failed}"; return;; esac
    activate_extension "$uuid" "$desired"; rc=$?
    case $rc in
        0) record "$state" "$name" "$detail; $desired";;
        2) record ACTIVATE "$name" "$state; logout required";;
        *) record ACTIVATE "$name" "$state; activation failed"; RESTART_NEEDED=1;;
    esac
}

#
# Post-install: idempotent files, optional service, optional script_file.
# Returns 0 unchanged, 1 changed, 20 would-change (check-only), other = error.
#
post_prepare_stage() {
    local post_json=$1 stage=$2 catalog_dir
    catalog_dir=$(cd -- "$(dirname -- "$CATALOG_FILE")" && pwd) || return 1
    python3 - "$post_json" "$stage" "$catalog_dir" <<'PY'
import json, pathlib, shutil, sys
post = json.loads(sys.argv[1])
stage = pathlib.Path(sys.argv[2])
script_dir = pathlib.Path(sys.argv[3])
files = post.get("files") or []
for i, f in enumerate(files):
    content = f["content"]
    if not content.endswith("\n"):
        content += "\n"
    (stage / f"{i}.body").write_text(content, encoding="utf-8")
    mode = f.get("mode", "0644")
    (stage / f"{i}.meta").write_text(f"{mode}\n{f['path']}\n", encoding="utf-8")
(stage / "count").write_text(str(len(files)), encoding="utf-8")
svc = post.get("service")
if isinstance(svc, dict) and svc:
    (stage / "service.json").write_text(json.dumps(svc, separators=(",", ":")), encoding="utf-8")
check = post.get("check")
if isinstance(check, str) and check:
    (stage / "check.sh").write_text(check + ("\n" if not check.endswith("\n") else ""), encoding="utf-8")
script_file = post.get("script_file")
if isinstance(script_file, str) and script_file:
    src = script_dir / script_file
    shutil.copy2(src, stage / "script.sh")
PY
}
# Check-only: no sudo. Unreadable/missing counts as drift.
post_files_drift() {
    local stage=$1 i n path body
    n=$(<"$stage/count")
    [[ $n =~ ^[0-9]+$ ]] || return 1
    for ((i=0; i<n; i++)); do
        path=$(sed -n '2p' "$stage/$i.meta")
        body="$stage/$i.body"
        if [[ -r $path ]] && cmp -s "$body" "$path"; then
            continue
        fi
        return 0
    done
    return 1
}
post_apply_files() {
    local stage=$1 i n path mode body changed=0
    n=$(<"$stage/count")
    [[ $n =~ ^[0-9]+$ ]] || return 2
    for ((i=0; i<n; i++)); do
        mode=$(sed -n '1p' "$stage/$i.meta")
        path=$(sed -n '2p' "$stage/$i.meta")
        body="$stage/$i.body"
        if root cmp -s "$body" "$path" 2>/dev/null; then
            continue
        fi
        root install -m "$mode" "$body" "$path" || return 2
        changed=1
    done
    return "$changed"
}
post_apply_service() {
    local stage=$1 force_restart=$2
    local unit scope action
    [[ -f $stage/service.json ]] || return 0
    eval "$(python3 - "$stage/service.json" <<'PY'
import json, shlex, sys
s = json.load(open(sys.argv[1], encoding="utf-8"))
print(f"unit={shlex.quote(s['unit'])}")
print(f"scope={shlex.quote(s.get('scope', 'system'))}")
print(f"action={shlex.quote(s.get('action', 'enable-restart'))}")
PY
)" || return 1
    case $scope in
        user)
            systemctl --user enable "$unit" || return 1
            if [[ $action == enable-now ]]; then
                systemctl --user enable --now "$unit" || return 1
            elif (( force_restart )) || ! systemctl --user is-active --quiet "$unit" 2>/dev/null; then
                systemctl --user restart "$unit" || return 1
            fi
            ;;
        system)
            root systemctl enable "$unit" || return 1
            if [[ $action == enable-now ]]; then
                root systemctl enable --now "$unit" || return 1
            elif (( force_restart )) || ! systemctl is-active --quiet "$unit" 2>/dev/null; then
                root systemctl restart "$unit" || return 1
            fi
            ;;
        *) return 1;;
    esac
}
post_run_check() {
    local stage=$1 rc=0
    if [[ -f $stage/check.sh ]]; then
        bash "$stage/check.sh"; rc=$?
        return "$rc"
    fi
    if [[ -f $stage/script.sh ]]; then
        BOB_POST_CHECK=1 bash "$stage/script.sh"; rc=$?
        return "$rc"
    fi
    return 0
}
post_run_script() {
    local stage=$1
    [[ -f $stage/script.sh ]] || return 0
    bash "$stage/script.sh"
}
#
# Apply or check post. Sets DETAIL. rc: 0 ok/unchanged, 1 applied changes, 20 drift (check).
#
apply_post() {
    local post_json=$1 mode=${2:-apply} stage rc=0 files_changed=0 script_changed=0
    DETAIL=''
    [[ -n $post_json ]] || return 0
    stage=$(mktemp -d "$CACHE/post.XXXXXX") || return 1
    if ! post_prepare_stage "$post_json" "$stage"; then
        rm -rf -- "$stage"
        DETAIL='post prepare failed'
        return 1
    fi
    if [[ $mode == check ]]; then
        if post_files_drift "$stage"; then
            DETAIL='config drift'
            rm -rf -- "$stage"
            return 20
        fi
        post_run_check "$stage"; rc=$?
        if (( rc == 0 )); then
            DETAIL='config ok'
            rm -rf -- "$stage"
            return 0
        fi
        DETAIL='config drift'
        rm -rf -- "$stage"
        return 20
    fi
    post_apply_files "$stage"; rc=$?
    case $rc in
        0) ;;
        1) files_changed=1;;
        *) DETAIL='post file write failed'; rm -rf -- "$stage"; return 1;;
    esac
    if ! post_apply_service "$stage" "$files_changed"; then
        DETAIL='post service failed'
        rm -rf -- "$stage"
        return 1
    fi
    if [[ -f $stage/script.sh ]]; then
        post_run_script "$stage"; rc=$?
        case $rc in
            0) ;;
            1) script_changed=1;;
            *) DETAIL='post script failed'; rm -rf -- "$stage"; return 1;;
        esac
    fi
    if (( files_changed || script_changed )); then
        DETAIL='config updated'
        rm -rf -- "$stage"
        return 1
    fi
    DETAIL='config ok'
    rm -rf -- "$stage"
    return 0
}

#
# Catalog row processing and run modes.
#
parse_row() {
    local rest=$1 field
    for field in category name method target; do
        [[ $rest == *'|'* ]] || return 1
        printf -v "$field" '%s' "${rest%%|*}"
        rest=${rest#*|}
    done
    [[ $rest == *'|'* ]] || return 1
    extra=${rest%%|*}
    rest=${rest#*|}
    [[ $rest == *'|'* ]] || return 1
    alt=${rest%%|*}
    post=${rest#*|}
}
process_row() {
    local row=$1 category name method target extra alt post installed rc=0 post_rc=0 post_detail=''
    parse_row "$row" || { record ERROR Catalog "Invalid row"; return; }
    [[ $method != manual ]] || { record SKIPPED "$name" "$extra"; return; }
    if (( DRY )); then
        if installed=$(detect "$method" "$target" "$extra" "$alt"); then
            if [[ -n $post ]]; then
                apply_post "$post" check; post_rc=$?; post_detail=$DETAIL
                if (( post_rc == 20 )); then record PLANNED "$name" "$installed; would configure"
                elif (( post_rc == 0 )); then record PRESENT "$name" "$installed; $post_detail"
                else record ERROR "$name" "${post_detail:-post check failed}"; fi
            else
                record PRESENT "$name" "$installed"
            fi
        else
            record PLANNED "$name" "$method: $target${post:+; +post}"
        fi
        return
    fi
    if [[ $method == gnome ]]; then process_extension "$name" "$target" "$extra"; return; fi
    if [[ $method == node ]] && (( ! FNM_READY )) && command -v fnm >/dev/null; then fnm_env || true; fi
    if installed=$(detect "$method" "$target" "$extra" "$alt"); then
        if [[ -n $post ]]; then
            note "Configuring: $name (post)"
            apply_post "$post" apply; post_rc=$?; post_detail=$DETAIL
            if (( post_rc == 0 )); then record PRESENT "$name" "$installed; $post_detail"
            elif (( post_rc == 1 )); then record INSTALLED "$name" "$installed; $post_detail"
            else record ERROR "$name" "${post_detail:-post failed}"; fi
        else
            record PRESENT "$name" "$installed"
        fi
        return
    fi
    DETAIL=''
    note "Installing: $name ($method)"
    case $method in
        pkg|dnf) install_pkg "$target";; repo) install_repo "$target" "$extra";; repo_file) install_repo_file "$target" "$extra";;
        flatpak) install_flatpak "$target";; snap) install_snap "$target" "$extra";;
        script) install_script "$target" "$extra";; rpm_url) install_rpm_url "$target" "$extra";;
        node) install_node "$extra";; dotnet) install_dotnet "$target" "$extra";;
        git) install_git "$target" "$extra";; composer) install_composer "$target";;
        archive) install_archive "$target" "$extra";; appimage) install_appimage "$target" "$extra";;
        service) install_service "$target" "$extra";; *) record ERROR "$name" "Unknown method: $method"; return;;
    esac
    rc=$?
    if (( rc == 20 )); then record SKIPPED "$name" "${DETAIL:-Unavailable}"; return; fi
    if (( rc != 0 )); then record ERROR "$name" "${DETAIL:-exit $rc}"; return; fi
    if ! installed=$(detect "$method" "$target" "$extra" "$alt"); then
        record ERROR "$name" 'installed but not detected'
        return
    fi
    if [[ -n $post ]]; then
        note "Configuring: $name (post)"
        apply_post "$post" apply; post_rc=$?; post_detail=$DETAIL
        if (( post_rc == 0 || post_rc == 1 )); then record INSTALLED "$name" "$installed; $post_detail"
        else record ERROR "$name" "$installed; ${post_detail:-post failed}"; fi
    else
        record INSTALLED "$name" "$installed"
    fi
}
selected() {
    local mode=$1 category=$2
    [[ $mode == all || ( $category == base && $mode != gnome && $mode != gnome-apps ) || $mode == "$category" || ( $mode == desktop && $category == gnome-apps ) || ( $mode == gnome && $category == gnome-apps ) ]]
}
run_catalog() {
    local mode=$1 row category last='' count=0 total=0
    for row in "${CATALOG[@]}"; do selected "$mode" "${row%%|*}" && ((total+=1)); done
    for row in "${CATALOG[@]}"; do
        category=${row%%|*}; selected "$mode" "$category" || continue
        if [[ $category != "$last" ]]; then section "${category^^}"; last=$category; fi
        ((count+=1))
        printf -v PROGRESS_TAG '%s[%02d/%02d]%s ' "$C_DIM" "$count" "$total" "$C_RESET"
        process_row "$row"
        PROGRESS_TAG=''
    done
}
verify_all() {
    local row category name method target extra alt post value post_rc=0 post_detail=''
    section 'INVENTORY'
    if (( ! FNM_READY )) && command -v fnm >/dev/null; then fnm_env || true; fi
    for row in "${CATALOG[@]}"; do
        parse_row "$row" || { record ERROR Catalog "Invalid row"; continue; }
        if [[ $method == manual ]]; then record SKIPPED "$name" "$extra"
        elif value=$(detect "$method" "$target" "$extra" "$alt"); then
            if [[ -n $post ]]; then
                apply_post "$post" check; post_rc=$?; post_detail=$DETAIL
                if (( post_rc == 0 )); then record PRESENT "$name" "$value; $post_detail"
                elif (( post_rc == 20 )); then record WARN "$name" "$value; $post_detail"
                else record ERROR "$name" "$value; ${post_detail:-post check failed}"; fi
            else
                record PRESENT "$name" "$value"
            fi
        else record MISSING "$name" "$method: $target${post:+; +post}"; fi
    done
}
update_system() {
    section 'UPDATES'
    case $DISTRO_FAMILY in
        fedora) root dnf upgrade --refresh -y && record OK 'DNF upgrade' || record ERROR 'DNF upgrade';;
        debian) root apt-get update -y && root DEBIAN_FRONTEND=noninteractive apt-get upgrade -y && record OK 'APT upgrade' || record ERROR 'APT upgrade';;
        arch) root pacman -Syu --noconfirm && record OK 'Pacman upgrade' || record ERROR 'Pacman upgrade';;
        *) record ERROR 'Upgrade' "family $DISTRO_FAMILY";;
    esac
    if command -v flatpak >/dev/null; then
        root flatpak update --system -y --noninteractive && record OK 'Flatpak system' || record ERROR 'Flatpak system'
        flatpak update --user -y --noninteractive && record OK 'Flatpak user' || record ERROR 'Flatpak user'
    fi
    if command -v snap >/dev/null; then root snap refresh && record OK 'Snap refresh' || record ERROR 'Snap refresh'; fi
}
check_updates() {
    local rc scope file label=PKG
    section 'UPDATE CHECK'
    if sudo -v; then
        USE_SUDO=1
        case $DISTRO_FAMILY in
            fedora)
                label=DNF
                root dnf check-upgrade --refresh > "$CACHE/pkg-updates.txt" 2>&1; rc=$?
                ;;
            debian)
                label=APT
                root apt-get update -y > "$CACHE/pkg-updates.txt" 2>&1
                root apt-get -s upgrade >> "$CACHE/pkg-updates.txt" 2>&1; rc=$?
                if grep -q '^Inst ' "$CACHE/pkg-updates.txt" 2>/dev/null; then rc=100; elif (( rc == 0 )); then rc=0; fi
                ;;
            arch)
                label=Pacman
                root pacman -Qu > "$CACHE/pkg-updates.txt" 2>&1; rc=$?
                if [[ -s $CACHE/pkg-updates.txt ]]; then rc=100; elif (( rc == 1 )); then rc=0; fi
                ;;
            *) rc=1; printf 'Unsupported family\n' > "$CACHE/pkg-updates.txt";;
        esac
    else
        rc=1; printf 'sudo authentication failed\n' > "$CACHE/pkg-updates.txt"
    fi
    case $rc in 0) record OK "$label" 'No updates available';; 100) record WARN "$label" 'Updates available';; *) record ERROR "$label" "Check failed: code $rc";; esac
    cat "$CACHE/pkg-updates.txt"
    if command -v flatpak >/dev/null; then
        for scope in system user; do
            file="$CACHE/flatpak-$scope-updates.txt"
            if flatpak remote-ls --updates "--$scope" --columns=application > "$file" 2> "$file.err"; then
                if grep -q '[^[:space:]]' "$file"; then record WARN "Flatpak $scope" 'Updates available'; cat "$file"; else record OK "Flatpak $scope" 'No updates'; fi
            else record ERROR "Flatpak $scope" 'Check failed'; cat "$file.err"; fi
        done
    fi
    if command -v snap >/dev/null; then
        note 'Snap updates: snap refresh --list'; timeout 30 snap refresh --list || true
    fi
}
#
# HTML report + sticky summary until the operator returns to the menu.
#
report() {
    local rowsfile="$CACHE/results-$RUN_ID.tsv" downloadsfile="$CACHE/downloads-$RUN_ID.txt"
    printf '%s\n' "${ROWS[@]}" > "$rowsfile"; printf '%s\n' "${DOWNLOADS[@]}" > "$downloadsfile"
    python3 - "$rowsfile" "$downloadsfile" "$REPORT" "$VERSION" "$LOG" <<'PY'
import sys,html,collections,datetime
from pathlib import Path
r,d,p,v,l=sys.argv[1:]; esc=html.escape
rows=[]
for line in Path(r).read_text().splitlines():
    if not line: continue
    parts=line.split('\t',2)
    if len(parts)!=3: continue
    rows.append(parts)
counts=collections.Counter(x[0] for x in rows)
css='''*{box-sizing:border-box}body{margin:0;background:#101827;color:#e5edf8;font:15px system-ui}main{max-width:1100px;margin:auto;padding:32px}h1{color:#67e8f9;margin:0}h2{font-size:19px;color:#a5d9fa}small{color:#9baac0}.stats{display:flex;flex-wrap:wrap;gap:12px;margin:26px 0}.stat{background:#1b293d;padding:15px 20px;border-radius:12px}.num{font-size:27px;font-weight:700}table{border-collapse:collapse;width:100%;background:#172438}td,th{text-align:left;padding:12px;border-bottom:1px solid #30415b;overflow-wrap:anywhere}th{color:#9bc9e9}.PRESENT,.INSTALLED,.OK{color:#86efac}.ERROR{color:#fca5a5}.SKIPPED,.ACTIVATE,.WARN,.MISSING{color:#fcd34d}.PLANNED{color:#93c5fd}li{overflow-wrap:anywhere}'''
out=['<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Bob - Report</title><style>'+css+'</style><main><h1>BobHasAnewLinuxDistro</h1><p>Version '+esc(v)+' | '+esc(datetime.datetime.now().astimezone().isoformat(timespec='seconds'))+'</p><div class="stats">']
for state,n in sorted(counts.items()): out.append(f'<div class="stat"><div class="num {esc(state)}">{n}</div>{esc(state)}</div>')
out.append('</div><h2>Results</h2><table><thead><tr><th>State</th><th>Item</th><th>Detail</th></tr></thead><tbody>')
for state,name,detail in rows: out.append(f'<tr><td class="{esc(state)}">{esc(state)}</td><td>{esc(name)}</td><td>{esc(detail)}</td></tr>')
out.append('</tbody></table><h2>Download</h2><ul>')
for line in Path(d).read_text().splitlines():
    if line: out.append('<li>'+esc(line)+'</li>')
out.append('</ul><h2>Log</h2><p>'+esc(l)+'</p></main></html>')
Path(p).write_text(''.join(out),encoding='utf-8')
PY
    if [[ $? == 0 ]]; then note "Report HTML: $REPORT"; else record ERROR Report 'Failed to generate HTML'; fi
    local row state n=0 errors=0 line
    for row in "${ROWS[@]}"; do state=${row%%$'\t'*}; ((n+=1)); [[ $state == ERROR ]] && ((errors+=1)); done
    local -A counts=()
    for row in "${ROWS[@]}"; do state=${row%%$'\t'*}; counts[$state]=$(( ${counts[$state]:-0} + 1 )); done
    printf -v line '%sResults: %d | Errors: %d%s' "$C_BOLD" "$n" "$errors" "$C_RESET"
    if (( LIVE )); then ui_line "$line"; else printf '\n%s\n' "$line"; fi
    printf -v line '%sPresent: %d | Installed: %d | OK: %d%s' "$C_GREEN" "${counts[PRESENT]:-0}" "${counts[INSTALLED]:-0}" "${counts[OK]:-0}" "$C_RESET"
    if (( LIVE )); then ui_line "$line"; else printf '%s\n' "$line"; fi
    printf -v line '%sSkipped: %d | Activate: %d | Warn: %d%s' "$C_YELLOW" "${counts[SKIPPED]:-0}" "${counts[ACTIVATE]:-0}" "${counts[WARN]:-0}" "$C_RESET"
    if (( LIVE )); then ui_line "$line"; else printf '%s\n' "$line"; fi
    printf -v line '%sPlanned: %d | Missing: %d%s' "$C_CYAN" "${counts[PLANNED]:-0}" "${counts[MISSING]:-0}" "$C_RESET"
    if (( LIVE )); then ui_line "$line"; else printf '%s\n' "$line"; fi
    (( RESTART_NEEDED )) && note 'GNOME: log out/in to apply extensions.'
    refresh_header_meta
    (( LIVE )) && ui_paint
    (( errors == 0 ))
}
start_run() {
    ROWS=(); DOWNLOADS=(); GNOME_BACKUP=''; RESTART_NEEDED=0; FLATPAK_READY=0; SNAP_READY=0; DOTNET_READY=0
    UI_LINES=(); PROGRESS_TAG=''
    RUN_ID="$(date +%Y%m%d-%H%M%S)-$$-$RANDOM"; REPORT="$REPORTS/report-$RUN_ID.html"
    (( LIVE )) && ui_paint
}
perform() {
    local mode=$1; start_run
    case $mode in
        verify) verify_all;;
        updates) check_updates;;
        update) update_system;;
        backup) backup_gnome;;
        all)
            run_catalog "$mode"
            if (( ! DRY )); then check_updates; fi
            ;;
        *)
            run_catalog "$mode"
            ;;
    esac
    report
}
category_label() {
    case $1 in
        development) printf 'Development';;
        desktop) printf 'Desktop';;
        network) printf 'Network / containers';;
        gnome) printf 'GNOME only';;
        gnome-apps) printf 'GNOME apps';;
        base) printf 'Base';;
        *) printf '%s' "$1";;
    esac
}

catalog_categories() {
    local row cat
    local -A seen=()
    for row in "${CATALOG[@]}"; do
        cat=${row%%|*}
        [[ -n $cat && -z ${seen[$cat]+x} ]] || continue
        seen[$cat]=1
        printf '%s\n' "$cat"
    done
}

catalog_has_category() {
    local want=$1 row
    for row in "${CATALOG[@]}"; do
        [[ ${row%%|*} == "$want" ]] && return 0
    done
    return 1
}

#
# Menu entries are derived from categories present in the loaded catalog.
#
build_menu() {
    local cat n=1 line label
    MENU_MODES=(); MENU_LABELS=()
    MENU_MODES+=("all"); MENU_LABELS+=("Full install")
    while IFS= read -r cat; do
        [[ $cat == base || $cat == gnome-apps ]] && continue
        label=$(category_label "$cat")
        MENU_MODES+=("$cat"); MENU_LABELS+=("$label")
    done < <(catalog_categories | LC_ALL=C sort)
    if catalog_has_category gnome-apps && ! catalog_has_category desktop && ! catalog_has_category gnome; then
        MENU_MODES+=("gnome-apps"); MENU_LABELS+=("$(category_label gnome-apps)")
    fi
    MENU_MODES+=("update"); MENU_LABELS+=("Upgrade system")
    MENU_MODES+=("updates"); MENU_LABELS+=("Check updates")
    MENU_MODES+=("verify"); MENU_LABELS+=("Inventory")
    if catalog_has_category gnome || catalog_has_category gnome-apps; then
        MENU_MODES+=("backup"); MENU_LABELS+=("Backup GNOME")
    fi
    MENU_MODES+=("dry"); MENU_LABELS+=("Dry-run")
}

refresh_header_meta() {
    HEADER_META="$DISTRO_FAMILY/$PKG_BIN"
    [[ -n ${REPORT:-} ]] && HEADER_META+="  ${REPORT##*/}"
}

pause_for_menu() {
    local line
    refresh_header_meta
    if (( LIVE )); then
        printf -v line '%s[INFO]%s Press Enter to return to the menu' "$C_BLUE" "$C_RESET"
        ui_line "$line"
        read -r _ <"$TTY" || true
    else
        read -rp 'Press Enter to return to the menu... ' _ || true
    fi
}

menu() {
    local choice mode line i n
    while true; do
        build_menu
        n=${#MENU_MODES[@]}
        if (( LIVE )); then
            UI_LINES=()
            printf -v line '%s%s  MAIN MENU%s' "$C_BOLD" "$C_CYAN" "$C_RESET"
            UI_LINES+=("$line")
            for ((i=0; i<n; i++)); do
                printf -v line '  %d. %s' "$((i+1))" "${MENU_LABELS[$i]}"
                UI_LINES+=("$line")
            done
            UI_LINES+=('  0. Exit')
            UI_TRIM=0
            ui_paint
            UI_TRIM=1
            printf '  Choice > ' >"$TTY"
            read -r choice <"$TTY" || return 0
        else
            printf '\n%s%s  MAIN MENU%s\n' "$C_BOLD" "$C_CYAN" "$C_RESET"
            for ((i=0; i<n; i++)); do
                printf '  %d. %s\n' "$((i+1))" "${MENU_LABELS[$i]}"
            done
            printf '  0. Exit\n'
            read -rp '  Choice > ' choice || return 0
        fi
        DRY=0
        [[ $choice == 0 ]] && return 0
        if [[ $choice =~ ^[1-9][0-9]*$ ]] && (( choice >= 1 && choice <= n )); then
            mode=${MENU_MODES[choice-1]}
            if [[ $mode == dry ]]; then mode=all; DRY=1; fi
            perform "$mode" || true
            pause_for_menu
        else
            note 'Invalid choice'
        fi
    done
}
#
# Smoke checks: catalog parse, menu shape, detect idempotence, dry-run.
#
self_test() {
    local fail=0 row category name method target extra alt post mode
    local tmp root_save catalog_save installers_save logs_save reports_save cache_save
    local post_items=0
    pass() { printf '%s[OK]%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
    fail_msg() { printf '%s[FAIL]%s %s\n' "$C_RED" "$C_RESET" "$*"; fail=1; }
    skip() { printf '%s[SKIP]%s %s\n' "$C_YELLOW" "$C_RESET" "$*"; }

    printf '%s%sBob self-test%s\n' "$C_BOLD" "$C_CYAN" "$C_RESET"
    detect_distro || fail_msg 'detect_distro'
    [[ -n $DISTRO_FAMILY && -n $PKG_BIN ]] && pass "distro $DISTRO_FAMILY ($PKG_BIN)" || fail_msg 'distro vars'

    load_catalog "$SCRIPT_DIR/catalog.example.json" || fail_msg 'load catalog.example.json'
    ((${#CATALOG[@]} > 0)) && pass "example items=${#CATALOG[@]}" || fail_msg 'example empty'
    build_menu
    ((${#MENU_MODES[@]} >= 4)) && pass "menu modes=${#MENU_MODES[@]}" || fail_msg "menu too small (${#MENU_MODES[@]})"

    for row in "${CATALOG[@]}"; do
        parse_row "$row" || { fail_msg "parse_row example: $row"; continue; }
        case $method in
            pkg|flatpak|snap|repo|repo_file|rpm_url|script|node|dotnet|git|composer|archive|appimage|service|gnome|manual) ;;
            *) fail_msg "unhandled method: $method ($name)";;
        esac
        [[ -n $post ]] && ((post_items+=1))
        if [[ -n $post ]]; then
            python3 -c 'import json,sys; json.loads(sys.argv[1])' "$post" || fail_msg "post JSON: $name"
        fi
    done
    (( post_items > 0 )) && pass "example post items=$post_items" || fail_msg 'example missing post item'

    if [[ -f $SCRIPT_DIR/catalog.json ]]; then
        load_catalog "$SCRIPT_DIR/catalog.json" || fail_msg 'load catalog.json'
        pass "catalog.json items=${#CATALOG[@]}"
        for row in "${CATALOG[@]}"; do
            parse_row "$row" || { fail_msg "parse_row catalog: ${row:0:80}"; continue; }
        done
        build_menu
        local m
        for m in all verify update updates dry; do
            local found=0 i
            for ((i=0; i<${#MENU_MODES[@]}; i++)); do
                [[ ${MENU_MODES[i]} == "$m" ]] && found=1
            done
            (( found )) || fail_msg "menu missing $m"
        done
        pass "menu utilities present"
    else
        skip 'catalog.json missing: skip personal profile test'
    fi

    # Detect must be idempotent for the same base pkg target.
    load_catalog "$SCRIPT_DIR/catalog.example.json" || true
    if ((${#CATALOG[@]} > 0)); then
        parse_row "${CATALOG[0]}"
        local a b
        a=$(detect "$method" "$target" "$extra" "$alt" || true)
        b=$(detect "$method" "$target" "$extra" "$alt" || true)
        [[ $a == "$b" ]] && pass 'detect idempotent' || fail_msg "detect unstable: [$a] vs [$b]"
    fi

    # Non-interactive dry-run of the example catalog (LIVE off).
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/bob-selftest.XXXXXX") || {
        fail_msg 'mktemp'
        printf '%s%sSELF-TEST FAILED%s\n' "$C_BOLD" "$C_RED" "$C_RESET"
        return 1
    }
    root_save=$ROOT
    catalog_save=$CATALOG_FILE
    installers_save=$INSTALLERS; logs_save=$LOGS; reports_save=$REPORTS; cache_save=$CACHE
    ROOT=$tmp/root
    CATALOG_FILE=$SCRIPT_DIR/catalog.example.json
    if mkdir -p "$ROOT/installers" "$ROOT/logs" "$ROOT/reports" "$ROOT/cache"; then
        INSTALLERS=$ROOT/installers; LOGS=$ROOT/logs; REPORTS=$ROOT/reports; CACHE=$ROOT/cache
        LIVE=0; DRY=1; ROWS=(); DOWNLOADS=()
        load_catalog "$CATALOG_FILE" || fail_msg 'reload example for dry-run'
        start_run
        run_catalog all
        report || true
        ((${#ROWS[@]} > 0)) && pass "dry-run rows=${#ROWS[@]}" || fail_msg 'dry-run produced no rows'
        [[ -f $REPORT ]] && pass "report generated" || fail_msg 'report missing'
    else
        fail_msg 'tmpdir'
    fi
    ROOT=$root_save
    CATALOG_FILE=$catalog_save
    INSTALLERS=$installers_save; LOGS=$logs_save; REPORTS=$reports_save; CACHE=$cache_save
    rm -rf -- "$tmp"

    if (( fail == 0 )); then
        printf '%s%sSELF-TEST OK%s\n' "$C_BOLD" "$C_GREEN" "$C_RESET"
        return 0
    fi
    printf '%s%sSELF-TEST FAILED%s\n' "$C_BOLD" "$C_RED" "$C_RESET"
    return 1
}

usage() { printf '%s\n' "Usage: $0 [--all|--verify|--updates|--update|--backup|--list|--self-test] [--category NAME] [--dry-run]" "Extra categories: --development|--desktop|--network|--gnome or --category <catalog-category>"; }
#
# Entry: flags, prerequisites, lock, then menu or one-shot mode.
#
main() {
    local mode=menu arg line cmd i
    local -a argv=("$@")
    for ((i=0; i<${#argv[@]}; i++)); do
        arg=${argv[i]}
        case $arg in
            --help|-h) usage; return 0;;
            --version) echo "$APP $VERSION"; return 0;;
            --list) mode=list;;
            --self-test) mode=self-test;;
            --dry-run) DRY=1;;
            --category)
                ((i+1<${#argv[@]})) || { usage; return 2; }
                mode=${argv[++i]}
                ;;
            --all|--development|--desktop|--network|--gnome|--gnome-apps|--verify|--updates|--update|--backup) mode=${arg#--};;
            *) usage; return 2;;
        esac
    done
    if (( EUID == 0 )); then echo 'Do not run as root.' >&2; return 1; fi
    if [[ -e /run/ostree-booted ]]; then echo 'Atomic/ostree distros are not supported.' >&2; return 1; fi
    case $(uname -m) in x86_64|amd64) ;; *) echo 'Unsupported architecture (x86_64 required).' >&2; return 1;; esac
    detect_distro || { echo 'Unsupported distro (fedora/debian/arch).' >&2; return 1; }
    for cmd in sudo curl python3 flock tee timeout "$PKG_BIN"; do command -v "$cmd" >/dev/null || { echo "Missing command: $cmd" >&2; return 1; }; done
    if [[ $mode == self-test ]]; then
        COLOR=1
        [[ -t 1 && ${TERM:-dumb} != dumb && ! -v NO_COLOR ]] || COLOR=0
        if (( COLOR )); then
            C_RESET=$'\e[0m'; C_GREEN=$'\e[92m'; C_RED=$'\e[91m'; C_YELLOW=$'\e[93m'
            C_CYAN=$'\e[96m'; C_BLUE=$'\e[94m'; C_DIM=$'\e[2m'; C_BOLD=$'\e[1m'
        fi
        self_test
        return
    fi
    load_catalog || return 1
    if [[ $mode == list ]]; then printf '%s\n' "${CATALOG[@]}"; return 0; fi
    if (( DRY )) && [[ $mode == update || $mode == updates || $mode == backup ]]; then echo '--dry-run is not supported with --update/--updates/--backup.'; return 2; fi
    if (( DRY )) && [[ $mode == menu ]]; then mode=all; fi
    mkdir -p "$INSTALLERS" "$LOGS" "$REPORTS" "$CACHE" || return 1
    exec 9> "$ROOT/.bob.lock" || return 1
    flock -n 9 || { echo 'Bob is already running.' >&2; return 1; }
    LOG="$LOGS/bob-$(date +%Y%m%d-%H%M%S)-$$.log"
    if [[ -t 1 && -w $TTY ]]; then
        LIVE=1
        exec >>"$LOG" 2>&1
        trap 'printf "\nInterrupted. Log: %s\n" "$LOG" >"$TTY"; exit 130' INT
        refresh_header_meta
        UI_LINES=()
        printf 'Distro=%s Catalog=%s Log=%s\n' "$DISTRO_FAMILY/$PKG_BIN" "$CATALOG_FILE" "$LOG"
        header
    else
        LIVE=0
        exec > >(tee -a "$LOG") 2>&1
        trap 'printf "\nInterrupted. Log: %s\n" "$LOG"; exit 130' INT
        refresh_header_meta
        header
        note "$HEADER_META"
        note "Log: $LOG"
    fi
    [[ $mode == menu ]] && { menu; return; }
    perform "$mode"
}

[[ ${BASH_SOURCE[0]} != "$0" ]] || main "$@"
