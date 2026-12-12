#!/usr/bin/bash

find src -mindepth 1 -type d \
  -not -path '*/.*' \
  -not -name media \
  -exec sh -c '
    for dir do
      [ ! -f "$dir/index.md" ] && touch "$dir/index.md" && echo "Created $dir/index.md"
    done
  ' sh {} +
