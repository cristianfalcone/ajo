/** A token is a class name (empty for plain text) and its source text. */
export type Token = [string, string]

export type Language = 'tsx' | 'ts' | 'js' | 'json' | 'sh' | 'html' | 'css' | 'text'

const keywords = new Set(('import export from const let var function return yield while for of if else try catch finally ' +
  'async await new type interface extends default as true false null undefined this typeof in instanceof ' +
  'throw break continue switch case declare keyof satisfies void delete do enum implements static readonly').split(' '))

// Each rule is [class, pattern]; the first rule that matches at a position wins.
type Rule = [string | ((text: string) => string), RegExp]

const script: Rule[] = [
  ['tok-c', /\/\/[^\n]*|\/\*[\s\S]*?\*\//y],
  ['tok-s', /'(?:\\.|[^'\\\n])*'|"(?:\\.|[^"\\\n])*"|`(?:\\.|[^`\\])*`/y],
  ['tok-g', /(?<![\w$)\]])<\/?(?=[A-Za-z>])[\w.:-]*|\/>/y],
  ['tok-a', /[A-Za-z_][\w:-]*(?==[{"'])/y],
  ['tok-n', /\b\d[\d_]*(?:\.\d+)?\b/y],
  [word => keywords.has(word) ? 'tok-k' : /^[A-Z]/.test(word) ? 'tok-t' : '', /[A-Za-z_$][\w$]*(?![\w$]|\s*\()/y],
  [word => keywords.has(word) ? 'tok-k' : 'tok-f', /[A-Za-z_$][\w$]*(?=\s*\()/y],
]

const rules: Record<Exclude<Language, 'text'>, Rule[]> = {
  tsx: script,
  ts: script,
  js: script,
  json: [
    ['tok-a', /"(?:\\.|[^"\\])*"(?=\s*:)/y],
    ['tok-s', /"(?:\\.|[^"\\])*"/y],
    ['tok-n', /-?\b\d+(?:\.\d+)?\b/y],
    ['tok-k', /\b(?:true|false|null)\b/y],
  ],
  sh: [
    ['tok-c', /#[^\n]*/y],
    ['tok-s', /'[^']*'|"(?:\\.|[^"\\])*"/y],
    ['tok-v', /\b[A-Z][A-Z0-9_]*(?==)/y],
    ['tok-o', /(?<=\s)--?[\w-]+/y],
    ['tok-f', /(?<=^|\n|&& |\| )[\w./-]+/y],
  ],
  html: [
    ['tok-c', /<!--[\s\S]*?-->/y],
    ['tok-g', /<\/?[\w-]+|\/?>|<!DOCTYPE[^>]*>/y],
    ['tok-a', /[\w:-]+(?==)/y],
    ['tok-s', /"[^"]*"|'[^']*'/y],
  ],
  css: [
    ['tok-c', /\/\*[\s\S]*?\*\//y],
    ['tok-s', /'[^']*'|"[^"]*"/y],
    ['tok-a', /[\w-]+(?=\s*:)/y],
    ['tok-n', /-?\b\d+(?:\.\d+)?(?:px|rem|em|%|ms|s|vh|vw)?\b/y],
  ],
}

const cache = new Map<string, Token[]>()

/** Splits source into highlighted tokens. Plain text between matches is kept verbatim. */
export function highlight(code: string, language: Language): Token[] {
  const key = language + '\0' + code
  const hit = cache.get(key)
  if (hit) return hit
  const tokens: Token[] = []
  const list = language === 'text' ? [] : rules[language]
  let plain = ''
  let at = 0
  scan: while (at < code.length) {
    for (const [kind, pattern] of list) {
      pattern.lastIndex = at
      const match = pattern.exec(code)
      if (!match || !match[0]) continue
      const text = match[0]
      const name = typeof kind === 'function' ? kind(text) : kind
      if (!name) { plain += text; at += text.length; continue scan }
      if (plain) tokens.push(['', plain]), plain = ''
      tokens.push([name, text])
      at += text.length
      continue scan
    }
    plain += code[at++]
  }
  if (plain) tokens.push(['', plain])
  if (cache.size > 200) cache.delete(cache.keys().next().value!)
  cache.set(key, tokens)
  return tokens
}
