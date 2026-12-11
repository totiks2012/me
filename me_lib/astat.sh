#!/usr/bin/env bash
#true_method
#true_afm
# astat — монитор реального состояния автозапуска.
#
# Читает записи автозапуска (*.desktop) и показывает для каждой:
#   • включён ли автозапуск (Hidden / X-GNOME-Autostart-enabled);
#   • запущен ли процесс сейчас (pgrep по пути/имени из Exec);
#   • PID найденных процессов.
#
# Использование:
#   me astat [КАТАЛОГ_AUTOSTART]
#
# По умолчанию: ${XDG_CONFIG_HOME:-$HOME/.config}/autostart
# Таблица рисуется через метод me_lib/uni_tables.sh.

set -o pipefail

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -d "$LIB_DIR" ] || LIB_DIR="$HOME/.local/bin/me/me_lib"

# shellcheck source=/dev/null
[ -f "$LIB_DIR/color.sh" ] && . "$LIB_DIR/color.sh"
# shellcheck source=/dev/null
[ -f "$LIB_DIR/uni_tables.sh" ] && . "$LIB_DIR/uni_tables.sh"

if ! declare -f uni_tables >/dev/null 2>&1; then
    uni_tables() {
        [ "${1:-}" = "---" ] && return 0
        printf '%s\t%s\n' "$1" "${2:-}"
    }
fi

usage() {
    cat <<'EOF'
me astat — монитор реального состояния автозапуска.

Использование:
  me astat [КАТАЛОГ_AUTOSTART]

Читает *.desktop из каталога (по умолчанию
${XDG_CONFIG_HOME:-$HOME/.config}/autostart) и выводит таблицу:
  Скрипт | Автозапуск | Статус | PID | Команда

Статус «запущен» определяется по процессу из Exec (путь и имя),
для скриптов-обёрток дополнительно проверяются цели exec/nohup.
EOF
}

die() { printf 'me astat: %s\n' "$*" >&2; exit 1; }

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
esac

AUTOSTART_DIR="${1:-${XDG_CONFIG_HOME:-$HOME/.config}/autostart}"
[ -d "$AUTOSTART_DIR" ] || die "каталог не найден: $AUTOSTART_DIR"
command -v pgrep >/dev/null 2>&1 || die "требуется pgrep (пакет procps)"

trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

truncate_col() {
    local s="$1" max="$2"
    if [ "${#s}" -gt "$max" ]; then
        printf '%s…' "${s:0:max-1}"
    else
        printf '%s' "$s"
    fi
}

# Поля [Desktop Entry]: Name, Exec, Hidden, X-GNOME-Autostart-enabled.
desktop_fields() {
    awk -F'=' '
        /^\[/ {
            in_entry = ($0 == "[Desktop Entry]")
            next
        }
        !in_entry { next }
        /^Name=/                && name  == "" { sub(/^Name=/, ""); name = $0 }
        /^Exec=/                && exec  == "" { sub(/^Exec=/, ""); exec = $0 }
        /^Hidden=/              { hidden = $2 }
        /^X-GNOME-Autostart-enabled=/ { enabled = $2 }
        END { printf "%s\x1f%s\x1f%s\x1f%s\n", name, exec, hidden, enabled }
    ' "$1"
}

# Exec без field-codes (%f, %U, ...).
clean_exec() {
    printf '%s' "$1" | awk '{ gsub(/%[fFuUdDnNickvm]/, ""); sub(/[[:space:]]+$/, ""); print }'
}

# Первое слово команды с учётом кавычек (без eval).
first_token() {
    local s
    s=$(trim "$1")
    case "$s" in
        \"*)
            s="${s#\"}"
            printf '%s' "${s%%\"*}"
            ;;
        \'*)
            s="${s#\'}"
            printf '%s' "${s%%\'*}"
            ;;
        *)
            printf '%s' "${s%%[[:space:]]*}"
            ;;
    esac
}

# Экранирование для pgrep -f (расширенное регулярное выражение).
regex_escape() {
    printf '%s' "$1" | sed 's/[][\\.^$*+?(){}|]/\\&/g'
}

