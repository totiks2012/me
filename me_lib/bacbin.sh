#!/usr/bin/env bash
#true_method
#true_afm
# bacbin — немедленный бэкап каталогов.
# Путь к движку можно переопределить через BAC_SNOOZE_BIN.
BAC_SNOOZE="${BAC_SNOOZE_BIN:-$HOME/.local/bin/Auto_bacup/bac-snooze.sh}"
[ -x "$BAC_SNOOZE" ] || { printf 'bacbin: не найден %s\n' "$BAC_SNOOZE" >&2; exit 127; }
exec "$BAC_SNOOZE" now
