// design/check/part-o.mjs — Part O of design/check.mjs, the W1.2 drift gate.
// design/check.mjs runs every design/check/part-*.mjs in order; this module runs
// its Part when imported. Moved out of check.mjs with no change in behaviour.

import { bumpFailed, FAULT } from "./state.mjs";
import { atSource, ledger, LEDGER_MARKER, readDesignSource } from "./part-e.mjs";

// ── Part O: hand-stamped TYPE/MEASURE literal ratchet ────────────────────────
// The third literal census, after Part E (colour) and Part N (duration). Both of
// those were written because nothing in the repo could SEE their category; type
// was the last blind one. Part E's LEDGER_LITERAL matches colour and only colour
// — `git grep font-size design/check.mjs` was empty before this part — so a
// hand-stamped `font-size: 13px` added to api/assets/paper-surface/paper-surface.css
// was invisible to every gate in CI. This part closes that hole with Part E's
// machinery, over size instead of colour.
//
// FILE SET — DERIVED, NEVER HAND-LISTED. The surfaces are exactly the `.css` /
// `.heex` members of the colour ledger (`entries` in design/exemptions.json):
// those are, by construction, the stylesheets the design system has already
// declared it owns. `type.entries` must COVER that derived set exactly — a new
// colour-ledger stylesheet reds this part until its type baseline is stamped
// too, and a stylesheet leaving the colour ledger reds it until its type row
// goes with it. The non-CSS colour entries (bp-graph.js Canvas renderers, the
// deploy.sh holding page) are excluded: they hold no CSS type declarations, and
// a row frozen at 0 would be a ratchet with nothing to hold.
//
// COUNTING RULE (documented here, next to the implementation, as E's and N's are):
//   A "type/measure literal" is a number carrying a `px`/`rem`/`em`/`ch` unit
//   inside the VALUE of a `font-size` / `letter-spacing` / `line-height` /
//   `max-width` declaration — plus, for `line-height` ONLY, a UNITLESS ratio
//   (`line-height: 1.45`), which is that property's ordinary hand-stamped form;
//   excluding it would leave line-height all but uncounted. `%` is not counted
//   (a percentage is relative layout, not a stamped measure).
//   `var(--bp-…)` is not a number and so is not counted — that is exactly what
//   lets a literal→token sweep register as a SHRINK.
//   PRECEDENCE — a fallback literal COUNTS: in `max-width: var(--x, 50ch)` the
//   `50ch` is counted. It is a hand-stamped value like any other; it paints
//   whenever the token is absent, and dropping it (the tokenized end state) must
//   register as a shrink, exactly as dropping a dead `var(--paper-x, #hex)`
//   colour fallback does under Part E.
//   Blanked before counting (newline-preserving, so no regex spans the gap):
//     1. every BEGIN/END GENERATED region — an emitted size is not a hand-stamp;
//     2. comments (CSS block, HTML, HEEx, Elixir) and the contents of CSS strings and URLs;
//     3. `@media` and `@container` preludes. A `max-width` breakpoint selects a
//        responsive rule. The count includes declarations inside the block.
console.log("\ndesign/check.mjs — Part O: hand-stamped type/measure literal ratchet");
{
  let oFailed = 0;
  const oFail = (m) => { console.error(m); oFailed++; bumpFailed(); };

  const TYPE_DECL = /\b(font-size|letter-spacing|line-height|max-width)\s*:\s*([^;{}]*)/gi;
  const TYPE_UNIT = /(?<![\w.-])\d*\.?\d+(?:px|rem|em|ch)(?![\w-])/gi;
  // A bare ratio: a number not glued to a unit, a word, a `%` or a `#`.
  const TYPE_RATIO = /(?<![\w.#-])\d*\.?\d+(?![\w.%-])/g;
  const typeBlank = (m) => m.replace(/[^\r\n\f]/g, " ");
  const CSS_ESCAPE = /\\(?:([\da-f]{1,6})(?:\r\n|[ \t\r\n\f])?|([^\r\n\f]))/gi;
  const CSS_NAME = new RegExp(String.raw`(?:[\w\u0080-\uFFFF-]|${CSS_ESCAPE.source})+`, "iy");
  const RAW_TAGS = new Set(["script", "style", "textarea", "title"]);
  const HTML_SPACE = /[ \t\r\n\f]/;
  const TAG_NAME_END = /[ \t\r\n\f/>]/;
  const ATTRIBUTE_BOUNDARY = /[ \t\r\n\f=<>/"'{]/;
  const ELIXIR_SIGIL = /~([a-z]|[A-Z][A-Z0-9]*)("""|'''|[([{</|"'])/y;
  const SIGIL_CLOSERS = new Map([["(", ")"], ["[", "]"], ["{", "}"], ["<", ">"]]);
  const ELIXIR_CALL_TARGET = /(?:[\p{ID_Continue}?!.\])}]|>>)$/u;
  const ELIXIR_CHAR = /(?<![\p{ID_Continue}@])\?\\?./suy;
  // Match symbolic operators longest first, including those that share a prefix with a group opener.
  const ELIXIR_STYLE_TOKEN = new RegExp([
    String.raw`:?[\p{ID_Start}_][\p{ID_Continue}]*[?!]?`,
    String.raw`\.\.//|<<<|>>>|<<~|<~>|~>>|===|!==|\+\+\+|---|\.\.\.|&&&|\|\|\||\^\^\^`,
    String.raw`<>|<<|>>|<-|->|<=|>=|==|!=|=~|=>|&&|\|\||\|>|<~|~>|\+\+|--|\.\.|//|\*\*|::|\\\\`,
    ".",
  ].join("|"), "uy");
  const ELIXIR_STYLE_CALL_ARG = /[ \t]+(?!(?:do|end|in|not|and|or|when)\b)(?=["'~@%{[:?\d\p{ID_Start}_])/uy;
  const ELIXIR_GROUP_CLOSERS = new Map([["(", ")"], ["[", "]"], ["{", "}"], ["<<", ">>"]]);
  // Operators at or below the precedence of <> and separators between expressions.
  const ELIXIR_STYLE_BOUNDARY = new Set([
    ",", ";", ":", "->", "else", "rescue", "catch", "after",
    "++", "--", "+++", "---", "..", "//", "..//", "in", "|>", "<<<", ">>>", "<<~", "<~>", "~>>", "<~", "~>",
    "<", ">", "<=", ">=", "==", "!=", "===", "!==", "=~", "&&", "&&&", "|||", "||", "^^^", "and", "or",
    "=", "&", "...", "=>", "|", "::", "when", "<-", "\\\\",
  ]);
  const ELIXIR_STYLE_INFIX_CONTINUATION = new Set(["<>", ".", "**", "*", "/"]);
  const ELIXIR_STYLE_PREFIX_CONTINUATION = new Set(["+", "-", "!", "^", "@", "not"]);
  const ELIXIR_ESCAPE = /\\(?:x([0-9a-fA-F]{2})|u(?:([0-9a-fA-F]{4})|\{([0-9a-fA-F]{1,6})\})|(\r\n|.))/suy;
  const ELIXIR_ESCAPES = new Map(Object.entries({
    a: "\x07", b: "\b", e: "\x1b", f: "\f", n: "\n", r: "\r", s: " ", t: "\t", v: "\v",
    "\n": "", "\r\n": "",
  }));
  const isQuote = (char) => char === '"' || char === "'";

  function decodeElixirEscape([, byte, unicode, braced, char]) {
    if (char !== undefined) return ELIXIR_ESCAPES.get(char) ?? char;
    const codePoint = parseInt(byte ?? unicode ?? braced, 16);
    return codePoint <= 0x10ffff ? String.fromCodePoint(codePoint) : "\uFFFD";
  }

  function decodeCssName(name) {
    return name.replace(CSS_ESCAPE, (_, hex, char) => {
      if (!hex) return char;
      const codePoint = parseInt(hex, 16);
      if (codePoint === 0 || (codePoint >= 0xd800 && codePoint <= 0xdfff) || codePoint > 0x10ffff)
        return "\uFFFD";
      return String.fromCodePoint(codePoint);
    }).toLowerCase();
  }

  function cssStringEnd(css, start) {
    const quote = css[start];
    for (let i = start + 1; i < css.length; i++) {
      const char = css[i];
      if (char === quote || char === "\n" || char === "\r" || char === "\f") return i;
      if (char === "\\") i += css.startsWith("\r\n", i + 1) ? 2 : 1;
    }
    return css.length;
  }

  function unquotedUrlEnd(css, start) {
    let i = start;
    while (i < css.length && /[ \t\r\n\f]/.test(css[i])) i++;
    if (css[i] === '"' || css[i] === "'") return -1;
    for (; i < css.length; i++) {
      if (css[i] === ")") return i;
      if (css[i] === "\\") i++;
    }
    return css.length;
  }

  function blankTypeCss(css) {
    let result = "", copiedThrough = 0;
    const blank = (start, end) => {
      result += css.slice(copiedThrough, start) + typeBlank(css.slice(start, end));
      copiedThrough = end;
    };

    let preludeStart = -1, parens = 0;
    for (let i = 0; i < css.length; i++) {
      const char = css[i];
      if (char === '"' || char === "'") {
        const end = cssStringEnd(css, i);
        if (preludeStart === -1) blank(i + 1, end);
        i = css[end] === char ? end : end - 1;
        continue;
      }
      if (css.startsWith("/*", i)) {
        const close = css.indexOf("*/", i + 2);
        const end = close === -1 ? css.length : close + 2;
        if (preludeStart === -1) blank(i, end);
        i = end - 1;
        continue;
      }

      const atKeyword = char === "@";
      CSS_NAME.lastIndex = atKeyword ? i + 1 : i;
      const name = CSS_NAME.exec(css)?.[0];
      if (name) {
        const end = CSS_NAME.lastIndex;
        if (atKeyword && preludeStart === -1) {
          const keyword = decodeCssName(name);
          if (keyword === "media" || keyword === "container") preludeStart = i;
        }
        i = end - 1;
        if (!atKeyword && css[end] === "(" && decodeCssName(name) === "url") {
          const close = unquotedUrlEnd(css, end + 1);
          if (close !== -1) {
            if (preludeStart === -1) blank(end + 1, close);
            i = close;
          }
        }
        continue;
      }

      if (preludeStart !== -1) {
        if (char === "(") parens++;
        else if (char === ")" && parens > 0) parens--;
        else if (parens === 0 && (char === "{" || char === ";" || char === "}")) {
          blank(preludeStart, i);
          preludeStart = -1;
        }
      }
    }
    if (preludeStart !== -1) blank(preludeStart, css.length);
    return result + css.slice(copiedThrough);
  }

  function blankTypeHeex(source) {
    let result = "", copiedThrough = 0;
    // Decoding can shorten the text and change its line breaks. Track the
    // original offset of every code unit the declaration matcher will see.
    const sourceOffsets = new Uint32Array(source.length);
    const copyThrough = (end) => {
      const outputStart = result.length;
      for (let i = copiedThrough; i < end; i++) sourceOffsets[outputStart + i - copiedThrough] = i;
      result += source.slice(copiedThrough, end);
      copiedThrough = end;
    };
    const replace = (start, end, value) => {
      copyThrough(start);
      const sameLength = value.length === end - start;
      for (let i = 0; i < value.length; i++) sourceOffsets[result.length + i] = sameLength ? start + i : start;
      result += value;
      copiedThrough = end;
    };
    const blank = (start, end) => replace(start, end, typeBlank(source.slice(start, end)));

    function skipSpace(i) {
      while (i < source.length && HTML_SPACE.test(source[i])) i++;
      return i;
    }

    function delimitedEnd(start, close) {
      const end = source.indexOf(close, start);
      return end === -1 ? source.length : end + close.length;
    }

    function htmlQuotedEnd(start) {
      const end = source.indexOf(source[start], start + 1);
      return end === -1 ? source.length : end;
    }

    function elixirLiteralEnd(literalStart, delimiter, escaped, parts, sigilPrefixLength = 0) {
      const start = literalStart + sigilPrefixLength + delimiter.length;
      const close = SIGIL_CLOSERS.get(delimiter) ?? delimiter;
      const interpolations = parts && [];
      let i = start;
      for (; i < source.length; i++) {
        if (source.startsWith(close, i) &&
            (close.length === 1 || /^[ \t]*$/.test(source.slice(source.lastIndexOf("\n", i - 1) + 1, i)))) {
          break;
        }
        if (source[i] === "\\") {
          i += source.startsWith(close, i + 1) ? close.length : 1;
        } else if (escaped && source.startsWith("#{", i)) {
          const nested = parts && [];
          const end = expressionEnd(i + 1, nested);
          interpolations?.push({ start: i, end, parts: nested });
          i = end - 1;
        }
      }
      let literalEnd = Math.min(i + close.length, source.length);
      if (sigilPrefixLength) {
        while (literalEnd < source.length && /[a-z]/i.test(source[literalEnd])) literalEnd++;
      }
      parts?.push({
        kind: "literal", start, end: Math.min(i, source.length), interpolations, escaped, close,
      });
      return literalEnd;
    }

    function addStyleToken(token, end, prefix, frames) {
      const frame = frames.at(-1);
      const keyword = !/[.@]$/.test(prefix) && source[end] !== ":";
      if (token === frame.close && (token !== "end" || keyword)) {
        frames.pop();
      } else if (token === ";") {
        frame.parts.push({ kind: "statementBreak" });
      } else {
        const block = keyword && (token === "do" || token === "fn");
        const close = block ? "end" : ELIXIR_GROUP_CLOSERS.get(token);
        if (close) {
          const kind = token === "(" && !ELIXIR_CALL_TARGET.test(prefix) ? "group" : "opaque";
          const child = { kind, close, parts: [] };
          frame.parts.push(child);
          frames.push(child);
        } else {
          ELIXIR_STYLE_CALL_ARG.lastIndex = end;
          const bareCall = /[\p{ID_Start}_]/u.test(token[0]) && !prefix.endsWith("@") &&
            ELIXIR_STYLE_CALL_ARG.test(source);
          const separator = bareCall || ELIXIR_STYLE_BOUNDARY.has(token);
          const kind = token === "<>" ? "concat" : separator ? "separator" : "opaque";
          frame.parts.push({ kind });
        }
      }
    }

    function expressionEnd(start, parts) {
      let depth = 1;
      let previousTokenEnd = start + 1;
      let previousToken, lineBreak = false;
      const frames = parts && [{ close: "}", parts }];
      for (let i = start + 1; i < source.length; i++) {
        const char = source[i];
        if (/\s/.test(char)) {
          if (char === "\n") lineBreak = true;
          continue;
        }
        if (char === "#") {
          const newline = source.indexOf("\n", i + 1);
          const end = newline === -1 ? source.length : newline;
          if (!parts) blank(i, end);
          i = end - 1;
          continue;
        }
        if (char === "\\" && (source[i + 1] === "\n" || source.startsWith("\r\n", i + 1))) {
          i += source[i + 1] === "\n" ? 1 : 2;
          continue;
        }

        const frame = frames?.at(-1);
        const frameParts = frame?.parts;
        let token, tokenEnd, prefix;
        if (frame) {
          ELIXIR_STYLE_TOKEN.lastIndex = i;
          [token] = ELIXIR_STYLE_TOKEN.exec(source);
          tokenEnd = ELIXIR_STYLE_TOKEN.lastIndex;
          const statementBreak = lineBreak &&
            !ELIXIR_STYLE_BOUNDARY.has(previousToken) && !ELIXIR_STYLE_BOUNDARY.has(token) &&
            !ELIXIR_STYLE_INFIX_CONTINUATION.has(previousToken) && !ELIXIR_STYLE_INFIX_CONTINUATION.has(token) &&
            !ELIXIR_STYLE_PREFIX_CONTINUATION.has(previousToken);
          // Delimit statements within this frame. A closer finishes the frame itself.
          if (statementBreak && frameParts.length && token !== frame.close) {
            frameParts.push({ kind: "statementBreak" });
          }
          prefix = statementBreak ? "" : source.slice(Math.max(0, previousTokenEnd - 2), previousTokenEnd);
          previousToken = token;
          lineBreak = false;
        }
        if (isQuote(char)) {
          const triple = char.repeat(3);
          const delimiter = source.startsWith(triple, i) ? triple : char;
          previousTokenEnd = elixirLiteralEnd(i, delimiter, true, frameParts);
          i = previousTokenEnd - 1;
          continue;
        }
        if (char === "~") {
          ELIXIR_SIGIL.lastIndex = i;
          const sigil = ELIXIR_SIGIL.exec(source);
          if (sigil) {
            const [, name, delimiter] = sigil;
            previousTokenEnd = elixirLiteralEnd(i, delimiter, /[a-z]/.test(name), frameParts, 1 + name.length);
            i = previousTokenEnd - 1;
            continue;
          }
        }
        if (char === "?") {
          ELIXIR_CHAR.lastIndex = i;
          if (ELIXIR_CHAR.test(source)) {
            frameParts?.push({ kind: "opaque" });
            previousTokenEnd = ELIXIR_CHAR.lastIndex;
            i = previousTokenEnd - 1;
            continue;
          }
        }
        if (char === "{") depth++;
        else if (char === "}" && --depth === 0) return i + 1;
        if (frame) {
          addStyleToken(token, tokenEnd, prefix, frames);
          previousTokenEnd = tokenEnd;
          i = tokenEnd - 1;
        }
      }
      return source.length;
    }

    function scanStyleLiterals(literals, fragments) {
      let css = "";
      const offsets = [], nested = [];
      for (const { start, end, interpolations, escaped, close } of literals) {
        let i = start, indent = 0;
        if (close.length === 3) {
          const openingLineEnd = source.indexOf("\n", start);
          if (openingLineEnd !== -1 && openingLineEnd < end && /^[ \t\r]*$/.test(source.slice(start, openingLineEnd))) {
            i = openingLineEnd + 1;
          }
          if (source.startsWith(close, end)) indent = end - (source.lastIndexOf("\n", end - 1) + 1);
        }
        for (let interpolationIndex = 0; i < end;) {
          if (indent && source[i - 1] === "\n") {
            // A heredoc removes the closing delimiter's indentation from each line.
            const lineStart = i;
            while (i < end && i - lineStart < indent && /[ \t]/.test(source[i])) i++;
            if (i === end) break;
          }
          const interpolation = interpolations[interpolationIndex];
          if (interpolation?.start === i) {
            // The CSS scanner sees one opaque value for the entire interpolation.
            nested.push({ cssIndex: css.length, parts: interpolation.parts });
            offsets.push(i);
            css += "x";
            i = interpolation.end;
            interpolationIndex++;
            continue;
          }

          let value = source[i], next = i + 1;
          if (value === "\\") {
            if (escaped) {
              ELIXIR_ESCAPE.lastIndex = i;
              const match = ELIXIR_ESCAPE.exec(source);
              if (match && ELIXIR_ESCAPE.lastIndex <= end) {
                value = decodeElixirEscape(match);
                next = ELIXIR_ESCAPE.lastIndex;
              }
            } else if (next + close.length <= end && source.startsWith(close, next)) {
              // Raw sigils drop only the backslash escaping their own closer.
              value = "";
            } else {
              next = Math.min(next + 1, end);
              value = source.slice(i, next);
            }
          }
          for (let j = 0; j < value.length; j++) offsets.push(value.length === next - i ? i + j : i);
          css += value;
          i = next;
        }
      }

      const masked = blankTypeCss(css);
      fragments.push({ text: masked, offsets });
      // Scan visible interpolation literals separately so the outer CSS can
      // still carry a declaration through the interpolation.
      for (const { cssIndex, parts } of nested) {
        if (masked[cssIndex] !== " ") scanStyleParts(parts, fragments);
      }
    }

    function* groupedStyleOperands(parts, fragments) {
      let end = parts.length;
      while (parts[end - 1]?.kind === "statementBreak") end--;

      // Earlier statements are scanned independently. Only the final statement
      // supplies operands to the surrounding concatenation.
      let start = 0;
      for (let i = 0; i < end; i++) {
        if (parts[i].kind !== "statementBreak") continue;
        if (i > start) scanStyleParts(parts.slice(start, i), fragments);
        start = i + 1;
      }

      const finalStatement = parts.slice(start, end);
      if (finalStatement.some(({ kind }) => kind === "separator")) {
        // Keep branch and operator boundaries within the group opaque outside it.
        scanStyleParts(finalStatement, fragments);
        yield null;
        return;
      }
      yield* styleOperands(finalStatement, fragments);
    }

    function* styleOperands(parts, fragments) {
      let start = 0;
      for (let i = 0; i <= parts.length; i++) {
        const delimiter = parts[i]?.kind;
        const separator = delimiter === "separator" || delimiter === "statementBreak";
        if (delimiter && delimiter !== "concat" && !separator) continue;

        const operand = i === start + 1 ? parts[start] : undefined;
        if (operand?.kind === "literal") {
          yield operand;
        } else if (operand?.kind === "group") {
          yield* groupedStyleOperands(operand.parts, fragments);
        } else {
          // Scan literals and nested expressions inside opaque operands in isolation.
          yield null;
          for (let j = start; j < i; j++) {
            const part = parts[j];
            if (part.kind === "literal") yield part;
            else if (part.parts) yield* styleOperands(part.parts, fragments);
            else continue;
            yield null;
          }
        }
        if (separator) yield null;
        start = i + 1;
      }
    }

    function scanStyleParts(parts, fragments) {
      let literals = [];
      for (const operand of styleOperands(parts, fragments)) {
        if (operand) literals.push(operand);
        else if (literals.length) {
          scanStyleLiterals(literals, fragments);
          literals = [];
        }
      }
      if (literals.length) scanStyleLiterals(literals, fragments);
    }

    function replaceStyleExpression(start, end, parts) {
      const fragments = [];
      scanStyleParts(parts, fragments);
      copyThrough(start + 1);
      for (const { text, offsets } of fragments) {
        if (!text.length) continue;
        // Finish any declaration from an independent branch or operand.
        sourceOffsets[result.length] = offsets[0];
        result += ";";
        sourceOffsets.set(offsets, result.length);
        result += text;
      }
      copiedThrough = source[end - 1] === "}" ? end - 1 : end;
    }

    function eexEnd(start, blankComment) {
      if (source.startsWith("<%!--", start)) {
        const end = delimitedEnd(start + 5, "--%>");
        blankComment(start, end);
        return end;
      }
      const end = delimitedEnd(start + 2, "%>");
      if (source[start + 2] === "#") blankComment(start, end);
      return end;
    }

    function openingTagEnd(start) {
      let selfClosing = false;
      let i = start;
      while ((i = skipSpace(i)) < source.length) {
        const char = source[i];
        if (char === ">") return { end: i + 1, selfClosing };
        if (source.startsWith("<%", i)) {
          i = eexEnd(i, blank);
          continue;
        }

        selfClosing = char === "/";
        if (char === "{") i = expressionEnd(i);
        else if (isQuote(char)) i = htmlQuotedEnd(i) + 1;
        else if (ATTRIBUTE_BOUNDARY.test(char)) i++;
        else {
          const nameStart = i++;
          while (i < source.length && !ATTRIBUTE_BOUNDARY.test(source[i])) i++;
          const nameEnd = i;
          i = skipSpace(i);
          if (source[i] !== "=") continue;
          i = skipSpace(i + 1);
          const isStyle = source.slice(nameStart, nameEnd).toLowerCase() === "style";
          if (source[i] === "{") {
            const parts = isStyle ? [] : undefined;
            const end = expressionEnd(i, parts);
            if (parts) replaceStyleExpression(i, end, parts);
            i = end;
          } else if (isQuote(source[i])) {
            const end = htmlQuotedEnd(i);
            if (isStyle) replace(i + 1, end, blankTypeCss(source.slice(i + 1, end)));
            i = end + 1;
          }
        }
      }
      return { end: source.length, selfClosing };
    }

    function rawBodyEnd(tag, start) {
      const closer = `</${tag}`;
      let css = "", copiedCssThrough = start;
      const blankComment = (from, end) => {
        if (tag !== "style") return;
        css += source.slice(copiedCssThrough, from) + typeBlank(source.slice(from, end));
        copiedCssThrough = end;
      };

      let i = start, end = source.length;
      for (; i < source.length; i++) {
        if (source[i] !== "<") continue;
        if (source.startsWith("<%", i)) {
          i = eexEnd(i, blankComment) - 1;
          continue;
        }
        if (source.slice(i, i + closer.length).toLowerCase() === closer) {
          const close = skipSpace(i + closer.length);
          if (source[close] === ">") {
            end = close + 1;
            break;
          }
        }
      }

      // Give the CSS scanner the entire style body, including any HTML comment
      // markers. Template comments become whitespace before it sees the CSS.
      if (tag === "style") replace(start, i, blankTypeCss(css + source.slice(copiedCssThrough, i)));
      else blank(start, end);
      return end;
    }

    let textComment = -1;
    for (let i = 0; i < source.length;) {
      const char = source[i];
      if (char === "<" || char === "{") textComment = -1;

      if (source.startsWith("<!--", i)) {
        const end = delimitedEnd(i + 4, "-->");
        blank(i, end);
        i = end;
      } else if (source.startsWith("<%", i)) {
        i = eexEnd(i, blank);
      } else if (char === "<" && /[a-z.]/i.test(source[i + 1] ?? "")) {
        let nameEnd = i + 2;
        while (nameEnd < source.length && !TAG_NAME_END.test(source[nameEnd])) nameEnd++;
        const tag = source.slice(i + 1, nameEnd).toLowerCase();
        const { end, selfClosing } = openingTagEnd(nameEnd);
        i = !selfClosing && RAW_TAGS.has(tag) ? rawBodyEnd(tag, end) : end;
      } else if (source.startsWith("\\{", i)) {
        i += 2;
      } else if (char === "{") {
        i = expressionEnd(i);
      } else if (textComment !== -1 && source.startsWith("*/", i)) {
        blank(textComment, i + 2);
        textComment = -1;
        i += 2;
      } else if (textComment === -1 && source.startsWith("/*", i)) {
        // Commit the blank only if the comment closes within this text node.
        textComment = i;
        i += 2;
      } else {
        i++;
      }
    }
    copyThrough(source.length);
    return { text: result, sourceOffsets };
  }

  function countTypeLiterals(path, baseline) {
    const source = readDesignSource(path).replace(LEDGER_MARKER, typeBlank);
    const { text, sourceOffsets } = path.endsWith(".heex")
      ? blankTypeHeex(source)
      : { text: blankTypeCss(source) };
    let count = 0, firstNew = null;
    const declarations = [...text.matchAll(TYPE_DECL)];
    // Interpolation fragments follow their outer CSS in the scan buffer.
    if (sourceOffsets) declarations.sort((a, b) => sourceOffsets[a.index] - sourceOffsets[b.index]);
    for (const m of declarations) {
      const units = (m[2].match(TYPE_UNIT) || []).length;
      count += m[1].toLowerCase() === "line-height"
        // Strip the unit-bearing numbers first so `1.5rem` is not counted twice.
        ? units + (m[2].replace(TYPE_UNIT, " ").match(TYPE_RATIO) || []).length
        : units;
      if (firstNew === null && count > baseline) {
        const offset = sourceOffsets?.[m.index] ?? m.index;
        const line = source.slice(0, offset).split("\n").length;
        firstNew = `${path}:${line}: ${m[0].trim().replace(/\s+/g, " ").slice(0, 100)}`;
      }
    }
    return { count, firstNew };
  }

  // The derived set: every stylesheet/template already on the COLOUR ledger.
  const derived = (ledger.entries || [])
    .map((e) => e.path)
    .filter((p) => p.endsWith(".css") || p.endsWith(".heex"));
  const typeLedger = (ledger.type && ledger.type.entries) || [];
  const stamped = typeLedger.map((e) => e.path);

  if (derived.length === 0)
    oFail(
      "  Part O FAIL: the derived file set is EMPTY — design/exemptions.json `entries` holds no " +
        ".css/.heex surface, so this ratchet would scan nothing and pass forever.",
    );
  const missing = derived.filter((p) => !stamped.includes(p));
  const orphan = stamped.filter((p) => !derived.includes(p));
  if (missing.length)
    oFail(
      `  Part O FAIL: ${missing.length} colour-ledger stylesheet(s) carry NO type baseline: ` +
        `${missing.join(", ")}.\n` +
        `    The file set is derived from \`entries\`, so a surface joining the colour ledger joins\n` +
        `    this one. Add a \`type.entries\` row with the COMPUTED count (run this gate to read it).`,
    );
  if (orphan.length)
    oFail(
      `  Part O FAIL: ${orphan.length} \`type.entries\` row(s) name a path that is no longer a ` +
        `.css/.heex colour-ledger entry: ${orphan.join(", ")}. Drop the row in the same diff.`,
    );

  const oRows = [];
  let oBaseTotal = 0, oActualTotal = 0;
  for (const entry of typeLedger) {
    if (!derived.includes(entry.path)) continue; // already reported as an orphan
    const baseline = entry.count;
    let actual, firstNew;
    try { ({ count: actual, firstNew } = countTypeLiterals(entry.path, baseline)); }
    catch (e) { oFail(`  Part O FAIL: ${entry.path} — cannot count (${e.message})`); continue; }
    oBaseTotal += baseline;
    oActualTotal += actual;
    const delta = actual - baseline;
    oRows.push({ path: entry.path, baseline, actual, delta });
    if (delta > 0) {
      oFail(
        `  Part O FAIL: ${atSource(entry.path)} GREW ${baseline} → ${actual} (+${delta}). A new hand-stamped ` +
          `type/measure literal landed in a font-size/letter-spacing/line-height/max-width ` +
          `declaration.\n` +
          (firstNew ? `    first literal past the baseline: ${firstNew}\n` : "") +
          `    Consume the emitted type scale (var(--text-…)/var(--paper-…)) instead; if the value ` +
          `is genuinely un-tokenizable, RAISE the baseline in design/exemptions.json IN THIS SAME ` +
          `DIFF with a note saying which literal and why.`,
      );
    } else if (delta < 0) {
      oFail(
        `  Part O FAIL: ${entry.path} SHRANK ${baseline} → ${actual} (${delta}) — a type literal was ` +
          `tokenized (good!). LOWER the baseline to ${actual} in design/exemptions.json IN THIS SAME ` +
          `DIFF so the ratchet holds (a stale-high baseline lets a future regression hide under the slack).`,
      );
    }
  }

  // POSITIVE CONTROL. A census that scans zero files, or whose every row reads 0,
  // passes forever and measures nothing — the exact failure Part E's `_retired`
  // note records for the minified editor bundle. Assert the instrument has a
  // subject before believing its verdict.
  if (oRows.length === 0)
    oFail("  Part O FAIL: no type-ledger row was measured — this part scanned nothing and would pass forever.");
  else if (oRows.every((r) => r.actual === 0))
    oFail(
      "  Part O FAIL: every type-ledger row counted 0 literals. Either every stylesheet is fully " +
        "tokenized (then retire this part deliberately) or the counting rule stopped matching — " +
        "a census that finds nothing everywhere is a broken instrument, not a clean tree.",
    );

  {
    const pad = (s, n) => String(s).padEnd(n);
    const wPath = Math.max(4, ...oRows.map((r) => r.path.length));
    console.log(`  ${pad("path", wPath)}  baseline  actual  delta`);
    for (const r of oRows) {
      const mark = r.delta === 0 ? "ok  " : r.delta > 0 ? "GREW" : "SHRUNK";
      const d = r.delta > 0 ? `+${r.delta}` : String(r.delta);
      console.log(`  ${pad(r.path, wPath)}  ${pad(r.baseline, 8)}  ${pad(r.actual, 6)}  ${pad(d, 5)} ${mark}`);
    }
    console.log(`  ${pad("TOTAL", wPath)}  ${pad(oBaseTotal, 8)}  ${pad(oActualTotal, 6)}`);
  }

  if (FAULT.has("O")) oFail("  Part O FAIL: injected fault (--selftest)");
  if (!oFailed)
    console.log(
      `  ok   ${oRows.length} derived stylesheet(s), ${oActualTotal} hand-stamped type/measure ` +
        `literal(s) frozen — none grew, none silently shrank`,
    );
}
