// Export de sauvegarde hebdomadaire, appelé par la tâche GitHub
// .github/workflows/sauvegarde-hebdomadaire.yml (script SQL 55).
//
// Pas de compte utilisateur ici : l'appel est gardé par la clé
// CLE_EXPORT_SAUVEGARDE (secret du projet), comparée en temps constant.
// Lecture seule. Aucune donnée n'est écrite dans les journaux.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });

async function cleValide(recue: string | null): Promise<boolean> {
  const attendue = Deno.env.get("CLE_EXPORT_SAUVEGARDE") ?? "";
  if (attendue.length < 32 || !recue) return false;
  // Comparaison des empreintes : même durée quelle que soit la clé reçue.
  const enc = new TextEncoder();
  const [a, b] = await Promise.all([
    crypto.subtle.digest("SHA-256", enc.encode(attendue)),
    crypto.subtle.digest("SHA-256", enc.encode(recue)),
  ]);
  const x = new Uint8Array(a), y = new Uint8Array(b);
  let diff = 0;
  for (let i = 0; i < x.length; i++) diff |= x[i] ^ y[i];
  return diff === 0;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json(405, { error: "methode" });
  if (!(await cleValide(req.headers.get("x-cle-export")))) {
    return json(401, { error: "cle" });
  }

  const admin = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
  );

  try {
    const body = await req.json().catch(() => ({}));

    if (body?.action === "inventaire") {
      const { data, error } = await admin.rpc("sauvegarde_inventaire");
      if (error) return json(500, { error: "inventaire" });
      return json(200, data);
    }

    if (body?.action === "table") {
      const nom = String(body?.nom ?? "");
      const depuis = Number.isInteger(body?.depuis) ? body.depuis : 0;
      const combien = Number.isInteger(body?.combien) ? body.combien : 1000;
      const { data, error } = await admin.rpc("sauvegarde_table", {
        _nom: nom,
        _depuis: depuis,
        _combien: combien,
      });
      if (error) return json(400, { error: "table" });
      return json(200, { lignes: data });
    }

    if (body?.action === "fichier") {
      const compartiment = String(body?.compartiment ?? "");
      const chemin = String(body?.chemin ?? "");
      if (!compartiment || !chemin || chemin.includes("..")) {
        return json(400, { error: "fichier" });
      }
      const { data, error } = await admin.storage
        .from(compartiment)
        .createSignedUrl(chemin, 300); // 5 minutes, le temps du téléchargement
      if (error || !data?.signedUrl) return json(404, { error: "fichier" });
      return json(200, { url: data.signedUrl });
    }

    return json(400, { error: "action" });
  } catch (_e) {
    console.error("export-sauvegarde: erreur interne");
    return json(500, { error: "interne" });
  }
});
