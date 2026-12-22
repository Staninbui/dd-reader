import { defineConfig } from 'vite';
export default defineConfig({
  base: './',
  root: '.',
  publicDir: 'public',
  build: { outDir: 'dist', emptyOutDir: true, target: 'es2023', chunkSizeWarningLimit: 2000 },
  server: { port: 5173, strictPort: true },
});
