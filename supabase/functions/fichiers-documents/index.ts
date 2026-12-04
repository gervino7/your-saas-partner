// Ouvrir, télécharger ou supprimer un fichier du coffre documentaire
// (script 63, fin du constat E-08).
//
// Le stockage ne donne plus la lecture directe des fichiers « documents » aux
// comptes : toute ouverture passe ici. Le droit est vérifié AU NOM DE
// L'APPELANT, par les règles de la base (on lit la ligne avec son jeton : si la
// base la lui cache, il n'a pas le droit). Ensuite seulement, la clé serveur
// signe un lien valable une minute.
//
//   type 'document'    : document de mission (table documents) — l'accès est
//                        inscrit au journal document_access_log, côté serveur.
//   type 'obligation'  : pièce d'une obligation (table obligation_documents).
//   type 'depot_libre' : envoi libre d'un client, tel que la page Dépôts le
//                        montre (get_deposits_inbox, au nom de l'appelant).
//   type 'supprimer'   : supprime un document de mission (la base décide,
//                        documents_delete), puis son fichier.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.95.3";
import { corsFor, jsonResponse } from "../_shared/strict-cors.ts";
import { secondFacteurValide } from "../_shared/second-facteur.ts";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DUREE_LIEN = 60; // secondes : le temps d'ouvrir, pas de partager

type Corps = { type?: unknown; id?: unknown; mode?: unknown };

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
    const appelant = u?.user?.id;
    if (!appelant) return jsonResponse(req, 401, { error: "non_authentifie" });
    if (!(await secondFacteurValide(authHeader))) return jsonResponse(req, 403, { error: "second_facteur_requis" });

    const corps = (await req.json().catch(() => ({}))) as Corps;
    const type = String(corps.type ?? "");
    const id = String(corps.id ?? "");
    const apercu = corps.mode === "apercu";
    if (!UUID.test(id)) return jsonResponse(req, 400, { error: "donnees_invalides" });

    const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

    // Signe le premier dossier de stockage où le fichier existe.
    const signer = async (chemin: string, dossiers: string[], nom: string | null) => {
      for (const dossier of dossiers) {
        const { data } = await admin.storage.from(dossier).createSignedUrl(
          chemin, DUREE_LIEN, !apercu && nom ? { download: nom } : undefined,
        );
        if (data?.signedUrl) return data.signedUrl;
      }
      return null;
    };

    if (type === "document" || type === "supprimer") {
      // La ligne, lue avec les droits de l'appelant (documents_select_v2_secure + portee_mission)
      const { data: doc } = await user.from("documents")
        .select("id, name, file_path, mime_type")
        .eq("id", id).maybeSingle();
      if (!doc?.file_path) return jsonResponse(req, 404, { error: "introuvable" });

      if (type === "supprimer") {
        // La base décide (documents_delete) ; le fichier ne part qu'après la ligne.
        const { data: suppr, error } = await user.from("documents").delete().eq("id", id).select("id");
        if (error || !suppr || suppr.length === 0) return jsonResponse(req, 403, { error: "interdit" });
        const { data: encore } = await admin.from("documents").select("id").eq("file_path", doc.file_path).limit(1);
        if (!encore || encore.length === 0) {
          const { error: errFichier } = await admin.storage.from("documents").remove([doc.file_path]);
          if (errFichier) console.error("fichiers-documents: fichier non retiré");
        }
        return jsonResponse(req, 200, { success: true });
      }

      const lien = await signer(doc.file_path, ["documents"], doc.name);
      if (!lien) return jsonResponse(req, 404, { error: "fichier_absent" });

      const { error: errJournal } = await admin.from("document_access_log").insert({
        document_id: doc.id, user_id: appelant, action: apercu ? "view" : "download",
      });
      if (errJournal) {
        // Pas de trace, pas de fichier.
        console.error("fichiers-documents: journal en échec");
        return jsonResponse(req, 500, { error: "erreur_interne" });
      }
      return jsonResponse(req, 200, { url: lien, nom: doc.name, mime: doc.mime_type });
    }

    if (type === "obligation") {
      // obldoc_select : les pièces du cabinet de l'appelant
      const { data: piece } = await user.from("obligation_documents")
        .select("id, file_name, file_path, source")
        .eq("id", id).maybeSingle();
      if (!piece?.file_path) return jsonResponse(req, 404, { error: "introuvable" });
      const dossiers = piece.source === "portail" ? ["portal-shared", "documents"] : ["documents", "portal-shared"];
      const lien = await signer(piece.file_path, dossiers, piece.file_name);
      if (!lien) return jsonResponse(req, 404, { error: "fichier_absent" });
      return jsonResponse(req, 200, { url: lien, nom: piece.file_name });
    }

    if (type === "depot_libre") {
      // La boîte de dépôts telle que la base la montre à l'appelant
      const { data: boite, error } = await user.rpc("get_deposits_inbox", { _only_mine: false });
      if (error) return jsonResponse(req, 403, { error: "interdit" });
      const envois = ((boite as { free_uploads?: Array<Record<string, string | null>> })?.free_uploads) ?? [];
      const envoi = envois.find((e) => e.document_id === id);
      if (!envoi?.file_path) return jsonResponse(req, 404, { error: "introuvable" });
      const lien = await signer(envoi.file_path, ["portal-shared", "documents"], envoi.file_name ?? null);
      if (!lien) return jsonResponse(req, 404, { error: "fichier_absent" });
      return jsonResponse(req, 200, { url: lien, nom: envoi.file_name });
    }

    return jsonResponse(req, 400, { error: "donnees_invalides" });
  } catch (_e) {
    console.error("fichiers-documents: erreur interne");
    return jsonResponse(req, 500, { error: "erreur_interne" });
  }
});
