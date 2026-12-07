echo "Enable alternate-screen rendering by default for Antigravity CLI"

# Desktop-only counterpart of product migration 1796128215.sh. That one reruns
# omarchy-install-ai-cli-agy; the overlay applies only the defaults it writes,
# so this can never reach a package install.
omarchy-install-ai-cli --check agy || exit 0

# Inline rendering clears and replays scrollback on window resize, flashing
# blank when tiled windows open or close beside agy. A setting the user has
# chosen stays, and a settings file linked from the user's dotfiles is written
# through the link.
agy_dir=${AGY_DIR:-$HOME/.gemini/antigravity-cli}
mkdir -p "$agy_dir"

defaults='{"altScreenMode": "always"}'
settings="$agy_dir/settings.json"
if [[ ! -e $settings && ! -L $settings ]]; then
  jq -n "$defaults" >"$settings"
elif jq -e --argjson defaults "$defaults" 'type == "object" and ($defaults | keys) - keys != []' "$settings" &>/dev/null; then
  target=$(realpath "$settings")
  tmp=$(mktemp "$target.XXXXXX")
  jq --argjson defaults "$defaults" '$defaults + .' "$target" >"$tmp" && mv "$tmp" "$target"
fi
