// Réinitialiser la double authentification d'un compte (téléphone perdu).
//
// Réservé aux administrateurs de la plateforme (rôle admin ou owner). Leur
// propre session doit être au niveau aal2 : la base le garantit, car
// is_platform_admin passe par le contrôle verifier_second_facteur (script 56).
// La personne enregistrera une nouvelle application à sa prochaine connexion.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.95.3";
import { corsFor, jsonResponse } from "../_shared/strict-cors.ts";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: corsFor(req) });
  if (req.method !== "POST") return jsonResponse(req, 405, { error: "methode" });

  const url = Deno.env.get("SUPABASE_URL")!;
  try {
    const authHeader = req.headers.get("Authorization");
    if (!authHeader?.startsWith("Bearer ")) return jsonResponse(req, 401, { error: "non_authentifie" });

    const user = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, {
      global: { headers: { Authorization: authHeader } },
    });
    const { data: u } = await user.auth.getUser();
    const callerId = u?.user?.id;
    if (!callerId) return jsonResponse(req, 401, { error: "non_authentifie" });

    const body = await req.json().catch(() => ({}));
    const cible = typeof body?.userId === "string" ? body.userId : "";
    if (!UUID.test(cible)) return jsonResponse(req, 400, { error: "donnees_invalides" });
    if (cible === callerId) return jsonResponse(req, 403, { error: "pas_soi_meme" });

    // Au nom de l'appelant : refusé si la session n'a pas le second facteur.
    const { data: estAdmin, error: errAdmin } = await user.rpc("is_platform_admin", { _min_role: "admin" });
    if (errAdmin || estAdmin !== true) return jsonResponse(req, 403, { error: "interdit" });

    const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
    const { data: liste, error: errListe } = await admin.auth.admin.mfa.listFactors({ userId: cible });
    if (errListe) return jsonResponse(req, 404, { error: "compte_introuvable" });

    let retires = 0;
    for (const f of liste?.factors ?? []) {
      const { error } = await admin.auth.admin.mfa.deleteFactor({ userId: cible, id: f.id });
      if (!error) retires++;
    }

    const { data: p } = await admin.from("profiles").select("full_name, organization_id").eq("id", cible).maybeSingle();
    await user.rpc("log_super_admin_action", {
      _action: "mfa_reset",
      _target_type: "user",
      _target_id: cible,
      _target_label: p?.full_name ?? null,
      _details: { facteurs_retires: retires },
    });

    return jsonResponse(req, 200, { success: true, facteurs_retires: retires });
  } catch (_e) {
    console.error("reinitialiser-second-facteur: erreur interne");
    return jsonResponse(req, 500, { error: "erreur_interne" });
  }
});
