#!/usr/bin/env bash
# Fails if an iPhone screen calls an operation that changes the library.
set -euo pipefail
cd "$(dirname "$0")/.."

files=$(find App/iPhone -name '*.swift' | sort)
if [[ -z $files ]]; then
  echo "No Swift files in App/iPhone" >&2
  exit 1
fi

# Everyday names such as `move` count only on the model or the store. The other names have no innocent use.
# shortcut: a renamed model (`let vault = model`) hides the everyday names, so upgrade to a compiler check if that appears.
tr '\n' '\0' <<<"$files" | xargs -0 perl -0777 -ne '
  while (/(?:\b(?:model|store|VaultModel|CloudStore)\s*[?!]?\s*\.\s*(?:add|rename|move|restore|export)|\.\s*(?:addPicked|addFolder|addFile|moveToTrash|deleteForever|imports))\b/g) {
    my ($call, $line) = ($&, 1 + (substr($_, 0, $+[0]) =~ tr/\n//));
    $call =~ s/\s+//g;
    print "$ARGV:$line: $call changes the library, and the iPhone app only browses and plays\n";
    $found = 1;
  }
  END { $? ||= $found }
'
