
#!/usr/bin/env bash

set -uo pipefail

CONFIG_DIR="$HOME/.config"
NIXA_DIR="$CONFIG_DIR/nixa"

mkdir -p "$CONFIG_DIR"

# If the installer is not already running from ~/.config/nixa,
# move the repository there and restart from its new location.
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ "$CURRENT_DIR" != "$NIXA_DIR" ]]; then
    if [[ -e "$NIXA_DIR" ]]; then
        err "Destination already exists: $NIXA_DIR"
        exit 1
    fi

    mv "$CURRENT_DIR" "$NIXA_DIR" || {
        err "Could not move the repository to $NIXA_DIR"
        exit 1
    }

    exec bash "$NIXA_DIR/install.sh" "$@"
fi

APPS_FILE="$NIXA_DIR/apps.json"

# ============================================================
# Paths and state
# ============================================================


INSTALLED=()
FAILED=()
SKIPPED=()

log()  { echo -e "\033[1;34m[INFO]\033[0m $*"; }
ok()   { echo -e "\033[1;32m[ OK ]\033[0m $*"; }
warn() { echo -e "\033[1;33m[WARN]\033[0m $*"; }
err()  { echo -e "\033[1;31m[FAIL]\033[0m $*"; }

# ============================================================
# Dependencies
# ============================================================

for cmd in jq git; do
    if ! command -v "$cmd" &>/dev/null; then
        err "Missing dependency: $cmd"
        exit 1
    fi
done

[[ -f "$APPS_FILE" ]] || {
    err "apps.json not found."
    exit 1
}

jq -e '.apps | type == "array"' "$APPS_FILE" >/dev/null || {
    err "Invalid apps.json."
    exit 1
}

# ============================================================
# JSON helpers
# ============================================================

json() {
    jq -r "$1" "$APPS_FILE"
}

json_array() {
    mapfile -t RESULT < <(json "$1 | .[]")
}

setting() {
    json ".settings.$1"
}

# ============================================================
# Package manager detection
# ============================================================

detect_pm() {
    if [[ -f /etc/arch-release ]] && command -v pacman &>/dev/null; then
        echo "pacman"
    else
        echo "unknown"
    fi
}

PM="$(detect_pm)"

if [[ "$PM" != "pacman" ]]; then
    err "This installer only supports Arch Linux."
    exit 1
fi

# ============================================================
# Root command helper
# ============================================================

run_privileged() {
    if [[ $EUID -eq 0 ]]; then
        "$@"
    else
        sudo "$@"
    fi
}

# ============================================================
# Read package manager configuration
# ============================================================

PM_COMMAND="$(json ".managers.$PM.command // empty")"
PM_INSTALL="$(json ".managers.$PM.install_command // empty")"
PM_SUDO="$(json ".managers.$PM.sudo // false")"
PM_PREFIX="$(json ".managers.$PM.package_prefix // empty")"

json_array ".managers.$PM.flags // []"
PM_FLAGS=("${RESULT[@]}")

# ============================================================
# Package name resolution
# ============================================================

get_package() {
    local app="$1"

    json ".package_overrides.$PM[\"$app\"] // \"$app\""
}

# ============================================================
# Run configured commands
# ============================================================

install_custom() {
    local app="$1"

    local command
    command="$(json ".commands[\"$app\"].command // empty")"

    [[ -n "$command" ]] || return 1

    json_array ".commands[\"$app\"].args // []"
    local args=("${RESULT[@]}")

    if ! command -v "$command" &>/dev/null; then
        return 1
    fi

    log "Running custom installer for $app"

    "$command" "${args[@]}"
}

# ============================================================
# Native installation
# ============================================================

install_native() {
    local app="$1"
    local package

    [[ "$PM" != "unknown" ]] || return 1

    package="$(get_package "$app")"

    if [[ -z "$package" || "$package" == "null" ]]; then
        return 1
    fi

    local -a cmd=()

    if [[ "$PM_SUDO" == "true" ]]; then
        cmd+=(sudo)
    fi

    cmd+=("$PM_COMMAND")

    if [[ -n "$PM_INSTALL" ]]; then
        read -r -a install_parts <<< "$PM_INSTALL"
        cmd+=("${install_parts[@]}")
    fi

    cmd+=("${PM_FLAGS[@]}")

    if [[ -n "$PM_PREFIX" ]]; then
        package="${PM_PREFIX}${package}"
    fi

    cmd+=("$package")

    log "Native install: $package"

    "${cmd[@]}"
}

# ============================================================
# Homebrew backup
# ============================================================

install_brew_backup() {
    local app="$1"
    local package
    local cask

    [[ "$(setting brew_backup_enabled)" == "true" ]] || return 1

    command -v brew &>/dev/null || return 1

    # Don't retry Homebrew if it is already the primary manager.
    [[ "$PM" != "brew" ]] || return 1

    package="$(json ".package_overrides.brew[\"$app\"] // \"$app\"")"

    log "Trying Homebrew formula: $package"

    if brew install --formula "$package"; then
        return 0
    fi

    # Try configured cask if formula installation fails.
    cask="$(json ".brew.casks[\"$app\"] // empty")"

    [[ -n "$cask" ]] || return 1

    log "Trying Homebrew cask: $cask"

    json_array ".brew.cask_flags // [\"--cask\"]"
    local flags=("${RESULT[@]}")

    brew install "${flags[@]}" "$cask"
}

# ============================================================
# AUR
# ============================================================

