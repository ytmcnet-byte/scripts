
#!/bin/sh
# VoxelPort Agent Custom Folder Installer
set -eu

base="${VOXELPORT_BASE:-https://cli.voxelport.in/agent/download}"

case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) file=voxelport-agent-linux-x64 ;;
  Linux-aarch64|Linux-arm64) file=voxelport-agent-linux-arm64 ;;
  *)
    echo "Unsupported system: $(uname -s) $(uname -m)" >&2
    exit 1
    ;;
esac

echo ""
echo "================================"
echo "     VoxelPort Agent Installer"
echo "================================"
echo ""
echo "Enter installation folder."
echo "Examples:"
echo "  $HOME/.local/bin"
echo "  $HOME/voxelport1"
echo "  $HOME/agents/agent1"
echo ""

default_dir="$HOME/.local/bin"

printf "Installation folder [%s]: " "$default_dir"
read install_dir

# Use default if empty
install_dir="${install_dir:-$default_dir}"

# Expand ~
case "$install_dir" in
  "~") install_dir="$HOME" ;;
  "~/"*) install_dir="$HOME/${install_dir#~/}" ;;
esac

echo ""
echo "Selected folder: $install_dir"
echo ""

mkdir -p "$install_dir"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

echo "Downloading VoxelPort agent..."

curl -fsSL "$base/$file" -o "$tmp/$file"
curl -fsSL "$base/SHA256SUMS" -o "$tmp/SHA256SUMS"

(
  cd "$tmp"
  grep " $file\$" SHA256SUMS | sha256sum -c -
) || {
  echo "Checksum verification failed. Installation cancelled." >&2
  exit 1
}

chmod 755 "$tmp/$file"

mv "$tmp/$file" "$install_dir/voxelport-agent"

agent="$install_dir/voxelport-agent"

echo ""
echo "================================"
echo "    Installation Successful"
echo "================================"
echo ""
echo "Installed at:"
echo "$agent"
echo ""
echo "Run agent:"
echo "$agent"
echo ""
echo "Install startup service:"
echo "$agent install"
echo ""
