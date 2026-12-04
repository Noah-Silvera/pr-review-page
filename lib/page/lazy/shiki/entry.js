import { createHighlighterCoreSync } from 'shiki/core'
import { createJavaScriptRegexEngine } from 'shiki/engine/javascript'
import githubLight from '@shikijs/themes/github-light'
import githubDark from '@shikijs/themes/github-dark'
import ruby from '@shikijs/langs/ruby'
import erb from '@shikijs/langs/erb'
import html from '@shikijs/langs/html'
import javascript from '@shikijs/langs/javascript'
import yaml from '@shikijs/langs/yaml'
import scss from '@shikijs/langs/scss'
import css from '@shikijs/langs/css'
import json from '@shikijs/langs/json'
import markdown from '@shikijs/langs/markdown'
import shellscript from '@shikijs/langs/shellscript'
import sql from '@shikijs/langs/sql'

const highlighter = createHighlighterCoreSync({
  themes: [githubLight, githubDark],
  langs: [ruby, erb, html, javascript, yaml, scss, css, json, markdown, shellscript, sql],
  engine: createJavaScriptRegexEngine()
})

const LANGS = new Set(['ruby', 'erb', 'html', 'javascript', 'yaml', 'scss', 'css', 'json', 'markdown', 'shellscript', 'sql'])

const OPTIONS = { themes: { light: 'github-light', dark: 'github-dark' }, defaultColor: false }

function runsOf(line) {
  const runs = []
  for (const token of line) {
    const light = (token.htmlStyle && token.htmlStyle['--shiki-light']) || null
    const dark = (token.htmlStyle && token.htmlStyle['--shiki-dark']) || null
    const last = runs[runs.length - 1]
    if (last && last[1] === light && last[2] === dark) last[0] += token.content
    else runs.push([token.content, light, dark])
  }
  return runs
}

function tokens(text, lang) {
  if (!LANGS.has(lang)) return null
  return highlighter.codeToTokens(text, { lang, ...OPTIONS }).tokens.map(runsOf)
}

function tokenChunk(text, lang, state) {
  if (!LANGS.has(lang)) return null
  const result = highlighter.codeToTokens(text, { lang, ...OPTIONS, grammarState: state || undefined })
  return { lines: result.tokens.map(runsOf), state: highlighter.getLastGrammarState(result.tokens) }
}

window.ReviewShiki = { tokens, tokenChunk }
