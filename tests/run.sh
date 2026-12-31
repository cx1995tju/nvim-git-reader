#!/bin/sh
set -eu
NVIM_BIN=${NVIM_BIN:-nvim}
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
GIT_COMMITTER_DATE='2025-06-30T23:30:00-0700' git commit -qm 'first revision'
git mv 'a file.txt' 'b file.txt'
GIT_COMMITTER_DATE='2025-07-01T23:59:00-0700' git commit -qm 'rename input'
printf 'first\nnew line\nlast\n' > 'b file.txt'
GIT_COMMITTER_DATE='2025-07-02T00:01:00-0700' git commit -qam 'fix input order'
printf 'hello\n' > another
git add .
git commit -qsm 'fix another'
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
"$NVIM_BIN" --headless -u NONE -i NONE -n 'b file.txt' -c 'lua dofile(vim.env.GR_PLUGIN.."/tests/live.lua")'
"$NVIM_BIN" --headless -u NONE -i NONE -n 'b file.txt' -c 'lua dofile(vim.env.GR_PLUGIN.."/tests/smoke.lua")'
XDG_CACHE_HOME="$t/quota-cache" "$NVIM_BIN" --headless -u NONE -i NONE -n 'b file.txt' -c 'lua dofile(vim.env.GR_PLUGIN.."/tests/worktrees.lua")'
git status --porcelain > "$t/after"
cmp "$t/before" "$t/after"
test "$(git branch --show-current)" = main
awk 'BEGIN { for(i=1;i<=45;i++) print "line " i }' > 'b file.txt'
dir='docs/reference/implementation/long directory/专题/100%done'
mkdir -p "$dir"
printf '* Historical heading\n** Details\nRead me\n' > "$dir/note.org"
git add 'b file.txt' "$dir/note.org"
GIT_COMMITTER_DATE='2025-08-15T10:00:00+0800' git commit -qm 'focus base'
git mv 'b file.txt' '目标 file.txt'
git commit -qm 'rename again'
printf 'unrelated change\n' > aaa
printf 'unrelated change\n' > zzz
awk 'BEGIN { for(i=1;i<=45;i++) print (i==3 ? "other hunk" : i==40 ? "target change" : "line " i) }' > '目标 file.txt'
git add aaa zzz '目标 file.txt'
git commit -qsm 'focus edit' -m 'explanation in body'
(
  export GIT_INDEX_FILE="$t/drop-index"
  git read-tree HEAD
  git update-index --force-remove -- '目标 file.txt' aaa
  git branch drop "$(git commit-tree "$(git write-tree)" -p HEAD -m 'drop file')"
)
git status --porcelain > "$t/before"
"$NVIM_BIN" --headless -u NONE -i NONE -n '目标 file.txt' -c 'lua dofile(vim.env.GR_PLUGIN.."/tests/focus.lua")'
git status --porcelain > "$t/after"
cmp "$t/before" "$t/after"
test "$(git branch --show-current)" = main
export NVIM_BIN
sh "$GR_PLUGIN/tests/forward.sh" "$t"
echo "PASS  $t"
