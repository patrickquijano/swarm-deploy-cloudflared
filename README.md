# Swarm Deploy via Cloudflare Tunnel

Deploy a Docker Swarm stack from one or more Compose files through a cloudflared tunnel.

The action connects to a Swarm manager over SSH through Cloudflare Tunnel, forwards its Docker socket to the runner, runs `docker stack deploy` and waits for every service to converge. The manager needs no public SSH port.

## Contents

- [Getting started](#getting-started)
- [Usage](#usage)
- [Inputs](#inputs)
- [Outputs](#outputs)
- [Behavior](#behavior)
- [Security](#security)
- [Development](#development)
- [Support](#support)
- [License](#license)

## Getting started

### Prerequisites

Runner:

- Linux with `docker` (Docker CLI 26.0 or later), OpenSSH `ssh` and `timeout`. GitHub-hosted Ubuntu runners have all three.

Swarm manager:

- The SSH user can use the Docker socket. This access is equivalent to root.
- `sshd` allows stream local forwarding (`AllowStreamLocalForwarding`, on by default).

Cloudflare:

- A tunnel with a public hostname that points to the manager's SSH service, such as `ssh://localhost:22`.
- If an Access application protects the hostname, a service token and a Service Auth policy that accepts it.

To get the `ssh-known-hosts` value, run this on the manager and replace the example hostname with your `ssh-host`:

```bash
echo "ssh.example.com $(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)"
```

## Usage

```yaml
jobs:
  deploy:
    runs-on: ubuntu-latest
    concurrency:
      group: deploy-my-app
      cancel-in-progress: false
    steps:
      - uses: actions/checkout@v7
      - uses: patrickquijano/swarm-deploy-cloudflared@v0
        with:
          ssh-host: ssh.example.com
          ssh-username: deploy
          ssh-private-key: ${{ secrets.SSH_PRIVATE_KEY }}
          ssh-known-hosts: ${{ secrets.SSH_KNOWN_HOSTS }}
          cf-access-client-id: ${{ secrets.CF_ACCESS_CLIENT_ID }}
          cf-access-client-secret: ${{ secrets.CF_ACCESS_CLIENT_SECRET }}
          stack-name: my-app
          compose-files: |
            compose.yaml
            compose.prod.yaml
          env-vars: |
            IMAGE_TAG=${{ github.sha }}
            DB_PASSWORD=${{ secrets.DB_PASSWORD }}
```

The `concurrency` group keeps two runs from deploying the same stack at once.

## Inputs

| Input                     | Required | Default                | Description                          |
| ------------------------- | -------- | ---------------------- | ------------------------------------ |
| `ssh-host`                | yes      |                        | Tunnel hostname of the SSH service   |
| `ssh-username`            | yes      |                        | SSH user on the manager              |
| `ssh-private-key`         | yes      |                        | Private key without a passphrase     |
| `ssh-known-hosts`         | yes      |                        | Pinned host key lines                |
| `cf-access-client-id`     | no       |                        | Access service token ID              |
| `cf-access-client-secret` | no       |                        | Access service token secret          |
| `stack-name`              | yes      |                        | Stack to create or update            |
| `compose-files`           | no       | `compose.yaml`         | Files, one per line, merged in order |
| `working-directory`       | no       | `.`                    | Base directory of the Compose files  |
| `env-vars`                | no       |                        | `KEY=VALUE` lines for interpolation  |
| `registry`                | no       | `docker.io`            | Registry hostname, see below         |
| `registry-username`       | no       |                        | Registry user                        |
| `registry-password`       | no       |                        | Registry password or token           |
| `docker-socket`           | no       | `/var/run/docker.sock` | Socket on the manager                |
| `timeout`                 | no       | `600`                  | Seconds to wait for convergence      |

### Registry choices

| `registry`            | Service                     | Credentials              |
| --------------------- | --------------------------- | ------------------------ |
| `docker.io`           | Docker Hub                  | Only for private images  |
| `ghcr.io`             | GitHub Container Registry   | Required                 |
| `registry.gitlab.com` | GitLab Container Registry   | Required                 |
| `quay.io`             | Red Hat Quay                | Required                 |
| `mcr.microsoft.com`   | Microsoft Artifact Registry | Not needed, public pulls |
| `lscr.io`             | LinuxServer.io              | Not needed, public pulls |
| `registry.k8s.io`     | Kubernetes                  | Not needed, public pulls |

Any other registry hostname also works, with an optional port, and needs credentials. To pull only public images from `ghcr.io`, `registry.gitlab.com` or `quay.io`, leave `registry` unset.

## Outputs

| Output     | Description                                |
| ---------- | ------------------------------------------ |
| `services` | Space separated service names in the stack |

## Behavior

- Compose files must work with `docker stack deploy`.
- `env-vars` values are used as written, one line each, without quote processing. These names are refused: `PATH`, `HOME`, `IFS`, `CLOUDFLARED_IMAGE`, any name that starts with `__`, `BASH`, `SHELL`, `LD_`, `DOCKER_`, `GITHUB_`, `RUNNER_` or `INPUT_`, and names that are read-only in bash, such as `UID`.
- For multiline values, write a file in an earlier step and reference it from a Compose `secrets` or `configs` entry.
- The run fails if a service rolls back or pauses its update, or if any service in the stack has not reached its replica count before the timeout.
- Services that are no longer in the Compose files are not removed.
- To wait for a rollback instead of a stopped update, set `deploy.update_config.failure_action: rollback` in your Compose file.

## Security

- Store keys, tokens and passwords as GitHub secrets.
- Host key checking is always on.
- Keys and the registry login live in a private temporary directory that is removed when the step ends. Nothing is written to `~/.ssh` or your checkout.
- The `cloudflared` image is pinned by digest.
- The action needs no `GITHUB_TOKEN` permissions of its own. To pull from GHCR, pass a token with `packages: read` as `registry-password`.

## Development

Install Node.js 26, pnpm 12.30.1 and Python 3 (used by the Git hooks) first.

```bash
pnpm install
pnpm lint
pnpm format:check
pnpm test
```

Linting and formatting also need `actionlint`, `shellcheck`, `shfmt`, `yamlfmt`, `yamllint` and `ruff` on your `PATH`. CI pins their versions in [checks.yml](.github/workflows/checks.yml) and [requirements.txt](.github/requirements.txt).

## Support

Report problems in [GitHub issues](https://github.com/patrickquijano/swarm-deploy-cloudflared/issues).

## License

[MIT](LICENSE)
