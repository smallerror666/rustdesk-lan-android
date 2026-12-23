#!/data/data/com.termux/files/usr/bin/sh
# Start (or check) the phone-side RustDesk local forwarder inside Termux.
# Phone RustDesk favorite: 127.0.0.1:21119  ->  PC direct server <pc-ip>:21118
# Control port for the PC's IP push: 21120 (TCP + UDP)

WORK="$HOME/.rustdesk-lan"
cd "$WORK" || exit 1

# Keep the CPU and Wi-Fi/hotspot alive while Termux is in the background.
termux-wake-lock 2>/dev/null || true

if ! command -v python >/dev/null 2>&1; then
    echo "python is not installed. Run: pkg install -y python" >&2
    exit 1
fi

if [ ! -f rustdesk-lan-proxy.py ]; then
    echo "missing $WORK/rustdesk-lan-proxy.py" >&2
    exit 1
fi

if [ -f proxy.pid ] && kill -0 "$(cat proxy.pid 2>/dev/null)" 2>/dev/null; then
    echo "proxy already running (pid $(cat proxy.pid))"
else
    nohup python -u rustdesk-lan-proxy.py >> proxy.log 2>&1 &
    echo $! > proxy.pid
    sleep 1
fi

if kill -0 "$(cat proxy.pid 2>/dev/null)" 2>/dev/null; then
    echo "proxy: running (pid $(cat proxy.pid))"
    echo "favorite: 127.0.0.1:21119"
    if [ -s target.txt ]; then
        echo "target: $(cat target.txt):21118"
    else
        echo "target: (waiting for the PC to push its IP)"
    fi
else
    echo "proxy: FAILED to start; see $WORK/proxy.log"
    exit 1
fi
