#!/usr/bin/env bash
#true_method
#true_afm
# ffglue — склейка или вставка аудио/видео.
# EAP: целевой файл — объект под курсором; дополнительные файлы — отметки AFM
# (AFM_MARKED_JSON) или аргументы CLI.

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=fflib.sh
source "$SCRIPT_DIR/fflib.sh"
FFLIB_NAME=ffglue

usage() {
    cat <<'HELP'
Использование:
  me ffglue TARGET [EXTRA...] [опции]

Режимы:
  concat  склеить: TARGET + EXTRA... по порядку
  insert  вставить EXTRA... в TARGET в точку --at

Опции:
  --mode concat|insert   режим (иначе спрашивается)
  --at TIME              точка вставки для insert (30, 1:30, 00:01:30)
  --out PATH             выходной файл
  --copy                 сначала пробовать без перекодирования (по умолчанию)
  --reencode             сразу нормализовать/перекодировать
  -y, --yes              не спрашивать подтверждение
  --force                разрешить перезапись
  -h, --help             эта справка

Дополнительные файлы:
  - CLI: все позиционные аргументы после TARGET;
  - AFM: отметки активной панели (AFM_MARKED_JSON);
  - если отметок нет — пути можно ввести по одному на строку.

Сначала делается попытка copy, если потоки совместимы. При несовпадении
кодеков/разрешений/частот ffglue сообщает об этом и нормализует все файлы
до одного общего формата.

Из AFM: отметить клипы, поставить курсор на целевой файл,
Alt+2 → eap или Alt+2 → ffglue.
HELP
}

TARGET=""
EXTRAS=()
MODE=""
AT=""
OUT=""
ASSUME_YES=0
FORCE=0
FORCE_REENCODE=0

while (( $# > 0 )); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --mode) [ $# -ge 2 ] || fflib_die "--mode требует concat|insert"; MODE=$2; shift 2 ;;
        --mode=*) MODE=${1#*=}; shift ;;
        --at) [ $# -ge 2 ] || fflib_die "--at требует значение"; AT=$2; shift 2 ;;
        --at=*) AT=${1#*=}; shift ;;
        --out|--output) [ $# -ge 2 ] || fflib_die "$1 требует значение"; OUT=$2; shift 2 ;;
        --out=*|--output=*) OUT=${1#*=}; shift ;;
        --copy) FORCE_REENCODE=0; shift ;;
        --reencode) FORCE_REENCODE=1; shift ;;
        -y|--yes) ASSUME_YES=1; shift ;;
        --force) FORCE=1; shift ;;
        --) shift; while (( $# > 0 )); do
                if [ -z "$TARGET" ]; then TARGET=$1; else EXTRAS+=("$1"); fi
                shift
            done ;;
        -*) fflib_die "неизвестная опция: $1" ;;
        *) if [ -z "$TARGET" ]; then TARGET=$1; else EXTRAS+=("$1"); fi; shift ;;
    esac
done

[ -n "$TARGET" ] || TARGET=${AFM_SELECTED:-}
[ -n "$TARGET" ] || usage
[ -e "$TARGET" ] || fflib_die "целевой файл не найден: $TARGET"
[ -f "$TARGET" ] || fflib_die "целевой файл не обычный: $TARGET"
fflib_require_tools
command -v python3 >/dev/null 2>&1 || fflib_die "не установлен: python3"

