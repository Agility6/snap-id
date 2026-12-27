import { defineConfig } from 'astro/config';

export default defineConfig({
  output: 'static',
  // public/photos1 contains camera originals. Only ship prepared web assets.
  publicDir: './static',
  i18n: {
    locales: ['zh-CN', 'en'],
    defaultLocale: 'zh-CN',
    routing: { prefixDefaultLocale: false },
  },
  devToolbar: { enabled: false },
});
