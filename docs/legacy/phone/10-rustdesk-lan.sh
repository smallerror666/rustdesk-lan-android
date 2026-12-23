#!/data/data/com.termux/files/usr/bin/sh
# Termux:Boot script. Copy this file to ~/.termux/boot/10-rustdesk-lan.sh and chmod +x it.
# Open the Termux:Boot app once after installing it, and allow Termux/Termux:Boot to
# auto-start and run in the background in ColorOS.

sleep 10
"$HOME/.rustdesk-lan/start-rustdesk-lan.sh" >> "$HOME/.rustdesk-lan/boot.log" 2>&1
