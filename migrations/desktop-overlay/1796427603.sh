echo "Name the HEY and Zoom windows in their launchers, so the dock knows them"

# Desktop-only counterpart of product migration 1795961905.sh. Keep its
# completion independent from the product migration ledger.

# HEY and Zoom open through their own link handlers, and their launchers
# shipped without a StartupWMClass, so nothing tied their windows to them.
applications=$HOME/.local/share/applications

for app in "HEY|omarchy-webapp-handler-hey|https://app.hey.com" "Zoom|omarchy-webapp-handler-zoom|https://app.zoom.us/wc/home"; do
  IFS="|" read -r name handler url <<<"$app"
  desktop_file=$applications/$name.desktop

  if [[ -f $desktop_file ]] && grep -q "^Exec=$handler" "$desktop_file" && ! grep -q '^StartupWMClass=' "$desktop_file"; then
    printf 'StartupWMClass=%s\n' "$(omarchy-webapp-window-class "$url")" >>"$desktop_file"
  fi
done
