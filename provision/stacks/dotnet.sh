#!/usr/bin/env bash
# stacks/dotnet.sh — .NET SDK via the official install script (architecture is
# auto-detected). NOT from apt: Ubuntu's dotnet-sdk package can lag behind what a
# project's global.json requires.
# Version precedence: WT_DOTNET_VERSION env var > stack_options.dotnet_version
# from the config (WT_DOTNET_VERSION_DEFAULT in the derived env) > latest LTS
# channel.
#
# The value may name SEVERAL SDKs (a YAML list in the config, or a space- or
# comma-separated env var): each is installed side by side into the same
# DOTNET_ROOT, and every repo's global.json then picks its own. A single string
# still means one SDK, as before. Needed when branches of one repo straddle a
# major version (a release branch on N while the default branch is on N+1).
set -eu -o pipefail

DOTNET_VERSIONS="${WT_DOTNET_VERSION:-${WT_DOTNET_VERSION_DEFAULT:-}}"
DOTNET_VERSIONS="${DOTNET_VERSIONS//,/ }"
curl -fsSL https://dot.net/v1/dotnet-install.sh -o /tmp/dotnet-install.sh
if [ -n "${DOTNET_VERSIONS// /}" ]; then
  for v in $DOTNET_VERSIONS; do
    echo "dotnet stack: installing SDK $v"
    sudo bash /tmp/dotnet-install.sh --version "$v" --install-dir /usr/share/dotnet
  done
else
  DOTNET_VERSIONS=""
  sudo bash /tmp/dotnet-install.sh --channel LTS --install-dir /usr/share/dotnet
fi
sudo ln -sf /usr/share/dotnet/dotnet /usr/local/bin/dotnet
sudo tee /etc/profile.d/dotnet.sh >/dev/null <<'EOF'
export DOTNET_ROOT=/usr/share/dotnet
export PATH="$PATH:/usr/share/dotnet:/usr/local/bin"
export DOTNET_CLI_TELEMETRY_OPTOUT=1
export DOTNET_NOLOGO=1
EOF

# Prove every requested SDK is there, rather than trusting the installer's exit
# code: a version that does not exist, or a partial download, must fail the
# provision here and not surface later as a global.json error in some session.
# (WT_DOTNET_BIN only exists so tests/t/23 can run this without a real SDK.)
SDKS="$("${WT_DOTNET_BIN:-/usr/share/dotnet/dotnet}" --list-sdks)"
echo "dotnet stack: installed SDKs:"; printf '%s\n' "$SDKS"
for v in $DOTNET_VERSIONS; do
  printf '%s\n' "$SDKS" | grep -q "^$v " || { echo "dotnet stack: SDK $v missing after install" >&2; exit 1; }
done

# Make interactive shells (incl. the dashboard's `bash -ic`) see the trusted
# ASP.NET dev-cert dir when present, so Kestrel and dev processes consider the
# dev cert trusted. Keep the system cert dir too so normal CA verification still
# works. Marker-guarded; idempotent.
if ! grep -q "worktree-vm dotnet stack" ~/.bashrc 2>/dev/null; then
  cat >> ~/.bashrc <<'EOF'

# --- worktree-vm dotnet stack ----------------------------------------------
[ -d "$HOME/.aspnet/dev-certs/trust" ] && export SSL_CERT_DIR="$HOME/.aspnet/dev-certs/trust:/usr/lib/ssl/certs"
# ---------------------------------------------------------------------------
EOF
fi
