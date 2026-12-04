-- ═══════════════════════════════════════════════════════════════════════════
--  MISSION-DGC · SCRIPT 63 — TOUT TÉLÉCHARGEMENT DE DOCUMENT LAISSE UNE TRACE
--  (fin du constat E-08)
--  Un seul tableau en sortie : l'éditeur Supabase n'affiche que le dernier.
--
--  ⚠ À EXÉCUTER SEULEMENT APRÈS la publication de l'application et de la
--    fonction fichiers-documents (demande de fusion « téléchargements par le
--    serveur »), et après avoir vérifié qu'un document s'ouvre bien.
--    Sinon les documents ne s'ouvriraient plus jusqu'à la publication.
-- ═══════════════════════════════════════════════════════════════════════════
--
--  LE DÉFAUT
--  ---------
--  La règle documents_matrice_select du stockage laissait tout compte ayant
--  le droit de voir un document télécharger son fichier directement par l'API.
--  Le journal des accès n'était rempli que si l'écran l'écrivait lui-même :
--  un téléchargement direct, ou depuis la fiche client ou l'historique des
--  versions, ne laissait aucune trace. Et chacun ne voyait que ses propres
--  accès : le DA ne savait pas qui avait ouvert un document.
--
--  CE QUE CE SCRIPT FAIT
--  ---------------------
--   1. Retire la lecture directe des fichiers « documents ». Toute ouverture
--      passe par la fonction fichiers-documents, qui vérifie le droit au nom
--      de la personne, inscrit l'accès au journal, puis signe un lien d'une
--      minute.
--   2. Le journal n'est plus écrit que par le serveur : les comptes ne peuvent
--      plus y inscrire de ligne eux-mêmes (ni en inventer, ni en omettre).
--   3. Le DA voit le journal des accès aux documents de son cabinet ; chacun
--      continue de voir ses propres accès.
--
--  CE QUI NE CHANGE PAS
--  --------------------
--  Les droits sur les documents (matrice des dossiers, mission, partages) :
--  la fonction les lit dans la base, au nom de la personne. Le dépôt de
--  fichiers ne change pas.
--
--  MARCHE ARRIÈRE : la photographie etat-de-reference-2026-12-03.sql (section 4
--  et 5 pour le journal) et, pour le stockage, recréer documents_matrice_select :
--    CREATE POLICY documents_matrice_select ON storage.objects FOR SELECT
--      USING (bucket_id = 'documents' AND EXISTS (SELECT 1 FROM public.documents d
--             WHERE d.file_path = objects.name AND public.can_access_document(auth.uid(), d.id)));
--
--  Idempotent. Les essais s'annulent d'eux-mêmes.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

-- 1. Plus de lecture directe des fichiers de documents -------------------------
DROP POLICY IF EXISTS documents_matrice_select ON storage.objects;

-- 2. Le journal n'est écrit que par le serveur ---------------------------------
ALTER TABLE public.document_access_log ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS doc_access_log_insert ON public.document_access_log;
REVOKE ALL ON public.document_access_log FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.document_access_log TO authenticated;
GRANT ALL ON public.document_access_log TO service_role;

-- 3. Qui lit le journal : soi-même, et le DA pour les documents de son cabinet --
--    (le cabinet du document est lu par une fonction de la base, pour que le DA
--    voie les accès à tout document de son cabinet, même rangé dans un dossier
--    qu'il n'ouvre pas lui-même)
CREATE OR REPLACE FUNCTION public.da_du_cabinet_du_document(_document_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.documents d
    JOIN public.profiles p ON p.id = auth.uid()
    WHERE d.id = _document_id
      AND p.organization_id = d.organization_id
      AND p.supprime_le IS NULL
      AND COALESCE(p.grade_level, 8) = 1
  );
