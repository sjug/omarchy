echo "Remove agent launchers Omarchy no longer ships or whose agent is not installed"

# Desktop-only counterpart of the launcher part of product migrations
# 1795441383.sh and 1796064502.sh, without their package and mise changes.
applications="$HOME/.local/share/applications"
default_agent="$HOME/.config/omarchy/defaults/agent"
removed=false

# Command Code's and Kiro CLI's terms don't allow Omarchy to ship them, so they
# are no longer Omarchy's agents, and their stock launchers and a default
# naming one open nothing now. Each shipped one launcher (f525d4368 until
# 5f1460d9f); only a copy still exactly that goes. One the user changed, to
# run the agent some other way say, or linked from their dotfiles, is theirs.
retired_launchers=(
  "commandcode 550f78f031388acc83b587f63b817344f4c070abc8110d978596f95c4153a43e"
  "kiro-cli e4980f8a7436c5bdf494ef219ecfc3fe83f0867c2ed0043b50e836dcf96e2831"
)
for retired in "${retired_launchers[@]}"; do
  read -r agent shipped <<<"$retired"
  launcher="$applications/omarchy-agent-$agent.desktop"
  if [[ -f $launcher && ! -L $launcher && $(sha256sum <"$launcher") == "$shipped "* ]]; then
    rm -f "$launcher"
    removed=true
  fi
  if [[ -f $default_agent ]] && grep -qx "$agent" "$default_agent"; then
    rm -f "$default_agent"
  fi
done

# An agent the user's own mise config installs is found only on mise's shims.
PATH="$PATH:${MISE_SHIMS_DIR:-${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}/shims}"

# A launcher that installs its agent with no prompt when clicked goes where the
# agent isn't installed. Only an unchanged copy of Omarchy's launcher: one the
# user edited, to run the agent in a container say, is theirs.
for launcher in "$applications"/omarchy-agent-*.desktop; do
  [[ -f $launcher && ! -L $launcher ]] || continue
  agent=${launcher##*/omarchy-agent-}
  agent=${agent%.desktop}
  cmp -s "$launcher" "$OMARCHY_PATH/default/applications/omarchy-agent-$agent.desktop" || continue
  omarchy-default-agent --installed "$agent" 2>/dev/null && continue
  rm -f "$launcher"
  removed=true
done

if $removed; then
  update-desktop-database "$applications" 2>/dev/null || true
fi
