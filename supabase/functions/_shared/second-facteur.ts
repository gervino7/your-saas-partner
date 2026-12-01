// Double authentification dans les fonctions Edge (scripts 56 et 57).
//
// Le contrôle de la base s'applique à toute requête faite AU NOM de
// l'utilisateur. Une fonction qui n'agit qu'avec la clé de service doit donc
// le demander elle-même : mon_second_facteur est la seule fonction que la base
// laisse appeler avant la validation, et elle dit si elle est requise et faite.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.95.3";

/** Vrai si la session peut agir : second facteur non requis, ou validé. */
export async function secondFacteurValide(authHeader: string): Promise<boolean> {
  const user = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
    global: { headers: { Authorization: authHeader } },
  });
  const { data, error } = await user.rpc("mon_second_facteur");
  if (error || !data) return false;
  const etat = data as { requis?: boolean; valide?: boolean };
  return etat.requis !== true || etat.valide === true;
}
