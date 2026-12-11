#!/usr/bin/env bash
#true_method
#true_afm
# ffscale — изменение разрешения видео.
# EAP: объект приходит первым аргументом или через AFM_SELECTED.

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=fflib.sh
source "$SCRIPT_DIR/fflib.sh"
FFLIB_NAME=ffscale

usage() {
    cat <<'HELP'
Использование:
  me ffscale FILE [опции]

Опции:
  --size WxH        целевое разрешение (1920x1080, 1280x720, 854x480, ...)
  --out PATH        выходной файл
  -y, --yes         не спрашивать подтверждение
  --force           разрешить перезапись
  -h, --help        эта справка

Без --size разрешение выбирается в консоли. Соотношение сторон сохраняется,
размеры приводятся к чётным значениям.

Из AFM: Alt+2 → eap или Alt+2 → ffscale; файл берётся под курсором.
HELP
}

FILE=""
SIZE=""
OUT=""
ASSUME_YES=0
FORCE=0

while (( $# > 0 )); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --size) [ $# -ge 2 ] || fflib_die "--size требует WxH"; SIZE=$2; shift 2 ;;
        --size=*) SIZE=${1#*=}; shift ;;
        --out|--output) [ $# -ge 2 ] || fflib_die "$1 требует значение"; OUT=$2; shift 2 ;;
        --out=*|--output=*) OUT=${1#*=}; shift ;;
        -y|--yes) ASSUME_YES=1; shift ;;
        --force) FORCE=1; shift ;;
        --) shift; [ $# -gt 0 ] || break; [ -n "$FILE" ] && fflib_die "лишний аргумент: $1"; FILE=$1; shift ;;
        -*) fflib_die "неизвестная опция: $1" ;;
        *) [ -z "$FILE" ] || fflib_die "лишний аргумент: $1"; FILE=$1; shift ;;
    esac
done

[ -n "$FILE" ] || FILE=${AFM_SELECTED:-}
[ -n "$FILE" ] || usage
[ -e "$FILE" ] || fflib_die "файл не найден: $FILE"
[ -f "$FILE" ] || fflib_die "не обычный файл: $FILE"
fflib_require_tools

fflib_has_stream v "$FILE" || fflib_die "в файле нет видеопотока: $FILE"

if [ -z "$SIZE" ]; then
    if (( ASSUME_YES )); then
        SIZE=1280x720
    else
        echo "Разрешение:"
        echo "  1) 1920x1080"
        echo "  2) 1280x720"
        echo "  3) 854x480"
        echo "  4) другое (WxH)"
        read -r -p "Выбор [2]: " ans || exit 0
        case "${ans:-2}" in
            1) SIZE=1920x1080 ;;
            2) SIZE=1280x720 ;;
            3) SIZE=854x480 ;;
            4)
                read -r -p "Введите WxH: " SIZE || exit 0
                ;;
            *) fflib_die "неверный выбор: $ans" ;;
        esac
    fi
fi

[[ $SIZE =~ ^([0-9]+)[xX]([0-9]+)$ ]] || fflib_die "разрешение должно быть WxH, например 1280x720"
W=${BASH_REMATCH[1]}
H=${BASH_REMATCH[2]}
(( W >= 16 && H >= 16 && W <= 16384 && H <= 16384 )) || fflib_die "недопустимый размер: $SIZE"
(( W % 2 == 0 && H % 2 == 0 )) || fflib_die "ширина и высота должны быть чётными"

base=${FILE%.*}
ext=${FILE##*.}
[ "$ext" != "$FILE" ] || ext=mp4
if ! fflib_is_video_ext "$ext"; then
    fflib_die "выходной контейнер не видео: .$ext"
fi
default_out="${base}_${W}x${H}.${ext}"
if [ -z "$OUT" ]; then
    if (( ASSUME_YES )); then
        OUT=$default_out
    else
        read -r -p "Выходной файл [$default_out]: " OUT || exit 0
        [ -z "$OUT" ] && OUT=$default_out
    fi
fi
fflib_check_output "$OUT" "$FORCE" "$ASSUME_YES"
[ "$OUT" != "$FILE" ] || fflib_die "выходной файл совпадает с исходным"

out_ext=${OUT##*.}
fflib_is_video_ext "$out_ext" || fflib_die "выходной контейнер не видео: .$out_ext"

scale_filter="scale=${W}:${H}:force_original_aspect_ratio=decrease,scale=trunc(iw/2)*2:trunc(ih/2)*2"
args=(ffmpeg -hide_banner -nostdin -i "$FILE" -vf "$scale_filter" -map 0:v? -map 0:a?)
case "${out_ext,,}" in
    webm)
        args+=(-c:v libvpx-vp9 -crf 32 -b:v 0 -c:a libopus)
        ;;
    avi)
        args+=(-c:v mpeg4 -q:v 3 -c:a libmp3lame -b:a 192k)
        ;;
    mpg|mpeg)
        args+=(-c:v mpeg2video -q:v 3 -c:a mp2 -b:a 192k)
        ;;
    *)
        args+=(-c:v libx264 -crf 20 -preset medium)
        ;;
esac
args+=("$OUT")

printf '\nФайл: %s\nРазрешение: %sx%s\nВыход: %s\n' "$FILE" "$W" "$H" "$OUT"
fflib_print_command "${args[@]}"
fflib_confirm_run "$ASSUME_YES"

"${args[@]}"
rc=$?
fflib_finish "$rc" "$OUT"
