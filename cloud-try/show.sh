#!/bin/bash
# Prints the pictures of a folder as text, to be read from the log. $2: longest side
for f in "$1"/*; do
  [ -e "$f" ] || continue
  n=$(basename "${f%.*}")
  sips -Z ${2:-1100} -s format jpeg -s formatOptions 60 "$f" --out "/tmp/$n.jpg" >/dev/null 2>&1
  echo "PICTURE-BEGIN $n.jpg"
  base64 -i "/tmp/$n.jpg" | fold -w 3000
  echo "PICTURE-END"
done
