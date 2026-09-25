import type { Stateless } from 'ajo'

type Args = { id: string; class?: string; label?: string }

/**
 * The Ajo mark: the letters are a face ("a" and "o" are the eyes, "j" is the
 * nose) above a smile. Its paint comes from theme tokens: satin gold on the
 * dark theme, navy ink with a gilded smile on the light theme.
 */
export const Logo: Stateless<Args> = ({ id, class: name, label }) => (
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="36 36 754 594" width="50" height="39" class={name ?? 'logo'} role={label ? 'img' : undefined} aria-label={label} aria-hidden={label ? undefined : 'true'}>
    <defs>
      <linearGradient id={`${id}-face`} gradientUnits="userSpaceOnUse" x1="40" y1="20" x2="760" y2="460">
        <stop offset="0" style="stop-color: var(--mark-1)" />
        <stop offset="0.3" style="stop-color: var(--mark-2)" />
        <stop offset="0.55" style="stop-color: var(--mark-3)" />
        <stop offset="0.78" style="stop-color: var(--mark-2)" />
        <stop offset="1" style="stop-color: var(--mark-4)" />
      </linearGradient>
      <linearGradient id={`${id}-smile`} gradientUnits="userSpaceOnUse" x1="200" y1="500" x2="630" y2="630">
        <stop offset="0" style="stop-color: var(--gold-2)" />
        <stop offset="0.35" style="stop-color: var(--gold-3)" />
        <stop offset="0.7" style="stop-color: var(--gold-5)" />
        <stop offset="1" style="stop-color: var(--gold-6)" />
      </linearGradient>
    </defs>
    <g fill="none" stroke={`url(#${id}-face)`} stroke-width="46" stroke-linecap="round">
      <circle cx="200" cy="200" r="133" />
      <path d="M333 67V333" />
      <path d="M413 67V380A57 57 0 0 1 356 437" />
      <circle cx="626" cy="200" r="133" />
    </g>
    <path d="M208 522.5A300 300 0 0 0 618 522.5" fill="none" stroke={`url(#${id}-smile)`} stroke-width="37" stroke-linecap="round" />
  </svg>
)
