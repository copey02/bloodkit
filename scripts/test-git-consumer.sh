#!/bin/bash
# Check the package boundary without a remote, an installed app or an open window.
# Usage: ./scripts/test-git-consumer.sh [Blood version]
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
version="${1:-$("$root/scripts/workspace-toolchain.sh")}"
if [[ $# -gt 1 || ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Usage: $0 [Blood version]" >&2
    exit 2
fi
tmp="$(mktemp -d /tmp/bk_consumer.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
export BLOOD_TOOLCHAIN="$version" BLOOD_CACHE_DIR="$tmp/cache" GIT_ALLOW_PROTOCOL=file

# Include the working copy so the check also exercises uncommitted fixes.
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
mkdir -p sdk client/app
rsync -a --exclude='.git' --exclude='.blood/' --exclude='.DS_Store' --exclude='.env*' "$root/bloodkit/" sdk/bloodkit/
git -C sdk -c init.defaultBranch=fixture init -q
# Include the shipped metallibs even on machines with a global build-output ignore.
git -C sdk -c core.excludesFile=/dev/null add bloodkit
git -C sdk -c user.name=copey02 -c user.email=copey02@users.noreply.github.com -c commit.gpgsign=false \
    commit -q -m "Snapshot BloodKit for the local consumer test"
rev="$(git -C sdk rev-parse HEAD)"

cd client
printf 'Workspace { members: ["app"], toolchain: "%s" }\n' "$version" > workspace.blood
cat > app/package.blood <<EOF
Package {
    name: "probe"
    entry: "probe.main"
    deps: [Dep { name: "bloodkit", source: .Git { url: "file://$tmp/sdk", rev: "$rev", path: "bloodkit" }, allow_ffi: true }]
}
EOF
cp "$root/scripts/git-consumer/main.blood" app/
compiler="$(blood --version)"
echo "$compiler"
[[ "$compiler" == "blood $version "* ]]
blood pkg lock
# The checker visits all four grid definitions. The build also compiles the
# native sources with the Git dependency restrictions and links IOSurface.
blood check --all-errors
blood build probe.main -o ./consumer
./consumer
echo "PASS  Git consumer on Blood $version, plain and selectable page and destination grids, adaptive pages and collections, emit_once"
