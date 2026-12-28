#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

UPSTREAM_REMOTE="origin"
UPSTREAM_BRANCH="main"
SKIP_FETCH=0
SKIP_REBASE=0
SKIP_INSTALL=0
SYNC_ONLY=0
PUSH_REMOTE=""
KEEP_BUILD=0
DRY_RUN=0
INSTALL_PATH="/Applications/CodexBar.app"
CLI_LINK="/opt/homebrew/bin/codexbar"
PARSER_HASH_FILE="Sources/CodexBarCore/Generated/CodexParserHash.generated.swift"

usage() {
  cat <<'EOF'
Usage: ./Scripts/sync_and_install_orca.sh [options]

Rebase the current Orca branch onto upstream CodexBar, auto-regenerate
CodexParserHash.generated.swift if it conflicts, package a Release arm64
CodexBar.app, replace /Applications/CodexBar.app, and clean build caches.

Options:
  --remote <name>     Upstream remote name (default: origin)
  --branch <name>     Upstream branch name (default: main)
  --skip-fetch        Skip git fetch
  --skip-rebase       Skip git rebase (only build and install)
  --skip-install      Build and verify CodexBar.app without replacing /Applications/CodexBar.app
  --sync-only         Only rebase, check parser hash/locales, and compile Swift targets (no Xcode required)
  --push <remote>     Force-with-lease push the rebased branch to <remote> (e.g. fork) to trigger GitHub Actions
  --keep-build        Keep .build and repo-root CodexBar.app after installing
  --dry-run           Print planned steps and check environment without modifying anything
  -h, --help          Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --remote)
      UPSTREAM_REMOTE="${2:?missing value for --remote}"
      shift 2
      ;;
    --branch)
      UPSTREAM_BRANCH="${2:?missing value for --branch}"
      shift 2
      ;;
    --skip-fetch)
      SKIP_FETCH=1
      shift
      ;;
    --skip-rebase)
      SKIP_REBASE=1
      shift
      ;;
    --skip-install)
      SKIP_INSTALL=1
      shift
      ;;
    --sync-only)
      SYNC_ONLY=1
      shift
      ;;
    --push)
      PUSH_REMOTE="${2:?missing value for --push}"
      shift 2
      ;;
    --keep-build)
      KEEP_BUILD=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown option '$1'" >&2
      usage >&2
      exit 2
      ;;
  esac
done

# Ensure macOS system tools (/usr/bin/xattr, codesign, etc.) win over conda/pyenv shims.
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:${PATH}"

UPSTREAM_REF="${UPSTREAM_REMOTE}/${UPSTREAM_BRANCH}"
CURRENT_BRANCH="$(git rev-parse --abbrev-ref HEAD)"

echo "==> Branch: ${CURRENT_BRANCH} | Upstream: ${UPSTREAM_REF}"

if [[ "$SKIP_REBASE" -eq 0 ]]; then
  if [[ -n "$(git status --porcelain)" ]]; then
    echo "error: working tree has uncommitted changes; commit or stash them before syncing." >&2
    exit 1
  fi
fi

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "[dry-run] xcode-select -p: $(xcode-select -p)"
  echo "[dry-run] xattr: $(command -v xattr)"
  echo "[dry-run] upstream ref: ${UPSTREAM_REF}"
  echo "[dry-run] would fetch=${SKIP_FETCH} rebase=${SKIP_REBASE} sync_only=${SYNC_ONLY} push=${PUSH_REMOTE:-none} install=${SKIP_INSTALL} keep_build=${KEEP_BUILD}"
  exit 0
fi

if [[ "$SKIP_FETCH" -eq 0 ]]; then
  echo "==> Fetching ${UPSTREAM_REMOTE}..."
  git fetch "$UPSTREAM_REMOTE" "$UPSTREAM_BRANCH" --tags
fi

if [[ "$SKIP_REBASE" -eq 0 ]]; then
  AHEAD_COUNT="$(git rev-list --count "HEAD..${UPSTREAM_REF}")"
  if [[ "$AHEAD_COUNT" -eq 0 ]]; then
    echo "==> Already up to date with ${UPSTREAM_REF}."
  else
    echo "==> Rebasing ${CURRENT_BRANCH} onto ${UPSTREAM_REF} (${AHEAD_COUNT} upstream commit(s))..."
    set +e
    git rebase "$UPSTREAM_REF"
    REBASE_STATUS=$?
    set -e

    while [[ "$REBASE_STATUS" -ne 0 ]]; do
      CONFLICTS="$(git diff --name-only --diff-filter=U)"
      if [[ "$CONFLICTS" == "$PARSER_HASH_FILE" ]]; then
        echo "==> Auto-resolving ${PARSER_HASH_FILE} via Scripts/regenerate-codex-parser-hash.sh..."
        ./Scripts/regenerate-codex-parser-hash.sh --write
        git add "$PARSER_HASH_FILE"
        set +e
        GIT_EDITOR=true git rebase --continue
        REBASE_STATUS=$?
        set -e
      else
        echo "" >&2
        echo "error: rebase paused with conflicts that need manual review:" >&2
        printf '  %s\n' $CONFLICTS >&2
        echo "" >&2
        echo "After resolving them, run:" >&2
        echo "  git add <resolved-files> && git rebase --continue" >&2
        echo "  ./Scripts/sync_and_install_orca.sh --skip-fetch --skip-rebase" >&2
        exit 1
      fi
    done
  fi
