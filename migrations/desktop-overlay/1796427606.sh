echo "Redraw the app icon set for the app and local model icons added since"

# Desktop-only counterpart of product migrations 1796124612.sh, 1796126326.sh
# and 1796213685.sh. Keep its completion independent from the product
# migration ledger.

# Earlier runs of omarchy-models-launchers wrote regular fallback SVGs straight
# into the user's hicolor icon directory, which kept omarchy-theme-set-icons
# from linking the active icon set's themed icons over them. Clear only the
# dark tiles omarchy-models-launchers generated, leaving any user-drawn SVG.
icons_dir="${XDG_DATA_HOME:-$HOME/.local/share}/icons/hicolor/scalable/apps"
shopt -s nullglob
for icon in "$icons_dir"/omarchy-models-*.svg; do
  [[ -f $icon && ! -L $icon ]] || continue
  if grep -q '<rect x="32" y="32" width="448" height="448" rx="104" fill="#16161e"' "$icon"; then
    rm -f "$icon"
  fi
done

# Icons are drawn from the set's templates on a theme or icon switch, whether
# or not the app is installed, so draw the new ones now rather than at the next
# switch. Existing local-model launchers are rewritten to seed their fallback
# tiles for the Original icon set.
omarchy-theme-set-icons || true
launchers=("${XDG_DATA_HOME:-$HOME/.local/share}/applications"/omarchy-models-*.desktop)
if (( ${#launchers[@]} > 0 )); then
  omarchy-models-launchers || true
fi
