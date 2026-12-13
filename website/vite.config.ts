import { resolve } from 'node:path'
import tailwindcss from '@tailwindcss/vite'
import react from '@vitejs/plugin-react'
import { defineConfig } from 'vite'

export default defineConfig({
  plugins: [react(), tailwindcss()],
  input: {
    home: resolve(import.meta.dirname, 'index.html'),
    terms: resolve(import.meta.dirname, 'terms/index.html'),
    privacy: resolve(import.meta.dirname, 'privacy/index.html'),
  },
})
