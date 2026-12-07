echo "Remove the Image Viewer launcher where imv is gone"

# Desktop-only counterpart of product migration 1795777042.sh. The overlay
# never removes imv, so its launcher only goes where imv itself has gone.
omarchy-cmd-missing imv || exit 0

# Only a copy still as Omarchy shipped it goes (the shipped copies product
# migration 1794774234.sh recognises), so one the user changed, to open another
# viewer say, or linked from their dotfiles, stays theirs.
applications="$HOME/.local/share/applications"
file="$applications/imv.desktop"
[[ -f $file && ! -L $file ]] || exit 0
case $(sha256sum <"$file") in
  120d30326a77e1f23d050e52293d0acf1aeb9499bf9cd47b93996d6e2be99480* | \
    a7a75999f161c6a409ff4c5da26ad9c79fc1ffdd4e633aac87f972ad72fc85d4* | \
    d105a16b60ecc1c67f6cc37e5bb7831ca8a08d0e602cb64dd4a1386703362385*)
    rm -f "$file"
    update-desktop-database "$applications"
    ;;
esac
