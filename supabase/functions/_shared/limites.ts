// Limites de requêtes (script 59) et comparaison de secrets en temps constant.

// deno-lint-ignore no-explicit-any
type Client = any;

/** Adresse IP de l'appelant, telle que la transmet la passerelle Supabase. */
export function ipAppelant(req: Request): string {
  const xff = req.headers.get("x-forwarded-for") ?? "";
  return (xff.split(",")[0] || req.headers.get("x-real-ip") || "inconnue").trim();
}

/**
 * Vrai si la clé a déjà atteint son maximum sur la fenêtre (ex. "1 hour").
 * Si la limite ne peut pas être lue (script 59 absent), l'appel passe et
 * l'incident est journalisé : une panne de compteur ne bloque pas le service.
 */
export async function limiteDepassee(admin: Client, cle: string, maximum: number, fenetre: string): Promise<boolean> {
  const { data, error } = await admin.rpc("limite_depassee", { _cle: cle, _maximum: maximum, _fenetre: fenetre });
  if (error) {
    console.error("limite_depassee indisponible:", error.code);
    return false;
  }
  return data === true;
}

/** Compare deux secrets sans que la durée trahisse leur ressemblance. */
export async function secretValide(recu: string | null, attendu: string | undefined): Promise<boolean> {
  if (!recu || !attendu) return false;
  const enc = new TextEncoder();
  const [a, b] = await Promise.all([
    crypto.subtle.digest("SHA-256", enc.encode(attendu)),
    crypto.subtle.digest("SHA-256", enc.encode(recu)),
  ]);
  const x = new Uint8Array(a), y = new Uint8Array(b);
  let diff = 0;
  for (let i = 0; i < x.length; i++) diff |= x[i] ^ y[i];
  return diff === 0;
}