install_aur() {
    local app="$1"
    local helper=""

    [[ "$PM" == "pacman" ]] || return 1
    [[ "$(setting aur_enabled)" == "true" ]] || return 1

    json_array ".settings.aur_helper_priority"
    local helpers=("${RESULT[@]}")

    for helper_candidate in "${helpers[@]}"; do
        if command -v "$helper_candidate" &>/dev/null; then
            helper="$helper_candidate"
            break
        fi
    done

    [[ -n "$helper" ]] || return 1

    if ! jq -e --arg app "$app" \
        '.aur.packages | index($app) != null' \
        "$APPS_FILE" >/dev/null; then
        return 1
    fi

    log "AUR install: $app"

    "$helper" -S --needed --noconfirm "$app"
}

# ============================================================
# Flatpak
# ============================================================

install_flatpak() {
    local app="$1"
    local id

    [[ "$(setting flatpak_enabled)" == "true" ]] || return 1

    command -v flatpak &>/dev/null || return 1

    id="$(json ".flatpak.applications[\"$app\"] // empty")"

    [[ -n "$id" ]] || return 1

    local remote
    remote="$(setting flatpak_remote)"

    # Configure Flathub if necessary.
    if ! flatpak remotes --columns=name | grep -Fxq "$remote"; then
        log "Adding Flatpak remote: $remote"

        flatpak remote-add --user --if-not-exists \
            "$remote" "$(setting flatpak_remote_url)" || return 1
    fi

    json_array ".flatpak.flags"
    local flags=("${RESULT[@]}")

    log "Flatpak install: $id"

    flatpak install "${flags[@]}" "$remote" "$id"
}

install_app() {
    local app="$1"

    echo
    log "Installing $app..."

    if install_native "$app"; then
        INSTALLED+=("$app")
        ok "$app installed through $PM."
        return
    fi

    if install_aur "$app"; then
        INSTALLED+=("$app")
        ok "$app installed through AUR."
        return
    fi

    # Backups
    
    if install_brew_backup "$app"; then
        INSTALLED+=("$app")
        ok "$app installed through Homebrew."
        return
    fi

    if install_flatpak "$app"; then
        INSTALLED+=("$app")
        ok "$app installed through Flatpak."
        return
    fi

    if install_custom "$app"; then
        INSTALLED+=("$app")
        ok "$app installed through custom command."
        return
    fi

    FAILED+=("$app")
    err "Could not install $app."
}

# ============================================================
# Move configuration files
# ============================================================

move_configs() {
    [[ "$(setting move_configs)" == "true" ]] || return

    mkdir -p "$CONFIG_DIR"

    local entry
    local name
    local target

    while IFS= read -r -d '' entry; do
        name="$(basename "$entry")"

        case "$name" in
            apps.json|install.sh|.git)
                continue
                ;;
        esac

        target="$CONFIG_DIR/$name"

        if [[ "$(setting preserve_existing)" == "true" ]] &&
            [[ -e "$target" || -L "$target" ]]; then

            warn "Preserving existing $target"
            SKIPPED+=("$name")
            continue
        fi

        if mv -- "$entry" "$target"; then
            ok "Moved $name"
        else
            err "Failed to move $name"
        fi

    done < <(
        find "$NIXA_DIR" -mindepth 1 -maxdepth 1 -print0
    )
}

link_configs() {
    log "Linking configuration files..."

    shopt -s dotglob nullglob

    for item in "$NIXA_DIR"/*; do
        [[ -e "$item" ]] || continue

        local name
        name="$(basename "$item")"

        # Never link installer files or repository metadata.
        case "$name" in
            apps.json|install.sh|.git|.gitignore|README.md|LICENSE)
                continue
                ;;
        esac

        local target="$CONFIG_DIR/$name"

        if [[ -L "$target" ]]; then
            local current
            current="$(readlink -f "$target" 2>/dev/null || true)"

            if [[ "$current" == "$item" ]]; then
                ok "$name is already linked"
                continue
            fi

            warn "Existing symlink found: $target"
            continue
        fi

        if [[ -e "$target" ]]; then
            warn "Preserving existing configuration: $target"
            continue
        fi

        if ln -s "$item" "$target"; then
            ok "Linked $name"
        else
            err "Failed to link $name"
            FAILED+=("$name")
        fi
    done

    shopt -u dotglob nullglob
}


# ============================================================
# Summary
# ============================================================

summary() {
    echo
    echo "======================================"
    echo "          INSTALL SUMMARY"
    echo "======================================"

    echo
    echo "Installed (${#INSTALLED[@]}):"
    printf '  %s\n' "${INSTALLED[@]}"

    echo
    echo "Failed (${#FAILED[@]}):"
    printf '  %s\n' "${FAILED[@]}"

    echo
    echo "Skipped (${#SKIPPED[@]}):"
    printf '  %s\n' "${SKIPPED[@]}"

    echo
    echo "======================================"
}

# ============================================================
# Execute
# ============================================================

json_array ".apps"
APPS=("${RESULT[@]}")

for app in "${APPS[@]}"; do
    install_app "$app"
done

# ============================================================
# Execute
# ============================================================

main() {
    json_array ".apps"
    APPS=("${RESULT[@]}")

    for app in "${APPS[@]}"; do
        install_app "$app"
    done

    link_configs

    if [[ "$(setting install_lazyvim)" == "true" ]]; then
        install_lazyvim
    fi

    summary
}

main "$@"
