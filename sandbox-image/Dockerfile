# The image Rocky's Fly Machines sandboxes boot (see README.md). Everything a machine needs that does not live on its
# volume is here: the system packages the runner install and the Versive profile install with apt, Docker, Node 24 for
# the runner, Chromium's system libraries, the `sprite` user with passwordless sudo (as on a sprite: the golden build's
# profile bootstrap and the runner install need it; a run machine takes it away before the repository's code runs, see
# entrypoint.sh), and the entrypoint that puts /home/sprite and Docker's data on the volume. What a profile installs for its user (nvm, Python,
# node_modules, browsers, the checkout, Docker images) lands on the volume and travels with its forks.
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8
ARG PLAYWRIGHT_VERSION=1.64.1

# System packages: the Versive profile's list, the GitHub CLI, Node 24 (NodeSource), and Chromium's libraries.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl gnupg git sudo build-essential python3 python3-venv python3-pip python3-dev lsof perl procps \
      psmisc postgresql-client jq unzip xz-utils fonts-liberation fonts-dejavu-core ffmpeg iptables iproute2 util-linux docker.io \
      docker-compose-v2 docker-buildx \
 && update-alternatives --set iptables /usr/sbin/iptables-legacy \
 && update-alternatives --set ip6tables /usr/sbin/ip6tables-legacy \
 && install -d -m 0755 /usr/share/keyrings \
 && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /usr/share/keyrings/githubcli-archive-keyring.gpg \
 && echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" > /etc/apt/sources.list.d/github-cli.list \
 && curl -fsSL https://deb.nodesource.com/setup_24.x | bash - \
 && apt-get install -y --no-install-recommends gh nodejs \
 && npx -y "playwright@${PLAYWRIGHT_VERSION}" install-deps chromium \
 && rm -rf /var/lib/apt/lists/* /root/.npm

# The runner's user. Ubuntu's image ships `ubuntu` at uid 1000; `sprite` takes its place so paths and ids match the
# sprite layout the runner and profile scripts expect. The session user (rocky-session) is made by the runner install
# on every boot, with no sudo rights of its own.
RUN (userdel -r ubuntu 2>/dev/null || true) \
 && (getent group rocky >/dev/null || groupadd --system rocky) \
 && useradd --create-home --uid 1000 --shell /bin/bash --groups sudo,docker,rocky sprite \
 && printf 'sprite ALL=(ALL) NOPASSWD:ALL\n' > /etc/sudoers.d/sprite \
 && chmod 0440 /etc/sudoers.d/sprite \
 && install -d -m 0700 /etc/rocky \
 && useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin rocky-egress

COPY daemon.json /etc/docker/daemon.json
COPY profile.d-rocky.sh /etc/profile.d/rocky.sh
COPY entrypoint.sh build.sh run.sh fetch-runner.sh login.sh egress-start.sh egress-netns.sh egress-prove.sh egress-proxy.mjs egress-lib.mjs /usr/local/lib/rocky/
RUN chmod 0755 /usr/local/lib/rocky/*.sh /usr/local/lib/rocky/egress-proxy.mjs && chmod 0644 /usr/local/lib/rocky/egress-lib.mjs

# The first boot copies /etc/skel onto the fresh volume. Seed the MCP browser there so the
# sandbox doesn't need general access to storage.googleapis.com for Chrome for Testing.
# Match PLAYWRIGHT_MCP_VERSION in packages/runner/src/bootstrap.sh.
ARG PLAYWRIGHT_MCP_VERSION=0.0.83
RUN npm install --no-fund --no-audit --ignore-scripts --prefix /tmp/rocky-pw "@playwright/mcp@${PLAYWRIGHT_MCP_VERSION}" \
 && PLAYWRIGHT_BROWSERS_PATH=/etc/skel/.cache/ms-playwright node /tmp/rocky-pw/node_modules/playwright/cli.js install chromium \
 && rm -rf /tmp/rocky-pw /root/.npm

ENTRYPOINT ["/usr/local/lib/rocky/entrypoint.sh"]
