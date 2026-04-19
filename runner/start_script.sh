#!/bin/sh

# Copyright 2025 Lukáš Fázik
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.


READY_FILE="/root/.runner_ready"

if [ ! -f "$READY_FILE" ]; then
    sudo -i touch "$READY_FILE"

    # ── System update ──────────────────────────────────────────────────────────
    sudo apt-get update
    sudo DEBIAN_FRONTEND=noninteractive apt-get full-upgrade -y
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y unattended-upgrades curl uidmap

    # ── CI system ─────────────────────────────────────────────────────────────
    CI_SYSTEM="${CI_SYSTEM:-gitlab}"
    if [ "$CI_SYSTEM" = "github" ]; then
        CI_USER="github-runner"
    else
        CI_SYSTEM="gitlab"
        CI_USER="gitlab-runner"
    fi

    # ── Unattended upgrades ────────────────────────────────────────────────────
    sudo tee /etc/apt/apt.conf.d/20auto-upgrades > /dev/null <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF

    # Quoted heredoc preserves ${distro_codename} for apt's own substitution engine
    sudo tee /etc/apt/apt.conf.d/52unattended-upgrades-local > /dev/null <<'EOF'
Unattended-Upgrade::Origins-Pattern {
        "origin=Debian,codename=${distro_codename},label=Debian";
        "origin=Debian,codename=${distro_codename},label=Debian-Security";
        "origin=Debian,codename=${distro_codename}-security,label=Debian-Security";
EOF
    if [ "$CI_SYSTEM" = "gitlab" ]; then
        echo '        "origin=packages.gitlab.com/runner/gitlab-runner,label=gitlab-runner";' | \
            sudo tee -a /etc/apt/apt.conf.d/52unattended-upgrades-local > /dev/null
    fi
    sudo tee -a /etc/apt/apt.conf.d/52unattended-upgrades-local > /dev/null <<'EOF'
};
Unattended-Upgrade::AutoFixInterruptedDpkg "true";
Unattended-Upgrade::MinimalSteps "true";
Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";
Unattended-Upgrade::Remove-Unused-Dependencies "true";
Unattended-Upgrade::Remove-New-Unused-Dependencies "true";
Unattended-Upgrade::Automatic-Reboot "true";
Unattended-Upgrade::Automatic-Reboot-WithUsers "true";
Unattended-Upgrade::Automatic-Reboot-Time "04:00";
EOF
    sudo systemctl restart unattended-upgrades

    # ── Container engine ───────────────────────────────────────────────────────
    if [ "$CONTAINER_ENGINE" = "docker" ]; then
        sudo DEBIAN_FRONTEND=noninteractive apt-get install -y ca-certificates
        sudo install -m 0755 -d /etc/apt/keyrings
        sudo curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
        sudo chmod a+r /etc/apt/keyrings/docker.asc
        echo \
            "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian \
            $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | \
            sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
        sudo apt-get update
        sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
            docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
        # Disable rootful mode; each CI user runs its own rootless daemon
        sudo systemctl disable --now docker.service docker.socket
        sudo rm /var/run/docker.sock
    else
        sudo apt-get update
        sudo DEBIAN_FRONTEND=noninteractive apt-get install -y podman podman-compose
    fi

    # ── CI-specific: user creation → rootless setup → runner install/register ──
    #
    # User must exist before usermod/loginctl/systemctl -M, so the CI-specific
    # section handles all three in the correct order for each system.

    if [ "$CI_SYSTEM" = "gitlab" ]; then

        # Install GitLab Runner package — this creates the gitlab-runner user/group
        curl -L "https://packages.gitlab.com/install/repositories/runner/gitlab-runner/script.deb.sh" | bash
        sudo apt-get update
        sudo DEBIAN_FRONTEND=noninteractive apt-get install -y gitlab-runner
        # Remove the default system service; we install a custom one below
        sudo gitlab-runner stop
        sudo gitlab-runner uninstall
        sudo systemctl mask gitlab-runner

        # Rootless container setup (user now exists)
        sudo usermod --add-subuids 100000-165535 --add-subgids 100000-165535 "$CI_USER"
        sudo loginctl enable-linger "$CI_USER"
        if [ "$CONTAINER_ENGINE" = "docker" ]; then
            sudo -i -u "$CI_USER" dockerd-rootless-setuptool.sh install
            DOCKER_HOST="unix:///run/user/$(id -u "$CI_USER")/docker.sock"
        else
            sudo systemctl -M "$CI_USER@" --user enable --now podman.socket
            DOCKER_HOST="unix:///run/user/$(id -u "$CI_USER")/podman/podman.sock"
        fi

        # Cache directory for GitLab's CI cache volume
        sudo -i -u "$CI_USER" mkdir -p '$HOME/runner-cache'

        # Strip the unix:// scheme to get the filesystem socket path.
        # Mounting this as /var/run/docker.sock lets jobs use the host engine
        # via docker CLI without nested Podman/Docker (which fails rootless).
        SOCKET_PATH="${DOCKER_HOST#unix://}"

        # Register runner; /mnt/data is the same path on host and in containers
        sudo -i -u "$CI_USER" \
            DOCKER_HOST="$DOCKER_HOST" \
            CI_SERVER_TOKEN="$CI_SERVER_TOKEN" \
            CI_SERVER_URL="$CI_SERVER_URL" \
            gitlab-runner register \
                --non-interactive \
                --executor "docker" \
                --docker-image alpine:latest \
                --docker-devices "/dev/kvm" \
                --env "VM_ID=$VM_ID" \
                --env "DOCKER_HOST=unix:///var/run/docker.sock" \
                --docker-volumes "$SOCKET_PATH:/var/run/docker.sock" \
                --docker-volumes "/dev/:/host_dev/" \
                --docker-volumes "/mnt/data:/mnt/data" \
                --docker-volumes '$HOME/runner-cache:/cache'
        sudo gitlab-runner install \
            --service gitlab-runner-custom \
            --working-directory "/home/$CI_USER" \
            --config "/home/$CI_USER/.gitlab-runner/config.toml" \
            --init-user "$CI_USER"
        # Reset token — the original is visible in the VM context configuration
        sudo -i -u "$CI_USER" gitlab-runner reset-token --all-runners
        if [ -n "$CONCURRENT_JOBS" ]; then
            sudo -i -u "$CI_USER" \
                sed -i "s/^concurrent = [0-9]*$/concurrent = $CONCURRENT_JOBS/" \
                '$HOME/.gitlab-runner/config.toml'
        fi

    else  # github

        # Create the runner user
        sudo useradd -m -s /bin/bash "$CI_USER"

        # Rootless container setup (user now exists)
        sudo usermod --add-subuids 100000-165535 --add-subgids 100000-165535 "$CI_USER"
        sudo loginctl enable-linger "$CI_USER"
        if [ "$CONTAINER_ENGINE" = "docker" ]; then
            sudo -i -u "$CI_USER" dockerd-rootless-setuptool.sh install
            DOCKER_HOST="unix:///run/user/$(id -u "$CI_USER")/docker.sock"
        else
            sudo systemctl -M "$CI_USER@" --user enable --now podman.socket
            DOCKER_HOST="unix:///run/user/$(id -u "$CI_USER")/podman/podman.sock"
        fi

        # Download and install GitHub Actions runner
        RUNNER_VERSION=$(curl -s "https://api.github.com/repos/actions/runner/releases/latest" | \
            sed -n 's/.*"tag_name": *"v\([^"]*\)".*/\1/p' | head -1)
        RUNNER_DIR="/home/$CI_USER/actions-runner"
        sudo -u "$CI_USER" mkdir -p "$RUNNER_DIR"
        sudo -u "$CI_USER" curl -fsSL \
            -o "$RUNNER_DIR/actions-runner.tar.gz" \
            "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz"
        sudo -u "$CI_USER" tar xzf "$RUNNER_DIR/actions-runner.tar.gz" -C "$RUNNER_DIR"
        sudo "$RUNNER_DIR/bin/installdependencies.sh"

        # Configure runner; registration tokens are single-use, no reset needed
        sudo -u "$CI_USER" "$RUNNER_DIR/config.sh" \
            --url "$GITHUB_REPO_URL" \
            --token "$GITHUB_RUNNER_TOKEN" \
            --unattended \
            --name "$(hostname)" \
            --labels "kvm,self-hosted,Linux,X64" \
            --work "$RUNNER_DIR/_work"

        # Expose runtime environment to all runner jobs via .env
        printf 'VM_ID=%s\nDOCKER_HOST=%s\nDATA_VOLUME_PATH=/mnt/data\nPACKER_CACHE_DIR=/mnt/data/packer_cache\nPACKER_PLUGIN_PATH=/mnt/data/packer_plugins\n' \
            "$VM_ID" "$DOCKER_HOST" | sudo tee -a "$RUNNER_DIR/.env" > /dev/null

        # Install and enable as a system service running as the CI user
        # Note: concurrent job count is controlled per-workflow via concurrency groups.
        # Register multiple runner instances on the same VM for parallelism.
        sudo "$RUNNER_DIR/svc.sh" install "$CI_USER"

    fi

    # ── KVM and block device permissions ──────────────────────────────────────
    # Written after the CI user/group exists so udev can resolve the group name
    # at next boot. Block devices are restricted to all disks except sda (OS disk).
    sudo tee /etc/udev/rules.d/999-ci-runner.rules > /dev/null <<EOF
KERNEL=="kvm", MODE="0666"
SUBSYSTEM=="block", KERNEL=="sd[b-z]*", GROUP="$CI_USER", MODE="0660"
SUBSYSTEM=="block", KERNEL=="sd[a-z][a-z]*", GROUP="$CI_USER", MODE="0660"
EOF

    # ── Shared data volume ─────────────────────────────────────────────────────
    # Both CI systems reference /mnt/data with the same path inside containers
    # (-v /mnt/data:/mnt/data), so no path translation is needed.
    sudo mkdir -p /mnt/data
    sudo chmod 1777 /mnt/data

    # Reboot to apply udev rules and finish pending upgrades
    sudo shutdown -r +1
fi
