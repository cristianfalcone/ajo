import { defineConfig } from 'vite'
import { kit } from 'ajo-kit/vite'
import unocss from 'unocss/vite'

export default defineConfig({
  plugins: [...kit(), unocss()],
  optimizeDeps: { exclude: ['ajo-kit/client'] },
})
