#!/usr/bin/env bash
#true_method
#true_afm
# me sqp2 [--output /path/archive.sb] source1 [source2 ...]
#
# Собрать SquashFS (.sb) из выбранных файлов и каталогов.
# Каталог назначения и имя образа выбираются интерактивно (fzf):
#   • «Каталог выбранного» — каталог первого источника (активная панель);
#   • «Вторая панель»      — каталог второй панели.
#
# При запуске из AFM доступны переменные окружения:
#   AFM_CURRENT_DIR — каталог активной панели;
#   AFM_OTHER_DIR   — каталог второй панели.
# Флаг --output (совместимость) задаёт предложенный путь образа и каталог
# второй панели; при его отсутствии всё определяется интерактивно.
#
# Сжатие: $SQP2_COMP (по умолчанию xz), уровень $SQP2_LEVEL; блок: 256K; проверка: unsquashfs -s.
# Прогресс: SQP2_PROGRESS=1 — сборка через tar | gv | mksquashfs -tar,
# полоса прогресса пишется в SQP2_PROGRESS_FD (по умолчанию 2; вне TTY gv молчит).
# Существующий архив не перезаписывается.
set -euo pipefail

usage() { cat <<'HELP'
sqp2 — собрать SquashFS (.sb) из выбранных файлов и каталогов.
Использование: sqp2 [--output /путь/архив.sb] источник [источник ...]
Сжатие: SQP2_COMP (по умолчанию xz), уровень SQP2_LEVEL; блок: 256K; проверка: unsquashfs -s.
Прогресс: SQP2_PROGRESS=1 (полоса через gv в SQP2_PROGRESS_FD, по умолчанию 2).
Существующий архив не перезаписывается.
HELP
}

case "${1:-}" in -h|--help) usage; exit 0;; esac

