echo "Write the account dispatchers for the installed claude, codex and grok"

# Desktop-only counterpart of the user-side part of product migrations
# 1795441383.sh and 1796127612.sh, without their package, mise and PAM changes.
# The session's PATH now leads with ~/.local/state/omarchy/agent-accounts/bin,
# which runs each of these CLIs as the selected subscription account. Installing
# an agent through Omarchy writes its dispatcher; ones already installed need
# theirs written once.

# An agent the user's own mise config installs is found only on mise's shims.
PATH="$PATH:${MISE_SHIMS_DIR:-${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}/shims}"

omarchy-agent-account-dispatch
