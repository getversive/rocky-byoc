# Rocky sandboxes on Fly Machines

Rocky runs reviews and setup sessions on Fly Machines (`sandbox.provisioner: fly`). A Fly Volume is a slice of an
NVMe drive on the machine's own server, and Fly forks volumes: that is what the golden volume model is built on.

How it works. Fly is one sandbox provider behind the Worker's provider interface (apps/worker/src/sandbox/provider.ts):
the Fly calls are apps/worker/src/sandbox/fly, and the images, run machines, pool and setup sessions around them are
provider-neutral (apps/worker/src/sandbox/images.ts, run-machines.ts, pool.ts; apps/worker/src/setup). What the
console calls a profile's image is its golden volume here.

- **Once per profile, a golden volume.** Rocky creates a volume and a build machine on it. The machine runs the
  runner install and the profile bootstrap (`ROCKY_MODE=build`, `build.sh`). When the bootstrap finishes, Rocky
  destroys the build machine and keeps the volume. The setup runs once per profile, not once per machine.
- **A new golden** is built when the profile's setup changes (bootstrap, env, repo, branch or image), when the
  current one is a week old, or when you press **Rebuild** in Setup. The old golden keeps serving runs until the
  new one is ready.
- **One machine per run.** Each queued run gets a fork of the golden volume and a machine on it (`ROCKY_MODE=run`,
  `run.sh`). The machine's runner registers, runs once, and exits. When the run ends, Rocky destroys the machine and
  its volume, and the next run starts from the golden again.
- **No root for the repository's code.** The `sprite` user's passwordless sudo is for the golden build and the runner
  install. On a run machine it goes before anything of the repository's runs: the entrypoint deletes
  `/etc/sudoers.d/sprite` and takes `sprite` out of the `sudo` and `docker` groups between `run.sh install` and
  `run.sh start` (an image built before 2026-11-16 does not; there the runner closes Docker's socket and deletes the
  rule itself, `ROCKY_RUNNER_DROP_ROOT`), and the runner starts the stack scripts under `setpriv --no-new-privs`. So
  the stack scripts and the app they start run as `sprite` without sudo or Docker, the session reads the checkout
  without being able to change it, and a profile whose stack needs root or containers does not come up on a run
  machine (its setup's clean machine fails the same way).
- **What lives where.** The image holds the system: apt packages, Docker with Compose and buildx, Node 24 for the
  runner, Chromium's libraries, and the `sprite` user. The volume holds `/home/sprite` and Docker's data, so whatever the profile
  installs travels with every fork.
- **Setup sessions** (apps/worker/src/setup/sandbox.ts, through the provider) boot the same image in build mode on a volume of their own
  (a fork of the golden, or a fresh one), with the session's preparation script in the profile-bootstrap slot: the
  runner install runs, the branch is checked out, and the machine stays up for the engineer's agent. Their machines
  carry `rocky_role: setup` and their volumes are named `rocky_ss_<session>`; the worker destroys both when the
  session ends.
- **Sign-in machines** (Connect ChatGPT; apps/worker/src/runs/model-login.ts, through the provider) make a member's
  model account sign-in with its provider's CLI and its device code sign-in, so no laptop shares it: for Codex, the
  member's ChatGPT sign-in with `codex login --device-auth`. They boot the same image in `ROCKY_MODE=login` with no
  volume: no repository, no Docker, and the runner's user gives up its sudo and the docker group before anything runs.
  `login.sh` downloads the sign-in program from the worker (`/runner/rocky-login.js`), which installs the CLI with npm
  and runs its sign-in; the outbound filter allows the provider's sign-in hosts (for Codex, OpenAI's sign-in and Codex
  hosts), npm's registry and the worker, nothing else. Its only credential is the attempt's one-time token. The
  machines carry `rocky_role: login` and `rocky_login: <attempt>`; the worker destroys each when its sign-in ends
  (connected, failed, expired or cancelled), and the sweep destroys any whose attempt is over. An image older than
  this mode cannot boot one (it wants a volume and stops at once): push the current image (step 2 below) before
  members use Connect ChatGPT.

## One-time setup (David)

You need `flyctl` (`brew install flyctl`) and a Fly login (`fly auth login`).

1. Create the app the machines and volumes live in. It never runs a service, and nothing is deployed to it:

   ```sh
   fly apps create rocky-sandboxes --org <your-fly-org>
   ```

