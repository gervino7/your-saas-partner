import { defineConfig, loadEnv, type Plugin } from "vite";
import react from "@vitejs/plugin-react-swc";
import path from "path";
import { componentTagger } from "lovable-tagger";
import { VitePWA } from "vite-plugin-pwa";


// Politique de sécurité du contenu (constat M-05), ajoutée au site publié
// seulement : l'aperçu de développement en a besoin d'autres (rechargement à
// chaud). N'autorise que ce que l'application utilise : son propre domaine,
// Supabase (API, temps réel, fichiers), les polices Google.
function politiqueDeSecurite(supabaseUrl: string): Plugin {
  const supa = supabaseUrl.replace(/\/$/, "");
  const supaWs = supa.replace(/^https:/, "wss:");
  const csp = [
    "default-src 'self'",
    "script-src 'self'",
    "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com",
    "font-src 'self' data: https://fonts.gstatic.com",
    `img-src 'self' data: blob: https:`,
    `connect-src 'self' ${supa} ${supaWs}`,
    `frame-src 'self' blob: ${supa}`,
    `media-src 'self' blob: ${supa}`,
    "worker-src 'self' blob:",
    "manifest-src 'self'",
    "object-src 'none'",
    "base-uri 'self'",
    "form-action 'self'",
    "upgrade-insecure-requests",
  ].join("; ");
  return {
    name: "politique-de-securite",
    apply: "build",
    transformIndexHtml(html) {
      return html.replace(
        "<head>",
        `<head>\n    <meta http-equiv="Content-Security-Policy" content="${csp}" />\n    <meta name="referrer" content="strict-origin-when-cross-origin" />`,
      );
    },
  };
}

// https://vitejs.dev/config/
export default defineConfig(({ mode }) => ({
  // (loadEnv lit VITE_SUPABASE_URL dans .env au moment de la construction)
  server: {
    host: "::",
    port: 8080,
    hmr: {
      overlay: false,
    },
  },
  plugins: [
    react(),
    mode === "development" && componentTagger(),
    politiqueDeSecurite(loadEnv(mode, process.cwd(), "").VITE_SUPABASE_URL ?? ""),
    VitePWA({
      registerType: "autoUpdate",
      includeAssets: ["favicon.ico", "icon-192.png", "icon-512.png"],
      manifest: false, // using public/manifest.json
      workbox: {
        clientsClaim: true,
        skipWaiting: true,
        cleanupOutdatedCaches: true,
        maximumFileSizeToCacheInBytes: 5 * 1024 * 1024,
        navigateFallbackDenylist: [/^\/~oauth/, /^\/portal\//, /^\/survey\//],
        runtimeCaching: [
          // App shell: Cache First
          {
            urlPattern: /\.(js|css|woff2?|ttf|otf)$/,
            handler: "CacheFirst",
            options: {
              cacheName: "app-shell",
              expiration: { maxEntries: 100, maxAgeSeconds: 30 * 24 * 60 * 60 },
            },
          },
          // Les réponses de l'API (données des cabinets, filtrées par compte) ne
          // sont PAS mises en cache : elles survivraient à la déconnexion et
          // seraient lisibles par le compte suivant sur le même poste.
          // Images: Stale While Revalidate
          {
            urlPattern: /\.(png|jpg|jpeg|gif|webp|svg|ico)$/,
            handler: "StaleWhileRevalidate",
            options: {
              cacheName: "images",
              expiration: { maxEntries: 100, maxAgeSeconds: 7 * 24 * 60 * 60 },
            },
          },
        ],
      },
    }),
  ].filter(Boolean),
  resolve: {
    alias: {
      "@": path.resolve(__dirname, "./src"),
    },
  },
}));
