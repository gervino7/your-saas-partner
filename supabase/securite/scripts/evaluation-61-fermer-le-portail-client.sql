-- ═══════════════════════════════════════════════════════════════════════════
--  MISSION-DGC · SCRIPT 61 — FERMER LE PORTAIL CLIENT
--  Un seul tableau en sortie : l'éditeur Supabase n'affiche que le dernier.
-- ═══════════════════════════════════════════════════════════════════════════
--
--  LE DÉFAUT
--  ---------
--  L'écran du portail client a été retiré de l'application, mais sa mécanique
--  est restée ouverte en base :
--   - un compte client est toujours actif et peut lire, par l'API, les
--     documents et les fichiers de son client ;
--   - les jetons d'accès des clients sont lisibles par tout manager de
--     n'importe quel cabinet (la règle ne vérifie pas le cabinet), et un jeton
--     peut être créé pour le client d'un autre cabinet ;
--   - un compte client désactivé peut se réactiver lui-même (sa règle de
--     mise à jour n'interdit que l'inverse) ;
--   - un manager peut transformer un compte de connexion en compte client ;
--   - 20 fonctions du portail restent appelables par tout compte connecté.
--
--  CE QUE CE SCRIPT FAIT
--  ---------------------
--   1. Désactive le ou les comptes clients (la ligne est gardée, rien n'est
--      effacé) ; current_portal_client() et is_portal_user() ne reconnaissent
--      plus personne, même si un compte était réactivé.
--   2. Retire les règles d'accès côté client, celles des jetons, et les deux
--      règles du stockage qui donnaient aux clients leurs fichiers.
--   3. Ferme les 5 tables du portail aux comptes connectés et anonymes :
--      seules les fonctions du serveur et de la base y accèdent encore.
--   4. Ferme toutes les fonctions du portail aux comptes connectés.
--   5. Supprime get_client_shared_documents (script 32 : plus rien ne l'appelle).
--
--  CE QUI NE CHANGE PAS
--  --------------------
--  Les pièces déjà déposées par les clients (tables et fichiers du dossier
--  « portal-shared ») sont conservées. La page « Dépôts » continue de les lire
--  et de les rattacher aux obligations : ses fonctions passent par la base,
--  pas par les droits des comptes. La règle du stockage côté cabinet est gardée.
--
--  MARCHE ARRIÈRE : la photographie etat-de-reference-2026-12-03.sql contient
--  l'état d'avant (fonctions, règles et droits du portail).
--
--  Idempotent. Les essais s'annulent d'eux-mêmes.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

-- 1. Plus aucun compte client reconnu ------------------------------------------
UPDATE public.portal_users SET is_active = false WHERE is_active;

CREATE OR REPLACE FUNCTION public.current_portal_client()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  -- SCRIPT 61 : le portail client est fermé, plus aucun compte client n'est reconnu.
  SELECT NULL::uuid;
$$;

CREATE OR REPLACE FUNCTION public.is_portal_user()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  -- SCRIPT 61 : le portail client est fermé.
  SELECT false;
$$;

-- 2. Les règles d'accès côté client et celles des jetons ---------------------
DROP POLICY IF EXISTS pdocs_client_insert      ON public.portal_documents;
DROP POLICY IF EXISTS pdocs_client_select      ON public.portal_documents;
DROP POLICY IF EXISTS portal_users_self        ON public.portal_users;
DROP POLICY IF EXISTS portal_users_self_update ON public.portal_users;
DROP POLICY IF EXISTS portal_users_staff       ON public.portal_users;
DROP POLICY IF EXISTS pinv_staff               ON public.portal_invitations;
DROP POLICY IF EXISTS portal_tokens_select     ON public.client_portal_tokens;
DROP POLICY IF EXISTS portal_tokens_insert     ON public.client_portal_tokens;
DROP POLICY IF EXISTS portal_tokens_update     ON public.client_portal_tokens;
DROP POLICY IF EXISTS portal_tokens_delete     ON public.client_portal_tokens;

DROP POLICY IF EXISTS portal_shared_client        ON storage.objects;
DROP POLICY IF EXISTS portal_shared_client_upload ON storage.objects;

-- 3. Les tables du portail : plus aucun droit direct -------------------------
DO $t$
DECLARE _t text;
BEGIN
  FOREACH _t IN ARRAY ARRAY['portal_users', 'portal_documents', 'portal_invitations',
                            'client_portal_tokens', 'portal_access_log'] LOOP
    IF to_regclass('public.' || _t) IS NOT NULL THEN
      EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', _t);
      EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated', _t);
      EXECUTE format('GRANT ALL ON public.%I TO service_role', _t);
    END IF;
  END LOOP;
END $t$;

-- 4. Les fonctions du portail : serveur seul ---------------------------------
--    (les fonctions de déclencheur ne sont pas concernées : elles s'exécutent
--    avec la table, quels que soient les droits du compte)
DO $f$
DECLARE _p regprocedure;
BEGIN
  FOR _p IN
    SELECT p.oid::regprocedure
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.prorettype <> 'trigger'::regtype
      AND (p.proname ILIKE '%portal%')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', _p);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', _p);
  END LOOP;
END $f$;

-- 5. Script 32 : l'onglet « documents partagés » n'existe plus -----------------
DROP FUNCTION IF EXISTS public.get_client_shared_documents(uuid);

COMMIT;


