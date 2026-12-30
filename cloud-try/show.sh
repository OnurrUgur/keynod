#!/bin/bash
# Prints the pictures of a folder as text, to be read from the log.
for f in "$1"/*.png; do
  [ -e "$f" ] || continue
  sips -Z ${2:-1400} "$f" >/dev/null 2>&1
  echo "PICTURE-BEGIN $(basename "$f")"
  base64 -i "$f" | fold -w 3000
  echo "PICTURE-END"
done
