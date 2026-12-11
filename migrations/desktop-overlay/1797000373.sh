echo "Replace the theme's hex gum colors in the session environment with palette colors"

# Desktop-only counterpart of product migration 1796739295.sh. Gum now takes
# ANSI palette numbers from default/hypr/gum.lua; the running session's systemd
# environment still carries the hex colors exported at login. The fix is
# entirely user-side, so run the product migration's logic deliberately.
bash -euo pipefail "$OMARCHY_PATH/migrations/1796739295.sh"