resolve_cmd() {
    local cmd="$1" resolved
    if [[ "$cmd" == */* ]]; then
        printf '%s' "$cmd"
        return
    fi
    resolved=$(command -v -- "$cmd" 2>/dev/null || true)
    printf '%s' "${resolved:-$cmd}"
}

# Цели exec/nohup внутри скрипта-обёртки (например, l_sxhkd.sh → sxhkd).
nested_targets() {
    local f="$1"
    [ -f "$f" ] && [ -r "$f" ] || return 0
    [ "$(head -c 2 "$f" 2>/dev/null)" = '#!' ] || return 0
    awk '
        /^[[:space:]]*#/ { next }
        {
            line = $0
            sub(/^[[:space:]]+/, "", line)
            if (match(line, /^(exec|nohup)[[:space:]]+/)) {
                line = substr(line, RLENGTH + 1)
                sub(/^[[:space:]]+/, "", line)
                n = split(line, a, /[[:space:]&;|]+/)
                for (i = 1; i <= n; i++) {
                    t = a[i]
                    if (t == "" || t ~ /^-/ || t ~ /^[A-Za-z_][A-Za-z0-9_]*=/) continue
                    print t
                    break
                }
            }
        }
    ' "$f"
}

add_sig() {
    local sig="$1" cur
    [ -n "$sig" ] || return 0
    for cur in "${SIGS[@]}"; do
        [ "$cur" = "$sig" ] && return 0
    done
    SIGS+=("$sig")
}

add_sig_nested() {
    local sig="$1" cur
    [ -n "$sig" ] || return 0
    for cur in "${SIGS_NESTED[@]}"; do
        [ "$cur" = "$sig" ] && return 0
    done
    SIGS_NESTED+=("$sig")
}

pids_for_sigs() {
    local array_name="$1" sig pids=""
    local -n sigs="$array_name"
    for sig in "${sigs[@]}"; do
        [ "${#sig}" -ge 3 ] || continue
        pids+=$(pgrep -f -- "$(regex_escape "$sig")" 2>/dev/null | awk -v self="$$" '$1 != self')
        pids+=$'\n'
    done
    printf '%s\n' "$pids" | awk 'NF && !seen[$1]++ { printf "%s%s", sep, $1; sep = "," }'
}

SIGS=()
SIGS_NESTED=()

uni_tables "Скрипт" "Автозапуск" "Статус" "PID" "Команда"

total=0
running=0
stopped=0

while IFS= read -r -d '' file; do
    total=$((total + 1))
    base=$(basename -- "$file" .desktop)

    IFS=$'\x1f' read -r name exec_line hidden enabled < <(desktop_fields "$file")
    name=$(trim "$name")
    [ -n "$name" ] || name="$base"

    auto=1
    [ "$(trim "$hidden")" = "true" ] && auto=0
    [ "$(trim "$enabled")" = "false" ] && auto=0
    if [ "$auto" -eq 1 ]; then
        auto_col=$(green "вкл")
    else
        auto_col=$(gray "выкл")
    fi

    exec_line=$(clean_exec "$exec_line")
    cmd=$(first_token "$exec_line")
    resolved=$(resolve_cmd "$cmd")

    SIGS=()
    SIGS_NESTED=()
    add_sig "$cmd"
    add_sig "$(basename -- "$resolved")"
    if [ -f "$resolved" ]; then
        while IFS= read -r t; do
            add_sig_nested "$t"
            add_sig_nested "$(basename -- "$(resolve_cmd "$t")")"
        done < <(nested_targets "$resolved")
    fi

    pids=""
    if [ -n "$cmd" ]; then
        pids=$(pids_for_sigs SIGS)
        if [ -z "$pids" ]; then
            pids=$(pids_for_sigs SIGS_NESTED)
        fi
    fi

    if [ -n "$pids" ]; then
        running=$((running + 1))
        status_col=$(bgreen "запущен")
        pid_col=$(cyan "$(truncate_col "$pids" 28)")
    else
        stopped=$((stopped + 1))
        status_col=$(bred "нет")
        pid_col=$(gray "-")
    fi

    uni_tables "$name" "$auto_col" "$status_col" "$pid_col" "$(truncate_col "$exec_line" 48)"
done < <(find "$AUTOSTART_DIR" -maxdepth 1 -type f -name '*.desktop' -print0 2>/dev/null | sort -z)

uni_tables "---"

if [ "$total" -eq 0 ]; then
    echo "Нет записей автозапуска в $AUTOSTART_DIR"
    exit 0
fi

printf 'Всего: %d, запущено: %d, не запущено: %d\n' "$total" "$running" "$stopped"
