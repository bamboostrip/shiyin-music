import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { traditionalLocalePlugin } from '../dev/i18n/traditionalLocalePlugin.mjs';
import { icuFoliaDataPlugin } from '../dev/icuFolia/icuFoliaDataPlugin.mjs';
import { nebbiaStrokesPlugin } from '../dev/nebbia/nebbiaStrokesPlugin.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));

// Standalone bundle: only the visualizer runtime, driven by the host bridge.
export default defineConfig({
    root: path.resolve(here, '..'),
    base: './',
    plugins: [traditionalLocalePlugin(), icuFoliaDataPlugin(), nebbiaStrokesPlugin(), react()],
    build: {
        outDir: path.resolve(here, '../dist-embed'),
        emptyOutDir: true,
        target: 'es2022',
        cssCodeSplit: false,
        reportCompressedSize: false,
        chunkSizeWarningLimit: 6000,
        rollupOptions: {
            input: path.resolve(here, 'embed.html'),
        },
    },
});
