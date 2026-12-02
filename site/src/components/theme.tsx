import type { Stateful } from 'ajo'
import { daylight } from '../cloves'
import { Moon, Sun } from './icons'

/**
 * Switches between the ivory (light) and black-suit (dark) themes. The page's
 * theme is the class on <html>: the system preference applies until a choice
 * is saved, and CSS shows the matching icon before hydration, so the server
 * never has to guess.
 */
const ThemeToggle: Stateful<{}, 'span'> = function* () {

  const light = daylight(this)

  const toggle = () => {
    const next = light.day ? 'dark' : 'light'
    try { localStorage.setItem('theme', next) } catch {}
    document.documentElement.classList.remove('light', 'dark')
    document.documentElement.classList.add(next)
  }

  while (true) yield (
    <button type="button" class="icon-button theme-toggle" aria-label="Dark theme" aria-pressed={light.day ? 'false' : 'true'} set:onclick={toggle}>
      <Sun class="icon icon-sun" />
      <Moon class="icon icon-moon" />
    </button>
  )
}

ThemeToggle.is = 'span'
ThemeToggle.attrs = { class: 'contents' }

export default ThemeToggle
