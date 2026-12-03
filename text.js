// UTF-8 aware string helpers shared by the model, the activity reader and the views.
// Luau patterns have no alternation or case-insensitive flag, so the regexes of the original are spelled out here.
// JS strings iterate by code point (`for...of`, spread), which stands in for Luau's `utf8` library.

// Lua's `%s`: ASCII whitespace only (JS `\s` also takes Unicode spaces).
const WS = "[ \\t\\n\\v\\f\\r]";
const LEADING = new RegExp("^" + WS + "+");
const TRAILING = new RegExp(WS + "+$");
const RUNS = new RegExp(WS + "+", "g");
const TAG_END = /[ \t\n\v\f\r>/]/;

// Lua's `string.lower` changes ASCII letters only, so offsets in the lowered copy match the original.
function asciiLower(s) {
  return s.replace(/[A-Z]/g, (c) => c.toLowerCase());
}

/** Code points in `s`. */
function len(s) {
  return [...s].length;
}

/** The first `n` code points of `s`. */
function head(s, n) {
  if (n <= 0) {
    return "";
  }
  const points = [...s];
  if (points.length <= n) {
    return s;
  }
  return points.slice(0, n).join("");
}

function trim(s) {
  return s.replace(LEADING, "").replace(TRAILING, "");
}

function trimEnd(s) {
  return s.replace(TRAILING, "");
}

/** Whitespace runs collapsed to one space, trimmed. */
function squash(s) {
  return trim(s.replace(RUNS, " "));
}

/** `s` cut to `limit` code points, ending with an ellipsis when cut. */
function clip(s, limit) {
  if (len(s) <= limit) {
    return s;
  }
  return trimEnd(head(s, limit - 1)) + "…";
}

/** Removes every `<tag ...>...</tag>` block, case-insensitively (as `/<tag\b[^>]*>[\s\S]*?<\/tag>/gi`). */
function stripTag(s, tag) {
  const open = "<" + tag;
  const close = "</" + tag + ">";
  let out = s;
  let from = 0;
  while (true) {
    const lower = asciiLower(out);
    const a = lower.indexOf(open, from);
    if (a < 0) {
      break;
    }
    const after = lower.slice(a + open.length, a + open.length + 1);
    // `\b`: the tag name must end here.
    if (after !== "" && !TAG_END.test(after)) {
      from = a + 1;
      continue;
    }
    const c = lower.indexOf(close, a + open.length);
    if (c < 0) {
      break;
    }
    const b = c + close.length;
    out = out.slice(0, a) + " " + out.slice(b);
    from = a + 1;
  }
  return out;
}

/** Removes fenced code blocks (```...```). */
function stripFences(s) {
  let out = s;
  while (true) {
    const a = out.indexOf("```");
    if (a < 0) {
      break;
    }
    const b = out.indexOf("```", a + 3);
    if (b < 0) {
      break;
    }
    out = out.slice(0, a) + " " + out.slice(b + 3);
  }
  return out;
}

/** True for CJK, Hangul and full-width code points (the original's `[　-鿿가-힯＀-￯]`). */
function isWide(code) {
  return (code >= 0x3000 && code <= 0x9fff) || (code >= 0xac00 && code <= 0xd7af) || (code >= 0xff00 && code <= 0xffef);
}

/** Compact token counts: 1.2K, 3.4M, 1.05B. */
function tokens(value) {
  if (value >= 1e9) {
    return (value / 1e9).toFixed(2) + "B";
  } else if (value >= 1e6) {
    return (value / 1e6).toFixed(1) + "M";
  } else if (value >= 1e3) {
    return (value / 1e3).toFixed(1) + "K";
  }
  return String(Math.floor(value));
}

function duration(ms) {
  const seconds = Math.max(0, Math.floor(ms / 1000 + 0.5));
  if (seconds < 60) {
    return `${seconds}s`;
  }
  const minutes = Math.floor(seconds / 60);
  if (minutes < 60) {
    return `${minutes}m ${seconds % 60}s`;
  }
  return `${Math.floor(minutes / 60)}h ${minutes % 60}m`;
}

module.exports = { len, head, trim, trimEnd, squash, clip, stripTag, stripFences, isWide, tokens, duration };
