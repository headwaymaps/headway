/* eslint-env node */

import { realpathSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { resolve } from 'node:path';
import type { Plugin } from 'vite';

/*
 * This file runs in a Node context (it's NOT transpiled by Babel), so use only
 * the ES6 features that are supported by your Node version. https://node.green/
 */

// Configuration for your app
// https://v2.quasar.dev/quasar-cli-vite/quasar-config-js

import { defineConfig } from '#q-app/wrappers';

// Where `yarn dev` proxies the backend services. Point it at a local stack with
// e.g. HEADWAY_HOST=http://localhost:8080 yarn dev
const HEADWAY_HOST = process.env.HEADWAY_HOST ?? 'https://maps.earth';

//   HEADWAY_HOST=http://localhost:8080 HEADWAY_TRAVELMUX_HOST=http://localhost:8000 yarn dev
const HEADWAY_TRAVELMUX_HOST = process.env.HEADWAY_TRAVELMUX_HOST;
const travelmuxProxy = HEADWAY_TRAVELMUX_HOST
  ? {
      target: HEADWAY_TRAVELMUX_HOST,
      rewrite: (path: string) => path.replace(/^\/travelmux/, ''),
    }
  : { target: HEADWAY_HOST };

//   HEADWAY_VALHALLA_HOST=http://localhost:8002 yarn dev
const HEADWAY_VALHALLA_HOST = process.env.HEADWAY_VALHALLA_HOST;
const valhallaProxy = HEADWAY_VALHALLA_HOST
  ? {
      target: HEADWAY_VALHALLA_HOST,
      rewrite: (path: string) => path.replace(/^\/valhalla/, ''),
    }
  : { target: HEADWAY_HOST };

//   HEADWAY_GEOCODER_HOST=http://localhost:8001 yarn dev
const HEADWAY_GEOCODER_HOST = process.env.HEADWAY_GEOCODER_HOST;
const geocoderProxy = HEADWAY_GEOCODER_HOST
  ? {
      target: HEADWAY_GEOCODER_HOST,
      rewrite: (path: string) => path.replace(/^\/pelias/, ''),
    }
  : { target: HEADWAY_HOST };

// contrib/compare-routes, which serves the trip corpus for the directions page's debug tools.
const HEADWAY_COMPARE_ROUTES_HOST =
  process.env.HEADWAY_COMPARE_ROUTES_HOST ?? 'http://127.0.0.1:8431';

// Render the Rust style locally, while its tiles, sprites, and fonts continue through the
// /tileserver proxy. This makes it possible to iterate on a style against upstream world data:
// changing maplibre-style/src recompiles the style and redraws the map.
//   HEADWAY_LOCAL_STYLE=1 yarn dev
const LOCAL_STYLE_ENABLED = process.env.HEADWAY_LOCAL_STYLE === '1';
const REPO_ROOT = resolve(__dirname, '../../..');
const MAPLIBRE_STYLE_DIR = resolve(
  REPO_ROOT,
  'services/tileserver/maplibre-style',
);
const MAPLIBRE_STYLE_SOURCE_DIR = resolve(MAPLIBRE_STYLE_DIR, 'src');
const MAPLIBRE_STYLE_INPUTS = [
  MAPLIBRE_STYLE_SOURCE_DIR,
  resolve(MAPLIBRE_STYLE_DIR, 'Cargo.toml'),
  resolve(REPO_ROOT, 'Cargo.toml'),
  resolve(REPO_ROOT, 'Cargo.lock'),
];

function renderLocalStyle(): string {
  return execFileSync(
    'cargo',
    [
      'run',
      '--locked',
      '--quiet',
      '-p',
      'maplibre-style',
      '--bin',
      'headway-style',
      'v5',
    ],
    { cwd: REPO_ROOT, encoding: 'utf8' },
  );
}

// Sprites and fonts come from a martin serving ./services/tileserver/assets, so new
// sprites show up without publishing them, while tiles still come from upstream.
//   HEADWAY_LOCAL_STYLE=1 HEADWAY_LOCAL_ASSETS=http://localhost:8095 yarn dev
const LOCAL_ASSETS_HOST = process.env.HEADWAY_LOCAL_ASSETS;

// The page the browser opens to once the dev server is up, rather than the site root.
//   HEADWAY_DEV_OPEN_PATH=/directions/transit/... yarn dev
const DEV_OPEN_PATH = process.env.HEADWAY_DEV_OPEN_PATH;

const SPRITES_DIR = resolve(__dirname, '../../tileserver/assets/sprites');

// The worktree shares dependencies with the main checkout through a node_modules
// symlink. Vite resolves Quasar's web fonts to that real path, which must be
// explicitly allowed in addition to this worktree's app directory.
const VITE_FS_ALLOW = [
  __dirname,
  realpathSync(resolve(__dirname, 'node_modules')),
  SPRITES_DIR,
];

const localStylePlugin: Plugin = {
  name: 'headway-local-style',
  configureServer(server) {
    server.watcher.add(SPRITES_DIR);

    if (!LOCAL_STYLE_ENABLED) {
      return;
    }

    let renderedStyle = renderLocalStyle();

    server.middlewares.use((request, response, next) => {
      if (request.url?.split('?')[0] !== '/local-style/basic-v5.json') {
        next();
        return;
      }

      // maplibre rejects a relative sprite URL outright, so serve an absolute one.
      const origin = `http://${request.headers.host}`;

      const style = JSON.parse(renderedStyle);
      for (const source of Object.values(style.sources) as Array<{
        url?: string;
      }>) {
        if (source.url?.startsWith('/')) {
          source.url = `/tileserver${source.url}`;
        }
      }
      const assetPrefix = LOCAL_ASSETS_HOST ? '/local-assets' : '/tileserver';
      style.sprite = `${origin}${assetPrefix}${style.sprite}`;
      style.glyphs = `${origin}${assetPrefix}${style.glyphs}`;

      response.setHeader('Content-Type', 'application/json');
      response.setHeader('Cache-Control', 'no-store');
      response.end(JSON.stringify(style));
    });

    server.watcher.add(MAPLIBRE_STYLE_INPUTS);
    server.watcher.on('all', (_event, path) => {
      if (
        path === MAPLIBRE_STYLE_SOURCE_DIR ||
        path.startsWith(`${MAPLIBRE_STYLE_SOURCE_DIR}/`) ||
        MAPLIBRE_STYLE_INPUTS.includes(path)
      ) {
        try {
          renderedStyle = renderLocalStyle();
        } catch {
          server.config.logger.error(
            'maplibre-style failed to render the style; serving the last good one',
          );
          return;
        }
        server.ws.send({ type: 'full-reload' });
      }
    });
  },
};

export default defineConfig((/* ctx */) => {
  return {
    eslint: {
      // fix: true,
      // include = [],
      // exclude = [],
      // rawOptions = {},
      warnings: true,
      errors: true,
    },

    // https://v2.quasar.dev/quasar-cli-vite/prefetch-feature
    // preFetch: true,

    // app boot file (/src/boot)
    // --> boot files are part of "main.js"
    // https://v2.quasar.dev/quasar-cli-vite/boot-files
    boot: ['config', 'i18n'],

    // https://v2.quasar.dev/quasar-cli-vite/quasar-config-js#css
    css: ['app.scss'],

    // https://github.com/quasarframework/quasar/tree/dev/extras
    extras: [
      // 'ionicons-v4',
      // 'mdi-v5',
      // 'fontawesome-v6',
      // 'eva-icons',
      // 'themify',
      // 'line-awesome',
      // 'roboto-font-latin-ext', // this or either 'roboto-font', NEVER both!

      'roboto-font', // optional, you are not bound to it
      'material-icons', // optional, you are not bound to it
    ],

    // Full list of options: https://v2.quasar.dev/quasar-cli-vite/quasar-config-js#build
    build: {
      env: {
        HEADWAY_LOCAL_STYLE: String(LOCAL_STYLE_ENABLED),
        // Set by contrib/compare-routes, for its page comparing several routers.
        HEADWAY_COMPARE_ROUTES: process.env.HEADWAY_COMPARE_ROUTES ?? '',
      },
      target: {
        browser: ['es2019', 'edge88', 'firefox78', 'chrome87', 'safari13.1'],
        node: 'node16',
      },

      typescript: {
        strict: true,
        vueShim: true,
        // extendsTsConfig (tsConfig) {}
      },

      vueRouterMode: 'history', // available values: 'hash', 'history'
      // Dev: Use this where we don't have mod_rewrite, otherwise refreshing page with path 404's
      // vueRouterMode: 'hash',

      // vueRouterBase,
      // vueDevtools,
      // vueOptionsAPI: false,

      // rebuildCache: true, // rebuilds Vite/linter/etc cache on startup

      // publicPath: '/',
      // analyze: true,
      // env: {},
      // rawDefine: {}
      // ignorePublicFolder: true,
      // minify: false,
      // polyfillModulePreload: true,
      // distDir

      // Quasar can only open the site root, but Vite opens a path at whatever port it settles on.
      extendViteConf(viteConf) {
        if (DEV_OPEN_PATH) {
          viteConf.server = { ...viteConf.server, open: DEV_OPEN_PATH };
        }
      },
      // viteVuePluginOptions: {},

      vitePlugins: [
        localStylePlugin,
        [
          'vite-plugin-checker',
          {
            vueTsc: true,
            eslint: {
              lintCommand:
                'eslint -c ./eslint.config.mjs "./src/**/*.{ts,js,mjs,cjs,vue}"',
              useFlatConfig: true,
            },
          },
          { server: false },
        ],
      ],
    },

    // Full list of options: https://v2.quasar.dev/quasar-cli-vite/quasar-config-js#devServer
    devServer: {
      fs: {
        allow: VITE_FS_ALLOW,
      },
      // Keep port fallback and browser opening on the same loopback interface.
      // Otherwise a service bound to 127.0.0.1 (for example Valhalla) can occupy
      // a port that Vite only probes over IPv6, and the opened localhost URL
      // reaches that other service instead of this dev server.
      host: '127.0.0.1',
      // https: true
      open: !DEV_OPEN_PATH, // opens browser window automatically
      proxy: {
        ...(LOCAL_ASSETS_HOST && {
          '/local-assets': {
            changeOrigin: true,
            target: LOCAL_ASSETS_HOST,
            rewrite: (path: string) => path.replace(/^\/local-assets/, ''),
          },
        }),
        '/tileserver': {
          // martin tileserver needs to receive headers in order to expand relative paths to the right
          // protocol+host
          xfwd: true,
          changeOrigin: true,
          target: HEADWAY_HOST,
          // target: 'http://localhost:8000',
          // rewrite: (path) => path.replace(/^\/tileserver/, ''),
        },
        '/pelias': {
          changeOrigin: true,
          ...geocoderProxy,
        },
        '/geocode': {
          changeOrigin: true,
          target: HEADWAY_HOST,
        },
        '/travelmux': {
          changeOrigin: true,
          ...travelmuxProxy,
        },
        '/valhalla': {
          changeOrigin: true,
          ...valhallaProxy,
        },
        '/compare-routes': {
          changeOrigin: true,
          target: HEADWAY_COMPARE_ROUTES_HOST,
          rewrite: (path: string) => path.replace(/^\/compare-routes/, ''),
        },
        '/transit-zoner': {
          changeOrigin: true,
          target: HEADWAY_HOST,
          // target: 'http://127.0.0.1:8420',
          // rewrite: (path) => path.replace(/^\/transit-zoner/, ''),
        },
      },
    },

    // https://v2.quasar.dev/quasar-cli-vite/quasar-config-js#framework
    framework: {
      config: {},

      // iconSet: 'material-icons', // Quasar icon set
      // lang: 'en-US', // Quasar language pack

      // For special cases outside of where the auto-import strategy can have an impact
      // (like functional components as one of the examples),
      // you can manually specify Quasar components/directives to be available everywhere:
      //
      // components: [],
      // directives: [],

      // Quasar plugins
      plugins: [],
    },

    // animations: 'all', // --- includes all animations
    // https://v2.quasar.dev/options/animations
    animations: [],

    // https://v2.quasar.dev/quasar-cli-vite/quasar-config-js#sourcefiles
    // sourceFiles: {
    //   rootComponent: 'src/App.vue',
    //   router: 'src/router/index',
    //   store: 'src/store/index',
    //   registerServiceWorker: 'src-pwa/register-service-worker',
    //   serviceWorker: 'src-pwa/custom-service-worker',
    //   pwaManifestFile: 'src-pwa/manifest.json',
    //   electronMain: 'src-electron/electron-main',
    //   electronPreload: 'src-electron/electron-preload'
    // },

    // https://v2.quasar.dev/quasar-cli-vite/developing-ssr/configuring-ssr
    ssr: {
      // ssrPwaHtmlFilename: 'offline.html', // do NOT use index.html as name!
      // will mess up SSR

      // extendSSRWebserverConf (esbuildConf) {},
      // extendPackageJson (json) {},

      pwa: false,

      // manualStoreHydration: true,
      // manualPostHydrationTrigger: true,

      prodPort: 3000, // The default port that the production server should use
      // (gets superseded if process.env.PORT is specified at runtime)

      middlewares: [
        'render', // keep this as last one
      ],
    },

    // https://v2.quasar.dev/quasar-cli-vite/developing-pwa/configuring-pwa
    pwa: {
      workboxMode: 'generateSW', // or 'injectManifest'
      injectPwaMetaTags: true,
      swFilename: 'sw.js',
      manifestFilename: 'manifest.json',
      useCredentialsForManifestTag: false,
      // extendGenerateSWOptions (cfg) {}
      // extendInjectManifestOptions (cfg) {},
      // extendManifestJson (json) {}
      // extendPWACustomSWConf (esbuildConf) {}
    },

    // Full list of options: https://v2.quasar.dev/quasar-cli-vite/developing-cordova-apps/configuring-cordova
    cordova: {
      // noIosLegacyBuildFlag: true, // uncomment only if you know what you are doing
    },

    // Full list of options: https://v2.quasar.dev/quasar-cli-vite/developing-capacitor-apps/configuring-capacitor
    capacitor: {
      hideSplashscreen: true,
    },

    // Full list of options: https://v2.quasar.dev/quasar-cli-vite/developing-electron-apps/configuring-electron
    electron: {
      // extendElectronMainConf (esbuildConf)
      // extendElectronPreloadConf (esbuildConf)

      inspectPort: 5858,

      bundler: 'packager', // 'packager' or 'builder'

      packager: {
        // https://github.com/electron-userland/electron-packager/blob/master/docs/api.md#options
        // OS X / Mac App Store
        // appBundleId: '',
        // appCategoryType: '',
        // osxSign: '',
        // protocol: 'myapp://path',
        // Windows only
        // win32metadata: { ... }
      },

      builder: {
        // https://www.electron.build/configuration/configuration

        appId: 'headway-frontend',
      },
    },

    // Full list of options: https://v2.quasar.dev/quasar-cli-vite/developing-browser-extensions/configuring-bex
    bex: {
      contentScripts: ['my-content-script'],

      // extendBexScriptsConf (esbuildConf) {}
      // extendBexManifestJson (json) {}
    },
  };
});
