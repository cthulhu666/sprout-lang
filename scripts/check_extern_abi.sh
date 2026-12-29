#!/usr/bin/env bash
# Every `declare` in Sprout-emitted IR must agree with clang's view of the same C symbol:
# parameter count and types, the result type, and the sign/zero extension of a narrow
# parameter or result. The registers often agree when the types do not, so a mismatch passes every
# test. docs/extern-c-abi-v0.md §4.5, docs/gates.md §Extern ABI.
#
# usage: check_extern_abi.sh <emitted.ll> [--c FILE.c]... [--header FILE.h]...
#                            [--cflags "FLAGS"] [--require NAMES.txt] [--struct] [--verbose]
#
# C side, per name the IR declares: a `define` from a --c file (compiled `clang -O0 -S
# -emit-llvm`, host target), else the `declare` clang emits for the name when a --header
# declares it. A name with neither is skipped and counted. --require names a file of symbols
# (one per line) that must end up checked, so a dropped --c file fails instead of skipping.
#
# Rules: parameter count equal; parameter and result types equal, `ptr` being `i64`, and Sprout
# `i8` matching clang `i1` (C `_Bool`; as a parameter it needs zeroext). On an `i8` or `i16`
# parameter where clang writes signext/zeroext, the Sprout declare writes the same. A clang
# parameter with byval, sret, inalloca, preallocated, byref or dead_on_return is an aggregate
# through a hidden pointer: always a mismatch. A Sprout declare writes no result attribute, so
# the result's sign is read from the call sites in the IR: where clang writes signext/zeroext on
# an i1/i8/i16 result, each call of the name must be extended by sext/zext to match, and an
# unextended call fails. No clang result attribute (aarch64-linux omits it) or no call site:
# nothing to compare.
#
# --struct is the struct-by-value mode (docs/c-structs-v0.md §4.8): the C side is compiled for the
# target in --cflags, and each parameter and the result are compared as the same ABI argument rather
# than as the same text. Both sides' types are resolved (`%struct.F12` to its literal body) and
# nested struct braces flattened, `ptr` is read as `i64` inside a type, `byval` and `sret` compare
# their pointee's size and `align` (not its spelling), an indirect parameter (`ptr align N` here,
# `ptr dead_on_return` in clang, with or without `align`) only as "indirect", and `alignstack(n)` is
# compared. The `align` of an indirect parameter is not compared: it is an optimiser fact about the
# pointee, which clang 22 omits and clang 23 writes, not part of how the argument is passed. A plain
# pointer parameter is `i64` on this side and a bare `ptr` in clang. The `_Bool` rule and the
# call-site extension rule are not part of it. Without the flag nothing above changes.
#
# --callbacks is the callee side of a struct `c_callback` (docs/c-callbacks-v0.md §7.2) and of a closure slot
# (docs/c-closures-v0.md §7), and implies --struct. What the Sprout side lists is not the `declare`s but the
# C thunks: each internal `define ... @<module>.<name>$cb(` (a slot's is `@"<module>.<name>$cl"(`) is read as
# the C function `<name>`, and compared with the `define`
# clang writes for that name. A thunk is a definition, so its parameters carry no `signext` or `zeroext`
# by design (docs/extern-c-abi-v0.md §3.2) while clang's do: neither is compared. A result is compared
# one way: where clang writes `signext` or `zeroext`, the thunk must write the same; where clang
# writes none, an extension the thunk adds is harmless. `--require` should list every thunk.
set -euo pipefail

usage() {
  echo "usage: $0 <emitted.ll> [--c FILE.c]... [--header FILE.h]... [--cflags \"FLAGS\"] [--require NAMES.txt] [--struct] [--callbacks] [--verbose]" >&2
  exit 2
}

