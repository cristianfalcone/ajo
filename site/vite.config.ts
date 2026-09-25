import { defineConfig } from 'vite'
import { kit } from 'ajo-kit/vite'

export default defineConfig({
  plugins: [...kit()],
  optimizeDeps: { exclude: ['ajo-kit/client'] },
})