# --- дополнительные файлы -------------------------------------------------
if [ ${#EXTRAS[@]} -eq 0 ] && [ -n "${AFM_MARKED_JSON:-}" ] && [ "$AFM_MARKED_JSON" != "[]" ]; then
    mapfile -d '' EXTRAS < <(
        printf '%s' "$AFM_MARKED_JSON" | python3 -c 'import json,sys
try:
    for p in json.load(sys.stdin):
        sys.stdout.write(p + "\0")
except Exception:
    pass' 2>/dev/null
    )
fi

if [ ${#EXTRAS[@]} -eq 0 ] && (( ! ASSUME_YES )); then
    echo "Дополнительные файлы (по одному на строку, пустая строка — готово):"
    while true; do
        read -r extra || break
        [ -z "$extra" ] && break
        EXTRAS+=("$extra")
    done
fi

[ ${#EXTRAS[@]} -gt 0 ] || fflib_die "нужен хотя бы один дополнительный файл (отметь файлы в AFM или передай аргументами)"

# Убираем дубликаты и сам TARGET.
dedup=()
declare -A seen=()
target_real=$(realpath -e -- "$TARGET") || fflib_die "не удалось разрешить путь: $TARGET"
seen["$target_real"]=1
for f in "${EXTRAS[@]}"; do
    [ -e "$f" ] || fflib_die "файл не найден: $f"
    [ -f "$f" ] || fflib_die "не обычный файл: $f"
    real=$(realpath -e -- "$f") || fflib_die "не удалось разрешить путь: $f"
    [ -n "${seen[$real]+x}" ] && continue
    seen["$real"]=1
    dedup+=("$f")
done
EXTRAS=("${dedup[@]}")
[ ${#EXTRAS[@]} -gt 0 ] || fflib_die "после удаления дубликатов не осталось дополнительных файлов"

if [ -z "$MODE" ]; then
    if (( ASSUME_YES )); then
        MODE=concat
    else
        echo "Режим:"
        echo "  1) concat — склеить TARGET + дополнительные файлы"
        echo "  2) insert — вставить дополнительные файлы в TARGET"
        read -r -p "Выбор [1]: " ans || exit 0
        case "${ans:-1}" in
            1|concat) MODE=concat ;;
            2|insert) MODE=insert ;;
            *) fflib_die "неверный режим: $ans" ;;
        esac
    fi
fi
case "${MODE,,}" in
    concat|glue) MODE=concat ;;
    insert|splice) MODE=insert ;;
    *) fflib_die "неизвестный режим: $MODE" ;;
esac

# --- медиа-тип ------------------------------------------------------------
has_video=0
has_audio=0
for f in "$TARGET" "${EXTRAS[@]}"; do
    fflib_has_stream v "$f" && has_video=$((has_video + 1))
    fflib_has_stream a "$f" && has_audio=$((has_audio + 1))
done
if (( has_video == ${#EXTRAS[@]} + 1 )); then
    MEDIA=video
elif (( has_video == 0 && has_audio == ${#EXTRAS[@]} + 1 )); then
    MEDIA=audio
else
    fflib_die "нельзя смешивать видео и аудио или файлы без аудиодорожки"
fi

# --- точка вставки --------------------------------------------------------
at_sec=0
if [ "$MODE" = insert ]; then
    if [ -z "$AT" ]; then
        if (( ASSUME_YES )); then
            fflib_die "для insert нужен --at"
        fi
        while true; do
            read -r -p "Вставить после (30, 1:30, 00:01:30): " AT || exit 0
            [ -n "$AT" ] && at_sec=$(fflib_parse_time "$AT" 2>/dev/null) && break
            echo "Неверный формат времени." >&2
        done
    else
        at_sec=$(fflib_parse_time "$AT") || fflib_die "неверное время вставки: $AT"
    fi
fi

base=${TARGET%.*}
orig_ext=${TARGET##*.}
[ "$orig_ext" != "$TARGET" ] || orig_ext=mp4
if [ -z "$OUT" ]; then
    if (( ASSUME_YES )); then
        OUT="${base}_${MODE}.${orig_ext}"
    else
        default_out="${base}_${MODE}.${orig_ext}"
        read -r -p "Выходной файл [$default_out]: " OUT || exit 0
        [ -z "$OUT" ] && OUT=$default_out
    fi
fi
fflib_check_output "$OUT" "$FORCE" "$ASSUME_YES"
[ "$OUT" != "$TARGET" ] || fflib_die "выходной файл совпадает с целевым"
out_ext=${OUT##*.}
if [ "$MEDIA" = video ]; then
    fflib_is_video_ext "$out_ext" || fflib_die "выходной контейнер не видео: .$out_ext"
else
    fflib_is_audio_ext "$out_ext" || fflib_die "выходной контейнер не аудио: .$out_ext"
fi

TMPDIR_GLUE=$(mktemp -d "${TMPDIR:-/tmp}/ffglue.XXXXXX") || fflib_die "mktemp"
trap 'rm -rf -- "$TMPDIR_GLUE"' EXIT
tmp_final="$TMPDIR_GLUE/final.$out_ext"

media_signature() {
    ffprobe -v error -print_format json -show_streams -- "$1" 2>/dev/null | python3 -c '
import json, sys
d = json.load(sys.stdin)
parts = []
for s in d.get("streams", []):
    t = s.get("codec_type")
    if t == "video":
        parts.append("v:%s:%sx%s" % (s.get("codec_name"), s.get("width"), s.get("height")))
    elif t == "audio":
        parts.append("a:%s:%s:%s" % (s.get("codec_name"), s.get("sample_rate"), s.get("channels")))
print("|".join(sorted(parts)))
' 2>/dev/null
}

concat_list() {
    local list=$1 f
    shift
    : > "$list"
    for f in "$@"; do
        printf "file '%s'\n" "$(printf '%s' "$f" | sed "s/'/'\\\\''/g")" >> "$list"
    done
}

video_dimensions() {
    ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=s=x:p=0 -- "$1" 2>/dev/null
}

codec_args_for_video() {
    local ext=${1,,}
    case "$ext" in
        webm) printf '%s\n' "-c:v libvpx-vp9 -crf 32 -b:v 0 -c:a libopus -b:a 160k" ;;
        avi)  printf '%s\n' "-c:v mpeg4 -q:v 3 -c:a libmp3lame -b:a 192k" ;;
        mpg|mpeg) printf '%s\n' "-c:v mpeg2video -q:v 3 -c:a mp2 -b:a 192k" ;;
        *)    printf '%s\n' "-c:v libx264 -crf 20 -preset medium -c:a aac -b:a 192k" ;;
    esac
}

codec_args_for_audio() {
    local ext=${1,,}
    case "$ext" in
        mp3)  printf '%s\n' "-c:a libmp3lame -b:a 192k" ;;
        m4a|aac) printf '%s\n' "-c:a aac -b:a 192k" ;;
        flac) printf '%s\n' "-c:a flac" ;;
        wav)  printf '%s\n' "-c:a pcm_s16le" ;;
        opus) printf '%s\n' "-c:a libopus -b:a 160k" ;;
        ogg)  printf '%s\n' "-c:a libvorbis -b:a 192k" ;;
        *)    printf '%s\n' "-c:a aac -b:a 192k" ;;
    esac
}

