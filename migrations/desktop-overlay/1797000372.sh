echo "Move Files (Folio) pinned folders to Folio's own bookmarks file"

# Desktop-only counterpart of product migration 1796457399.sh, whose work is
# entirely user-side, so run its logic deliberately. It exits 75 while the
# installed Folio predates bookmarks.json; this runner has no retry for that, so
# leave the import to Folio's first launch instead, as the product migration
# does during a Quattro upgrade.
status=0
bash -euo pipefail "$OMARCHY_PATH/migrations/1796457399.sh" || status=$?
if (( status == 75 )); then
  exit 0
fi
exit "$status"
