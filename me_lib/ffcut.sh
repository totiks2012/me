#!/usr/bin/env bash
#true_method
#true_afm
# ffcut — обрезка аудио/видео по времени.
# EAP: объект приходит первым аргументом или через AFM_SELECTED.
# Интерактивно спрашивает начало, конец, режим и имя файла; поддерживает
# неинтерактивные флаги для автоматизации.

set -euo pipefail

die() { printf 'ffcut: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'HELP'
Использование:
  me ffcut FILE [опции]
  me ffcut [опции] FILE

Опции:
  --start TIME        начало (30, 1:30, 00:01:30)
  --end TIME          конец (30, 1:30, 00:01:30)
  --out PATH          выходной файл
  --copy              без перекодирования (по умолчанию, если не задан --reencode)
  --reencode          перекодирование (точная обрезка, совместимость)
  -y, --yes           не спрашивать подтверждение запуска
  --force             разрешить перезапись выходного файла
  -h, --help          эта справка

Без --start/--end значения спрашиваются в консоли. По умолчанию:
start=0, end=длительность файла, output=<имя>_cut.<ext>.

Из AFM: Alt+2 → eap или Alt+2 → ffcut; файл берётся под курсором.
HELP
}

parse_time() {
    local input=$1
    [[ $input =~ ^([0-9]{1,2}):([0-9]{2}):([0-9]{2})$ ]] && { echo $(( 10#${BASH_REMATCH[1]}*3600 + 10#${BASH_REMATCH[2]}*60 + 10#${BASH_REMATCH[3]} )); return 0; }
    [[ $input =~ ^([0-9]{1,2}):([0-9]{2})$ ]] && { echo $(( 10#${BASH_REMATCH[1]}*60 + 10#${BASH_REMATCH[2]} )); return 0; }
    [[ $input =~ ^[0-9]+$ ]] && { echo $((10#$input)); return 0; }
    return 1
}

seconds_to_hms() {
    local s=$1
    printf '%02d:%02d:%02d' $((s / 3600)) $(((s % 3600) / 60)) $((s % 60))
}

is_audio_ext() {
    case "${1,,}" in
        mp3|flac|wav|m4a|aac|ogg|opus) return 0 ;;
    esac
    return 1
}

probe_duration() {
    ffprobe -v error -show_entries format=duration -of csv=p=0 -- "$1" 2>/dev/null | awk '
        /^[0-9]+([.][0-9]+)?$/ { printf "%d\n", $1; found=1 }
        END { if (!found) exit 1 }
    '
}

has_stream() {
    local kind=$1 file=$2
    ffprobe -v error -select_streams "$kind" -show_entries stream=index -of csv=p=0 -- "$file" 2>/dev/null | grep -q .
}

prompt_time() {
    local label=$1 default=$2 value
    while true; do
        if [ -n "$default" ]; then
            read -r -p "$label [$(seconds_to_hms "$default")]: " value || exit 0
            [ -z "$value" ] && { echo "$default"; return 0; }
        else
            read -r -p "$label: " value || exit 0
            [ -z "$value" ] && return 1
        fi
        parse_time "$value" 2>/dev/null && return 0
        printf 'Неверный формат времени: %s\n' "$value" >&2
    done
}

FILE=""
START=""
END=""
OUT=""
MODE="copy"
MODE_SET=0
ASSUME_YES=0
FORCE=0

while (( $# > 0 )); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --start) [ $# -ge 2 ] || die "--start требует значение"; START=$2; shift 2 ;;
        --start=*) START=${1#*=}; shift ;;
        --end) [ $# -ge 2 ] || die "--end требует значение"; END=$2; shift 2 ;;
        --end=*) END=${1#*=}; shift ;;
        --out|--output) [ $# -ge 2 ] || die "$1 требует значение"; OUT=$2; shift 2 ;;
        --out=*|--output=*) OUT=${1#*=}; shift ;;
        --copy) MODE=copy; MODE_SET=1; shift ;;
        --reencode) MODE=reencode; MODE_SET=1; shift ;;
        -y|--yes) ASSUME_YES=1; shift ;;
        --force) FORCE=1; shift ;;
        --) shift; [ $# -gt 0 ] || break; [ -n "$FILE" ] && die "лишний аргумент: $1"; FILE=$1; shift ;;
        -*) die "неизвестная опция: $1" ;;
        *) [ -z "$FILE" ] || die "лишний аргумент: $1"; FILE=$1; shift ;;
    esac
done

[ -n "$FILE" ] || FILE=${AFM_SELECTED:-}
[ -n "$FILE" ] || usage
[ -e "$FILE" ] || die "файл не найден: $FILE"
[ -f "$FILE" ] || die "не обычный файл: $FILE"
for cmd in ffmpeg ffprobe; do
    command -v "$cmd" >/dev/null 2>&1 || die "не установлен: $cmd"
done

duration=$(probe_duration "$FILE") || die "не удалось определить длительность: $FILE"
[ "$duration" -gt 0 ] || die "пустая или неизвестная длительность: $FILE"

if [ -z "$START" ]; then
    if (( ASSUME_YES )); then
        START=0
    else
        START=$(prompt_time "Начало" 0)
    fi
fi
start_sec=$(parse_time "$START") || die "неверное начало: $START"

if [ -z "$END" ]; then
    if (( ASSUME_YES )); then
        END=$duration
    else
        END=$(prompt_time "Конец" "$duration")
    fi
fi
end_sec=$(parse_time "$END") || die "неверный конец: $END"

[ "$start_sec" -lt "$end_sec" ] || die "начало должно быть меньше конца"
[ "$end_sec" -le "$duration" ] || die "конец ($end_sec) больше длительности ($duration)"

base=${FILE%.*}
ext=${FILE##*.}
[ "$ext" != "$FILE" ] || ext=mp4
default_out="${base}_cut.${ext}"
if [ -z "$OUT" ]; then
    if (( ASSUME_YES )); then
        OUT=$default_out
    else
        read -r -p "Выходной файл [$default_out]: " OUT || exit 0
        [ -z "$OUT" ] && OUT=$default_out
    fi
fi
[ -n "$OUT" ] || die "пустой выходной файл"
out_dir=$(dirname -- "$OUT")
[ -d "$out_dir" ] || die "каталог назначения не существует: $out_dir"
if [ -e "$OUT" ] && (( ! FORCE )); then
    if (( ASSUME_YES )); then
        die "выходной файл уже существует: $OUT (используй --force)"
    fi
    read -r -p "Файл существует. Перезаписать? [y/N] " ans || exit 0
    case "$ans" in y|Y|yes|YES) ;; *) die "отменено: $OUT";; esac
fi
[ "$OUT" != "$FILE" ] || die "выходной файл совпадает с исходным"

out_ext=${OUT##*.}
if (( ! MODE_SET )); then
    if (( ASSUME_YES )); then
        MODE=copy
    else
        echo "Режим:"
        echo "  1) copy     — быстро, без перекодирования; границы по ключевым кадрам"
        echo "  2) reencode — точно, с перекодированием"
        read -r -p "Выбор [1]: " mode_ans || exit 0
        case "${mode_ans:-1}" in
            1|copy|Copy) MODE=copy ;;
            2|reencode|Reencode) MODE=reencode ;;
            *) die "неверный режим: $mode_ans" ;;
        esac
    fi
fi

# Аудио-контейнер не принимает видео: принудительно перекодируем.
if [ "$MODE" = copy ] && is_audio_ext "$out_ext" && has_stream v "$FILE"; then
    printf 'ffcut: видео в аудио-контейнер требует перекодирования; режим переключён на reencode\n' >&2
    MODE=reencode
fi

clip_len=$((end_sec - start_sec))
args=(ffmpeg -hide_banner -nostdin -ss "$(seconds_to_hms "$start_sec")" -i "$FILE" -t "$(seconds_to_hms "$clip_len")")
if is_audio_ext "$out_ext"; then
    args+=(-vn)
fi
if [ "$MODE" = copy ]; then
    args+=(-map 0:v? -map 0:a? -c copy -avoid_negative_ts make_zero)
else
    # Даём ffmpeg выбрать кодеки по контейнеру; это переносимо для видео и аудио.
    args+=(-map 0:v? -map 0:a?)
fi
args+=("$OUT")

printf '\nФайл: %s\nДлительность: %s\nОтрезок: %s — %s (%s)\nРежим: %s\nВыход: %s\n' \
    "$FILE" "$(seconds_to_hms "$duration")" "$(seconds_to_hms "$start_sec")" \
    "$(seconds_to_hms "$end_sec")" "$(seconds_to_hms "$clip_len")" "$MODE" "$OUT"
printf 'Команда: '
printf '%q ' "${args[@]}"
printf '\n\n'
if [ "$MODE" = copy ]; then
    printf 'ffcut: copy не гарантирует точные границы — режется по ключевым кадрам\n' >&2
fi

if (( ! ASSUME_YES )); then
    read -r -p "Выполнить? [Y/n] " run_ans || exit 0
    case "$run_ans" in n|N|no|NO) echo "Отменено."; exit 0 ;; esac
fi

"${args[@]}"
rc=$?
if [ "$rc" -eq 0 ]; then
    printf '\nOK: %s\n' "$OUT"
    notify-send -i video-x-generic -t 2000 "ffcut" "Готово: $(basename -- "$OUT")" 2>/dev/null || true
else
    printf '\nffcut: ffmpeg завершился с кодом %d\n' "$rc" >&2
    exit "$rc"
fi