# --- быстрый путь: concat + copy ------------------------------------------
if [ "$MODE" = concat ] && (( ! FORCE_REENCODE )); then
    target_sig=$(media_signature "$TARGET")
    compatible=1
    for f in "${EXTRAS[@]}"; do
        [ "$(media_signature "$f")" = "$target_sig" ] || { compatible=0; break; }
    done
    if (( compatible )); then
        concat_list "$TMPDIR_GLUE/copy.list" "$TARGET" "${EXTRAS[@]}"
        copy_args=(ffmpeg -hide_banner -nostdin -f concat -safe 0 -i "$TMPDIR_GLUE/copy.list" -c copy -avoid_negative_ts make_zero "$tmp_final")
        printf '\nСклейка: %d файлов\nВыход: %s\n' "$(( ${#EXTRAS[@]} + 1 ))" "$OUT"
        fflib_print_command "${copy_args[@]}"
        fflib_confirm_run "$ASSUME_YES"
        if "${copy_args[@]}"; then
            mv -f -- "$tmp_final" "$OUT"
            fflib_finish 0 "$OUT"
            exit 0
        fi
        printf '\nffglue: copy не удался; нормализую и перекодирую\n' >&2
        rm -f -- "$tmp_final"
    else
        printf '\nffglue: потоки файлов не совпадают (кодеки/разрешение/частота); нормализую и перекодирую\n' >&2
    fi
    # после неудачной/неприменимой попытки copy пользователь уже подтвердил запуск
    ASSUME_YES=1
fi

if [ "$MODE" = insert ] && (( ! FORCE_REENCODE )); then
    printf '\nffglue: вставка в точку требует перекодирования; copy для insert не применяется\n' >&2
fi

