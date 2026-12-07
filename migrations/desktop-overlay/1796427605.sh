echo "Keep the dock out of the way now that it shows on every workspace"

# Desktop-only counterpart of product migrations 1796068910.sh and
# 1796068911.sh. Keep its completion independent from the product migration
# ledger. A shell.json that can't be read fails here, leaving it pending.

# On the bar's edge the dock stacks on top of the bar, so a bar moved to the
# bottom sends the dock to the right.
bar_position=$(omarchy-bar position)
dock_position=$(omarchy-dock position)
if [[ $bar_position == "bottom" && $dock_position == "bottom" ]]; then
  omarchy-dock position right
fi

# The dock only used to show on floating workspaces, so a desktop that tiles by
# default never had one in the way: there it stays hidden, and a desktop that
# floats by default keeps it out until the first app opens. A visibility
# already chosen stays, as does autohide, which the dock reads as hidden.
config_file="$HOME/.config/omarchy/shell.json"
if [[ -s $config_file ]] && jq -e '.dock.visibility != null or .dock.autohide == true' "$config_file" >/dev/null 2>&1; then
  exit 0
fi

if [[ $(omarchy-hyprland-workspace-layout-default) == "floating" ]]; then
  omarchy-dock visibility first-app
else
  omarchy-dock visibility hidden
fi
