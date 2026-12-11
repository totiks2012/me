#!/usr/bin/env bash
# install_me.sh — минимальный установщик «me».
#
# Делает ровно три вещи:
#   1. определяет целевого пользователя и его домашний каталог автоматически;
#   2. прописывает me в PATH и автокомплит в ~/.bashrc, PATH — в ~/.profile;
#   3. устанавливает fzf.
#
# Целевой пользователь: ME_USER → SUDO_USER → logname (при запуске от root)
# → текущий пользователь. ME_HOME переопределяет домашний каталог.
set -euo pipefail

# ---- 1. Пользователь и домашний каталог -----------------------------------
if [ -n "${ME_USER:-}" ]; then
    TARGET_USER=$ME_USER
elif [ -n "${SUDO_USER:-}" ]; then
    TARGET_USER=$SUDO_USER
elif [ "$(id -u)" -eq 0 ]; then
    TARGET_USER=$(logname 2>/dev/null || id -un)
else
    TARGET_USER=$(id -un)
fi

passwd_entry=$(getent passwd "$TARGET_USER" || true)
if [ -z "$passwd_entry" ]; then
    echo "[me] пользователь не найден: $TARGET_USER" >&2
    exit 1
fi

TARGET_HOME=${ME_HOME:-$(printf '%s\n' "$passwd_entry" | cut -d: -f6)}
TARGET_GROUP=$(id -gn "$TARGET_USER")
if [ -z "$TARGET_HOME" ] || [ ! -d "$TARGET_HOME" ]; then
    echo "[me] домашний каталог не найден: ${TARGET_HOME:-<пусто>}" >&2
    exit 1
fi
ME_DIR="$TARGET_HOME/.local/bin/me"

echo "[me] целевой пользователь: $TARGET_USER ($TARGET_HOME)"

priv() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    else
        sudo "$@"
    fi
}

# Добавить строку в файл пользователя, если её ещё нет; поправить владельца.
add_line() {
    local file=$1 marker=$2 line=$3
    touch "$file"
    if grep -qF -- "$marker" "$file"; then
        echo "[me] уже есть в $file: $marker"
        return 0
    fi
    printf '%s\n' "$line" >> "$file"
    echo "[me] добавлено в $file: $line"
    if [ "$(id -u)" -eq 0 ] && [ "$TARGET_USER" != "root" ]; then
        chown "$TARGET_USER:$TARGET_GROUP" "$file"
    fi
}

# ---- 2. PATH и автокомплит в .bashrc / .profile ---------------------------
path_line='export PATH="'"$ME_DIR"':$PATH"'
add_line "$TARGET_HOME/.bashrc" "$ME_DIR" "$path_line"

if [ -f "$ME_DIR/me_lib/me.completion" ]; then
    add_line "$TARGET_HOME/.bashrc" "$ME_DIR/me_lib/me.completion" \
        'source "'"$ME_DIR"'/me_lib/me.completion"'
else
    echo "[me] автокомплит не найден: $ME_DIR/me_lib/me.completion — пропускаю" >&2
fi

add_line "$TARGET_HOME/.profile" "$ME_DIR" "$path_line"

# ---- 3. fzf ----------------------------------------------------------------
if command -v fzf >/dev/null 2>&1; then
    echo "[me] fzf уже установлен: $(command -v fzf)"
else
    pm=
    for c in apt-get pacman dnf apk zypper; do
        if command -v "$c" >/dev/null 2>&1; then
            pm=$c
            break
        fi
    done
    if [ -z "$pm" ]; then
        echo "[me] fzf не установлен, пакетный менеджер не найден — установите fzf вручную" >&2
        exit 1
    fi
    echo "[me] устанавливаю fzf через $pm..."
    case $pm in
        apt-get) priv apt-get update -qq && priv apt-get install -y -qq fzf ;;
        pacman)  priv pacman -S --noconfirm fzf ;;
        dnf)     priv dnf install -y fzf ;;
        apk)     priv apk add fzf ;;
        zypper)  priv zypper --non-interactive install fzf ;;
    esac
    if ! command -v fzf >/dev/null 2>&1; then
        echo "[me] не удалось установить fzf" >&2
        exit 1
    fi
    echo "[me] fzf установлен: $(command -v fzf)"
fi

echo "[me] Готово. Откройте новый терминал или выполните: source \"$TARGET_HOME/.profile\""
