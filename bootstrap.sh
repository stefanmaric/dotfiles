#!/bin/bash -i

# Exit on error. Append "|| true" if you expect an error.
set -o errexit

SETUP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" >/dev/null && pwd)"

# Create symlinks. This should be done early.
setup_links() {
  source "$SETUP_DIR/DOTFILES_LINKS.sh"

  for file in "${!DOTFILES_LINKS[@]}"; do
    local SRC_PATH="$SETUP_DIR/$file"

    if [[ ! -f "$SRC_PATH" ]]; then
      echo ERROR: "$SRC_PATH doesn't exist"
      continue
    fi

    # A file may map to several space-separated destinations.
    for DST_PATH in ${DOTFILES_LINKS[$file]}; do
      echo INFO: "Linking $file in $DST_PATH"
      mkdir -p "$(dirname "$DST_PATH")"
      ln -s -f "$SRC_PATH" "$DST_PATH"
    done
  done
}

# Cross-platform util to find shell config paths.
get_dotfile_for_shell() {
  case "$1" in
    bash)
      if [ "$(uname | tr '[:upper:]' '[:lower:]')" = "darwin" ]; then
        echo "$HOME/.bash_profile"
      else
        echo "$HOME/.bashrc"
      fi
      ;;
    fish) echo "$HOME/.config/fish/config.fish" ;;
    zsh) echo "$HOME/.zshrc" ;;
    csh) echo "$HOME/.cshrc" ;;
    tcsh) echo "$HOME/.tcshrc" ;;
    ash | dash)
      if [ -z "${ENV:-}" ] || [ ! -f "$ENV" ]; then
        error_and_abort "for ash and dash, the \$ENV var must be properly configured"
      else
        echo "$ENV"
      fi
      ;;
  esac
}


# This is the base Ubuntu setup, used for both, Ubuntu as desktop OS and Ubuntu inside WSL.
setup_ubuntu() {
  # enable all Ubuntu repos
  sudo apt-add-repository -n -y main
  sudo apt-add-repository -n -y universe
  sudo apt-add-repository -n -y restricted
  sudo apt-add-repository -n -y multiverse

  # setup other repositories
  wget -qO - https://download.docker.com/linux/ubuntu/gpg | sudo gpg --dearmor -o /usr/share/keyrings/docker-archive-keyring.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/docker-archive-keyring.gpg] https://download.docker.com/linux/ubuntu $(lsb_release -cs) stable" | sudo tee /etc/apt/sources.list.d/docker.list

  wget -qO - https://syncthing.net/release-key.gpg | sudo tee /usr/share/keyrings/syncthing-archive-keyring.gpg >/dev/null
  echo "deb [signed-by=/usr/share/keyrings/syncthing-archive-keyring.gpg] https://apt.syncthing.net/ syncthing stable" | sudo tee /etc/apt/sources.list.d/syncthing.list

  wget -qO - https://cli.github.com/packages/githubcli-archive-keyring.gpg | sudo tee /usr/share/keyrings/githubcli-archive-keyring.gpg >/dev/null
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" | sudo tee /etc/apt/sources.list.d/githubcli.list

  sudo add-apt-repository -n -y ppa:fish-shell/release-3
  sudo add-apt-repository -n -y ppa:git-core/ppa

  # install cli essentials
  BASIC_PACKAGES=(
    apt-transport-https
    aptitude
    binutils
    bison
    build-essential
    ca-certificates
    containerd.io
    curl
    docker-ce
    docker-ce-cli
    docker-compose-plugin
    fish
    gcc
    gh
    git
    git-delta
    git-extras
    gitk
    gnupg-agent
    htop
    jq
    lm-sensors
    make
    mlocate
    p7zip-full
    powertop
    smem
    software-properties-common
    syncthing
    tree
    whois
  )

  sudo apt update
  sudo apt dist-upgrade -y
  sudo apt install -y "${BASIC_PACKAGES[@]}"

  if grep -qvEi "(Microsoft|WSL)" /proc/version &>/dev/null; then
    # if running outside of WSL, install userland packages
    echo "skipped userland packages because NOT using ubuntu userland again, leaving this logic for future reference"
    # ubuntu_userland
  fi

  # remove the update notifications and cleanup orphan packages
  sudo apt remove -y update-notifier update-manager
  sudo apt autoremove -y
  sudo apt autoclean -y

  sudo usermod -s $(which fish) $USERNAME
}

