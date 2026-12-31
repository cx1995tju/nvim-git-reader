#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
export GR_PLUGIN="$PWD"
t=$(mktemp -d "${TMPDIR:-/tmp}/gr-test.XXXXXXXX")
export GR_REPO="$t/repo" XDG_CACHE_HOME="$t/cache" XDG_DATA_HOME="$t/data" XDG_STATE_HOME="$t/state"
export GIT_AUTHOR_NAME=Reader GIT_AUTHOR_EMAIL=reader@example.invalid
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
git init --quiet -b main "$GR_REPO"
cd "$GR_REPO"
git config core.hooksPath /dev/null
git config commit.gpgSign false
printf 'first\nold line\nlast\n' > 'a file.txt'
printf 'untouched\n' > '中文.md'
git add .
git commit -qm 'first revision'
git mv 'a file.txt' 'b file.txt'
git commit -qm 'rename input'
printf 'first\nnew line\nlast\n' > 'b file.txt'
git commit -qam 'fix input order'
printf 'hello\n' > another
git add .
git commit -qm 'fix another'
printf 'uncommitted\n' >> another
printf 'local\n' > unstaged
git status --porcelain > "$t/before"
export GR_CAPTURE="$t/capture"
mkdir "$GR_CAPTURE" "$t/bin"
cat > "$t/bin/codex" <<'EOF'
#!/bin/sh
set -eu
test -t 0 && test -t 1 || exit 4
git rev-parse HEAD > "$GR_CAPTURE/head"
pwd -P > "$GR_CAPTURE/root"
printf '%s\n' "$#" "$1" "$2" "$3" > "$GR_CAPTURE/args"
printf '%s' "$4" > "$GR_CAPTURE/prompt"
printf 'start\n' >> "$GR_CAPTURE/runs"
read -r answer
EOF
chmod +x "$t/bin/codex"
export PATH="$t/bin:$PATH"
"${NVIM_BIN:-nvim}" --headless -u NONE -i NONE -n 'b file.txt' -c 'lua dofile(vim.env.GR_PLUGIN.."/tests/smoke.lua")'
git status --porcelain > "$t/after"
cmp "$t/before" "$t/after"
test "$(git branch --show-current)" = main
echo "PASS  $t"
