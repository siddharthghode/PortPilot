#!/usr/bin/env bash
# PortPilot One-Step Installer for EC2 & Linux Servers
# Installs PortPilot into an isolated virtual environment and exposes `portpilot`
# globally (/usr/local/bin/portpilot when privileged) and/or in ~/.local/bin/portpilot.
#
# Usage:
#   ./install.sh                # Standard install (works with `portpilot` and `sudo portpilot`)
#   ./install.sh --user         # User-local install (~/.local/bin/portpilot, no /usr/local/bin link)
#   ./install.sh --dev          # Editable dev install into .venv with pytest & ruff
#   ./install.sh --uninstall    # Remove installed PortPilot venv and symlinks

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

USER_ONLY=false
DEV_MODE=false
UNINSTALL=false
INSTALL_SYS_DEPS=true

while [[ $# -gt 0 ]]; do
    case "$1" in
        --user)
            USER_ONLY=true
            shift
            ;;
        --dev)
            DEV_MODE=true
            shift
            ;;
        --no-system-deps)
            INSTALL_SYS_DEPS=false
            shift
            ;;
        --uninstall)
            UNINSTALL=true
            shift
            ;;
        -h|--help)
            cat <<'EOF'
Usage: ./install.sh [OPTIONS]

Install PortPilot directly after cloning onto an EC2 or Linux instance.

Options:
  --user             Install for current user only (~/.local/bin/portpilot)
  --dev              Install editable package + dev tools into ./.venv
  --no-system-deps   Skip automatic apt/dnf/yum installation of Python/venv/iproute2
  --uninstall        Remove PortPilot venv and CLI symlinks
  -h, --help         Show this help message
EOF
            exit 0
            ;;
        *)
            echo "Error: Unknown option '$1'" >&2
            exit 2
            ;;
    esac
done

IS_ROOT=false
if [[ "$(id -u)" -eq 0 ]]; then
    IS_ROOT=true
fi

if "${IS_ROOT}"; then
    DEFAULT_VENV_DIR="/opt/portpilot/venv"
else
    DEFAULT_VENV_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/portpilot/venv"
fi

if "${DEV_MODE}"; then
    VENV_DIR="${REPO_ROOT}/.venv"
else
    VENV_DIR="${PORTPILOT_VENV_DIR:-${DEFAULT_VENV_DIR}}"
fi

USER_BIN_DIR="$HOME/.local/bin"
SYSTEM_BIN_LINK="/usr/local/bin/portpilot"
USER_BIN_LINK="${USER_BIN_DIR}/portpilot"

run_privileged() {
    if "${IS_ROOT}"; then
        "$@"
    elif command -v sudo >/dev/null 2>&1; then
        sudo "$@"
    else
        return 1
    fi
}

if "${UNINSTALL}"; then
    echo "Uninstalling PortPilot..."
    if [[ -L "${USER_BIN_LINK}" || -f "${USER_BIN_LINK}" ]]; then
        rm -f "${USER_BIN_LINK}"
        echo "Removed ${USER_BIN_LINK}"
    fi
    if [[ -L "${SYSTEM_BIN_LINK}" || -f "${SYSTEM_BIN_LINK}" ]]; then
        if "${IS_ROOT}" || [[ -w "$(dirname "${SYSTEM_BIN_LINK}")" ]]; then
            rm -f "${SYSTEM_BIN_LINK}"
            echo "Removed ${SYSTEM_BIN_LINK}"
        elif command -v sudo >/dev/null 2>&1; then
            sudo rm -f "${SYSTEM_BIN_LINK}"
            echo "Removed ${SYSTEM_BIN_LINK}"
        fi
    fi
    for dir in "${VENV_DIR}" "/opt/portpilot/venv" "${XDG_DATA_HOME:-$HOME/.local/share}/portpilot/venv"; do
        if [[ -d "${dir}" ]]; then
            if [[ -w "$(dirname "${dir}")" ]]; then
                rm -rf "${dir}"
                echo "Removed ${dir}"
            elif command -v sudo >/dev/null 2>&1; then
                sudo rm -rf "${dir}"
                echo "Removed ${dir}"
            fi
        fi
    done
    echo "PortPilot uninstalled."
    exit 0
fi

find_python311_plus() {
    local candidate major minor
    for candidate in python3.14 python3.13 python3.12 python3.11 python3; do
        if command -v "${candidate}" >/dev/null 2>&1; then
            major="$("${candidate}" -c 'import sys; print(sys.version_info.major)' 2>/dev/null || echo 0)"
            minor="$("${candidate}" -c 'import sys; print(sys.version_info.minor)' 2>/dev/null || echo 0)"
            if [[ "${major}" -gt 3 ]] || { [[ "${major}" -eq 3 ]] && [[ "${minor}" -ge 11 ]]; }; then
                command -v "${candidate}"
                return 0
            fi
        fi
    done
    return 1
}

python_has_venv() {
    local py_bin="$1"
    "${py_bin}" -c 'import venv, ensurepip' >/dev/null 2>&1
}

