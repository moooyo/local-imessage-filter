#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BASE_VM="${TART_BASE_VM:-macos27-xcode-base}"
WORK_VM="${TART_WORK_VM:-macos27-xcode-work}"
VM_CPU="${TART_VM_CPU:-4}"
VM_MEMORY="${TART_VM_MEMORY:-8192}"
VM_DISPLAY="${TART_VM_DISPLAY:-2880x1800px@144}"
STATE_DIR="${VM_STATE_DIR:-/tmp/dealradar-vm}"
ARTIFACTS_DIR="${VM_ARTIFACTS_DIR:-$STATE_DIR/artifacts}"
PREVIEW_DERIVED_DIR="${PREVIEW_DERIVED_DIR:-/tmp/dr-preview-derived}"
PREVIEW_SPM_DIR="${PREVIEW_SPM_DIR:-/tmp/dr-preview-spm}"
LOG_FILE="$STATE_DIR/tart.log"
PID_FILE="$STATE_DIR/tart.pid"

export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"

usage() {
    cat <<'EOF'
Usage: ./scripts/vm-ui.sh <command> [options]

Headless Tart macOS VM helper for building, launching, and screenshotting the app
without stealing host foreground focus or changing host appearance.

Commands:
  start                             Start the headless working VM (auto-clones from base)
  stop                              Stop the running working VM
  reset                             Delete and re-clone the working VM from the base image
  status                            Show VM running state, IP, and artifact directory
  appearance <light|dark>           Switch macOS appearance inside the VM
  launch [options]                  Stage and launch an app bundle inside the VM
    --preview                       Use DealRadarMacPreview.app (default)
    --prod                          Use dist/Rewards Filter.app if present, otherwise /Applications/Rewards Filter.app
    --app <path>                    Use an explicit .app bundle path on host
    --build                         Build the selected app on host before launching
    --appearance <light|dark>       Set VM appearance before launching
  shot [name] [--delay <sec>]       Capture the VM desktop to a PNG in artifacts dir
  exec <cmd...>                     Execute a command inside the VM via tart exec

Environment overrides:
  TART_BASE_VM       Base image name (default: macos27-xcode-base)
  TART_WORK_VM       Working clone name (default: macos27-xcode-work)
  TART_VM_CPU        CPU cores (default: 4)
  TART_VM_MEMORY     Memory in MB (default: 8192)
  TART_VM_DISPLAY    Display spec (default: 2880x1800px@144)
  VM_ARTIFACTS_DIR   Shared host artifacts directory (default: /tmp/dealradar-vm/artifacts)
EOF
}

require_tart() {
    if ! command -v tart >/dev/null 2>&1; then
        echo "Error: tart is not installed. Run: brew install openai/tools/tart" >&2
        exit 1
    fi
}

vm_exists() {
    tart list -q | grep -Fxq "$1"
}

vm_ready() {
    tart exec "$WORK_VM" /usr/bin/true >/dev/null 2>&1
}

ensure_work_vm() {
    if ! vm_exists "$WORK_VM"; then
        if ! vm_exists "$BASE_VM"; then
            echo "Error: Base VM '$BASE_VM' does not exist. Pull/clone it first." >&2
            exit 1
        fi
        echo "Cloning '$WORK_VM' from '$BASE_VM'..."
        tart clone "$BASE_VM" "$WORK_VM"
    fi
}

suppress_screencapture_prompt() {
    tart exec "$WORK_VM" /usr/bin/python3 -c '
import datetime, os, plistlib
agent = os.path.realpath("/opt/homebrew/bin/tart-guest-agent")
base = os.path.expanduser("~/Library/Group Containers/group.com.apple.replayd")
os.makedirs(base, exist_ok=True)
path = os.path.join(base, "ScreenCaptureApprovals.plist")
data = {}
if os.path.exists(path):
    with open(path, "rb") as f:
        data = plistlib.load(f)
now = datetime.datetime.utcnow()
future = datetime.datetime(2099, 1, 1)
entry = data.get(agent, {})
entry["kScreenCaptureApprovalLastAlerted"] = now
entry["kScreenCaptureApprovalLastUsed"] = now
entry["kScreenCapturePrivacyHintDate"] = future
entry["kScreenCapturePrivacyHintPolicy"] = 2592000
data[agent] = entry
with open(path, "wb") as f:
    plistlib.dump(data, f, fmt=plistlib.FMT_BINARY)
'
    tart exec "$WORK_VM" /usr/bin/killall UserNotificationCenter >/dev/null 2>&1 || true
}

