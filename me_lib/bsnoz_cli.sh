#!/usr/bin/env bash
#true_method
#true_afm
# bsnoz_cli — статус бэкапа в терминале.
BAC_SNOOZE="${BAC_SNOOZE_BIN:-$HOME/.local/bin/Auto_bacup/bac-snooze.sh}"
[ -x "$BAC_SNOOZE" ] || { printf 'bsnoz_cli: не найден %s\n' "$BAC_SNOOZE" >&2; exit 127; }
exec "$BAC_SNOOZE" progress cli