fi

if ! ./Scripts/regenerate-codex-parser-hash.sh --check >/dev/null 2>&1; then
  echo "==> Regenerating stale ${PARSER_HASH_FILE}..."
  ./Scripts/regenerate-codex-parser-hash.sh --write
  if [[ "$SKIP_REBASE" -eq 0 ]]; then
    echo "note: ${PARSER_HASH_FILE} was updated locally; remember to amend/commit it." >&2
  fi
fi

if command -v node >/dev/null 2>&1; then
  echo "==> Checking localization catalogs..."
  node Scripts/check-app-locales.mjs
fi

if [[ "$SYNC_ONLY" -eq 1 ]]; then
  echo "==> Verifying Swift targets compile (CodexBarCore, CodexBarCLI)..."
  swift build --build-system native --product CodexBarCore --product CodexBarCLI
  if [[ -n "$PUSH_REMOTE" ]]; then
    echo "==> Pushing ${CURRENT_BRANCH} to ${PUSH_REMOTE}..."
    git push --force-with-lease "$PUSH_REMOTE" "$CURRENT_BRANCH"
  fi
  if [[ "$KEEP_BUILD" -eq 0 ]]; then
    echo "==> Cleaning temporary .build directory..."
    rm -rf "${ROOT_DIR}/.build"
  fi
  echo "==> Sync check complete."
  exit 0
fi

if ! /usr/bin/xcodebuild -version >/dev/null 2>&1; then
  echo "error: full Xcode.app is not active ($(xcode-select -p))." >&2
  echo "Either select Xcode.app, or run with --sync-only --push fork to build via GitHub Actions." >&2
  exit 1
fi

echo "==> Packaging Release arm64 CodexBar.app (ad-hoc signed)..."
CODEXBAR_SIGNING=adhoc ARCHES=arm64 ./Scripts/package_app.sh release

echo "==> Verifying code signature and packaged launch..."
codesign --verify --deep --strict "${ROOT_DIR}/CodexBar.app"
./Scripts/verify_packaged_app_launch.sh "${ROOT_DIR}/CodexBar.app"

if [[ "$SKIP_INSTALL" -eq 0 ]]; then
  echo "==> Installing to ${INSTALL_PATH}..."
  pkill -x CodexBar >/dev/null 2>&1 || pkill -f "CodexBar.app" >/dev/null 2>&1 || true
  sleep 1

  STAGE_PATH="${INSTALL_PATH}.new.$$"
  BACKUP_PATH="${INSTALL_PATH}.bak.$$"
  rm -rf "$STAGE_PATH" "$BACKUP_PATH"
  ditto "${ROOT_DIR}/CodexBar.app" "$STAGE_PATH"
  if [[ -d "$INSTALL_PATH" ]]; then
    mv "$INSTALL_PATH" "$BACKUP_PATH"
  fi
  if ! mv "$STAGE_PATH" "$INSTALL_PATH"; then
    if [[ -d "$BACKUP_PATH" ]]; then
      mv "$BACKUP_PATH" "$INSTALL_PATH"
    fi
    echo "error: failed to replace ${INSTALL_PATH}" >&2
    exit 1
  fi
  rm -rf "$BACKUP_PATH"

  if [[ -d "$(dirname "$CLI_LINK")" && -x "${INSTALL_PATH}/Contents/Helpers/CodexBarCLI" ]]; then
    ln -sf "${INSTALL_PATH}/Contents/Helpers/CodexBarCLI" "$CLI_LINK"
  fi

  open -n "$INSTALL_PATH"
  sleep 2
  if ! pgrep -x CodexBar >/dev/null 2>&1; then
    echo "warning: CodexBar process not detected immediately after launch." >&2
  fi
  if [[ -x "${INSTALL_PATH}/Contents/Helpers/CodexBarCLI" ]]; then
    echo "==> Installed CLI: $("${INSTALL_PATH}/Contents/Helpers/CodexBarCLI" --version)"
  fi
fi

if [[ -n "$PUSH_REMOTE" ]]; then
  echo "==> Pushing ${CURRENT_BRANCH} to ${PUSH_REMOTE}..."
  git push --force-with-lease "$PUSH_REMOTE" "$CURRENT_BRANCH"
fi

if [[ "$KEEP_BUILD" -eq 0 && "$SKIP_INSTALL" -eq 0 ]]; then
  echo "==> Cleaning temporary build artifacts (.build and repo-root CodexBar.app)..."
  rm -rf "${ROOT_DIR}/.build" "${ROOT_DIR}/CodexBar.app"
fi

echo "==> Done."
