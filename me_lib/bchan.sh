#!/usr/bin/env bash
#true_method
#true_afm
# bchan — ручной запуск chan_pack (снапшот live-системы).
# Без аргументов: chan_pack.sh now. Остальные аргументы передаются как есть.

set -u

CHAN_PACK_BIN=${CHAN_PACK_BIN:-$HOME/.local/bin/chan_pack/chan_pack.sh}

if [[ ! -x $CHAN_PACK_BIN ]]; then
  printf 'Ошибка: не найден исполняемый chan_pack: %s\n' "$CHAN_PACK_BIN" >&2
  exit 1
fi

if (($# == 0)); then
  exec "$CHAN_PACK_BIN" now
fi

exec "$CHAN_PACK_BIN" "$@"
