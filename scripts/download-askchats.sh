#!/bin/bash
# Download only. No installation, settings changes or access to WhatsApp.
set -euo pipefail
version=0.2.1
base="https://github.com/mansoub-team/SlemShadyWA/releases/download/v$version"
file="AskChats-$version.dmg"
folder="$(mktemp -d "$HOME/Downloads/AskChats-$version.XXXXXX")"
cd "$folder"
echo "Downloading AskChats $version to $folder"
fetch=(curl --proto '=https' --proto-redir '=https' -fsSL --connect-timeout 20)
"${fetch[@]}" "$base/$file.sha256" -o "$file.sha256"
expected="$(awk 'NR==1 {print $1}' "$file.sha256")"
[[ "$expected" =~ ^[0-9a-f]{64}$ ]] || { echo "Invalid checksum file." >&2; exit 1; }
size="$("${fetch[@]}" -I "$base/$file" | awk 'tolower($1)=="content-length:" {n=$2+0} END {print n+0}' || true)"
"${fetch[@]}" "$base/$file" | /usr/bin/perl -e '
  use strict;
  $|=1;
  my ($size,$path)=@ARGV;
  open my $out, ">:raw", $path or die $!;
  my ($bytes,$next)=(0,10);
  while (1) {
    my $n=read(STDIN,my $buf,65536);
    die $! unless defined $n;
    last unless $n;
    print {$out} $buf or die $!;
    $bytes+=$n;
    if ($size>0) {
      while ($next<100 && $bytes*100 >= $size*$next) {
        print "Downloading $next%\n";
        $next+=10;
      }
    } elsif ($bytes>=($next/10)*1048576) {
      printf "Downloaded %.1f MB\n",$bytes/1048576;
      $next+=10;
    }
  }
  close $out or die $!;
' "${size:-0}" "$file.part"
echo "Transfer finished. Verifying SHA-256..."
actual="$(shasum -a 256 "$file.part" | awk '{print $1}')"
[[ "$actual" == "$expected" ]] || { echo "Checksum mismatch. Do not install." >&2; exit 1; }
mv "$file.part" "$file"
echo "Download 100% complete and verified. $folder/$file"