CREATE OR REPLACE FUNCTION public.essai_portail_client_61()
RETURNS TABLE (n int, etat text, controle text, detail text)
LANGUAGE plpgsql AS $$
DECLARE
  _pu uuid;
  _vu uuid;
  _ok boolean;
  _txt text;
  _n int[] := '{}'; _e text[] := '{}'; _c text[] := '{}'; _d text[] := '{}';
BEGIN
  -- 1
  _n := _n || 1; _c := _c || 'Aucun compte client n''est actif'::text;
  _ok := NOT EXISTS (SELECT 1 FROM public.portal_users WHERE is_active);
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text;
  _d := _d || ((SELECT count(*) FROM public.portal_users) || ' compte(s) garde(s), desactive(s)')::text;

  -- 2 : même réactivé, un compte client n'est plus reconnu
  SELECT id INTO _pu FROM public.portal_users LIMIT 1;
  BEGIN
    IF _pu IS NOT NULL THEN
      UPDATE public.portal_users SET is_active = true WHERE id = _pu;
      PERFORM set_config('request.jwt.claims', json_build_object('sub', _pu, 'role', 'authenticated')::text, true);
      PERFORM set_config('request.jwt.claim.sub', _pu::text, true);
      _vu := public.current_portal_client();
      _ok := _vu IS NULL AND NOT public.is_portal_user();
      _txt := NULL;
    ELSE
      _ok := public.current_portal_client() IS NULL AND NOT public.is_portal_user();
      _txt := 'pas de compte client en base : verifie sans compte';
    END IF;
    RAISE EXCEPTION 'ANNULATION_VOULUE';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'ANNULATION_VOULUE' THEN _ok := false; _txt := SQLERRM; END IF;
  END;
  _n := _n || 2; _c := _c || 'Meme reactive, un compte client n''est plus reconnu'::text;
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || _txt;

  -- 3
  _n := _n || 3; _c := _c || 'Les 5 tables du portail sont fermees aux comptes'::text;
  SELECT string_agg(t || ' (' || r || ')', ', ') INTO _txt
  FROM unnest(ARRAY['portal_users','portal_documents','portal_invitations','client_portal_tokens','portal_access_log']) t,
       unnest(ARRAY['anon','authenticated']) r
  WHERE to_regclass('public.' || t) IS NOT NULL
    AND (has_table_privilege(r, 'public.' || t, 'SELECT') OR has_table_privilege(r, 'public.' || t, 'INSERT')
      OR has_table_privilege(r, 'public.' || t, 'UPDATE') OR has_table_privilege(r, 'public.' || t, 'DELETE'));
  _e := _e || (CASE WHEN _txt IS NULL THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || _txt;

  -- 4
  _n := _n || 4; _c := _c || 'Aucune fonction du portail n''est ouverte aux comptes'::text;
  SELECT string_agg(p.proname, ', ') INTO _txt
  FROM pg_proc p JOIN pg_namespace ns ON ns.oid = p.pronamespace
  WHERE ns.nspname = 'public' AND p.proname ILIKE '%portal%' AND p.prorettype <> 'trigger'::regtype
    AND (has_function_privilege('anon', p.oid, 'EXECUTE') OR has_function_privilege('authenticated', p.oid, 'EXECUTE'));
  _e := _e || (CASE WHEN _txt IS NULL THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || _txt;

  -- 5
  _n := _n || 5; _c := _c || 'Les jetons des clients ne sont plus lisibles d''un cabinet a l''autre'::text;
  _ok := NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND tablename = 'client_portal_tokens')
     AND NOT has_table_privilege('authenticated', 'public.client_portal_tokens', 'SELECT');
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

  -- 6
  _n := _n || 6; _c := _c || 'Le stockage ne donne plus rien aux comptes clients'::text;
  SELECT string_agg(policyname, ', ') INTO _txt FROM pg_policies
  WHERE schemaname = 'storage' AND (COALESCE(qual, '') || COALESCE(with_check, '')) ~ 'current_portal_client';
  _e := _e || (CASE WHEN _txt IS NULL THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || _txt;

  -- 7
  _n := _n || 7; _c := _c || 'L''onglet documents partages est retire (script 32)'::text;
  _ok := to_regprocedure('public.get_client_shared_documents(uuid)') IS NULL;
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

  -- 8
  _n := _n || 8; _c := _c || 'La page Depots lit et rattache toujours les pieces deposees'::text;
  _ok := has_function_privilege('authenticated', 'public.get_deposits_inbox(boolean)', 'EXECUTE')
     AND has_function_privilege('authenticated', 'public.attach_free_upload_to_obligation(uuid,uuid)', 'EXECUTE')
     AND has_function_privilege('authenticated', 'public.review_deposited_documents(uuid[],text,text)', 'EXECUTE');
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text;
  _d := _d || ((SELECT count(*) FROM public.portal_documents) || ' piece(s) du portail conservee(s) ; regle du stockage cote cabinet : '
               || CASE WHEN EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'storage' AND policyname = 'portal_shared_staff')
                       THEN 'gardee' ELSE 'absente' END)::text;

  FOR i IN 1 .. array_length(_n, 1) LOOP
    n := _n[i]; etat := _e[i]; controle := _c[i]; detail := _d[i];
    RETURN NEXT;
  END LOOP;
END;
$$;

-- La fonction d'essai reste en place, fermée à tous les comptes. Pour l'effacer :
--   DROP FUNCTION public.essai_portail_client_61();
REVOKE ALL ON FUNCTION public.essai_portail_client_61() FROM PUBLIC, anon, authenticated;

SELECT n AS "N", etat AS "Etat", controle AS "Controle", detail AS "Detail"
FROM public.essai_portail_client_61()
ORDER BY n;