LL="" cfiles=() headers=() cflags="" require="" verbose=0 struct_mode=0 thunk_mode=0
while (($#)); do
  case "$1" in
    --c) (($# >= 2)) || usage; cfiles+=("$2"); shift 2 ;;
    --header) (($# >= 2)) || usage; headers+=("$2"); shift 2 ;;
    --cflags) (($# >= 2)) || usage; cflags="$2"; shift 2 ;;
    --require) (($# >= 2)) || usage; require="$2"; shift 2 ;;
    --struct) struct_mode=1; shift ;;
    --callbacks) struct_mode=1; thunk_mode=1; shift ;;
    --verbose) verbose=1; shift ;;
    -*) usage ;;
    *) [[ -z "$LL" ]] || usage; LL="$1"; shift ;;
  esac
done
[[ -n "$LL" ]] || usage
[[ -f "$LL" ]] || { echo "check-extern-abi: missing $LL" >&2; exit 2; }

CLANG="${CLANG:-clang}"
read -r -a CFLAGS <<< "$cflags"
TMPD="$(mktemp -d "${TMPDIR:-/tmp}/sprout_externabi_XXXXXX")"
trap 'rm -rf "$TMPD"' EXIT

# One line per function: name<TAB>kind<TAB>result<TAB>param;param… (`type` or `type:ATTR`, ATTR the
# first of signext, zeroext or a hidden-pointer attribute: byval, sret, inalloca, preallocated,
# byref, dead_on_return). The result carries signext/zeroext the same way.
# Attribute lists are read with balanced parentheses: `range(i32 0, 2)`, `sret(%S)`.
# `kind` is declare or define; an internal/private define and a quoted name are dropped.
sigs() {
  ABI_STRUCT=$struct_mode ABI_THUNKS=$thunk_mode perl -e '
    my @ATTR_STOP = qw(void ptr double float half bfloat x86_fp80 fp128);
    sub balanced {   # $_[0] starts at an opening bracket; returns the length through its match
      my ($s) = @_; my $d = 0;
      for my $i (0 .. length($s) - 1) {
        my $c = substr($s, $i, 1);
        $d++ if $c =~ /[(\[{<]/;
        $d-- if $c =~ /[)\]}>]/;
        return $i + 1 if $d == 0;
      }
      return length($s);
    }
    sub split_top {
      my ($s) = @_; my ($d, $cur, @out) = (0, "");
      for my $c (split //, $s) {
        $d++ if $c =~ /[(\[{<]/;
        $d-- if $c =~ /[)\]}>]/;
        if ($c eq "," && $d == 0) { push @out, $cur; $cur = ""; } else { $cur .= $c; }
      }
      push @out, $cur if $cur =~ /\S/ || @out;
      return @out;
    }
    # Drops leading attribute words (and their "(…)" / number arguments); returns (rest, words).
    sub strip_attrs {
      my ($s) = @_; my @w;
      while ($s =~ /^\s*([a-z_][a-z_0-9]*)/ && $1 !~ /^(?:@{[join "|", @ATTR_STOP]}|i\d+)$/) {
        my $word = $1; push @w, $word;
        $s =~ s/^\s*\Q$word\E//;
        if ($s =~ /^\(/) { $s = substr($s, balanced($s)); }
        elsif ($word eq "align") { $s =~ s/^\s*\d+//; }
      }
      $s =~ s/^\s+|\s+$//g;
      return ($s, @w);
    }
    # --- struct mode (ABI_STRUCT=1): a parameter or result as the ABI argument it is ---
    my %TD;   # `%struct.X = type { ... }`
    sub load_types {
      my ($file) = @_; open(my $fh, "<", $file) or die "cannot read $file"; local $/; my $txt = <$fh>; close $fh;
      while ($txt =~ /^(%[\w.\$-]+)\s*=\s*type\s+(.*)$/mg) { $TD{$1} = $2; }
    }
    # A type as a tree: a leaf string, ["struct", child...], ["array", n, child] or ["vec", n, elem].
    sub parse_ty {
      my ($s) = @_; $s =~ s/^\s+//;
      if ($s =~ /^\{/) {
        my $n = balanced($s); my $inner = substr($s, 1, $n - 2);
        return (["struct", map { (parse_ty($_))[0] } grep { /\S/ } split_top($inner)], substr($s, $n));
      }
      if ($s =~ /^\[/) {
        my $n = balanced($s); my ($cnt, $el) = substr($s, 1, $n - 2) =~ /^\s*(\d+)\s*x\s*(.*)$/s;
        return (["array", $cnt, (parse_ty($el))[0]], substr($s, $n));
      }
      if ($s =~ /^<\s*(\d+)\s*x\s*(\w+)\s*>/) { return (["vec", $1, $2], substr($s, length($&))); }
      if ($s =~ /^(%[\w.\$-]+)/) {
        my $name = $1; die "unresolved type $name\n" unless exists $TD{$name};
        return ((parse_ty($TD{$name}))[0], substr($s, length($name)));
      }
      if ($s =~ /^(i\d+|float|double|half|ptr|void)/) { return ($1, substr($s, length($1))); }
      die "unreadable type: $s\n";
    }
    sub ty { return (parse_ty($_[0]))[0]; }
    # Leaves of a struct with nested structs flattened.
    sub leaves { my ($t) = @_; return map { ref($_) && $_->[0] eq "struct" ? leaves($_) : ($_) } @$t[1 .. $#$t]; }
    sub render {
      my ($t) = @_;
      return ($t eq "ptr" ? "i64" : $t) unless ref $t;
      return "<$t->[1] x $t->[2]>" if $t->[0] eq "vec";
      return "[$t->[1] x " . render($t->[2]) . "]" if $t->[0] eq "array";
      return "{ " . join(", ", map { render($_) } leaves($t)) . " }";
    }
    sub size_align {   # natural layout, the 64-bit data layouts of all six triples
      my ($t) = @_;
      if (!ref $t) {
        return (8, 8) if $t eq "ptr" || $t eq "double" || $t eq "i64";
        return (4, 4) if $t eq "float" || $t eq "i32";
        return (2, 2) if $t eq "i16" || $t eq "half";
        return (1, 1) if $t eq "i8";
        die "no size for $t\n";
      }
      if ($t->[0] eq "vec") { my ($e) = size_align($t->[2]); return ($t->[1] * $e, $t->[1] * $e); }
      if ($t->[0] eq "array") { my ($e, $a) = size_align($t->[2]); return ($t->[1] * $e, $a); }
      my ($off, $al) = (0, 1);
      for my $c (@$t[1 .. $#$t]) {
        my ($cs, $ca) = size_align($c); $off = int(($off + $ca - 1) / $ca) * $ca + $cs; $al = $ca if $ca > $al;
      }
      return (int(($off + $al - 1) / $al) * $al, $al);
    }
    sub attr_arg {    # the "(...)" of an attribute, or undef
      my ($attrs, $name) = @_;
      return undef unless $attrs =~ /\b\Q$name\E\(/;
      my $rest = substr($attrs, index($attrs, "$name(") + length($name));
      my $n = balanced($rest); return substr($rest, 1, $n - 2);
    }
    sub param_desc {
      my ($type, $attrs) = @_;
      my $al = $attrs =~ /\balign\s+(\d+)/ ? $1 : 0;
      for my $k (qw(byval sret)) {
        my $inner = attr_arg($attrs, $k); next unless defined $inner;
        my ($size) = size_align(ty($inner)); return "$k($size,$al)";
      }
      my $t = ty($type);
      if (!ref $t && $t eq "ptr") { return ($al || $attrs =~ /\b(?:dead_on_return|byref)\b/) ? "indirect" : "i64"; }
      my $d = render($t);
      $d .= ":alignstack($1)" if $attrs =~ /\balignstack\((\d+)\)/;
      $d .= ":$1" if !$ENV{ABI_THUNKS} && $d =~ /^i(?:8|16)$/ && $attrs =~ /\b(signext|zeroext)\b/;
      return $d;
    }
    load_types($ARGV[0]) if $ENV{ABI_STRUCT};
    while (<>) {
      chomp;
      next unless /^(declare|define)\s+(.*)$/;
      my ($kind, $rest) = ($1, $2);
      # A quoted name is not a C symbol, except the quoted `<module>.<name>$cl` of the thunk of a closure slot.
      my ($prefix, $name, $quotes);
      if ($rest =~ /^(.*?)\@([\w.\$-]+)\(/) { ($prefix, $name, $quotes) = ($1, $2, 0); }
      elsif ($ENV{ABI_THUNKS} && $rest =~ /^(.*?)\@"([\w.-]+\$cl)"\(/) { ($prefix, $name, $quotes) = ($1, $2, 2); }
      else { next; }
      my $open = index($rest, "(", length($prefix) + 1 + $quotes + length($name));
      my $plist = substr($rest, $open, balanced(substr($rest, $open)));
      $plist = substr($plist, 1, length($plist) - 2);
      my ($ret, @words) = strip_attrs($prefix);
      # Callback mode: an internal define `<module>.<name>$cb` is the thunk of C function `<name>`.
      if ($ENV{ABI_THUNKS} && $kind eq "define" && (grep { $_ eq "internal" } @words) && $name =~ /^(?:[\w.\$-]*\.)?(\w+)\$c[bl]$/) {
        ($name, $kind) = ($1, "thunk");
      }
      next if $kind eq "define" && grep { /^(?:internal|private)$/ } @words;
      $ret =~ s/\s+//g unless $ENV{ABI_STRUCT};
      my ($rext) = grep { /^(?:signext|zeroext)$/ } @words;
      $ret .= ":$rext" if defined $rext && !$ENV{ABI_STRUCT};
      $ret = render(ty($ret)) if $ENV{ABI_STRUCT};
      $ret .= ":$rext" if $ENV{ABI_THUNKS} && defined $rext && $ret =~ /^i(?:8|16|32)$/;
      my @p;
      for my $raw (split_top($plist)) {
        $raw =~ s/^\s+|\s+$//g;
        next if $raw eq "";
        my ($type, $attrs);
        if ($raw eq "...") { ($type, $attrs) = ("...", ""); }
        elsif ($raw =~ /^[\{\[<]/) { my $n = balanced($raw); ($type, $attrs) = (substr($raw, 0, $n), substr($raw, $n)); }
        else { ($type, $attrs) = $raw =~ /^(\S+)(.*)$/; }
        $type =~ s/\s+//g;
        if ($ENV{ABI_STRUCT}) { push @p, param_desc($type, $attrs); next; }
        my $ext = $attrs =~ /\b(signext|zeroext|byval|sret|inalloca|preallocated|byref|dead_on_return)\b/ ? ":$1" : "";
        push @p, "$type$ext";
      }
      print join("\t", $name, $kind, $ret, join(";", @p)), "\n";
    }
  ' "$@"
}

sprout_kind=declare
((thunk_mode)) && sprout_kind=thunk
sigs "$LL" | awk -F'\t' -v kind="$sprout_kind" '$2 == kind && $1 !~ /^llvm\./' | sort -u -t$'\t' -k1,1 > "$TMPD/sprout.sig"
cut -f1 "$TMPD/sprout.sig" > "$TMPD/sprout.names"

# C definitions. A name defined twice keeps the first.
: > "$TMPD/defs.raw"
i=0
for src in ${cfiles[@]+"${cfiles[@]}"}; do
  i=$((i + 1))
  if ! "$CLANG" -O0 -S -emit-llvm ${CFLAGS[@]+"${CFLAGS[@]}"} "$src" -o "$TMPD/c$i.ll" 2> "$TMPD/cc.err"; then
    echo "check-extern-abi: clang failed on $src" >&2
    cat "$TMPD/cc.err" >&2
    exit 1
  fi
  sigs "$TMPD/c$i.ll" | awk -F'\t' -v src="$(basename "$src")" '$2 == "define" { print $0 "\t" src }' >> "$TMPD/defs.raw"
done
sort -u -s -t$'\t' -k1,1 "$TMPD/defs.raw" > "$TMPD/c.sig"
comm -23 "$TMPD/sprout.names" <(cut -f1 "$TMPD/c.sig" | sort -u) > "$TMPD/needed.names"

# Header declarations for the names no --c file defines. A name the headers do not declare is an
# "undeclared identifier" error; drop each such name and compile again.
if ((${#headers[@]})) && [[ -s "$TMPD/needed.names" ]]; then
  for _ in 1 2 3; do
    [[ -s "$TMPD/needed.names" ]] || break
    {
      for h in "${headers[@]}"; do echo "#include \"$(cd "$(dirname "$h")" && pwd)/$(basename "$h")\""; done
      echo "void *sprout_extern_abi_refs[] = {"
      while IFS= read -r n; do echo "  (void *)&($n),"; done < "$TMPD/needed.names"
      echo "};"
    } > "$TMPD/refs.c"
    if "$CLANG" -O0 -S -emit-llvm -ferror-limit=0 ${CFLAGS[@]+"${CFLAGS[@]}"} -x c "$TMPD/refs.c" -o "$TMPD/refs.ll" 2> "$TMPD/cc.err"; then
      sigs "$TMPD/refs.ll" | awk -F'\t' '$2 == "declare" { print $0 "\theader" }' | sort -u -s -t$'\t' -k1,1 > "$TMPD/h.sig"
      break
    fi
    perl -ne 'print "$1\n" if /use of undeclared identifier \x27(\w+)\x27/' "$TMPD/cc.err" | sort -u > "$TMPD/undeclared.names"
    if [[ ! -s "$TMPD/undeclared.names" ]]; then
      echo "check-extern-abi: clang failed on the header probe" >&2
      cat "$TMPD/cc.err" >&2
      exit 1
    fi
    comm -23 "$TMPD/needed.names" "$TMPD/undeclared.names" > "$TMPD/needed.next"
    mv "$TMPD/needed.next" "$TMPD/needed.names"
  done
  if [[ ! -f "$TMPD/h.sig" ]] && [[ -s "$TMPD/needed.names" ]]; then
    echo "check-extern-abi: header probe did not compile after dropping undeclared names" >&2
    cat "$TMPD/cc.err" >&2
    exit 1
  fi
fi
[[ -f "$TMPD/h.sig" ]] || : > "$TMPD/h.sig"

# Compare. Writes the checked names to $TMPD/checked.names and the summary to stdout.
ABI_STRUCT=$struct_mode ABI_THUNKS=$thunk_mode SPROUT_ABI_VERBOSE=$verbose perl -e '
  my ($dir, $ll) = @ARGV; my $struct = $ENV{ABI_STRUCT};
  sub load { my ($f, $h) = @_; open(my $fh, "<", $f) or die; while (<$fh>) { chomp; my @f = split /\t/, $_, -1; $h->{$f[0]} //= \@f; } }
  my (%s, %c, %h); load("$dir/sprout.sig", \%s); load("$dir/c.sig", \%c); load("$dir/h.sig", \%h);
  sub norm { my $t = shift; $t =~ s/:.*//; $t = "i64" if $t eq "ptr"; return $t; }
  sub ext  { my $t = shift; return $t =~ /:(\w+)/ ? $1 : ""; }
  sub show { my ($r, $p) = @_; $r =~ s/:/ /g; my $x = $p; $x =~ s/;/, /g; $x =~ s/:/ /g; return "$r($x)"; }
  # Per name, how each Sprout call site extends an i8/i16 result: sext, zext or none.
  my %ext_seen;
  {
    open(my $lf, "<", $ll) or die; local $/; my $txt = <$lf>; close $lf;
    for my $body (split /^define\b/m, $txt) {
      my %v;
      while ($body =~ /^\s*(%[\w.\$-]+)\s*=\s*(?:(?:tail|musttail|notail)\s+)?call\s+[^\@\n(]*?\bi(?:8|16)\s+\@([\w.\$-]+)\(/mg) { $v{$1} = $2; }
      for my $var (keys %v) {
        my $k = "none";
        $k = $1 if $body =~ /^\s*%[\w.\$-]+\s*=\s*([sz]ext)\s+i(?:8|16)\s+\Q$var\E\s+to\b/m;
        $ext_seen{$v{$var}}{$k} = 1;
      }
    }
  }
  my ($checked, $skipped, $from_h, $bad) = (0, 0, 0, 0);
  open(my $ck, ">", "$dir/checked.names") or die;
  for my $name (sort keys %s) {
    my ($via, $f) = exists $c{$name} ? ($c{$name}[4], $c{$name}) : exists $h{$name} ? ("header", $h{$name}) : (undef, undef);
    if (!defined $f) { $skipped++; print { *STDERR } "skipped: $name\n" if $ENV{SPROUT_ABI_VERBOSE}; next; }
    $checked++; $from_h++ if $via eq "header"; print $ck "$name\n";
    my ($sr, $sp) = ($s{$name}[2], $s{$name}[3]);
    my ($cr, $cp) = ($f->[2], $f->[3]);
    my @sp = split /;/, $sp; my @cp = split /;/, $cp;
    my $why = "";
    if ($struct) {    # the same ABI argument, not the same text (see the header)
      if (@sp != @cp) { $why = "parameter count " . scalar(@sp) . " vs " . scalar(@cp); }
      else { for my $i (0 .. $#sp) { if ($sp[$i] ne $cp[$i]) { $why = "parameter " . ($i + 1) . ": $sp[$i] vs $cp[$i]"; last; } } }
      if ($why eq "" && $ENV{ABI_THUNKS}) {    # one way: an extension clang writes, the thunk must write
        my ($sb, $se) = split /:/, $sr, 2; my ($cbase, $ce) = split /:/, $cr, 2;
        $why = "result: $sr vs $cr" if $sb ne $cbase || (defined $ce && $ce ne "" && ($se // "") ne $ce);
      }
      elsif ($why eq "" && $sr ne $cr) { $why = "result: $sr vs $cr"; }
    }
    unless ($struct) {
    for my $i (0 .. $#cp) {    # a hidden pointer carries an aggregate no Sprout type matches
      my $h = ext($cp[$i]);
      next unless $h =~ /^(?:byval|sret|inalloca|preallocated|byref|dead_on_return)$/;
      $why = $h eq "sret" ? "C returns an aggregate through a hidden pointer (sret)"
        : "parameter " . ($i + 1) . ": C passes an aggregate through a hidden pointer ($h), which no Sprout type matches";
      last;
    }
    if ($why ne "") { }
    elsif (@sp != @cp) { $why = "parameter count " . scalar(@sp) . " vs " . scalar(@cp); }
    else {
      for my $i (0 .. $#sp) {
        if (norm($sp[$i]) eq "i8" && norm($cp[$i]) eq "i1") {    # a C _Bool takes a zero-extended byte
          next if ext($sp[$i]) eq "zeroext";
          $why = "parameter " . ($i + 1) . ": a C _Bool parameter needs i8 zeroext"; last;
        }
        if (norm($sp[$i]) ne norm($cp[$i])) { $why = "parameter " . ($i + 1) . ": " . norm($sp[$i]) . " vs " . norm($cp[$i]); last; }
        my $e = ext($cp[$i]);
        if ($e ne "" && norm($cp[$i]) =~ /^i(?:8|16)$/ && ext($sp[$i]) ne $e) {
          $why = "parameter " . ($i + 1) . ": clang writes " . norm($cp[$i]) . " $e, the Sprout declare " . (ext($sp[$i]) eq "" ? "writes none" : "writes " . ext($sp[$i])); last;
        }
      }
    }
    if ($why eq "") {
      my ($a, $b) = (norm($sr), norm($cr));
      $why = "result: $a vs $b" unless $a eq $b || ($a eq "i8" && $b eq "i1");
    }
    if ($why eq "" && ext($cr) ne "" && norm($cr) =~ /^i(?:1|8|16)$/ && $ext_seen{$name}) {
      my $want = ext($cr) eq "signext" ? "sext" : "zext";
      for my $k (sort keys %{ $ext_seen{$name} }) {
        next if $k eq $want;
        $why = "result: clang writes " . norm($cr) . " " . ext($cr) . ", the Sprout call "
          . ($k eq "none" ? "result is not extended" : "extends with $k");
        last;
      }
    }
    }
    if ($why ne "") {
      $bad++;
      print STDERR "check-extern-abi: \@$name: sprout ", show($sr, $sp), " vs clang ", show($cr, $cp), " [$via]: $why\n";
    }
  }
  close $ck;
  print "$checked $skipped $from_h $bad\n";
' "$TMPD" "$LL" > "$TMPD/summary"
read -r checked skipped from_h bad < "$TMPD/summary"

failed=0
if [[ -n "$require" ]]; then
  sed -E 's/#.*$//; s/^[[:space:]]+|[[:space:]]+$//g' "$require" | grep -v '^$' | sort -u > "$TMPD/required.names" || true
  sort -u "$TMPD/checked.names" > "$TMPD/checked.sorted"
  comm -23 "$TMPD/required.names" "$TMPD/checked.sorted" > "$TMPD/unchecked.names"
  while IFS= read -r n; do
    if grep -qxF -- "$n" "$TMPD/sprout.names"; then why="no --c file defines it and no --header declares it"
    else why="$LL does not declare it"; fi
    echo "check-extern-abi: @$n is required but was not checked: $why" >&2
    failed=$((failed + 1))
  done < "$TMPD/unchecked.names"
fi

if ((checked == 0)); then
  echo "check-extern-abi: no symbol was checked — no declare in $LL has a C counterpart" >&2
  exit 1
fi
if ((bad > 0 || failed > 0)); then
  echo "check-extern-abi: $bad mismatch(es), $failed required symbol(s) unchecked (checked $checked, skipped $skipped)" >&2
  exit 1
fi
echo "check-extern-abi: checked $checked ($from_h from headers), skipped $skipped"
