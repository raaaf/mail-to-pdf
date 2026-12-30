#!/usr/bin/env bash
# Fails an app's verification when it re-implements a design-kit component.
#
# Usage: guard.sh <srcdir> <allowlist> [<file>]
#
# Checks every .swift file under <srcdir>, or only <file> (absolute, or relative to <srcdir> or
# else to the working directory; for a hook after each edit; a file outside <srcdir> or not ending in .swift
# exits 0 silently), for:
#   1. a local token file (DesignTokens.swift, DesignTokens+iOS.swift, DesignTokens+macOS.swift, DesignTokens+watchOS.swift)
#   2. a ButtonStyle, ToggleStyle or LabelStyle conformance
#   3. a type named DK + uppercase + lowercase, e.g. DKCard (that namespace belongs to the kit)
#   4. a deprecated typography role used as a role: .dkTypography(.smallLabel) or DKTypography.smallLabel
#      (also .smallText, .bodyStrong)
#   5. Image(systemName:) or systemImage: (Label, Button, ...) outside files whose name contains Intent or
#      Shortcut (App Intents demand a system name; everything else uses DKIcon)
#   6. a .foregroundStyle( chained on .dkTypography( or on one of the next 3 lines while only modifier lines
#      (starting with a dot) lie between: dkTypography sets the colour itself and the later style has no
#      effect, pass tone: instead
#   7. .pickerStyle(.segmented): use DKSegmentedControl (the system tint paints a white label on orange)
#   8. a curve outside the tokens in the first argument of .animation( or withAnimation(: .snappy, .bouncy,
#      .smooth, .spring, .interpolatingSpring, .easeIn, .easeOut, .easeInOut, .linear, .timingCurve or
#      .default (whole words). Use DKMotion.animation(for:reduceMotion:) or .dkAnimation. .interactiveSpring
#      stays allowed for gestures.
#   9. a raw colour: Color(red:/hue:/white:/hex:), Color(.sRGB, .sRGBLinear, .displayP3), the UIColor and
#      NSColor component initialisers, #colorLiteral(, and a named system colour (red ... secondary) as
#      Color.<name> or as the direct first argument of foregroundStyle, foregroundColor, fill, stroke,
#      strokeBorder, background or tint. .clear is allowed.
#  10. a non-zero numeric literal in .padding(, in spacing:, horizontalSpacing:, verticalSpacing:, or in
#      EdgeInsets(
#  11. a non-zero numeric literal in cornerRadius: or .cornerRadius(
#  12. a system font: .font(.system(, Font.system(, or .font(.<text style>)
#
# In rules 10 and 11 a factor (next to * or /), a comparison operand and a number inside a nested call,
# parentheses or square brackets do not count.
#
# Every failure message starts with "<file>:<line>: R<n>" (R1 has no line). H1 is a hint on stderr and never
# fails: more than one .dkSignal or kind: .signal in one file (the limit is one per screen).
#
# Comments and string literals, raw strings included, are ignored; conformances count only in declaration
# position.
#
# <allowlist> lists exempt files, one per line: an exact path relative to <srcdir>, whitespace,
# then a reason. Blank lines and lines whose first character after whitespace is # are ignored. An entry without a reason
# fails, and so do more than 10 entries: an allowlist that grows means the kit is missing a component.
#
# Exit 0 when clean, 1 on any violation, 2 on a usage error.
#
# The script is copied into apps verbatim, so it reads no other kit file at run time.

set -u

MAX_ALLOWLIST=10

# step:points of DesignTokens.Size.spaceN, and points:name of DKSpacing for values that are equal on iOS and
# macOS. scripts/test-guard.sh compares the first with the token files.
SPACING_SCALE="1:4 2:6 3:8 4:10 5:12 6:14 7:16 8:20 9:24 10:32 11:40 12:48 13:56 14:64 15:80 16:96 18:128"
SPACING_NAMES="6:text 8:item 12:dense 12:headingLead 16:block 24:screenPadding 32:section"

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
  echo "usage: guard.sh <srcdir> <allowlist> [<file>]" >&2
  exit 2