SUGGESTED_OUTPUT=""
if [[ ${1:-} == --output ]]; then
    [[ $# -ge 3 ]] || { usage >&2; exit 2; }
    SUGGESTED_OUTPUT=$2
    shift 2
fi

[[ $# -ge 1 ]] || { usage >&2; exit 2; }

# --- Нормализация источников ---
sources=(); declare -A seen=()
for src in "$@"; do
  [[ -e $src || -L $src ]] || { echo "Источник не найден: $src" >&2; exit 2; }
  src=$(realpath -e -- "$src")
  name=$(basename -- "$src")
  [[ ! ${seen[$name]+yes} ]] || { echo "Совпадают имена источников: $name" >&2; exit 2; }
  seen[$name]=1
  sources+=("$src")
done

# --- Каталог «выбранного» (активная панель) ---
SEL_DIR=$(dirname -- "${sources[0]}")

# --- Каталог «второй панели» ---
SECOND_DIR=""
if [[ -n ${AFM_OTHER_DIR:-} && -d ${AFM_OTHER_DIR} ]]; then
    SECOND_DIR=$(cd -- "${AFM_OTHER_DIR}" && pwd -P)
elif [[ -n $SUGGESTED_OUTPUT ]]; then
    sugg_dir=$(dirname -- "$SUGGESTED_OUTPUT")
    if [[ -d $sugg_dir ]]; then SECOND_DIR=$(cd -- "$sugg_dir" && pwd -P); fi
fi

# --- Выбор каталога назначения ---
DEST_DIR="$SEL_DIR"
if [[ -n $SECOND_DIR && $SECOND_DIR != "$SEL_DIR" ]] && command -v fzf >/dev/null; then
    pick=$(printf '%s\t%s\n' \
        "Каталог выбранного" "$SEL_DIR" \
        "Вторая панель" "$SECOND_DIR" \
        | fzf --delimiter=$'\t' --with-nth=1,2 --reverse \
              --prompt='Куда сохранить > ' --header='Каталог для образа')
    [[ -z $pick ]] && { echo "Отменено."; exit 0; }
    DEST_DIR=$(printf '%s' "$pick" | cut -f2)
elif [[ -n $SECOND_DIR ]]; then
    DEST_DIR="$SECOND_DIR"
fi

[[ -d $DEST_DIR ]] || { echo "Нет каталога: $DEST_DIR" >&2; exit 2; }

# --- Имя образа ---
if [[ -n $SUGGESTED_OUTPUT ]]; then
    base=$(basename -- "$SUGGESTED_OUTPUT")
else
    base=$(basename -- "${sources[0]}")
    if [[ -e ${sources[0]} ]]; then base=${base%.*}; fi
fi
[[ -n $base ]] || base="archive"
[[ ${#sources[@]} -gt 1 ]] && base="${base}_and_${#sources[@]}"

NAME="$base"
if [[ -t 0 ]]; then
    read -e -i "$base" -p "Имя образа: " input_name || true
    if [[ -n ${input_name:-} ]]; then NAME="$input_name"; fi
fi
[[ $NAME == *.sb ]] || NAME="${NAME}.sb"

output="$DEST_DIR/$NAME"

command -v mksquashfs >/dev/null || { echo 'Нет mksquashfs (squashfs-tools)' >&2; exit 127; }
command -v unsquashfs >/dev/null || { echo 'Нет unsquashfs (squashfs-tools)' >&2; exit 127; }
[[ ! -e $output && ! -L $output ]] || { echo "Архив уже существует: $output" >&2; exit 3; }

# Временный файл в каталоге назначения: перенос готового образа атомарен.
tmp=$(mktemp -- "$DEST_DIR/.sqp2-XXXXXXXX.sb")
trap 'rm -f -- "$tmp"' EXIT
# mksquashfs требует несуществующий выходной файл при -noappend.
rm -f -- "$tmp"
printf 'Сборка %d объектов → %s\n' "${#sources[@]}" "$output"
COMP=${SQP2_COMP:-xz}
comp_opts=()
if [[ -n ${SQP2_LEVEL:-} ]]; then
    comp_opts=(-Xcompression-level "$SQP2_LEVEL")
fi

PROGRESS=${SQP2_PROGRESS:-0}
PROGRESS_FD=${SQP2_PROGRESS_FD:-2}
PROGRESS_FORMAT=${SQP2_PROGRESS_FORMAT:-text}
[[ $PROGRESS_FD =~ ^[0-9]+$ ]] || PROGRESS_FD=2
GVPACK=${SQP2_GVPACK:-${GV_BIN:-}}
if [[ -z $GVPACK && -n ${HOME:-} ]]; then
    for cand in "$HOME/.local/bin/gv" "$HOME/DEV/Gv/gv"; do
        if [[ -x $cand ]]; then
            GVPACK=$cand
            break
        fi
    done
fi
if [[ -z $GVPACK ]] && command -v gv >/dev/null 2>&1; then
    GVPACK=$(command -v gv)
fi
use_progress=0
if [[ $PROGRESS == 1 ]]; then
    if [[ -n $GVPACK && -x $GVPACK ]]; then
        use_progress=1
    else
        echo 'Прогресс: gv не найден, сборка без прогресса' >&2
    fi
fi

if (( use_progress )); then
    total=$(du -scb -- "${sources[@]}" 2>/dev/null | tail -n1 | cut -f1) || total=0
    [[ $total =~ ^[0-9]+$ ]] || total=0
    gv_args=(-p -e -b -format "$PROGRESS_FORMAT")
    (( total > 0 )) && gv_args+=(-s "$total")
    tar_args=()
    root_opts=()
    if (( ${#sources[@]} == 1 )) && [[ -d ${sources[0]} ]]; then
        tar_args=(-C "${sources[0]}" .)
        root_opts=(-root-mode "$(stat -c %a -- "${sources[0]}")")
    else
        for src in "${sources[@]}"; do
            tar_args+=(-C "$(dirname -- "$src")" "$(basename -- "$src")")
        done
    fi
    set +e
    tar --xattrs --xattrs-include='*' --warning=no-file-changed -cf - "${tar_args[@]}" |
        "$GVPACK" "${gv_args[@]}" 2>&"$PROGRESS_FD" |
        mksquashfs - "$tmp" -tar -comp "$COMP" "${comp_opts[@]}" "${root_opts[@]}" -b 256K -noappend -no-progress
    sqp2_ps=("${PIPESTATUS[@]}")
    set -e
    if (( sqp2_ps[0] > 1 || sqp2_ps[1] != 0 || sqp2_ps[2] != 0 )); then
        echo "Ошибка упаковки: tar=${sqp2_ps[0]} gv=${sqp2_ps[1]} mksquashfs=${sqp2_ps[2]}" >&2
        exit 1
    fi
else
    mksquashfs "${sources[@]}" "$tmp" -comp "$COMP" "${comp_opts[@]}" -b 256K -noappend
fi
unsquashfs -s "$tmp" >/dev/null || { echo 'Ошибка проверки SquashFS' >&2; exit 1; }
[[ ! -e $output && ! -L $output ]] || { echo 'Архив появился во время сборки, отмена' >&2; exit 3; }
mv -n -- "$tmp" "$output"
[[ -f $output ]] || { echo 'Не удалось сохранить образ' >&2; exit 1; }
trap - EXIT
printf 'Готово: %s\n' "$output"
du -h -- "$output"
