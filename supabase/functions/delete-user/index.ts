// Supprimer un compte (scripts 53 et 60, constat E-07).
//
// Qui : le DA dans son cabinet sur un grade inférieur au sien ;
// l'administrateur de la plateforme partout (lui seul retire un DA). La règle
// est en base (peut_supprimer_compte / supprimer_compte) : rien n'est décidé ici.
//
// Effet : la fiche part au cabinet d'archive « Comptes supprimés » avec son
// historique ; rattachements et données personnelles effacés ; le compte de
// connexion est bloqué et son adresse libérée ; la suppression est inscrite au
// journal inaltérable.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.95.3";
import { corsFor, jsonResponse } from "../_shared/strict-cors.ts";
import { secondFacteurValide } from "../_shared/second-facteur.ts";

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
    if (!(await secondFacteurValide(authHeader))) return jsonResponse(req, 403, { error: "second_facteur_requis" });

    const body = await req.json().catch(() => ({}));
    const cible = typeof body?.userId === "string" ? body.userId : "";
    const motif = typeof body?.motif === "string" ? body.motif.slice(0, 500) : null;
    if (!UUID.test(cible)) return jsonResponse(req, 400, { error: "donnees_invalides" });

    // La règle, au nom de l'appelant
    const { data: permis, error: errPermis } = await user.rpc("peut_supprimer_compte", { _cible: cible });
    if (errPermis || permis !== true) return jsonResponse(req, 403, { error: "interdit" });

    // La suppression, en une transaction (elle revérifie la règle)
    const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
    const { data: res, error: errSuppr } = await admin.rpc("supprimer_compte", {
      _cible: cible, _par: callerId, _motif: motif,
    });
    if (errSuppr) {
      if (String(errSuppr.message).includes("interdit")) return jsonResponse(req, 403, { error: "interdit" });
      console.error("delete-user: supprimer_compte", errSuppr.code);
      return jsonResponse(req, 500, { error: "erreur_interne" });
    }

    // Le compte de connexion : bloqué, adresse libérée (la fiche reste en archive)
    const { error: errAuth } = await admin.auth.admin.updateUserById(cible, {
      email: String((res as { email_archive?: string })?.email_archive),
      email_confirm: true,
      ban_duration: "876000h",
    });
    if (errAuth) {
      console.error("delete-user: blocage du compte en échec");
      return jsonResponse(req, 500, { error: "suppression_partielle" });
    }

    return jsonResponse(req, 200, { success: true });
  } catch (_e) {
    console.error("delete-user: erreur interne");
    return jsonResponse(req, 500, { error: "erreur_interne" });
  }
});
