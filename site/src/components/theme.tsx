import type { Stateful } from 'ajo'
import { scheme, storage } from 'ajo-cloves'
import { Moon, Sun } from './icons'

/**
 * Switches between the ivory (light) and black-suit (dark) themes. The system
 * preference applies until a choice is saved; CSS shows the matching icon
 * before hydration, so the server never has to guess.
 */
const ThemeToggle: Stateful<{}, 'span'> = function* () {

  const system = scheme(this)
  const saved = storage(this, { key: () => 'theme', fallback: 'system' })
  const dark = () => saved.value === 'dark' || (saved.value !== 'light' && system.dark)

  const toggle = () => {
    const next = dark() ? 'light' : 'dark'
    saved.set(next)
    document.documentElement.classList.remove('light', 'dark')
    document.documentElement.classList.add(next)
    this.next()
  }

  while (true) yield (
    <button type="button" class="icon-button theme-toggle" aria-label="Dark theme" aria-pressed={dark() ? 'true' : 'false'} set:onclick={toggle}>
      <Sun class="icon icon-sun" />
      <Moon class="icon icon-moon" />
    </button>
  )
}

ThemeToggle.is = 'span'
ThemeToggle.attrs = { class: 'contents' }

export default ThemeToggle