# The userland Fedora setup.
setup_fedora() {
  # Additional repos
  sudo rpm --import https://packages.microsoft.com/keys/microsoft.asc &&
  echo -e "[code]\nname=Visual Studio Code\nbaseurl=https://packages.microsoft.com/yumrepos/vscode\nenabled=1\nautorefresh=1\ntype=rpm-md\ngpgcheck=1\ngpgkey=https://packages.microsoft.com/keys/microsoft.asc" | sudo tee /etc/yum.repos.d/vscode.repo > /dev/null

  sudo dnf copr -y enable atim/starship
  sudo dnf copr -y enable scottames/ghostty

  RPM_PACKAGES=(
    atuin
    automake
    bat
    binutils
    bison
    bleachbit
    ca-certificates
    code
    curl
    fd-find
    fish
    gcc
    gh
    ghostty
    git-delta
    gitg
    gitk
    gnome-tweaks
    google-chrome-stable
    gparted
    htop
    jq
    langpacks-de
    langpacks-en
    langpacks-es
    lm_sensors
    make
    mpv
    fzf
    p7zip
    plocate
    podman
    podman-compose
    powertop
    ripgrep
    smem
    starship
    syncthing
    vlc
    whois
    zoxide
  )

  sudo dnf install -y "${RPM_PACKAGES[@]}"

  # Enable full flathub
  sudo flatpak remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo

  FLATPAK_PACKAGES=(
    com.github.wwmm.easyeffects
    com.mattjakeman.ExtensionManager
    de.haeckerfelix.Fragments
    org.inkscape.Inkscape
    org.gimp.GIMP
    me.iepure.devtoolbox
    org.gnome.Extensions
    ca.desrt.dconf-editor
    io.podman_desktop.PodmanDesktop
    io.github.realmazharhussain.GdmSettings
  )

  flatpak install -y --noninteractive flathub "${FLATPAK_PACKAGES[@]}"

  sudo dnf upgrade -y --refresh

  sudo usermod -s $(which fish) $USERNAME

  curl -f https://zed.dev/install.sh | sh
}

setup_omarchy() {
  PACMAN_PACKAGES=(
    7zip
    atuin
    automake
    binutils
    bison
    bleachbit
    curl
    dbeaver
    easyeffects
    fish
    fragments
    gcc
    gimp
    git-delta
    gitg
    gparted
    htop
    inkscape
    make
    podman-compose
    powertop
    syncthing
    tk
    tree
    vlc
  )

  omarchy pkg add "${PACMAN_PACKAGES[@]}"

  omarchy-pkg-add-curated github-cli

  omarchy install terminal ghostty

  if omarchy pkg missing visual-studio-code-bin; then
    omarchy install editor vscode
  fi
  if omarchy pkg missing zed; then
    omarchy install editor zed
  fi

  systemctl --user enable gcr-ssh-agent.socket
  mkdir -p "$HOME/.config/uwsm/env.d"
  echo 'export SSH_AUTH_SOCK="$XDG_RUNTIME_DIR/gcr/ssh"' > "$HOME/.config/uwsm/env.d/20-ssh-agent"

  sudo usermod -s "$(command -v fish)" "$USER"
}

setup_macos() {
  touch "$HOME/.bash_profile"

  BREW_CLI_PACKAGES=(
    atuin
    bash
    bat
    curl
    fd
    fish
    fzf
    gh
    git
    git-delta
    git-gui
    htop
    jq
    nano
    p7zip
    ripgrep
    starship
    syncthing
    tree
    wget
    zoxide
  )

  brew install "${BREW_CLI_PACKAGES[@]}"

  BREW_CASK_PACKAGES=(
    dbeaver-community
    firefox
    ghostty
    gimp
    google-chrome
    inkscape
    libreoffice
    lulu
    orbstack
    visual-studio-code
    zed
  )

  brew install --cask "${BREW_CASK_PACKAGES[@]}"

  echo $(which fish) | sudo tee -a /etc/shells
  chsh -s $(which fish)
  echo 'eval (/opt/homebrew/bin/brew shellenv)' >> $(get_dotfile_for_shell fish)
}

unpackaged() {
  # setup node env
  export PNPM_HOME="$HOME/.local/share/pnpm"
  curl -fsSL https://get.pnpm.io/install.sh | sh -
  fish -lc "$PNPM_HOME/bin/pnpm runtime set node lts -g"

  # setup golang env
  wget -qO - https://git.io/g-install | sh -s -- -y fish bash

  # fish extras
  mkdir -p ~/.config/fish/completions
  curl -Lo ~/.config/fish/conf.d/done.fish --create-dirs https://raw.githubusercontent.com/franciscolourenco/done/master/conf.d/done.fish
  gh completion -s fish > ~/.config/fish/completions/gh.fish

  # pgkx for everything else
  curl https://pkgx.sh | sh
}


init() {
  setup_links

  if [ "$(uname | tr '[:upper:]' '[:lower:]')" = "darwin" ]; then
    setup_macos
  else
    source /etc/os-release

    case $ID in
    ubuntu)
      export DEBIAN_FRONTEND=noninteractive
      setup_ubuntu
      ;;
    fedora)
      setup_fedora
      ;;
    omarchy)
      setup_omarchy
      ;;
    esac
  fi

  unpackaged
}

init
