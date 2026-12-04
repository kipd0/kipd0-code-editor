#!/bin/bash
set -euo pipefail
driver=$1
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
cd "$temp"
git init -q --bare --initial-branch=main origin.git
remote=${TEST_REMOTE:-file://$temp/origin.git}
a="$temp/one"
b="$temp/two"
mkdir "$a"
A() { "$driver" "$a" "$@"; }
B() { "$driver" "$b" "$@"; }
reject() { if "$@"; then echo "Expected rejection of $2" >&2; exit 1; fi; }
A init
test -z "$(A history)"
echo ignored > "$a/.gitignore"
touch "$a/ignored"
printf 'hello 🌍\n' > "$a/[file].txt"
A status | grep -F '2 [file].txt'
if A status | grep -q ' ignored'; then exit 1; fi
A diff '[file].txt' | grep -F 'hello 🌍'
A stage '[file].txt'
A cached '[file].txt' | grep -F 'hello 🌍'
A unstage '[file].txt'
reject A commit empty
A stage '[file].txt'
A stage .gitignore
A commit first
first=$(git -C "$a" rev-parse HEAD)
test "$(A history)" = "$(git -C "$a" log --format='%H%x09%an%x09%at%x09%B')"
A create topic
A switch topic
A branches | grep -Fx '1 topic'
echo topic >> "$a/[file].txt"
reject A switch main
A stage '[file].txt'
A commit topic
touch "$a/.git/HEAD.lock"
reject A switch main
test "$(git -C "$a" branch --show-current)" = topic
test -z "$(A status)"
rm "$a/.git/HEAD.lock"
A switch main
test "$(cat "$a/[file].txt")" = 'hello 🌍'
test "$(A history topic)" = "$(git -C "$a" log topic --format='%H%x09%an%x09%at%x09%B')"
test "$(git -C "$a" branch --show-current)" = main
test -z "$(A status)"
reject A history nonexistent
reject A history '' 41
A origin "$remote"
A push "$remote"
B clone "$remote"
test "$(B history)" = "$(A history)"
echo second >> "$b/[file].txt"
B stage '[file].txt'
B commit $'second 🌍\n\nWith a body'
second=$(git -C "$b" rev-parse HEAD)
test "$(B history '' 1 | tail -n 1)" = more
test "$(B history '' 1 "$second" 1)" = "$(A history)"
B push "$remote"
touch "$a/untracked"
printf 'local staged content\n' > "$a/[file].txt"
A stage '[file].txt'
printf 'newer unstaged content\n' > "$a/[file].txt"
local_status=$(A status)
cached=$(A cached '[file].txt')
A fetch "$remote"
test "$(A status)" = "$local_status"
test "$(A cached '[file].txt')" = "$cached"
test "$(git -C "$a" rev-parse HEAD)" = "$first"
test "$(cat "$a/[file].txt")" = 'newer unstaged content'
test -f "$a/untracked"
test "$(A tracking)" = '0 origin/main'
test "$(A tracking-history origin/main)" = "$(B history)"
git -C "$a" symbolic-ref refs/remotes/origin/main refs/heads/main
reject A fetch "$remote"
test "$(git -C "$a" rev-parse HEAD)" = "$first"
git -C "$a" update-ref --no-deref -d refs/remotes/origin/main
A unstage '[file].txt'
git -C "$a" restore '[file].txt'
reject A pull "$remote"
test -f "$a/untracked"
rm "$a/untracked"
A pull "$remote"
cmp "$a/[file].txt" "$b/[file].txt"
test -z "$(A status)"
echo third >> "$b/[file].txt"
B stage '[file].txt'
B commit third
test "$(B history '' 1 "$second" 1 | cut -f1)" = "$first"
test "$(B history | head -n 1 | cut -f1)" = "$(git -C "$b" rev-parse HEAD)"
B push "$remote"
rm "$a/[file].txt"
A stage '[file].txt'
A unstage '[file].txt'
git -C "$a" diff --cached --quiet
A stage '[file].txt'
A commit deletion
reject A push "$remote"
before=$(git -C "$a" rev-parse HEAD)
reject A pull "$remote"
test "$before" = "$(git -C "$a" rev-parse HEAD)"
test ! -e "$a/[file].txt"
if [[ -z "${TEST_REMOTE:-}" ]]; then
    git --git-dir=origin.git update-ref -d refs/heads/main
    reject A pull "$remote"
    test "$before" = "$(git -C "$a" rev-parse HEAD)"
fi
reject A origin 'https://user:private@example.invalid/r'
reject A origin 'ssh://example.invalid/r'
if [[ -n "${TEST_PASSWORD:-}" ]]; then
    if grep -RFq "$TEST_PASSWORD" "$a/.git" "$b/.git"; then exit 1; fi
fi
echo 'Git integration checks passed'
