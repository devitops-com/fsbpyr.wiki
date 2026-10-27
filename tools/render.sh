#!/bin/sh
# Regenerate the wiki's diagrams. Run from the wiki checkout:
#   tools/render.sh SRC_TREE
# SRC_TREE is an extracted fsbpyr release (git archive vX.Y.Z | tar -x -C DIR), whose
# src/fsbpyr gives the import graphs. Needs python3, dot (Graphviz) and rsvg-convert.
set -e
src=${1:?usage: tools/render.sh SRC_TREE}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
python3 -I tools/modgraph.py "$src/src" "$work/modgraph.json"
python3 -I tools/importgraphs.py "$work/modgraph.json" diagrams
for dot_file in diagrams/*.dot; do
    name=$(basename "$dot_file" .dot)
    dot -Tsvg "$dot_file" -o "images/$name.svg"
    rsvg-convert "images/$name.svg" > /dev/null
done
python3 -I tools/lint.py . "$src"