cmd_start() {
    require_tart
    mkdir -p "$STATE_DIR" "$ARTIFACTS_DIR"

    if vm_ready; then
        echo "VM '$WORK_VM' is already running (IP: $(tart ip "$WORK_VM" 2>/dev/null || echo 'pending'))."
        return 0
    fi

    ensure_work_vm
    tart set "$WORK_VM" --cpu "$VM_CPU" --memory "$VM_MEMORY" --display "$VM_DISPLAY"

    echo "Starting headless VM '$WORK_VM' ($VM_CPU CPU, ${VM_MEMORY}MB RAM, $VM_DISPLAY)..."
    nohup tart run \
        --no-graphics \
        --no-audio \
        --no-clipboard \
        --dir "workspace:$ROOT_DIR:ro" \
        --dir "artifacts:$ARTIFACTS_DIR" \
        "$WORK_VM" >"$LOG_FILE" 2>&1 </dev/null &
    local pid=$!
    echo "$pid" >"$PID_FILE"

    local waited=0
    local timeout=120
    while (( waited < timeout )); do
        if ! kill -0 "$pid" 2>/dev/null; then
            echo "Error: tart run exited unexpectedly. Log:" >&2
            tail -n 30 "$LOG_FILE" >&2 || true
            exit 1
        fi
        if vm_ready; then
            # Wait for VirtioFS automount to become visible inside guest.
            local fs_wait=0
            while (( fs_wait < 20 )); do
                if tart exec "$WORK_VM" test -d "/Volumes/My Shared Files/artifacts" 2>/dev/null; then
                    break
                fi
                sleep 1
                (( fs_wait += 1 ))
            done
            suppress_screencapture_prompt
            echo "VM '$WORK_VM' is ready (PID: $pid, IP: $(tart ip "$WORK_VM" 2>/dev/null || echo 'n/a'))."
            return 0
        fi
        sleep 2
        (( waited += 2 ))
    done

    echo "Error: Timed out waiting for guest agent in '$WORK_VM' after ${timeout}s." >&2
    tail -n 20 "$LOG_FILE" >&2 || true
    exit 1
}

cmd_stop() {
    require_tart
    echo "Stopping VM '$WORK_VM'..."
    tart stop "$WORK_VM" 2>/dev/null || true
    rm -f "$PID_FILE"
}

cmd_reset() {
    require_tart
    cmd_stop
    if vm_exists "$WORK_VM"; then
        echo "Deleting VM '$WORK_VM'..."
        tart delete "$WORK_VM"
    fi
    ensure_work_vm
    echo "Reset complete: '$WORK_VM' freshly cloned from '$BASE_VM'."
}

cmd_status() {
    require_tart
    if vm_ready; then
        echo "State:     running"
        echo "VM:        $WORK_VM"
        echo "IP:        $(tart ip "$WORK_VM" 2>/dev/null || echo 'n/a')"
    else
        echo "State:     stopped"
        echo "VM:        $WORK_VM (exists: $(vm_exists "$WORK_VM" && echo yes || echo no))"
    fi
    echo "Base VM:   $BASE_VM (exists: $(vm_exists "$BASE_VM" && echo yes || echo no))"
    echo "Artifacts: $ARTIFACTS_DIR"
    echo "Log:       $LOG_FILE"
}

cmd_appearance() {
    local mode="${1:-}"
    local dark_bool
    case "$mode" in
        dark)  dark_bool="True" ;;
        light) dark_bool="False" ;;
        *)
            echo "Error: appearance must be 'light' or 'dark'." >&2
            exit 1
            ;;
    esac
    cmd_start >/dev/null
    tart exec "$WORK_VM" /usr/bin/python3 -c "
import ctypes
sl = ctypes.CDLL('/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight')
sl.SLSSetAppearanceThemeNotifying.argtypes = [ctypes.c_bool, ctypes.c_bool]
sl.SLSSetAppearanceThemeNotifying($dark_bool, True)
"
    echo "VM appearance set to: $mode"
}

build_preview_app() {
    echo "Building DealRadarMacPreview on host..."
    xcodebuild build \
        -project "$ROOT_DIR/native-preview/DealRadarPreview.xcodeproj" \
        -scheme DealRadarMacPreview \
        -destination 'platform=macOS,arch=arm64' \
        -derivedDataPath "$PREVIEW_DERIVED_DIR" \
        -clonedSourcePackagesDirPath "$PREVIEW_SPM_DIR" \
        CODE_SIGNING_ALLOWED=NO >/dev/null
}