# --- нормализация ---------------------------------------------------------
norm_files=()
i=0
W=""; H=""
if [ "$MEDIA" = video ]; then
    dims=$(video_dimensions "$TARGET") || fflib_die "не удалось определить разрешение целевого файла"
    W=${dims%x*}; H=${dims#*x}
    (( W % 2 == 0 )) || W=$((W - 1))
    (( H % 2 == 0 )) || H=$((H - 1))
    (( W > 0 && H > 0 )) || fflib_die "недопустимое разрешение целевого файла: $dims"
fi
for f in "$TARGET" "${EXTRAS[@]}"; do
    norm="$TMPDIR_GLUE/norm_${i}.${out_ext}"
    if [ "$MEDIA" = video ]; then
        read -r -a cargs <<<"$(codec_args_for_video "$out_ext")"
        if fflib_has_stream a "$f"; then
            norm_args=(ffmpeg -hide_banner -loglevel error -nostdin -i "$f"
                -map 0:v:0 -map 0:a:0
                -vf "scale=${W}:${H}:force_original_aspect_ratio=decrease,pad=${W}:${H}:(ow-iw)/2:(oh-ih)/2,setsar=1,fps=30"
                "${cargs[@]}" -ar 48000 -ac 2 -shortest "$norm")
        else
            dur=$(fflib_probe_duration "$f") || dur=0
            norm_args=(ffmpeg -hide_banner -loglevel error -nostdin -i "$f"
                -f lavfi -t "$dur" -i "anullsrc=channel_layout=stereo:sample_rate=48000"
                -map 0:v:0 -map 1:a:0
                -vf "scale=${W}:${H}:force_original_aspect_ratio=decrease,pad=${W}:${H}:(ow-iw)/2:(oh-ih)/2,setsar=1,fps=30"
                "${cargs[@]}" -ar 48000 -ac 2 -shortest "$norm")
        fi
    else
        read -r -a cargs <<<"$(codec_args_for_audio "$out_ext")"
        norm_args=(ffmpeg -hide_banner -loglevel error -nostdin -i "$f"
            -vn -map 0:a:0 "${cargs[@]}" -ar 48000 -ac 2 "$norm")
    fi
    printf 'Нормализация %d/%d: %s\n' "$((i + 1))" "$(( ${#EXTRAS[@]} + 1 ))" "$(basename -- "$f")"
    "${norm_args[@]}" || fflib_die "не удалось нормализовать: $f"
    norm_files+=("$norm")
    i=$((i + 1))
done

# --- сборка ---------------------------------------------------------------
if [ "$MODE" = concat ]; then
    concat_list "$TMPDIR_GLUE/norm.list" "${norm_files[@]}"
    concat_args=(ffmpeg -hide_banner -nostdin -f concat -safe 0 -i "$TMPDIR_GLUE/norm.list" -c copy -avoid_negative_ts make_zero "$tmp_final")
    args=("${concat_args[@]}")
else
    target_norm="${norm_files[0]}"
    target_dur=$(fflib_probe_duration "$target_norm") || fflib_die "не удалось определить длительность нормализованного целевого файла"
    (( at_sec < 0 )) && at_sec=0
    (( at_sec > target_dur )) && at_sec=$target_dur

    args=(ffmpeg -hide_banner -nostdin)
    for f in "${norm_files[@]}"; do args+=(-i "$f"); done

    chains=()
    inputs=""
    idx=0
    if [ "$MEDIA" = video ]; then
        if (( at_sec > 0 )); then
            chains+=("[0:v]trim=start=0:end=${at_sec},setpts=PTS-STARTPTS[v0];[0:a]atrim=start=0:end=${at_sec},asetpts=PTS-STARTPTS[a0]")
            inputs+="[v0][a0]"
            idx=$((idx + 1))
        fi
        for ((j = 1; j < ${#norm_files[@]}; j++)); do
            chains+=("[${j}:v]setpts=PTS-STARTPTS[v${idx}];[${j}:a]asetpts=PTS-STARTPTS[a${idx}]")
            inputs+="[v${idx}][a${idx}]"
            idx=$((idx + 1))
        done
        if (( at_sec < target_dur )); then
            chains+=("[0:v]trim=start=${at_sec},setpts=PTS-STARTPTS[v${idx}];[0:a]atrim=start=${at_sec},asetpts=PTS-STARTPTS[a${idx}]")
            inputs+="[v${idx}][a${idx}]"
            idx=$((idx + 1))
        fi
        filter=$(printf '%s;' "${chains[@]}" | sed 's/;$//')
        filter="${filter};${inputs}concat=n=${idx}:v=1:a=1[outv][outa]"
        read -r -a cargs <<<"$(codec_args_for_video "$out_ext")"
        args+=(-filter_complex "$filter" -map "[outv]" -map "[outa]" "${cargs[@]}" -ar 48000 -ac 2 "$tmp_final")
    else
        if (( at_sec > 0 )); then
            chains+=("[0:a]atrim=start=0:end=${at_sec},asetpts=PTS-STARTPTS[a0]")
            inputs+="[a0]"
            idx=$((idx + 1))
        fi
        for ((j = 1; j < ${#norm_files[@]}; j++)); do
            chains+=("[${j}:a]asetpts=PTS-STARTPTS[a${idx}]")
            inputs+="[a${idx}]"
            idx=$((idx + 1))
        done
        if (( at_sec < target_dur )); then
            chains+=("[0:a]atrim=start=${at_sec},asetpts=PTS-STARTPTS[a${idx}]")
            inputs+="[a${idx}]"
            idx=$((idx + 1))
        fi
        filter=$(printf '%s;' "${chains[@]}" | sed 's/;$//')
        filter="${filter};${inputs}concat=n=${idx}:v=0:a=1[outa]"
        read -r -a cargs <<<"$(codec_args_for_audio "$out_ext")"
        args+=(-filter_complex "$filter" -map "[outa]" "${cargs[@]}" -ar 48000 -ac 2 "$tmp_final")
    fi
fi

printf '\nРежим: %s\nФайлов: %d\nТип: %s\nВыход: %s\n' "$MODE" "$(( ${#EXTRAS[@]} + 1 ))" "$MEDIA" "$OUT"
fflib_print_command "${args[@]}"
fflib_confirm_run "$ASSUME_YES"

"${args[@]}" || fflib_die "ffmpeg не смог собрать результат"
mv -f -- "$tmp_final" "$OUT"
fflib_finish 0 "$OUT"