2. Build the image on Fly's remote builder and push it to `registry.fly.io/rocky-sandboxes:rocky-sandbox`. No
   local Docker is needed:

   ```sh
   cd ~/dev/getversive/rocky/infra/fly
   fly deploy --build-only --push --remote-only --image-label rocky-sandbox -a rocky-sandboxes
   ```

3. Make a token that can manage the app's machines and volumes:

   ```sh
   fly tokens create deploy -a rocky-sandboxes --expiry 8760h
   ```

   It prints a token that starts with `FlyV1`. Copy it yourself into the next step. Do not paste it into a chat or
   a file.

4. In Rocky's console, go to **Setup → Sandboxes**:
   - choose **Fly Machines**;
   - enter the app name `rocky-sandboxes`;
   - paste the token, and save.

   The profile's size (CPUs, memory, disk) and region come from the profile (Settings → Sandbox profiles). Fly
   honors them: performance CPUs, with memory between 2 and 8 GB per CPU.

The first review, or a pool minimum above 0, starts the golden build. Setup shows its progress, and the Runners page
lists the build machine while it works.

## Outbound filter

A machine enforces its own outbound allowlist where its filter starts. The worker writes `/etc/rocky/egress.json`
into every build, run and setup machine (`egressPolicyFor` in apps/worker/src/sandbox/egress.ts: the hosts
every machine downloads from, the model endpoints, the worker, and the profile's `allowHosts`), and before anything
else starts the entrypoint runs `egress-start.sh`.

Fly's kernel has no iptables owner match (`xt_owner`: "Extension owner revision 0 not supported, missing kernel
module"), so the filter does not ask who sent a packet. It puts processes in a network namespace instead
(`egress-netns.sh`), which needs only what Docker already needs: network namespaces, a veth pair, and iptables NAT
(DNAT, as Docker's published ports use).

- **Who is inside:** everything the runner's user (`sprite`) runs: the runner install, the golden build's bootstrap,
  the runner, the review session (`rocky-session`), the stack scripts and the app they start, and a setup session's
  commands and scripts (the worker runs them through `ip netns exec`). A process cannot leave a network namespace
  without `CAP_SYS_ADMIN`. On a run machine neither user can become root (the entrypoint takes `sprite`'s sudo and
  Docker away before the runner starts), so the filter holds against the session and the repository's code. On a
  build or setup machine `sprite` keeps sudo for the bootstrap: the filter applies to what it runs, root included,
  but root could step out on purpose. Outside the namespace is only root's own work: the entrypoint, dockerd pulling
  images, and the proxy.
- **What they can reach:** loopback (the app under test, its database, the browser); TCP 443 and 80 to any address,
  which the host end of the veth pair redirects to `egress-proxy.mjs`; and DNS to any address, which goes to the
  proxy's resolver. The proxy reads the TLS server name or the HTTP Host header and connects only when the first
  matching rule allows the host (`*.example.com` is every subdomain, not the apex). It never decrypts. A name that
  resolves only to private addresses (10/8, 172.16/12, Fly's fdaa::/16, ...) is refused, so an allowed name cannot
  lead into Fly's private network. The resolver answers NXDOMAIN itself for every name no rule allows, so no data
  leaves in the names a process looks up. Everything else is refused at once (dropped, so it times out, on a kernel
  without iptables' REJECT target): other ports, UDP, this machine's own services, anything routed on, and IPv6
  altogether (the namespace has none), which keeps Fly's private network (the
  org's other machines, the Machines API at `_api.internal`) out of reach. Fly's Machines API socket inside the
  machine (`/.fly/api`) is made root's.
- **Containers:** they reach each other and this machine, never past it (`DOCKER-USER`). The Versive stack runs
  Supabase natively, so no container needs the internet; images are pulled by dockerd as root. A container's
  published port is on the machine, outside the namespace, so the app under test cannot reach it.
- **The proxy** runs as its own user, `rocky-egress`, in the machine's own namespace: it parses bytes from processes
  that may be compromised, so it is not root.
- **Fail open by default, closed when required.** A machine whose filter cannot start (no `ip` on an old image, a
  kernel without veth, a proxy that does not come up, a self-check that fails) takes every part of it down, logs a
  warning, and runs without a filter, as every machine did before. The runner reports which it is
  (`outboundFilter`, the Runners page), and so does a setup session (`setup_status`). With **Require the outbound
  filter** on (Settings → Sandboxes), the worker sets `ROCKY_EGRESS_REQUIRED=1` in the machine's environment, and
  such a machine starts nothing instead: a build then exits 97 with the reason in its log; a run machine writes
  `~/.rocky/boot.failed`, which the worker reads two minutes in and sets the machine aside as a setup failure.
- **Refusals** are JSON lines in `/var/log/rocky-egress.log`, with the host, the reason, the user, and where the
  connection was going (`dns_refused` for a name the resolver would not look up); the kept machine log includes the
  end of it. A host a profile needs goes in its allowed hosts (Settings → Sandbox profiles, Extra allowed hosts),
  which reach the machine on its next boot.

Known gaps: an allowed host on a shared CDN could be domain-fronted (a server name that is allowed, with another
site's Host inside the encrypted request); the authoritative servers of an allowed wildcard domain see the names
looked up under it.

## Proving the outbound filter

Nothing in the repository can show that the filter holds on Fly's kernel. Before an image with it serves reviews,
prove it on a throwaway machine. `egress-prove.sh` sets the filter up with a test allowlist (api.github.com only) and
checks, as `sprite` and as `rocky-session`, that an allowed host is reached and a host, a port, IPv6, Fly's private
network, the machine's own services, the Machines API and its socket are not, that DNS answers only allowed names,
and that neither user can leave the namespace or use sudo. It prints PASS or FAIL per check and exits with the
number of failures. It needs no volume, no worker and no secret. One INFO line is not a check: whether root can list
the app's machines through `/.fly/api`. Root is outside the filter, and on a build or setup machine the runner's user
keeps sudo for the bootstrap, which in a setup session the engineer's agent wrote; if root can, that bootstrap could
manage the app's other machines, and `/.fly/api` should be removed in the entrypoint (nothing in Rocky uses it) once a
throwaway machine shows `fly machine exec` still works without it.

```sh
cd ~/dev/getversive/rocky/infra/fly
# An image under a label of its own, so machines Rocky makes keep booting the current one.
fly deploy --build-only --push --remote-only --image-label rocky-sandbox-proof -a rocky-sandboxes
fly machine run registry.fly.io/rocky-sandboxes:rocky-sandbox-proof -a rocky-sandboxes --region sjc \
  --restart no --rm --entrypoint /usr/local/lib/rocky/egress-prove.sh
fly logs -a rocky-sandboxes --no-tail | grep -E 'PASS|FAIL|INFO|==' | tail -n 60
```

Every line PASS and `== 0 failure(s)`: push the image under the label machines boot (step 2 of the one-time setup),
then **Rebuild** the golden volume. Its build runs inside the filter, so a host the profile's bootstrap needs and
the allowlist lacks shows up as a refusal in the build's log: add it to the profile's allowed hosts. Once reviews run
with the Runners page showing the filter on, turn on **Require the outbound filter** in Settings → Sandboxes.

## Updating the image

Run step 2 again. Machines created after that boot the new image. The golden volume does not depend on the image's
tag, so press **Rebuild** in Setup when the system packages changed in a way the profile's setup cares about.

## Files

- `Dockerfile`: the image.
- `entrypoint.sh`: as root; puts `/home/sprite` and `/var/lib/docker` on the volume mounted at `/data`, moves Rocky's
  files from `/etc/rocky` into `~/.rocky` (the runner token's copy under `/etc/rocky` is removed), starts the
  outbound filter and dockerd, then runs `build.sh` or `run.sh` as `sprite`, in the filter's namespace when it is on.
- `build.sh`: the runner install and the profile bootstrap. Writes `~/.rocky/bootstrap.log` and
  `~/.rocky/bootstrap.exit`, which the worker reads through Fly's exec API.
- `run.sh`: `install` redoes the runner install's system half (the session user and its sudoers rule live on the
  image's disk); `start` runs `rocky-runner.sh --once`; with no argument, both. Its boot log is
  `~/.rocky/runner-boot.log`.
- `fetch-runner.sh`: downloads the runner install from the worker, on a new connection each attempt.
- `fly.toml`: used only to build the image with Fly's remote builder.
- `egress-start.sh`, `egress-netns.sh`, `egress-proxy.mjs`, `egress-lib.mjs`: the outbound filter (above);
  `egress-lib.test.mjs` tests the proxy's and the resolver's decisions (`node --test 'infra/fly/*.test.mjs'`);
  `egress-prove.sh` proves the filter on a real machine (above).

The session user (`rocky-session`) is kept out of the `docker` group (`ROCKY_SESSION_DOCKER=0`). That group is
root-equivalent, and sessions have never had Docker. On a run machine the runner's user leaves it too before the
stack scripts run (above).
