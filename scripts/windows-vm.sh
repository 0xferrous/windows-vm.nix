usage() {
  cat <<'EOF'
Usage: windows-vm <command> [options]

Commands:
  launch [-k|--keep-alive]  Start the VM if needed, connect over RDP, and stop it
                            when RDP closes (unless --keep-alive is given)
  start                     Start the VM without waiting or connecting
  stop                      Stop the VM
  status                    Show the VM state and connection details
  console                   Open the web console in a browser, or print its URL
  key                       Print the Windows product key stored in firmware
  help                      Show this help

On the first start, Windows installs automatically. Follow the progress in the
web console (http://127.0.0.1:<webPort>/); this usually takes 10-15 minutes.
EOF
}

die() {
  printf 'windows-vm: %s\n' "$*" >&2
  exit 1
}

service_state() {
  systemctl show -p ActiveState --value "$SERVICE" 2>/dev/null || printf 'unknown'
}

service_active() {
  systemctl is-active --quiet "$SERVICE" 2>/dev/null
}

admin_systemctl() {
  if (( EUID == 0 )); then
    systemctl "$@"
    return
  fi

  local output
  if output=$(systemctl "$@" 2>&1); then
    return 0
  fi

  case "$output" in
    *[Aa]uthentication* | *"Access denied"* | *[Pp]ermission* | *[Pp]olkit*) ;;
    *)
      printf '%s\n' "$output" >&2
      return 1
      ;;
  esac

  if [[ -t 0 ]] && command -v sudo >/dev/null 2>&1; then
    sudo systemctl "$@"
  elif command -v pkexec >/dev/null 2>&1; then
    pkexec systemctl "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo systemctl "$@"
  else
    printf '%s\n' "$output" >&2
    printf 'windows-vm: permission denied; run as root, add yourself to services.windows-vm.allowedUsers, or install sudo/pkexec.\n' >&2
    return 1
  fi
}

load_credentials() {
  if [[ -n $PASSWORD_FILE ]]; then
    [[ -r $PASSWORD_FILE ]] || die "cannot read passwordFile: $PASSWORD_FILE"
    WIN_PASS=$(<"$PASSWORD_FILE")
  else
    WIN_PASS="admin"
  fi

  [[ -n $WIN_PASS ]] || die "passwordFile is empty: $PASSWORD_FILE"
  case "$WIN_PASS" in
    *$'\n'* | *$'\r'*) die "passwordFile must contain a single line: $PASSWORD_FILE" ;;
  esac
}

start_vm() {
  if service_active; then
    echo "Windows VM is already running."
  else
    echo "Starting Windows VM (authorization may be requested)..."
    admin_systemctl start "$SERVICE" || die "failed to start the Windows VM"
  fi

  echo "Web console: http://127.0.0.1:${WEB_PORT}/"
  echo "RDP:         127.0.0.1:${RDP_PORT}"
  echo "Shared dir:  ${SHARED_DIR}"
  echo "To connect:  windows-vm launch"
}

stop_vm() {
  local state
  state=$(service_state)
  if [[ $state == inactive || $state == failed ]]; then
    echo "Windows VM is not running."
    return 0
  fi

  echo "Stopping Windows VM..."
  admin_systemctl stop "$SERVICE" || die "failed to stop the Windows VM"
  echo "Windows VM stopped."
}

status_vm() {
  local state substate
  state=$(systemctl show -p ActiveState --value "$SERVICE" 2>/dev/null || true)
  substate=$(systemctl show -p SubState --value "$SERVICE" 2>/dev/null || true)
  state=${state:-unknown}
  substate=${substate:-unknown}

  if [[ $state == active ]]; then
    if [[ -e $READY_FILE ]]; then
      echo "Windows VM: running (ready)"
    else
      echo "Windows VM: running (starting or installing)"
    fi
  else
    echo "Windows VM: ${state} (${substate})"
  fi

  echo "Web console: http://127.0.0.1:${WEB_PORT}/"
  echo "RDP:         127.0.0.1:${RDP_PORT}"
  echo "Disk:        ${STORAGE_DIR}"
  echo "Shared dir:  ${SHARED_DIR}"

  if [[ $state == active ]]; then
    echo "To connect:  windows-vm launch"
    echo "To stop:     windows-vm stop"
  else
    echo "To start:    windows-vm start"
  fi
}

