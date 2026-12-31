#!/bin/sh
# Separate DAG with enough past changes to cross the first history page.
set -eu
export GR_REPO="$1/forward"
mkdir "$GR_REPO"
git init -q -b main "$GR_REPO"
cd "$GR_REPO"
git config core.hooksPath /dev/null
git config commit.gpgSign false
{
  for i in $(awk 'BEGIN {for (i=1;i<=201;i++) print i}'); do
    printf 'commit refs/heads/main\ncommitter Reader <reader@example.invalid> %d +0000\ndata 4\nbase\nM 100644 inline before.c\ndata %d\n%s\n\n' "$((1000000000+i))" "${#i}" "$i"
  done
} | git fast-import --quiet
printf 'header\ntimeout = 200\nfooter\n' > before.c
git add before.c
git commit -qam 'C timeout original'
git tag C
git switch -qc feature
git mv before.c 'new name.c'
git commit -qm 'D rename'
printf 'header\ntimeout = 500\nfooter\n' > 'new name.c'
git commit -qam 'E timeout change'
git switch -q main
printf 'independent\n' > other
git add other
git commit -qm 'F independent'
git merge --no-ff -qm 'G merge' feature
printf 'header\nfooter\n' > 'new name.c'
git commit -qam 'H remove line'
# A separate merge where the resolution differs from the feature version.
git switch -qc resolution main~2
git merge -q --no-commit --no-ff feature
printf 'header\ntimeout = 800\nfooter\n' > 'new name.c'
git commit -qam 'merge adjustment'
git switch -q main
"$NVIM_BIN" --headless -u NONE -i NONE -n 'new name.c' -c 'lua dofile(vim.env.GR_PLUGIN.."/tests/forward.lua")'
test -z "$(git status --porcelain)"
