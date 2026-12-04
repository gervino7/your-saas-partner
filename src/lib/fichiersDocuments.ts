import { supabase } from '@/integrations/supabase/client';
import { codeErreurFonction } from '@/lib/fonctionErreur';

/**
 * Toute ouverture d'un fichier du coffre documentaire passe par la fonction
 * serveur fichiers-documents (script 63) : elle vérifie le droit au nom de
 * l'appelant, inscrit les accès aux documents de mission au journal, puis
 * renvoie un lien valable une minute. Le stockage ne se lit plus directement.
 */
export type TypeFichier = 'document' | 'obligation' | 'depot_libre';

export interface LienFichier {
  url: string;
  nom: string | null;
  mime?: string | null;
}

const MESSAGES: Record<string, string> = {
  introuvable: "Ce fichier n'existe pas ou vous n'avez pas le droit de l'ouvrir.",
  fichier_absent: 'Le fichier est introuvable dans le coffre documentaire.',
  interdit: "Vous n'avez pas le droit de faire cette opération.",
  second_facteur_requis: 'Confirmez d’abord votre connexion par le code reçu par courriel.',
};

async function appeler(corps: Record<string, string>): Promise<Record<string, unknown>> {
  const { data, error } = await supabase.functions.invoke('fichiers-documents', { body: corps });
  if (error) {
    const { code } = await codeErreurFonction(error);
    throw new Error(MESSAGES[code] ?? "Le fichier n'a pas pu être ouvert.");
  }
  return (data ?? {}) as Record<string, unknown>;
}

/** Lien signé (une minute) ; mode 'apercu' pour afficher, sinon téléchargement. */
export async function lienFichier(type: TypeFichier, id: string, mode: 'apercu' | 'telecharger' = 'telecharger'): Promise<LienFichier> {
  const r = await appeler({ type, id, mode });
  if (typeof r.url !== 'string') throw new Error("Le fichier n'a pas pu être ouvert.");
  return { url: r.url, nom: (r.nom as string) ?? null, mime: (r.mime as string) ?? null };
}

/** Télécharge le fichier (le lien porte déjà le nom du fichier). */
export async function telechargerFichier(type: TypeFichier, id: string): Promise<void> {
  const { url } = await lienFichier(type, id, 'telecharger');
  const a = document.createElement('a');
  a.href = url;
  a.rel = 'noopener';
  document.body.appendChild(a);
  a.click();
  a.remove();
}

/** Ouvre le fichier dans un nouvel onglet. */
export async function ouvrirFichier(type: TypeFichier, id: string): Promise<void> {
  // L'onglet est ouvert tout de suite (sinon le navigateur le bloque après l'attente).
  const onglet = window.open('about:blank', '_blank');
  try {
    const { url } = await lienFichier(type, id, 'apercu');
    if (onglet) {
      onglet.opener = null;
      onglet.location.href = url;
    } else {
      window.open(url, '_blank', 'noopener');
    }
  } catch (e) {
    onglet?.close();
    throw e;
  }
}

/** Supprime un document de mission et son fichier (la base décide du droit). */
export async function supprimerDocument(id: string): Promise<void> {
  await appeler({ type: 'supprimer', id });
}