open_console() {
  local url="http://127.0.0.1:${WEB_PORT}/"
  if [[ (-n ${DISPLAY:-} || -n ${WAYLAND_DISPLAY:-}) ]] && command -v xdg-open >/dev/null 2>&1; then
    xdg-open "$url" >/dev/null 2>&1 &
    echo "Opened $url"
  else
    echo "$url"
  fi
}

wait_ready() {
  local deadline=$((SECONDS + WAIT_TIMEOUT))
  while [[ ! -e $READY_FILE ]]; do
    if ! service_active; then
      printf 'windows-vm: the Windows VM service stopped unexpectedly (see: systemctl status %s)\n' "$SERVICE" >&2
      return 1
    fi
    if (( SECONDS >= deadline )); then
      printf 'windows-vm: Windows did not report ready within %ss.\n' "$WAIT_TIMEOUT" >&2
      printf 'If this is the first start, Windows is still installing. Watch the web console at http://127.0.0.1:%s/\n' "$WEB_PORT" >&2
      return 1
    fi
    sleep 2
  done
}

launch_vm() {
  local keep_alive=false
  while (($#)); do
    case "$1" in
      -k | --keep-alive) keep_alive=true ;;
      -h | --help)
        usage
        return 0
        ;;
      *) die "unknown launch option: $1" ;;
    esac
    shift
  done

  load_credentials

  if ! service_active; then
    echo "Starting Windows VM (authorization may be requested)..."
    admin_systemctl start "$SERVICE" || die "failed to start the Windows VM"
  fi

  wait_ready || return 1

  echo "Connecting to Windows over RDP..."
  if [[ $keep_alive == true ]]; then
    echo "The VM will keep running after RDP closes."
  else
    echo "The VM will stop when RDP closes (use --keep-alive to keep it running)."
  fi

  local -a rdp_args=(
    "/u:${WIN_USER}"
    "/p:${WIN_PASS}"
    "/v:127.0.0.1:${RDP_PORT}"
    "-grab-keyboard"
    "/sound"
    "/microphone"
    "/clipboard"
    "/cert:ignore"
    "/title:Windows VM"
    "/dynamic-resolution"
    "/gfx:AVC444"
    "/floatbar:sticky:off,default:visible,show:fullscreen"
  )
  if [[ -n $RDP_SCALE ]]; then
    rdp_args+=("/scale:${RDP_SCALE}")
  fi
  rdp_args+=("${RDP_EXTRA_ARGS[@]}")

  export KRB5_CONFIG="$KRB5_CONF"

  local rdp_status=0
  printf '%s\n' "${rdp_args[@]}" | xfreerdp /args-from:stdin || rdp_status=$?

  if [[ $keep_alive == false ]]; then
    echo "RDP session closed. Stopping Windows VM..."
    if admin_systemctl stop "$SERVICE"; then
      echo "Windows VM stopped."
    else
      printf 'windows-vm: could not stop the VM; stop it with: windows-vm stop\n' >&2
      return 1
    fi
  else
    echo "RDP session closed. Windows VM is still running."
  fi

  return "$rdp_status"
}

print_oem_key() {
  local msdm=${WINDOWS_VM_MSDM_FILE:-/sys/firmware/acpi/tables/MSDM}
  local pattern='[A-Z0-9]{5}(-[A-Z0-9]{5}){4}'
  local product_key=""

  [[ -e $msdm ]] || die "no Windows license key found in firmware ($msdm)"

  if [[ -r $msdm ]]; then
    product_key=$(grep -aoEm1 "$pattern" "$msdm" || true)
  elif command -v sudo >/dev/null 2>&1 && [[ -t 0 ]]; then
    product_key=$(sudo grep -aoEm1 "$pattern" "$msdm" || true)
  elif command -v pkexec >/dev/null 2>&1; then
    product_key=$(pkexec grep -aoEm1 "$pattern" "$msdm" || true)
  else
    product_key=$(sudo grep -aoEm1 "$pattern" "$msdm" || true)
  fi

  [[ -n $product_key ]] || die "firmware license table found but no key could be extracted"
  printf '%s\n' "$product_key"
}

WIN_PASS=""

case "${1:-help}" in
  launch)
    shift
    launch_vm "$@"
    ;;
  start)
    start_vm
    ;;
  stop | down)
    stop_vm
    ;;
  status)
    status_vm
    ;;
  console | web)
    open_console
    ;;
  key)
    print_oem_key
    ;;
  help | -h | --help)
    usage
    ;;
  *)
    printf 'windows-vm: unknown command: %s\n\n' "$1" >&2
    usage >&2
    exit 1
    ;;
esac
