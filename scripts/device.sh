#!/usr/bin/env bash
# Source this file: validates that exactly ONE device is connected and authorized,
# then exports ANDROID_SERIAL. Refuses 0 or >1 devices (never guesses).
#   source scripts/device.sh
_fm_fail() { echo "device.sh: $*" >&2; return 1 2>/dev/null || exit 1; }
command -v adb >/dev/null || _fm_fail "adb not found on PATH"
_fm_all=$(adb devices | awk 'NR>1 && NF>=2 {print $1" "$2}')
_fm_ready=$(printf '%s\n' "$_fm_all" | awk '$2=="device"{print $1}')
_fm_total=$(printf '%s\n' "$_fm_all" | grep -c . || true)
_fm_n=$(printf '%s\n' "$_fm_ready" | grep -c . || true)
if [ "$_fm_total" -ne 1 ] || [ "$_fm_n" -ne 1 ]; then
  echo "Connected devices:" >&2; printf '  %s\n' "$_fm_all" >&2
  _fm_fail "need exactly 1 authorized device, found $_fm_n ready / $_fm_total total (approve the USB debugging prompt or disconnect extras)"
else
  if [ -n "${ANDROID_SERIAL:-}" ] && [ "$ANDROID_SERIAL" != "$_fm_ready" ]; then
    _fm_fail "ANDROID_SERIAL=$ANDROID_SERIAL does not match the connected device"
  else
    export ANDROID_SERIAL="$_fm_ready"
    echo "device: $ANDROID_SERIAL ($(adb -s "$ANDROID_SERIAL" shell getprop ro.product.model | tr -d '\r'), Android $(adb -s "$ANDROID_SERIAL" shell getprop ro.build.version.release | tr -d '\r'))" >&2
  fi
fi
