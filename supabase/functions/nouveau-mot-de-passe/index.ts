// Nouveau mot de passe après « mot de passe oublié » (constat M-01).
//
// La page de réinitialisation passait directement par le service
// d'authentification : la règle du mot de passe n'était vérifiée que dans le
// navigateur. Ici, elle est vérifiée par le serveur avant le changement.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.95.3";
import { corsFor, jsonResponse } from "../_shared/strict-cors.ts";
import { reglesNonRespectees } from "../_shared/password-rules.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: corsFor(req) });
  if (req.method !== "POST") return jsonResponse(req, 405, { error: "methode" });

  const url = Deno.env.get("SUPABASE_URL")!;
  try {
    const authHeader = req.headers.get("Authorization");
    if (!authHeader?.startsWith("Bearer ")) return jsonResponse(req, 401, { error: "non_authentifie" });

    // La session ouverte par le lien de réinitialisation reçu par courriel.
    const user = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, {
      global: { headers: { Authorization: authHeader } },
    });
    const { data: u } = await user.auth.getUser();
    const userId = u?.user?.id;
    if (!userId) return jsonResponse(req, 401, { error: "non_authentifie" });

    const body = await req.json().catch(() => ({}));
    const nouveau = typeof body?.nouveau === "string" ? body.nouveau : "";
    const manquent = reglesNonRespectees(nouveau);
    if (manquent.length > 0 || nouveau.length > 72) {
      return jsonResponse(req, 400, { error: "mot_de_passe_faible", regles: manquent });
    }

    const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
    const { error } = await admin.auth.admin.updateUserById(userId, { password: nouveau });
    if (error) {
      console.error("nouveau-mot-de-passe: mise à jour refusée");
      return jsonResponse(req, 500, { error: "erreur_interne" });
    }
    return jsonResponse(req, 200, { success: true });
  } catch (_e) {
    console.error("nouveau-mot-de-passe: erreur interne");
    return jsonResponse(req, 500, { error: "erreur_interne" });
  }
});
