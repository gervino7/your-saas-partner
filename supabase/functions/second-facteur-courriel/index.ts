// Second facteur par courriel (script 57) pour les DA et les administrateurs
// de la plateforme.
//
//   { action: "envoyer" }          envoie un code à 6 chiffres à l'adresse du compte
//   { action: "verifier", code }   le vérifie ; s'il est bon, la session est validée 24 h
//
// La règle (limites, essais, durée, session) est en base : sf_demander_code et
// sf_verifier_code, réservées à service_role. Le code est lié à la session de
// connexion (session_id du jeton) : il ne sert pas depuis une autre session.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.95.3";
import { sendResend } from "../_shared/email-template.ts";
import { corsFor, escapeHtml, jsonResponse } from "../_shared/strict-cors.ts";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function sessionDuJeton(jeton: string): string | null {
  try {
    const partie = jeton.split(".")[1];
    const json = atob(partie.replace(/-/g, "+").replace(/_/g, "/").padEnd(Math.ceil(partie.length / 4) * 4, "="));
    const sid = JSON.parse(json)?.session_id;
    return typeof sid === "string" && UUID.test(sid) ? sid : null;
  } catch {
    return null;
  }
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: corsFor(req) });
  if (req.method !== "POST") return jsonResponse(req, 405, { error: "methode" });

  const url = Deno.env.get("SUPABASE_URL")!;
  try {
    const authHeader = req.headers.get("Authorization");
    if (!authHeader?.startsWith("Bearer ")) return jsonResponse(req, 401, { error: "non_authentifie" });
    const jeton = authHeader.slice(7);

    // getUser fait vérifier le jeton par le service d'authentification.
    const user = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, {
      global: { headers: { Authorization: authHeader } },
    });
    const { data: u } = await user.auth.getUser(jeton);
    const userId = u?.user?.id;
    const sessionId = sessionDuJeton(jeton);
    if (!userId || !sessionId) return jsonResponse(req, 401, { error: "non_authentifie" });

    const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
    const body = await req.json().catch(() => ({}));

    if (body?.action === "envoyer") {
      const { data, error } = await admin.rpc("sf_demander_code", { _user: userId, _session: sessionId });
      if (error) {
        console.error("second-facteur envoyer: rpc", error.code);
        return jsonResponse(req, 500, { error: "erreur_interne" });
      }
      if (!data?.envoyer) {
        return jsonResponse(req, data?.raison === "trop_de_demandes" ? 429 : 400, { error: data?.raison ?? "refuse" });
      }

      const nom = escapeHtml(String(data.nom ?? ""));
      const result = await sendResend({
        to: String(data.email),
        subject: "Votre code de connexion Mission-DGC",
        html: `
          <div style="font-family: Arial, sans-serif; max-width: 480px; margin: 0 auto; padding: 24px;">
            <h2 style="color: #1a1a1a; margin-bottom: 8px;">Code de connexion</h2>
            <p style="color: #555;">Bonjour ${nom},</p>
            <p style="color: #555;">Voici le code pour terminer votre connexion à Mission-DGC :</p>
            <div style="background: #f4f4f5; border-radius: 8px; padding: 20px; text-align: center; margin: 24px 0;">
              <span style="font-size: 32px; font-weight: bold; letter-spacing: 8px; color: #1a1a1a;">${String(data.code)}</span>
            </div>
            <p style="color: #888; font-size: 13px;">Ce code est valable <strong>10 minutes</strong>.</p>
            <p style="color: #b91c1c; font-size: 13px;">Si vous n'êtes pas en train de vous connecter, quelqu'un connaît votre mot de passe : changez-le tout de suite.</p>
            <hr style="border: none; border-top: 1px solid #eee; margin: 24px 0;" />
            <p style="color: #aaa; font-size: 12px;">Mission-DGC — Plateforme de gestion de missions</p>
          </div>`,
      });
      if (!result.ok) {
        console.error("second-facteur envoyer: courriel en échec");
        return jsonResponse(req, 502, { error: "envoi_impossible" });
      }
      return jsonResponse(req, 200, { success: true });
    }

    if (body?.action === "verifier") {
      const code = String(body?.code ?? "").trim();
      if (!/^\d{6}$/.test(code)) return jsonResponse(req, 400, { error: "code_invalide" });
      const { data, error } = await admin.rpc("sf_verifier_code", { _user: userId, _session: sessionId, _code: code });
      if (error) {
        console.error("second-facteur verifier: rpc", error.code);
        return jsonResponse(req, 500, { error: "erreur_interne" });
      }
      if (!data?.ok) return jsonResponse(req, 400, { error: "code_invalide" });
      return jsonResponse(req, 200, { success: true });
    }

    return jsonResponse(req, 400, { error: "action" });
  } catch (_e) {
    console.error("second-facteur-courriel: erreur interne");
    return jsonResponse(req, 500, { error: "erreur_interne" });
  }
});
