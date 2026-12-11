#!/usr/bin/env bash
#true_method
#true_afm
# red — открыть текст/скрипт в выбранном редакторе.
# Объект: аргумент (EAP) или AFM_SELECTED (AFM Alt+2 → red).
# Режимы: TUI — exec в текущем терминале; GUI — setsid -f (отвязать от терминала).

set -u

RED_CONF="${RED_CONF:-$HOME/.config/me/red.conf}"

usage() {
    cat <<'HELP'
me red — открыть файл в выбранном редакторе.

  me red <файл>     открыть файл
  me red            файл из AFM_SELECTED (AFM: Alt+2 → red)

Конфиг: ~/.config/me/red.conf, строки «метка<TAB>TUI|GUI<TAB>путь».
  TUI — редактор занимает терминал до выхода (micro, vim, nano);
  GUI — запускается отвязанным от терминала (geany, mousepad).
При одном редакторе в конфиге fzf не показывается.
Нужны аргументы редактору — сделай обёртку-скрипт и укажи её путь.
HELP
}

die() { printf 'red: %s\n' "$*" >&2; exit 1; }

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
esac
[ $# -le 1 ] || die "ожидается один файл (см. me red -h)"

file="${1:-${AFM_SELECTED:-}}"
[ -n "$file" ] || { usage >&2; exit 1; }
file=$(realpath -e -- "$file" 2>/dev/null) || die "файл не найден: ${1:-$file}"
[ -f "$file" ] || die "не обычный файл: $file"

mime=$(file -b --mime-type -- "$file" 2>/dev/null) || mime=''
if [ "$mime" != "inode/x-empty" ]; then
    encoding=$(file -b --mime-encoding -- "$file" 2>/dev/null) || encoding='binary'
    [ "$encoding" = "binary" ] && die "не текст/скрипт ($mime): $file"
fi

[ -r "$RED_CONF" ] || die "нет конфига: $RED_CONF"

entries=''
skipped=0
while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    case "$line" in ''|'#'*) continue ;; esac
    label=''; mode=''; path=''
    IFS=$'\t' read -r label mode path <<<"$line"
    mode=${mode,,}
    if [ -z "$label" ] || [ -z "$mode" ] || [ -z "$path" ]; then
        printf 'red: пропуск строки (нужно: метка<TAB>TUI|GUI<TAB>путь): %s\n' "$line" >&2
        skipped=$((skipped + 1))
        continue
    fi
    case "$mode" in
        tui|gui) ;;
        *) printf 'red: пропуск %s: режим "%s" (нужно TUI|GUI)\n' "$label" "$mode" >&2
           skipped=$((skipped + 1)); continue ;;
    esac
    [ -x "$path" ] || { printf 'red: пропуск %s: нет исполняемого файла %s\n' "$label" "$path" >&2
                       skipped=$((skipped + 1)); continue; }
    entries+="$label"$'\t'"$mode"$'\t'"$path"$'\n'
done < "$RED_CONF"

[ -n "$entries" ] || die "в $RED_CONF нет валидных редакторов"

count=$(printf '%s' "$entries" | grep -c .)
selected=''
if [ "$count" -gt 1 ]; then
    command -v fzf >/dev/null 2>&1 || die "нужен fzf для выбора редактора"
    selected=$(printf '%s' "$entries" | fzf --reverse --delimiter=$'\t' \
        --with-nth=1 --header="Файл: $file" --prompt='редактор > ') || exit 0
    [ -n "$selected" ] || exit 0
else
    selected=$(printf '%s' "$entries" | head -n1)
fi

label=''; mode=''; path=''
IFS=$'\t' read -r label mode path <<<"$selected"
[ -n "$path" ] || die "не удалось разобрать выбор"

case "$mode" in
    tui) exec "$path" "$file" ;;
    gui) setsid -f "$path" "$file" >/dev/null 2>&1 || die "не удалось запустить $path"
         exit 0 ;;
esac
