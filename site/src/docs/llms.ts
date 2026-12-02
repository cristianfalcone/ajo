import { origin, summary } from '../head.ts'
import { repository } from '../site.ts'
import { sections } from './nav.ts'

/** GET /llms.txt: the documentation in the llmstxt.org shape, one link list per sidebar section. */
export const llms = [
  '# Ajo',
  '',
  `> ${summary}`,
  '',
  `Essential rules for AI agents: Ajo TSX is not React. Use class (not className), style as a string, and DOM property handlers like set:onclick. Stateful components are JavaScript generators that hold state in local variables, re-render with this.next(), and clean up with this.signal. Always read node_modules/ajo/LLMs.md inside a project, or [packages/ajo/LLMs.md](${repository}/blob/main/packages/ajo/LLMs.md) in the monorepo, before writing components.`,
  '',
  `Commands and runtimes: use pnpm and pnpm kit <command> (never npx or npm install). Node 22.18+ runs development, builds, and tests only; production Kit apps run exclusively on Ajo Engine (Linux x64) with no Node built-ins. Every command in ajo-kit-server supports --json with stable error codes. For the full documentation in a single Markdown file, fetch ${origin}/llms-full.txt.`,
  ...sections.flatMap(section => [
    '',
    `## ${section.title}`,
    '',
    ...section.pages.map(doc => `- [${doc.title}](${origin}${doc.href}): ${doc.description}`),
  ]),
  '',
].join('\n')
