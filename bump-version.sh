#!/bin/sh
# Run before committing a change so phones and home-screen apps pick up the new version.
v=$(date +%Y%m%d%H%M)
sed -i.bak -E "s/(name=\"app-version\" content=\")[^\"]+/\1$v/; s/(config\.js\?v=)[0-9]+/\1$v/; s/(db\.js\?v=)[0-9]+/\1$v/" index.html && rm -f index.html.bak
echo "Version set to $v"
