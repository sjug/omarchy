echo "Play the Omarchy welcome tune the first time cliamp opens"

# Desktop-only counterpart of product migration 1796163594.sh, only where
# cliamp is installed: the overlay does not install it.
omarchy-cmd-present cliamp || exit 0

# cliamp makes its config directory on its first launch, so one that is
# missing means cliamp was never opened. Anyone who has opened it is left alone.
config_dir="${XDG_CONFIG_HOME:-$HOME/.config}/cliamp"
[[ ! -e $config_dir && ! -L $config_dir ]] || exit 0

shipped="$OMARCHY_PATH/config/cliamp/config.toml"
[[ -f $shipped ]] || exit 0

# Staged and renamed into place, so an interrupted run never leaves a directory
# that the next run would read as cliamp having been opened.
mkdir -p "${config_dir%/*}"
staging=$(mktemp -d "${config_dir%/*}/.cliamp.XXXXXX")
if ! cp "$shipped" "$staging/config.toml" || ! chmod 755 "$staging" || ! mv -T "$staging" "$config_dir"; then
  rm -rf "$staging"
  exit 1
fi
