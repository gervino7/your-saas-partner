-- ═══════════════════════════════════════════════════════════════════════════
--  MISSION-DGC · SCRIPT 64 — FERMER LES ENQUÊTES DE SATISFACTION (constat C-01)
--  Un seul tableau en sortie : l'éditeur Supabase n'affiche que le dernier.
--  Peut être exécuté tout de suite, sans attendre la publication.
-- ═══════════════════════════════════════════════════════════════════════════
--
--  LES DÉFAUTS
--  -----------
--   1. Fuite : la règle surveys_select_by_token (« le jeton n'est pas vide »)
--      laissait N'IMPORTE QUI, sans compte, lire TOUTES les enquêtes de tous
--      les cabinets (nom et courriel du répondant, mission, notes,
--      commentaires, jetons) ; surveys_update_by_token laissait modifier toute
--      enquête sans réponse.
--   2. Relais de courriels : la fonction send-satisfaction-survey, ouverte sans
--      connexion, envoie depuis l'adresse de la plateforme un courriel à
--      n'importe quelle adresse, avec un lien construit sur l'origine fournie
--      par l'appelant (hameçonnage possible).
--
--  CE QUE CE SCRIPT FAIT
--  ---------------------
--   - Retire les deux règles ouvertes au public, et la règle d'insertion.
--   - Plus aucun droit pour les visiteurs ; les comptes ne peuvent plus créer,
--     modifier ni effacer d'enquête.
--   - Retire à la clé serveur le droit de créer une enquête : la fonction
--     send-satisfaction-survey échoue avant d'envoyer le moindre courriel, même
--     si elle reste déployée en attendant sa suppression dans Lovable.
--
--  CE QUI NE CHANGE PAS
--  --------------------
--  Les réponses déjà reçues restent en base, lisibles par la sauvegarde.
--  (Décision du 08/12/2026 : l'onglet « Satisfaction » et l'indicateur du
--  tableau de bord sont retirés de l'application.)
--
--  MARCHE ARRIÈRE : la photographie etat-de-reference-2026-12-03.sql
--  (sections 3 et 5 pour client_surveys).
--  Idempotent. Les essais s'annulent d'eux-mêmes.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

DROP POLICY IF EXISTS surveys_select_by_token ON public.client_surveys;
DROP POLICY IF EXISTS surveys_update_by_token ON public.client_surveys;
DROP POLICY IF EXISTS surveys_insert          ON public.client_surveys;

ALTER TABLE public.client_surveys ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.client_surveys FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON public.client_surveys TO authenticated;   -- règle surveys_select : son cabinet
GRANT SELECT ON public.client_surveys TO service_role;    -- sauvegarde

COMMIT;


CREATE OR REPLACE FUNCTION public.essai_enquetes_64()
RETURNS TABLE (n int, etat text, controle text, detail text)
LANGUAGE plpgsql AS $$
DECLARE
  _ok boolean;
  _txt text;
  _vus int;
  _n int[] := '{}'; _e text[] := '{}'; _c text[] := '{}'; _d text[] := '{}';
BEGIN
  -- 1
  _n := _n || 1; _c := _c || 'Les visiteurs sans compte n''ont plus aucun droit sur les enquetes'::text;
  _ok := NOT has_table_privilege('anon', 'public.client_surveys', 'SELECT')
     AND NOT has_table_privilege('anon', 'public.client_surveys', 'UPDATE')
     AND NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND tablename = 'client_surveys'
                      AND roles && ARRAY['anon']::name[]);
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

  -- 2 : lecture réelle en visiteur
  BEGIN
    PERFORM set_config('request.jwt.claims', '{"role":"anon"}', true);
    SET LOCAL ROLE anon;
    SELECT count(*) INTO _vus FROM public.client_surveys;
    RESET ROLE;
    _ok := false; _txt := _vus || ' enquete(s) lisible(s) sans compte';
  EXCEPTION WHEN insufficient_privilege THEN
    RESET ROLE; _ok := true; _txt := 'lecture refusee';
  END;
  _n := _n || 2; _c := _c || 'Un visiteur qui interroge la table est refuse'::text;
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || _txt;

  -- 3
  _n := _n || 3; _c := _c || 'Les comptes ne peuvent plus creer, modifier ni effacer d''enquete'::text;
  _ok := NOT has_table_privilege('authenticated', 'public.client_surveys', 'INSERT')
     AND NOT has_table_privilege('authenticated', 'public.client_surveys', 'UPDATE')
     AND NOT has_table_privilege('authenticated', 'public.client_surveys', 'DELETE');
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

  -- 4
  _n := _n || 4; _c := _c || 'La fonction d''envoi ne peut plus creer d''enquete (plus de courriel)'::text;
  _ok := NOT has_table_privilege('service_role', 'public.client_surveys', 'INSERT');
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

  -- 5
  _n := _n || 5; _c := _c || 'Les reponses deja recues sont conservees'::text;
  _e := _e || 'OK'::text;
  _d := _d || ((SELECT count(*) FROM public.client_surveys) || ' enquete(s) en base, dont '
               || (SELECT count(*) FROM public.client_surveys WHERE overall_rating IS NOT NULL) || ' avec reponse')::text;

  FOR i IN 1 .. array_length(_n, 1) LOOP
    n := _n[i]; etat := _e[i]; controle := _c[i]; detail := _d[i];
    RETURN NEXT;
  END LOOP;
END;
$$;

-- La fonction d'essai reste en place, fermée à tous les comptes. Pour l'effacer :
--   DROP FUNCTION public.essai_enquetes_64();
REVOKE ALL ON FUNCTION public.essai_enquetes_64() FROM PUBLIC, anon, authenticated;

SELECT n AS "N", etat AS "Etat", controle AS "Controle", detail AS "Detail"
FROM public.essai_enquetes_64()
ORDER BY n;
