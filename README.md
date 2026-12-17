# cc-tf-dotfiles

A bootstrapping toolkit for setting up development environment dotfiles, including Git credential management (GitHub/GitLab via Infisical secrets) and agent asset deployment (standard AGENTS.md, skills and agents from ai/agentic-framework).

## Installation

```bash
git clone https://github.com/s10l/cc-tf-dotfiles.git
cd cc-tf-dotfiles
./bootstrap.sh
```

## Usage

Running `bootstrap.sh` will:

1. Add `bin/infisical` to your PATH in `~/.bashrc`
2. Run all scripts in `configure/`, in filename order. A failing module does
   not stop the run: every module is attempted, failures are listed at the end,
   and the exit status is non-zero if any failed.
3. Report which modules failed, if any

The modules are:

- **Docker** (`docker.sh`): Creates one `docker context` per
  `DOCKER_CONTEXT_<NAME>_HOST` entry in `~/.config/docker/.env`, updating
  existing ones in place (`_CA`, `_CERT`, `_KEY`, `_DESCRIPTION`, `_SSH_HOST_KEY` optional;
  skips if the env file or `docker` is missing)
- **GitHub** (`github.sh`): Stores a PAT credential via Infisical secret
  `/git/ghpat`
- **GitHub CLI** (`gh.sh`): Authenticates `gh` for github.com with the same PAT
  (skips if `gh` is not installed or already authenticated)
- **GitLab** (`gitlab.sh`): Stores a PAT credential + configures mTLS (reads
  config from `~/.config/gitlab/.env`)
- **GitLab CLI** (`glab.sh`): Converts the P12 bundle to PEM, points `glab` at
  it and authenticates with Infisical secret `/git/glpat-admin`
- **SSH** (`ssh-id.sh`): Installs your `id_ed25519*` keys from Infisical path
  `/ssh` and sets a default identity in `~/.ssh/config`
- **Agentic framework** (`agentic.sh`): Probes
  `https://gitlab.stefanbickel.com/ai/agentic-framework.git` (the git-centric
  source of truth for agent assets), clones or pulls it to
  `~/.config/agentic-framework` and runs its `deploy/install.sh` to install
  the standard AGENTS.md, skills and agents (skips with a reason when the
  repo is unreachable)
- **OpenCode** (`opencode.sh`): Patches OpenCode config (`opencode.json(c)`) to
  point `instructions` at `~/.agents/AGENTS.md` (dropping the retired
  `DOTFILES-AGENTS.md` entry left by earlier versions), default new sessions to
  the `coordinator` agent, and merge the `omlx` and `wonka` providers/models
  (v2 shape; keys/URLs from Infisical), the hard-deny permissions and the
  `home-assistant` / `ha-mcp-admin` MCP entries (and remove the retired
  `esphome` MCP entry). The script is the source of truth; the deployed config
  is its output, and is backed up to `opencode.json(c).bak` on every run

`./bootstrap.sh --dry-run` validates the module order and lists what would run
without touching anything.

## Development

`AGENTS.md` describes the deployment model, the module contract and how agent
assets are deployed.

## License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.