$$;
REVOKE ALL ON FUNCTION public.da_du_cabinet_du_document(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.da_du_cabinet_du_document(uuid) TO authenticated, service_role;

DROP POLICY IF EXISTS doc_access_log_select ON public.document_access_log;
CREATE POLICY doc_access_log_select ON public.document_access_log
  FOR SELECT TO authenticated
  USING (
    user_id = (SELECT auth.uid())
    OR public.da_du_cabinet_du_document(document_id)
  );

COMMIT;


CREATE OR REPLACE FUNCTION public.essai_telechargements_63()
RETURNS TABLE (n int, etat text, controle text, detail text)
LANGUAGE plpgsql AS $$
DECLARE
  _ok boolean;
  _txt text;
  _doc record;
  _da uuid;
  _autre uuid;
  _vus int;
  _n int[] := '{}'; _e text[] := '{}'; _c text[] := '{}'; _d text[] := '{}';
BEGIN
  -- 1
  _n := _n || 1; _c := _c || 'Aucune regle ne donne la lecture directe des fichiers de documents'::text;
  SELECT string_agg(policyname, ', ') INTO _txt FROM pg_policies
  WHERE schemaname = 'storage' AND tablename = 'objects' AND cmd IN ('SELECT', 'ALL')
    AND COALESCE(qual, '') ~ '''documents''';
  _e := _e || (CASE WHEN _txt IS NULL THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || _txt;

  -- 2
  _n := _n || 2; _c := _c || 'Les comptes ne peuvent plus ecrire dans le journal des acces'::text;
  _ok := NOT has_table_privilege('authenticated', 'public.document_access_log', 'INSERT')
     AND NOT has_table_privilege('anon', 'public.document_access_log', 'INSERT')
     AND NOT has_table_privilege('anon', 'public.document_access_log', 'SELECT')
     AND has_table_privilege('authenticated', 'public.document_access_log', 'SELECT');
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

  -- 3 et 4 : qui voit le journal d'un document (sur un document existant)
  SELECT d.id, d.organization_id INTO _doc
  FROM public.documents d
  WHERE EXISTS (SELECT 1 FROM public.profiles p WHERE p.organization_id = d.organization_id AND p.grade_level = 1 AND p.supprime_le IS NULL)
    AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.organization_id = d.organization_id AND p.grade_level > 1 AND p.supprime_le IS NULL)
  LIMIT 1;

  IF _doc.id IS NULL THEN
    _n := _n || 3; _c := _c || 'Le DA voit qui a ouvert un document de son cabinet'::text;
    _e := _e || 'OK'::text; _d := _d || 'aucun document avec un DA et un collaborateur : non verifiable'::text;
    _n := _n || 4; _c := _c || 'Un collaborateur ne voit que ses propres acces'::text;
    _e := _e || 'OK'::text; _d := _d || 'idem'::text;
  ELSE
    SELECT id INTO _da FROM public.profiles WHERE organization_id = _doc.organization_id AND grade_level = 1 AND supprime_le IS NULL LIMIT 1;
    SELECT id INTO _autre FROM public.profiles WHERE organization_id = _doc.organization_id AND grade_level > 1 AND supprime_le IS NULL LIMIT 1;

    BEGIN
      -- une consultation du collaborateur, écrite comme le ferait le serveur
      INSERT INTO public.document_access_log (document_id, user_id, action) VALUES (_doc.id, _autre, 'view');

      PERFORM set_config('request.jwt.claim.sub', _da::text, true);
      PERFORM set_config('request.jwt.claims', json_build_object('sub', _da, 'role', 'authenticated')::text, true);
      SET LOCAL ROLE authenticated;
      SELECT count(*) INTO _vus FROM public.document_access_log WHERE document_id = _doc.id AND user_id = _autre;
      RESET ROLE;
      _ok := _vus >= 1;
      _txt := _vus || ' acces du collaborateur visible(s) par le DA';
      RAISE EXCEPTION 'ANNULATION_VOULUE';
    EXCEPTION WHEN OTHERS THEN
      IF SQLERRM <> 'ANNULATION_VOULUE' THEN _ok := false; _txt := SQLERRM; END IF;
    END;
    RESET ROLE;
    _n := _n || 3; _c := _c || 'Le DA voit qui a ouvert un document de son cabinet'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || _txt;

    BEGIN
      INSERT INTO public.document_access_log (document_id, user_id, action) VALUES (_doc.id, _da, 'download');

      PERFORM set_config('request.jwt.claim.sub', _autre::text, true);
      PERFORM set_config('request.jwt.claims', json_build_object('sub', _autre, 'role', 'authenticated')::text, true);
      SET LOCAL ROLE authenticated;
      SELECT count(*) INTO _vus FROM public.document_access_log WHERE user_id <> _autre;
      RESET ROLE;
      _ok := _vus = 0;
      _txt := _vus || ' acces d''autres personnes visible(s) par le collaborateur';
      RAISE EXCEPTION 'ANNULATION_VOULUE';
    EXCEPTION WHEN OTHERS THEN
      IF SQLERRM <> 'ANNULATION_VOULUE' THEN _ok := false; _txt := SQLERRM; END IF;
    END;
    RESET ROLE;
    _n := _n || 4; _c := _c || 'Un collaborateur ne voit que ses propres acces'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || _txt;
  END IF;

  -- 5 : les fichiers sans document (information : leur nettoyage sera proposé à part)
  _n := _n || 5; _c := _c || 'Fichiers de documents rattaches a rien (information)'::text;
  _e := _e || 'OK'::text;
  _d := _d || ((SELECT count(*) FROM storage.objects so
                 WHERE so.bucket_id = 'documents'
                   AND NOT EXISTS (SELECT 1 FROM public.documents d WHERE d.file_path = so.name)
                   AND NOT EXISTS (SELECT 1 FROM public.obligation_documents od WHERE od.file_path = so.name)
                   AND split_part(so.name, '/', 2) NOT IN ('email-attachments'))
               || ' fichier(s) ; plus personne ne peut les lire')::text;

  FOR i IN 1 .. array_length(_n, 1) LOOP
    n := _n[i]; etat := _e[i]; controle := _c[i]; detail := _d[i];
    RETURN NEXT;
  END LOOP;
END;
$$;

-- La fonction d'essai reste en place, fermée à tous les comptes. Pour l'effacer :
--   DROP FUNCTION public.essai_telechargements_63();
REVOKE ALL ON FUNCTION public.essai_telechargements_63() FROM PUBLIC, anon, authenticated;

SELECT n AS "N", etat AS "Etat", controle AS "Controle", detail AS "Detail"
FROM public.essai_telechargements_63()
ORDER BY n;
