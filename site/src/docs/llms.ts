import { origin, summary } from '../head.ts'
import { repository } from '../site.ts'
import { sections } from './nav.ts'

/** GET /llms.txt: the documentation in the llmstxt.org shape, one link list per sidebar section. */
export const llms = [
  '# Ajo',
  '',
  `> ${summary}`,
  '',
  `Ajo TSX is not React. The ajo package ships its rules for writing components as LLMs.md: read node_modules/ajo/LLMs.md in a project, or [LLMs.md](${repository}/blob/main/packages/ajo/LLMs.md) in the Ajo repository.`,
  ...sections.flatMap(section => [
    '',
    `## ${section.title}`,
    '',
    ...section.pages.map(doc => `- [${doc.title}](${origin}${doc.href}): ${doc.description}`),
  ]),
  '',
].join('\n')
