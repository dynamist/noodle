#!/bin/bash
# Collect the Odoo modules of several directories into one, as the build
# context of the image and the source of `make upgrade`
#
#   stage-addons.sh DEST SOURCE...
#
# A module is a directory with a __manifest__.py directly under a SOURCE.

set -euo pipefail

dest=${1:?usage: $0 DEST SOURCE...}
shift

rm -rf "$dest"
mkdir -p "$dest"

for source in "$@"; do
  if [ ! -d "$source" ]; then
    echo "Error: addons directory ${source} not found" >&2
    exit 1
  fi
  found=0
  for manifest in "$source"/*/__manifest__.py; do
    [ -e "$manifest" ] || continue
    found=1
    module=$(basename "$(dirname "$manifest")")
    if [ -e "${dest}/${module}" ]; then
      echo "Error: module ${module} is in more than one addons directory" >&2
      exit 1
    fi
    tar -C "$source" --exclude=__pycache__ -cf - "$module" | tar -C "$dest" -xf -
  done
  if [ "$found" = 0 ]; then
    echo "Error: no Odoo modules in ${source}" >&2
    exit 1
  fi
done
