// « Mot de passe oublié » : envoie un lien de réinitialisation.
//
// Ouverte sans compte. Limites (script 59) : 3 demandes par heure et par
// adresse, 10 par heure et par adresse IP. La réponse est toujours la même,
// que l'adresse ait un compte ou non, et que la limite soit atteinte ou non.

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2.95.3';
import { buildEmailHtml, sendResend } from '../_shared/email-template.ts';
import { corsFor, jsonResponse } from '../_shared/strict-cors.ts';
import { ipAppelant, limiteDepassee } from '../_shared/limites.ts';

const APP_URL = Deno.env.get('APP_URL') || 'https://mamission.abodje.com';
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { headers: corsFor(req) });
  if (req.method !== 'POST') return jsonResponse(req, 405, { error: 'methode' });

  // Toujours la même réponse : on ne révèle ni l'existence d'un compte, ni la limite.
  const reponse = () => jsonResponse(req, 200, { success: true });

  try {
    const body = await req.json().catch(() => ({}));
    const email = typeof body?.email === 'string' ? body.email.trim().toLowerCase() : '';
    if (!EMAIL.test(email) || email.length > 254) {
      return jsonResponse(req, 400, { error: 'email_invalide' });
    }

    const admin = createClient(
      Deno.env.get('SUPABASE_URL')!,
      Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
    );

    if (await limiteDepassee(admin, `reset:ip:${ipAppelant(req)}`, 10, '1 hour')
        || await limiteDepassee(admin, `reset:email:${email}`, 3, '1 hour')) {
      return reponse();
    }

    const { data: linkData, error: linkError } = await admin.auth.admin.generateLink({
      type: 'recovery',
      email,
      options: { redirectTo: `${APP_URL}/reset-password` },
    });
    if (linkError || !linkData?.properties?.action_link) {
      return reponse();
    }

    const actionLink = linkData.properties.action_link;
    const html = buildEmailHtml({
      preheader: 'Réinitialisez le mot de passe de votre compte Mission-DGC.',
      title: 'Réinitialisation de votre mot de passe',
      greeting: 'Bonjour,',
      body: `
        <p style="margin:0 0 12px 0;">Nous avons reçu une demande de réinitialisation du mot de passe associé à votre compte <strong>Mission-DGC</strong>.</p>
        <p style="margin:0;">Pour choisir un nouveau mot de passe, cliquez sur le bouton ci-dessous :</p>
      `,
      ctaLabel: 'Réinitialiser mon mot de passe',
      ctaUrl: actionLink,
      footerNote: "Ce lien expire dans 1 heure. Si vous n'avez pas demandé cette réinitialisation, ignorez cet email — votre mot de passe restera inchangé.",
    });

    const result = await sendResend({
      to: email,
      subject: 'Réinitialisation de votre mot de passe — Mission-DGC',
      html,
    });
    if (!result.ok) {
      console.error('send-password-reset: envoi du courriel en échec');
    }
    return reponse();
  } catch (_err) {
    console.error('send-password-reset: erreur interne');
    return jsonResponse(req, 500, { error: 'erreur_interne' });
  }
});