cmd_launch() {
    local target="preview"
    local explicit_app=""
    local do_build=0
    local appearance=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --preview)
                target="preview"
                shift
                ;;
            --prod)
                target="prod"
                shift
                ;;
            --app)
                target="explicit"
                explicit_app="${2:-}"
                shift 2
                ;;
            --build)
                do_build=1
                shift
                ;;
            --appearance)
                appearance="${2:-}"
                shift 2
                ;;
            *)
                echo "Error: Unknown launch option: $1" >&2
                exit 1
                ;;
        esac
    done

    local app_path=""
    case "$target" in
        preview)
            if [[ "$do_build" == "1" ]]; then
                build_preview_app
            fi
            app_path="$PREVIEW_DERIVED_DIR/Build/Products/Debug/DealRadarMacPreview.app"
            ;;
        prod)
            if [[ "$do_build" == "1" ]]; then
                "$ROOT_DIR/scripts/build-app.sh" Release
            fi
            if [[ -d "$ROOT_DIR/dist/Rewards Filter.app" ]]; then
                app_path="$ROOT_DIR/dist/Rewards Filter.app"
            else
                app_path="/Applications/Rewards Filter.app"
            fi
            ;;
        explicit)
            app_path="$explicit_app"
            ;;
    esac

    if [[ ! -d "$app_path" ]]; then
        echo "Error: App bundle not found at: $app_path" >&2
        echo "Hint: Pass --build to build it first." >&2
        exit 1
    fi

    cmd_start
    if [[ -n "$appearance" ]]; then
        cmd_appearance "$appearance"
    fi

    local app_name
    app_name="$(basename "$app_path")"
    local exec_name
    exec_name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app_path/Contents/Info.plist" 2>/dev/null || true)"
    local bundle_id
    bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app_path/Contents/Info.plist" 2>/dev/null || true)"

    local stage_dir="$ARTIFACTS_DIR/_staging"
    mkdir -p "$stage_dir"
    rm -rf "$stage_dir/$app_name"
    ditto "$app_path" "$stage_dir/$app_name"

    if [[ -n "$exec_name" ]]; then
        tart exec "$WORK_VM" /usr/bin/pkill -x "$exec_name" >/dev/null 2>&1 || true
        sleep 0.5
    fi

    echo "Launching '$app_name' inside VM '$WORK_VM'..."
    tart exec "$WORK_VM" /bin/bash -lc "
        set -euo pipefail
        rm -rf \"/tmp/$app_name\"
        ditto \"/Volumes/My Shared Files/artifacts/_staging/$app_name\" \"/tmp/$app_name\"
        xattr -cr \"/tmp/$app_name\" 2>/dev/null || true
        open -a \"/tmp/$app_name\"
    "

    if [[ -n "$bundle_id" ]]; then
        tart exec "$WORK_VM" /usr/bin/osascript -l JavaScript -e "
ObjC.import('AppKit');
var target = '$bundle_id';
for (var attempt = 0; attempt < 20; attempt++) {
  var apps = \$.NSWorkspace.sharedWorkspace.runningApplications;
  var found = false;
  for (var i = 0; i < apps.count; i++) {
    var app = apps.objectAtIndex(i);
    var bid = ObjC.unwrap(app.bundleIdentifier);
    if (bid === target) {
      app.activateWithOptions(3);
      found = true;
    } else if (bid === 'com.apple.finder' || bid === 'com.apple.Terminal') {
      app.hide;
    }
  }
  if (found) break;
  delay(0.25);
}
" >/dev/null 2>&1 || true
    fi
    echo "Launched: $app_name"
}

cmd_shot() {
    local name=""
    local delay="0"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --delay)
                delay="${2:-0}"
                shift 2
                ;;
            -*)
                echo "Error: Unknown shot option: $1" >&2
                exit 1
                ;;
            *)
                name="$1"
                shift
                ;;
        esac
    done

    if [[ -z "$name" ]]; then
        name="vm-$(date +%Y%m%d-%H%M%S)"
    fi
    name="${name%.png}.png"

    cmd_start >/dev/null
    if [[ "$delay" != "0" ]]; then
        sleep "$delay"
    fi

    local guest_out="/Volumes/My Shared Files/artifacts/$name"
    local host_out="$ARTIFACTS_DIR/$name"
    tart exec "$WORK_VM" /usr/sbin/screencapture -x "$guest_out"
    if [[ ! -f "$host_out" ]]; then
        echo "Error: Screenshot was not written to $host_out" >&2
        exit 1
    fi
    echo "$host_out"
}

cmd_exec() {
    if [[ $# -eq 0 ]]; then
        echo "Error: Missing command for exec." >&2
        exit 1
    fi
    require_tart
    tart exec "$WORK_VM" "$@"
}

SUBCMD="${1:-help}"
shift || true

case "$SUBCMD" in
    start)       cmd_start "$@" ;;
    stop)        cmd_stop "$@" ;;
    reset)       cmd_reset "$@" ;;
    status)      cmd_status "$@" ;;
    appearance)  cmd_appearance "$@" ;;
    launch)      cmd_launch "$@" ;;
    shot)        cmd_shot "$@" ;;
    exec)        cmd_exec "$@" ;;
    help|-h|--help) usage ;;
    *)
        echo "Error: Unknown command: $SUBCMD" >&2
        usage >&2
        exit 1
        ;;
esac