install_os_prerequisites() {
    local need_python=false
    local need_ss=false
    local py_bin=""

    if py_bin="$(find_python311_plus)"; then
        if ! python_has_venv "${py_bin}"; then
            need_python=true
        fi
    else
        need_python=true
    fi

    if ! command -v ss >/dev/null 2>&1; then
        need_ss=true
    fi

    if ! "${need_python}" && ! "${need_ss}"; then
        return 0
    fi

    if ! "${INSTALL_SYS_DEPS}"; then
        return 0
    fi

    echo "[1/4] Installing missing OS prerequisites for EC2..."
    if command -v apt-get >/dev/null 2>&1; then
        local pkgs=()
        if "${need_python}"; then
            local py_mm=""
            if [[ -n "${py_bin}" ]]; then
                py_mm="$("${py_bin}" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')"
                pkgs+=("python${py_mm}-venv" "python3-pip")
            else
                # Ubuntu 22.04+ / Debian 12+
                pkgs+=("python3" "python3-venv" "python3-pip")
            fi
        fi
        if "${need_ss}"; then
            pkgs+=("iproute2")
        fi
        if [[ ${#pkgs[@]} -gt 0 ]]; then
            run_privileged env DEBIAN_FRONTEND=noninteractive apt-get update -qq
            if ! run_privileged env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${pkgs[@]}"; then
                # Fallback to generic python3-venv if versioned package wasn't found
                run_privileged env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq python3 python3-venv python3-pip iproute2
            fi
        fi
    elif command -v dnf >/dev/null 2>&1; then
        local pkgs=()
        if "${need_python}"; then
            if dnf list available python3.12 >/dev/null 2>&1; then
                pkgs+=("python3.12" "python3.12-pip")
            elif dnf list available python3.11 >/dev/null 2>&1; then
                pkgs+=("python3.11" "python3.11-pip")
            else
                pkgs+=("python3" "python3-pip")
            fi
        fi
        if "${need_ss}"; then
            pkgs+=("iproute")
        fi
        if [[ ${#pkgs[@]} -gt 0 ]]; then
            run_privileged dnf install -y -q "${pkgs[@]}"
        fi
    elif command -v yum >/dev/null 2>&1; then
        local pkgs=()
        if "${need_python}"; then
            pkgs+=("python3" "python3-pip")
        fi
        if "${need_ss}"; then
            pkgs+=("iproute")
        fi
        if [[ ${#pkgs[@]} -gt 0 ]]; then
            run_privileged yum install -y -q "${pkgs[@]}"
        fi
    else
        echo "Warning: No supported package manager (apt-get/dnf/yum) detected; skipping OS package install." >&2
    fi
}

echo "=========================================================="
echo "  PortPilot: EC2 / Linux Installer"
echo "=========================================================="

install_os_prerequisites

PYTHON_BIN="$(find_python311_plus || true)"
if [[ -z "${PYTHON_BIN}" ]]; then
    echo "Error: Python 3.11 or newer is required." >&2
    echo "Install Python 3.11+ (e.g. 'sudo apt-get install -y python3 python3-venv' or 'sudo dnf install -y python3.12') and re-run." >&2
    exit 1
fi

if ! python_has_venv "${PYTHON_BIN}"; then
    echo "Error: '${PYTHON_BIN}' is missing venv/ensurepip support." >&2
    echo "Install python3-venv (e.g. 'sudo apt-get install -y python3-venv') and re-run." >&2
    exit 1
fi

PY_VERSION="$("${PYTHON_BIN}" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}.{sys.version_info.micro}")')"
echo "[1/4] Using Python ${PY_VERSION} (${PYTHON_BIN})"

echo "[2/4] Creating isolated virtual environment at ${VENV_DIR}..."
mkdir -p "$(dirname "${VENV_DIR}")"
if [[ ! -x "${VENV_DIR}/bin/python" ]]; then
    "${PYTHON_BIN}" -m venv "${VENV_DIR}"
fi

echo "[3/4] Installing PortPilot..."
"${VENV_DIR}/bin/pip" install --upgrade pip >/dev/null
if "${DEV_MODE}"; then
    "${VENV_DIR}/bin/pip" install --no-cache-dir -e "${REPO_ROOT}[dev]"
else
    "${VENV_DIR}/bin/pip" install --no-cache-dir "${REPO_ROOT}"
fi

echo "[4/4] Linking portpilot CLI..."
LINKED_GLOBAL=false
LINKED_USER=false

if ! "${USER_ONLY}"; then
    if "${IS_ROOT}" || [[ -w "$(dirname "${SYSTEM_BIN_LINK}")" ]]; then
        ln -sf "${VENV_DIR}/bin/portpilot" "${SYSTEM_BIN_LINK}"
        LINKED_GLOBAL=true
    elif command -v sudo >/dev/null 2>&1; then
        if sudo ln -sf "${VENV_DIR}/bin/portpilot" "${SYSTEM_BIN_LINK}"; then
            LINKED_GLOBAL=true
        fi
    fi
fi

if ! "${IS_ROOT}"; then
    mkdir -p "${USER_BIN_DIR}"
    ln -sf "${VENV_DIR}/bin/portpilot" "${USER_BIN_LINK}"
    LINKED_USER=true
fi

echo ""
echo "Verified: $("${VENV_DIR}/bin/portpilot" --version)"
echo "=========================================================="
echo "  PortPilot installed successfully!"
if "${LINKED_GLOBAL}"; then
    echo "  CLI path : ${SYSTEM_BIN_LINK} (available to all users & sudo)"
fi
if "${LINKED_USER}"; then
    echo "  User path: ${USER_BIN_LINK}"
    if ! "${LINKED_GLOBAL}" && [[ ":${PATH}:" != *":${USER_BIN_DIR}:"* ]]; then
        echo ""
        echo "  Add ~/.local/bin to your PATH to run 'portpilot' from anywhere:"
        echo "    export PATH=\"\$HOME/.local/bin:\$PATH\""
        echo "    echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.bashrc"
    fi
fi
echo ""
echo "  Quick start:"
echo "    portpilot check"
echo "    portpilot services"
echo "    sudo portpilot inspect 80"
echo "    sudo portpilot stop 8000 --dry-run"
echo "=========================================================="