fi
srcdir=$1
while [ "${#srcdir}" -gt 1 ] && [ "${srcdir%/}" != "$srcdir" ]; do srcdir=${srcdir%/}; done
allowlist=$2
[ -d "$srcdir" ] || { echo "guard: not a directory: $srcdir" >&2; exit 2; }
[ -f "$allowlist" ] || { echo "guard: allowlist not found: $allowlist" >&2; exit 2; }

single=""
if [ "$#" -eq 3 ]; then
  case "$3" in *.swift) ;; *) exit 0 ;; esac
  case "$3" in /*) candidate=$3 ;; *) candidate=$srcdir/$3; [ -f "$candidate" ] || candidate=./$3 ;; esac
  [ -f "$candidate" ] || exit 0
  root=$(cd "$srcdir" && pwd -P)
  dir=$(cd "$(dirname "$candidate")" && pwd -P)
  case "$dir/" in "${root%/}/"*) ;; *) exit 0 ;; esac
  dir=${dir#"${root%/}"}
  single=$srcdir${dir}/$(basename "$candidate")
fi

failures=0
fail() { echo "guard: $1" >&2; failures=$((failures + 1)); }

allowed=""
entries=0
while IFS= read -r line || [ -n "$line" ]; do
  line=${line#"${line%%[![:space:]]*}"}
  case "$line" in ''|'#'*) continue ;; esac
  path=${line%%[[:space:]]*}
  reason=${line#"$path"}
  reason=${reason#"${reason%%[![:space:]]*}"}
  entries=$((entries + 1))
  [ -n "$reason" ] || fail "allowlist entry has no reason: $path"
  allowed="$allowed
${path#./}"
done < "$allowlist"
[ "$entries" -le "$MAX_ALLOWLIST" ] || fail "allowlist has $entries entries, the limit is $MAX_ALLOWLIST"

is_allowed() { printf '%s\n' "$allowed" | grep -Fxq -- "$1"; }

# analyze <file>: prints "conformance:<line>" and "dk:<line>" for the first hit of each kind, and
# "role:<line>", "symbol:<line>", "picker:<line>", "anim:<line>", "colour:<line>", "rawcolour:<line>",
# "spacing:<line>:<advice>", "radius:<line>", "font:<line>" and "signal:<line>" for every hit ("signal" once per
# occurrence, the others once per line).
# Comments and string literals are blanked first. A conformance counts only after the colon of a
# struct/class/enum/extension/actor declaration (the declaration may continue on the next lines),
# not in generic parameters or where clauses. A DK type is DK + uppercase + lowercase (DKCard),
# so all-caps acronyms such as DKIM pass.
analyze() {
  awk -v scale="$SPACING_SCALE" -v names="$SPACING_NAMES" '
    # intriple holds the delimiter that closes the open multiline string: """ plus the hashes of a raw one.
    function clean(line,   out, i, c, two, three, j, hashes, close_, esc) {
      out = ""
      i = 1
      while (i <= length(line)) {
        c = substr(line, i, 1); two = substr(line, i, 2); three = substr(line, i, 3)
        if (intriple != "") {
          esc = "\\" substr(intriple, 4)
          if (substr(line, i, length(intriple)) == intriple) { i += length(intriple); intriple = "" }
          else if (substr(line, i, length(esc)) == esc) i += length(esc) + 1
          else i++
          continue
        }
        if (inblock) { if (two == "*/") { inblock = 0; i += 2 } else i++; continue }
        if (c == "\"" || c == "#") {
          hashes = ""
          while (substr(line, i + length(hashes), 1) == "#") hashes = hashes "#"
          j = i + length(hashes)
          if (substr(line, j, 1) == "\"") {
            # Three quotes open a multiline string; a raw one only at the end of a line, so #"""# is one quote.
            if (substr(line, j, 3) == "\"\"\"" && (hashes == "" || substr(line, j + 3) ~ /^[[:space:]]*$/)) {
              intriple = "\"\"\"" hashes; i = j + 3; continue
            }
            out = out "\"\""; i = stringEnd(line, j + 1, hashes); continue
          }
        }
        if (two == "//") break
        if (two == "/*") { inblock = 1; i += 2; continue }
        out = out c; i++
      }
      return out
    }
    # Column after the string that opens before column j and closes with a quote plus hashes. Strings nested in
    # its interpolations are skipped with it, so their quotes and parentheses do not end it.
    function stringEnd(line, j, hashes,   close_, esc, depth, ch, inner) {
      close_ = "\"" hashes; esc = "\\" hashes; depth = 0
      while (j <= length(line)) {
        ch = substr(line, j, 1)
        if (depth == 0) {
          if (substr(line, j, length(close_)) == close_) break
          if (substr(line, j, length(esc)) == esc) {
            j += length(esc)
            if (substr(line, j, 1) == "(") depth = 1
          }
        } else if (ch == "\"" || ch == "#") {
          inner = ""
          while (substr(line, j + length(inner), 1) == "#") inner = inner "#"
          if (substr(line, j + length(inner), 1) == "\"") { j = stringEnd(line, j + length(inner) + 1, inner); continue }
        }
        else if (ch == "(") depth++
        else if (ch == ")") depth--
        j++
      }
      return j + length(close_)
    }
    function bounded(text, words) {
      return match(text, "(^|[^A-Za-z0-9_])(" words ")([^A-Za-z0-9_]|$)")
    }
    # Text of the call whose "(" (or argument label) ends before column col on line n: up to the closing
    # parenthesis, and with first also up to the first comma at depth 1, over at most 8 lines joined by "\n".
    function argText(n, col, first,   k, text, depth, i, ch, out) {
      depth = 1; out = ""
      for (k = n; k <= n + 8 && k <= NR; k++) {
        text = (k == n) ? substr(L[k], col) : L[k]
        for (i = 1; i <= length(text); i++) {
          ch = substr(text, i, 1)
          if (ch == "(" || ch == "[") depth++
          else if (ch == ")" || ch == "]") { depth--; if (depth == 0) return out }
          else if (first && ch == "," && depth == 1) return out
          out = out ch
        }
        out = out "\n"
      }
      return out
    }
    # Fills at[1..count] with the column after every match of re on line n and returns count.
    function calls(n, re,   rest, offset, count) {
      rest = L[n]; offset = 0; count = 0
      while (match(rest, re)) {
        offset += RSTART + RLENGTH - 1
        at[++count] = offset + 1
        rest = substr(rest, RSTART + RLENGTH)
      }
      return count
    }
    function emit(kind, n, detail) {
      if ((kind, n) in seen) return
      seen[kind, n] = 1
      print kind ":" n (detail == "" ? "" : ":" detail)
    }
    function spacingAdvice(v,   sign, abs, i, lo, hi, named) {
      sign = (v + 0 < 0) ? "-" : ""
      abs = (v + 0 < 0) ? -v : v + 0
      lo = 0; hi = 0
      for (i = 1; i <= steps; i++) {
        if (points[i] == abs) return v " is " sign step(i)
        if (points[i] < abs) lo = i
        else if (!hi) hi = i
      }
      if (!lo) return v " is off the scale, the smallest step is " sign step(hi)
      if (!hi) return v " is off the scale, the largest step is " sign step(lo)
      return v " is off the scale, use " sign step(lo) " or " sign step(hi)
    }
    function step(i,   j, out) {
      out = "DesignTokens.Size.space" ids[i] " (" points[i]
      for (j = 1; j <= named; j++) if (namePoints[j] == points[i]) out = out ", DKSpacing." nameIds[j]
      return out ")"
    }
    # Whether the expression goes on past the line break at column i. An operator needs a space before it, so
    # that a postfix ! or ? and a closing generic > do not count.
    function wraps(text, i,   head) {
      if (substr(text, i + 1) ~ /^[[:space:]]*[?:]/) return 1
      head = substr(text, 1, i - 1)
      sub(/[[:space:]]+$/, "", head)
      return head ~ /[[:space:]](\+|-|\*|\/|%|\?|:|&&|\|\||\?\?|==|!=|<=|>=|<|>)$/
    }
    # Reports every non-zero literal of an argument text that starts on line n: kind is "spacing" or "radius".
    # Nested parentheses and brackets, factors, comparison operands and digits inside names do not count. A label value
    # (labelled) also ends at a brace or, once it has content, at a line break, unless that line ends with an
    # operator or the next non-blank line starts with ? or : (a wrapped expression).
    function literals(kind, n, text, labelled,   i, ch, depth, line, before, after, num, j, p, unary) {
      depth = 0; line = n
      for (i = 1; i <= length(text); i++) {
        ch = substr(text, i, 1)
        if (ch == "\n") {
          if (labelled && substr(text, 1, i) !~ /^[[:space:]]*$/ && !wraps(text, i)) return
          line++; continue
        }
        if (labelled && (ch == "{" || ch == "}")) return
        if (ch == "(" || ch == "[") { depth++; continue }
        if (ch == ")" || ch == "]") { depth--; continue }
        if (depth > 0 || ch !~ /[0-9]/) continue
        if (i > 1 && substr(text, i - 1, 1) ~ /[A-Za-z0-9_.$]/) continue
        match(substr(text, i), /^[0-9][0-9_]*(\.[0-9]+)?/)
        num = substr(text, i, RLENGTH)
        j = i + RLENGTH
        p = i - 1; unary = ""
        while (p > 0 && substr(text, p, 1) ~ /[[:space:]]/) p--
        if (p > 0 && substr(text, p, 1) == "-") {
          p--
          while (p > 0 && substr(text, p, 1) ~ /[[:space:]]/) p--
          if (p == 0 || substr(text, p, 1) !~ /[A-Za-z0-9_)\]]/) unary = "-"
        }
        before = (p > 0) ? substr(text, p, 1) : ""
        after = substr(text, j); sub(/^[[:space:]]+/, "", after); after = substr(after, 1, 2)
        i = j - 1
        if (before ~ /[*\/<>=]/ || after ~ /^([*\/<>]|==|!=)/) continue
        gsub(/_/, "", num)
        if (num + 0 == 0) continue
        emit(kind, line, kind == "spacing" ? spacingAdvice(unary num) : "")
      }
    }
    function newRules(n,   line, i, count, arg) {
      line = L[n]
      if (bounded(line, "Color\\.(" hues ")") || line ~ /#colorLiteral\(/) emit("rawcolour", n)
      count = calls(n, "(^|[^A-Za-z0-9_])(Color|UIColor|NSColor)(\\.init)?\\(")
      for (i = 1; i <= count; i++) {
        arg = argText(n, at[i], 1)
        if (arg ~ /^[[:space:]]*(red|hue|white|hex|displayP3Red|srgbRed|calibratedRed|calibratedWhite|calibratedHue|deviceRed|deviceWhite|deviceHue|genericGamma22White)[[:space:]]*:/ || \
            arg ~ /^[[:space:]]*\.(sRGB|sRGBLinear|displayP3)([^A-Za-z0-9_]|$)/) emit("rawcolour", n)
      }
      count = calls(n, "\\.(foregroundStyle|foregroundColor|fill|stroke|strokeBorder|background|tint)\\(")
      for (i = 1; i <= count; i++)
        if (argText(n, at[i], 1) ~ ("^[[:space:]]*\\.(" hues ")([^A-Za-z0-9_]|$)")) emit("rawcolour", n)

      count = calls(n, "(\\.padding|(^|[^A-Za-z0-9_])EdgeInsets)\\(")
      for (i = 1; i <= count; i++) literals("spacing", n, argText(n, at[i], 0), 0)
      count = calls(n, "(^|[^A-Za-z0-9_])(spacing|horizontalSpacing|verticalSpacing)[[:space:]]*:")
      for (i = 1; i <= count; i++) literals("spacing", n, argText(n, at[i], 1), 1)
      count = calls(n, "(^|[^A-Za-z0-9_])cornerRadius[[:space:]]*:")
      for (i = 1; i <= count; i++) literals("radius", n, argText(n, at[i], 1), 1)
      count = calls(n, "\\.cornerRadius\\(")
      for (i = 1; i <= count; i++) literals("radius", n, argText(n, at[i], 1), 0)

      if (bounded(line, "Font\\.system\\(")) emit("font", n)
      count = calls(n, "\\.font\\(")
      for (i = 1; i <= count; i++)
        if (argText(n, at[i], 1) ~ /^[[:space:]]*\.(system\(|(largeTitle|title|title2|title3|headline|subheadline|body|callout|footnote|caption|caption2|extraLargeTitle)([^A-Za-z0-9_]|$))/) emit("font", n)

      count = calls(n, "\\.dkSignal|(^|[^A-Za-z0-9_])kind:[[:space:]]*\\.signal")
      for (i = 1; i <= count; i++)
        if (substr(line, at[i], 1) !~ /[A-Za-z0-9_]/) print "signal:" n
    }
    function badCurve(n,   rest, pos, arg, offset) {
      rest = L[n]; offset = 0
      while (match(rest, /(withAnimation|\.animation)\(/)) {
        arg = argText(n, offset + RSTART + RLENGTH, 1)
        if (arg ~ /\.(snappy|bouncy|smooth|spring|interpolatingSpring|easeInOut|easeIn|easeOut|linear|timingCurve|default)([^A-Za-z0-9_]|$)/) return 1
        offset += RSTART + RLENGTH - 1
        rest = substr(rest, RSTART + RLENGTH)
      }
      return 0
    }
    { L[NR] = clean($0) }
    END {
      hues = "red|orange|yellow|green|mint|teal|cyan|blue|indigo|purple|pink|brown|gray|black|white|primary|secondary"
      steps = split(scale, pairs, " ")
      for (i = 1; i <= steps; i++) { split(pairs[i], pair, ":"); ids[i] = pair[1]; points[i] = pair[2] + 0 }
      named = split(names, pairs, " ")
      for (i = 1; i <= named; i++) { split(pairs[i], pair, ":"); namePoints[i] = pair[1] + 0; nameIds[i] = pair[2] }
      for (n = 1; n <= NR; n++) {
        line = L[n]
        newRules(n)
        if (line ~ /dkTypography\([[:space:]]*\.(bodyStrong|smallText|smallLabel)([^A-Za-z0-9_]|$)/ || \
            line ~ /DKTypography\.(bodyStrong|smallText|smallLabel)([^A-Za-z0-9_]|$)/) print "role:" n
        if (line ~ /Image\(systemName:/ || line ~ /systemImage:/) print "symbol:" n
        if (line ~ /\.pickerStyle\(\.segmented\)/) print "picker:" n
        if (badCurve(n)) print "anim:" n
        if (line ~ /\.dkTypography\(.*\)[[:space:]]*\.foregroundStyle\(/) print "colour:" n
        else if (line ~ /\.dkTypography\(/) {
          for (k = n + 1; k <= n + 3 && k <= NR; k++) {
            if (L[k] !~ /^[[:space:]]*\./) break
            if (L[k] ~ /^[[:space:]]*\.foregroundStyle\(/) { print "colour:" k; break }
          }
        }
        if (!dk && bounded(line, "struct|class|enum|actor|protocol|typealias") && \
            match(line, /(struct|class|enum|actor|protocol|typealias)[[:space:]]+DK[A-Z][a-z]/)) { dk = 1; print "dk:" n }
        if (conf) continue
        if (!match(line, /(^|[^A-Za-z0-9_])(struct|class|enum|extension|actor)[[:space:]]+[A-Za-z0-9_.]+/)) continue
        text = substr(line, RSTART + RLENGTH); k = n
        while (text !~ /[{]/ && k < n + 3 && k < NR) { k++; text = text " " L[k] }
        sub(/[{].*/, "", text)
        sub(/^[[:space:]]+/, "", text)
        if (substr(text, 1, 1) == "<") {
          depth = 0
          for (i = 1; i <= length(text); i++) {
            ch = substr(text, i, 1)
            if (ch == "<") depth++
            else if (ch == ">") { depth--; if (depth == 0) break }
          }
          text = substr(text, i + 1); sub(/^[[:space:]]+/, "", text)
        }
        if (substr(text, 1, 1) != ":") continue
        sub(/[[:space:]]where[[:space:]].*/, "", text)
        if (bounded(text, "ButtonStyle|ToggleStyle|LabelStyle")) { conf = 1; print "conformance:" n }
      }
    }
  ' "$1"
}

list_files() {
  if [ -n "$single" ]; then printf '%s\n' "$single"; else find "$srcdir" -name '*.swift' -type f | sort; fi
}

while IFS= read -r file; do
  rel=${file#"$srcdir"/}
  is_allowed "$rel" && continue

  case "$(basename "$file")" in
    DesignTokens.swift|DesignTokens+iOS.swift|DesignTokens+macOS.swift|DesignTokens+watchOS.swift)
      fail "$rel: R1 local token file, use the DesignTokens product of design-kit" ;;
  esac
  signals=""
  signal_count=0
  while IFS=: read -r kind lineno detail; do
    case "$kind" in
      conformance) fail "$rel:$lineno: R2 ButtonStyle/ToggleStyle/LabelStyle conformance, use the kit style" ;;
      dk) fail "$rel:$lineno: R3 DK-named type outside the kit" ;;
      role) fail "$rel:$lineno: R4 deprecated typography role, use title, small or small with strong: true" ;;
      symbol)
        case "$(basename "$file")" in
          *Intent*|*Shortcut*) ;;
          *) fail "$rel:$lineno: R5 Image(systemName:) or systemImage:, use DKIcon" ;;
        esac ;;
      picker) fail "$rel:$lineno: R7 .pickerStyle(.segmented), use DKSegmentedControl" ;;
      anim) fail "$rel:$lineno: R8 curve outside the tokens, use DKMotion.animation(for:reduceMotion:) or .dkAnimation" ;;
      colour) fail "$rel:$lineno: R6 foregroundStyle after dkTypography has no effect, pass tone:" ;;
      rawcolour) fail "$rel:$lineno: R9 raw colour, use a DesignTokens.Palette role, text through tone:" ;;
      spacing) fail "$rel:$lineno: R10 raw spacing, $detail" ;;
      radius) fail "$rel:$lineno: R11 raw radius, use DKRadius.large (cards, sheets), .control (buttons, fields), .small (chips, thumbnails) or DKRadius.nested(in:inset:)" ;;
      font) fail "$rel:$lineno: R12 system font, use .dkTypography(role), icons DKIcon" ;;
      signal)
        signals="$signals${signals:+, }$lineno"
        signal_count=$((signal_count + 1)) ;;
    esac
  done < <(analyze "$file")
  [ "$signal_count" -le 1 ] || echo "guard: hint: $rel: H1 .dkSignal or kind: .signal on lines $signals, at most one per screen" >&2
done < <(list_files)

[ "$failures" -eq 0 ] || { echo "guard: FAILED ($failures)" >&2; exit 1; }
echo "guard: ok"
