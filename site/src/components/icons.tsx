import type { Stateless } from 'ajo'
import type { Slug } from '../platform'

type Args = { class?: string }

const Icon: Stateless<Args & { children?: unknown }> = ({ class: name, children }) => (
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="20" height="20" class={name ?? 'icon'} fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
    {children}
  </svg>
)

export const Arrow = () => <Icon class="arrow"><path d="M4 12h16m-6-6 6 6-6 6" /></Icon>

const paths = {
  stack: 'M2 7l10-5 10 5-10 5zM2 12l10 5 10-5M2 17l10 5 10-5',
  ajo: 'M4 4h16q2 0 2 2v12q0 2-2 2H4q-2 0-2-2V6q0-2 2-2zM2 9h20M6 6.5h.1M9 6.5h.1M9 9v11',
  kit: 'M3 7l9-5 9 5v10l-9 5-9-5zM3 7l9 5 9-5M12 12v10M7.5 4.5l9 5v4',
  engine: 'M7 5h10q2 0 2 2v10q0 2-2 2H7q-2 0-2-2V7q0-2 2-2zM9 9h6v6H9zM9 2v3m6-3v3M9 19v3m6-3v3M2 9h3m-3 6h3M19 9h3m-3 6h3',
  server: 'M4 4h16q2 0 2 2v3q0 2-2 2H4q-2 0-2-2V6q0-2 2-2zM4 13h16q2 0 2 2v3q0 2-2 2H4q-2 0-2-2v-3q0-2 2-2zM6 7.5h.3M6 16.5h.3M16 7.5h2M16 16.5h2',
}

export const LayerIcon = ({ name }: { name: Slug | 'stack' }) => (
  <Icon class="layer-icon"><path d={paths[name]} /></Icon>
)

export const Sun: Stateless<Args> = args => (
  <Icon {...args}>
    <circle cx="12" cy="12" r="4.2" />
    <path d="M12 2.5v2M12 19.5v2M4.6 4.6l1.4 1.4M18 18l1.4 1.4M2.5 12h2M19.5 12h2M4.6 19.4 6 18M18 6l1.4-1.4" />
  </Icon>
)

export const Moon: Stateless<Args> = args => (
  <Icon {...args}>
    <path d="M20 14.6A8.2 8.2 0 0 1 9.4 4a8.2 8.2 0 1 0 10.6 10.6Z" />
  </Icon>
)

export const Search: Stateless<Args> = args => (
  <Icon {...args}>
    <circle cx="10.8" cy="10.8" r="6.3" />
    <path d="m15.5 15.5 4.8 4.8" />
  </Icon>
)

export const Menu: Stateless<Args> = args => (
  <Icon {...args}>
    <path d="M4 8h16M4 16h16" />
  </Icon>
)

export const Close: Stateless<Args> = args => (
  <Icon {...args}>
    <path d="m6 6 12 12M18 6 6 18" />
  </Icon>
)

export const Copy: Stateless<Args> = args => (
  <Icon {...args}>
    <rect x="8.5" y="8.5" width="11" height="11" rx="2.5" />
    <path d="M15.5 8.5V6.8A2.3 2.3 0 0 0 13.2 4.5H6.8A2.3 2.3 0 0 0 4.5 6.8v6.4a2.3 2.3 0 0 0 2.3 2.3h1.7" />
  </Icon>
)

export const Check: Stateless<Args> = args => (
  <Icon {...args}>
    <path d="m5 12.5 4.3 4.3L19 7.2" />
  </Icon>
)

export const GitHub: Stateless<Args> = ({ class: name }) => (
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="20" height="20" class={name ?? 'icon'} fill="currentColor" aria-hidden="true">
    <path d="M12 2.2a9.9 9.9 0 0 0-3.13 19.3c.5.09.68-.21.68-.48v-1.7c-2.76.6-3.34-1.33-3.34-1.33-.45-1.15-1.1-1.46-1.1-1.46-.9-.62.07-.6.07-.6 1 .07 1.52 1.02 1.52 1.02.89 1.52 2.33 1.08 2.9.83.09-.65.35-1.08.63-1.33-2.2-.25-4.52-1.1-4.52-4.9 0-1.08.39-1.97 1.02-2.66-.1-.25-.44-1.26.1-2.63 0 0 .83-.27 2.72 1.02a9.4 9.4 0 0 1 4.95 0c1.89-1.29 2.72-1.02 2.72-1.02.54 1.37.2 2.38.1 2.63.63.7 1.02 1.58 1.02 2.66 0 3.81-2.33 4.65-4.54 4.9.36.3.68.92.68 1.85v2.74c0 .27.18.58.69.48A9.9 9.9 0 0 0 12 2.2Z" />
  </svg>
)
