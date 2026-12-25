# GitHub Actions runners

Ouranos runs self-hosted GitHub Actions runners for private repositories,
whose GitHub-hosted minutes are limited. Self-hosted minutes are free. Public
repositories keep GitHub's own runners: anyone can open a pull request against
one, and its workflows would run on this host.

## How it works

- `github-runner@<repo>` is one runner for one repository. On a personal
  account a runner belongs to a single repository, so each repository listed
  gets its own.
- Before each start, `config/github-runner/register` runs on the host. It
  checks that the repository is private and asks GitHub for a single-use
  (just-in-time) runner registration, which it hands to the container. The
  token that can register runners stays in `.env` and never enters the
  container.
- The container takes one job and exits, and systemd starts a fresh one. No
  job sees what an earlier one left behind.
- `github-runner.build` builds the image from `config/github-runner/Containerfile`
  before each start. With a cached build that takes about a second, so a
  changed Containerfile is used from the next job on, with nothing to restart.
- Workflows pick these runners with `runs-on: [self-hosted, ouranos]`.

## What jobs get

The image is GitHub's [`actions-runner`](https://github.com/actions/runner/pkgs/container/actions-runner)
(Ubuntu 24.04) with `git`, `git-lfs`, `gh`, `curl`, `jq`, `unzip` and `zstd`,
and what building Rust programs takes: `build-essential`, `pkg-config` and the
headers of ALSA and udev. Rust itself is up to the job, through `rustup`.
`setup-*` actions install their tools into the job's container as usual.
Unlike `ubuntu-latest`:

- **No `sudo`.** Jobs run as the image's `runner` user and can't become root
  (the image has no setuid programs), so a job that installs packages fails.
  Add the package to the Containerfile instead.
- **No Docker.** Container actions, `container:` and `services:` don't work.
  Building images does, for the repositories you allow it
  ([below](#building-images)).
- **One job at a time per repository.** Other jobs wait in the queue.
- **Low priority.** A runner gets the CPU and disk the rest of the stack leaves
  idle (`CPUWeight=20`, `IOWeight=20`), and up to 8 GB of memory.

## Adding a repository

1. Create a [fine-grained personal access token](https://github.com/settings/personal-access-tokens/new):
   - **Resource owner:** the account that owns the repositories.
   - **Repository access:** *Only select repositories*, and pick the private
     ones that should get a runner.
   - **Permissions:** Repository → *Administration: Read and write*, which
     covers registering runners. *Metadata: Read* is added on its own.

   Adding a repository later means editing the token's repository access, not
   making a new token.
2. Fill in `.env`:

   ```sh
   GITHUB_RUNNER_OWNER=davwales
   GITHUB_RUNNER_REPOS="my-game my-service"
   GITHUB_RUNNER_TOKEN=github_pat_...
   ```

3. Install the units and start the new runners:

   ```sh
   ouranos-install
   ouranos-start github-runner@my-game github-runner@my-service
   ```

   The first start pulls the base image and builds, which takes a minute.
   The runner then shows as idle under the repository's *Settings → Actions →
   Runners*.
4. Switch the repository's workflows to `runs-on: [self-hosted, ouranos]`.

## Building images

Jobs can't build container images themselves: that takes mounts and more than
one user, which their containers don't allow. The `buildkit` service does it for
them. A job sends it the sources over a socket, and can't start containers or
reach files on the host that way.

1. Add the repository to `GITHUB_RUNNER_BUILD_REPOS` in `.env`. It has to be in
   `GITHUB_RUNNER_REPOS` too.
2. Run `ouranos-install`, then `ouranos-start buildkit` and
   `ouranos-restart github-runner@<repo>`. The restart ends a job that is
   running.
3. In a job, tell the Docker client, which the image has, where to build:

   ```yaml
   - run: |
       docker buildx create --use --driver remote unix:///run/buildkit/buildkitd.sock
       docker buildx build --push --tag ghcr.io/me/my-service .
   ```

What to know about it:

- **All these repositories share one cache,** of up to 40 GB
  (`config/buildkit/buildkitd.toml`). A job could tamper with what a later
  build of another repository takes from it, so only add repositories you trust.
- **It has its own users and network.** Root in a build is an unused user id on
  the host. Builds reach the internet, but not the stack, not even through the
  ports it publishes.
- **It needs an AppArmor profile,** which `ouranos-install` loads: Ubuntu
  doesn't let programs without root create user namespaces otherwise.
- A build gets up to 8 GB of memory, next to the 8 GB of the job, and the CPU
  and disk that the rest of the stack leaves idle.

## Removing a repository

Stop its runner first (`ouranos-stop github-runner@<repo>`), then take it out
of `GITHUB_RUNNER_REPOS` and run `ouranos-install`. Do this **before** making a
repository public. `register` refuses a public repository, but a runner that
registered while the repository was private would still take one more job.

## Troubleshooting

- `ouranos-status` shows each runner. Its restart count is the number of jobs
  it has run, plus any failed starts.
- `ouranos-health` fails a runner whose last start failed, for example because
  GitHub refused the token.
- `ouranos-logs github-runner@<repo> -f` shows registrations and jobs as they
  run. The job logs themselves are on GitHub.
- When the token expires, every runner fails to register. Make a new token,
  put it in `.env`, and run `ouranos-restart github-runner@<repo>` for each
  runner.
- A runner that was stopped while idle shows as offline on GitHub for up to a
  day, until GitHub removes it.

## Updates

Renovate bumps the `FROM` line of the Containerfile when a new runner release
is out, and each runner uses the new image from its next job once the update
is pulled (`ouranos-update`). Until then, a runner older than GitHub's latest
downloads the new version itself at the start of each job, which makes every
job a little slower.
