# Prepare a Rocky test workspace

## Install the tools <!-- prereqs -->

Start here once per workspace. A sandbox check needs a GitHub account and one cloud. No model key, GitHub personal token or review PR is required. Use a disposable workspace with no other jobs. The cloud can charge for networking, storage, registry and compute until you clean up.

Use the [public Rocky setup repository](https://github.com/getversive/rocky-byoc). It contains the demo, Terraform modules, sandbox image build files, checks and an offline checklist at `docs/BYOC-TESTING-GUIDE.html`. You do not need Rocky’s application source.

Use Bash on macOS or Linux. Install [Git](https://git-scm.com/downloads), [Node.js 24 or later with npm](https://nodejs.org/en/download), [Docker Desktop](https://docs.docker.com/desktop/) with Linux containers and [Google Chrome](https://www.google.com/chrome/). Start Docker. For AWS, Google Cloud and Azure also install [Terraform 1.6 or later](https://developer.hashicorp.com/terraform/install) and [jq](https://jqlang.org/download/). Fly skips both. The Chrome checks are optional if you prefer to use Rocky’s buttons.

Open a terminal and enter `bash`. Use one terminal per provider. Keep the same terminal open for each step and stop at any error. Clone once into a new folder.

```bash
git clone https://github.com/getversive/rocky-byoc.git
cd rocky-byoc
```

If you already cloned the repository, use `cd "/path/to/rocky-byoc"` instead, replacing the path. Run the rest of the guide from the folder containing `package.json`.

```bash
umask 077
set -o pipefail
node --version
docker info
docker buildx version
```

Check that Docker shows a running server. The following optional local test installs the pinned browser driver, then tries the working, broken and fixed checkout. It creates no cloud resources. Run the install now if you want to automate the live check later.

```bash
npm ci --ignore-scripts
node scripts/check.mjs browser
```

**Pass** means the result is $30 → $13 → $30 and the checklist works. If the browser cannot launch, install Chrome or open `scripts/fixture/index.html` manually. Three seats should total $30.

## Connect a test repository <!-- repo -->

On GitHub choose [New repository](https://github.com/new), give it a unique name such as `rocky-smoke`, select Private, add a README and create it. Use `main` as the default branch. Choose **Add file → Upload files**, upload only `scripts/fixture/index.html` from the clone and commit to `main`. Verify `index.html` is at the repository root and contains “Each seat costs”.

Open [Rocky](https://rocky.getversive.com/), sign in with GitHub and use a separate test workspace where you are an owner or admin. During installation choose **Only select repositories** and grant Rocky access to this repository. For an existing installation use GitHub **Settings → Applications → Installed GitHub Apps → Rocky → Configure** under the repo owner. Keep automatic reviews and approvals off for this check.

In Rocky open **Setup → Sandboxes** and copy the **Workspace ID**. You can also find it in workspace Settings. Use the actual GitHub owner and repo name with no URL or `.git`. The sandbox check compares this exact repository and workspace before starting a machine.

```bash
export ROCKY_URL="https://rocky.getversive.com"
export ROCKY_WORKSPACE_ID="t_your_workspace_id"
export ROCKY_TEST_REPO="OWNER/rocky-smoke"
```

## Create the smoke profile <!-- profile -->

Keep sandboxes off while preparing the cloud. In Rocky choose **Settings → Sandboxes → Profiles** (`/console/settings/profiles`). Add `smoke`, select the test repository, set base branch `main`, workdir `/home/sprite/work`, app URL `http://127.0.0.1:3001/`, pool minimum `0` and maximum `1`. Keep the initial 4 CPUs, 8192 MB RAM and 50 GB disk. Fly uses the profile region (initially `sjc`). The other clouds use the location in the imported configuration. Enable Playwright. On Google Cloud, use this manual profile because interactive setup sessions are unavailable. Leave bootstrap, stack down, secrets and extra hosts blank.

Paste this entire script from `scripts/fixture/stack-up.sh` into **Stack up** in Rocky. It starts a local server inside the disposable machine and checks the page.

```bash
set -eu
test -f index.html
python3 -m http.server 3001 --bind 127.0.0.1 >/tmp/rocky-smoke.log 2>&1 &
for i in {1..20}; do
  if curl -fsS http://127.0.0.1:3001/ 2>/dev/null | grep -q 'Each seat costs'; then
    exit 0
  fi
  sleep 1
done
exit 1
```

Save. In **Settings → Sandboxes** (`/console/settings/sandboxes`) select `smoke` as the default profile, enable **Require the outbound filter** and save. Reload and verify both selections. Keep the filter enabled during troubleshooting.

Use a private terminal. Keep credentials, Terraform state, backups and plans outside Git and synced folders. Never paste them into a report, ticket or checklist. Each cloud uses its own directory under `$HOME/.rocky-tests`. To open the private folder on macOS, choose Finder → Go → Go to Folder and enter `~/.rocky-tests`. On Linux, enable hidden files in your home folder. If a directory already exists, stop and inspect its state before resuming. Reuse that state for cleanup.
