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
A origin "$remote"
A push "$remote"
B clone "$remote"
echo second >> "$b/[file].txt"
B stage '[file].txt'
B commit second
B push "$remote"
touch "$a/untracked"
reject A pull "$remote"
test -f "$a/untracked"
rm "$a/untracked"
A pull "$remote"
cmp "$a/[file].txt" "$b/[file].txt"
test -z "$(A status)"
echo third >> "$b/[file].txt"
B stage '[file].txt'
B commit third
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
