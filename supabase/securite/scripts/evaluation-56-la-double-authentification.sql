-- ═══════════════════════════════════════════════════════════════════════════
--  MISSION-DGC · SCRIPT 56 — LA DOUBLE AUTHENTIFICATION (préparation)
--  Un seul tableau en sortie : l'éditeur Supabase n'affiche que le dernier.
-- ═══════════════════════════════════════════════════════════════════════════
--
--  LA RÈGLE (constat E-05 du rapport d'audit)
--  ------------------------------------------
--  Les directeurs associés (grade de niveau 1) et les administrateurs de la
--  plateforme doivent confirmer leur connexion par un code à 6 chiffres
--  (application d'authentification sur téléphone). Sans ce second facteur,
--  leur session ne peut rien lire ni rien écrire.
--
--  LE MÉCANISME
--  ------------
--  Plutôt que d'ajouter le contrôle dans chacune des 39 fonctions et 289
--  règles qui donnent des pouvoirs selon le grade, un seul contrôle s'exécute
--  AVANT chaque requête de l'application (« pre-request » de PostgREST) :
--  verifier_second_facteur(). Une session qui doit avoir le second facteur et
--  ne l'a pas (niveau « aal1 ») est refusée, quelle que soit la table ou la
--  fonction appelée. Seule exception : mon_second_facteur(), que l'application
--  consulte pour savoir quoi demander.
--
--  CE SCRIPT NE CHANGE RIEN À L'USAGE
--  ----------------------------------
--  Il crée les fonctions et les essaie, sans les activer. L'activation est le
--  script 56b, à exécuter APRÈS la publication de l'application qui sait
--  demander et enregistrer le second facteur.
--
--  Idempotent. Les essais s'annulent d'eux-mêmes.
-- ═══════════════════════════════════════════════════════════════════════════


-- ═══════════════════════════════════════════════════════════════════════════
--  BLOC 1 — LES FONCTIONS
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

-- Qui doit avoir le second facteur.
CREATE OR REPLACE FUNCTION public.second_facteur_requis(_user uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT _user IS NOT NULL AND (
       EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _user AND p.grade_level = 1)
    OR EXISTS (SELECT 1 FROM public.platform_admins pa WHERE pa.user_id = _user AND pa.is_active)
  );
$$;
REVOKE ALL ON FUNCTION public.second_facteur_requis(uuid) FROM PUBLIC, anon, authenticated;


-- Ce que l'application consulte : faut-il le second facteur, l'a-t-on déjà
-- enregistré, la session est-elle au bon niveau.
CREATE OR REPLACE FUNCTION public.mon_second_facteur()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid       uuid := auth.uid();
  _niveau    text := COALESCE(auth.jwt()->>'aal', 'aal1');
  _facteurs  integer := 0;
BEGIN
  IF _uid IS NULL THEN
    RETURN jsonb_build_object('requis', false, 'niveau', _niveau, 'facteurs', 0);
  END IF;
  IF to_regclass('auth.mfa_factors') IS NOT NULL THEN
    EXECUTE 'SELECT count(*) FROM auth.mfa_factors WHERE user_id = $1 AND status = ''verified'''
      INTO _facteurs USING _uid;
  END IF;
  RETURN jsonb_build_object(
    'requis',   public.second_facteur_requis(_uid),
    'niveau',   _niveau,
    'facteurs', _facteurs);
END;
$$;
REVOKE ALL ON FUNCTION public.mon_second_facteur() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mon_second_facteur() TO authenticated;


-- La session est-elle au niveau exigé ? (pour les règles du stockage)
CREATE OR REPLACE FUNCTION public.session_au_niveau()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE(auth.jwt()->>'aal', 'aal1') = 'aal2'
      OR NOT public.second_facteur_requis(auth.uid());
$$;
REVOKE ALL ON FUNCTION public.session_au_niveau() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.session_au_niveau() TO anon, authenticated;


-- Le contrôle exécuté avant chaque requête (activé par le script 56b).
-- Il tourne pour TOUTES les requêtes, visiteurs compris : il doit être
-- exécutable par anon et authenticated, et ne jamais échouer par lui-même.
CREATE OR REPLACE FUNCTION public.verifier_second_facteur()
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _claims  jsonb;
  _uid     uuid;
  _requis  boolean := false;
BEGIN
  BEGIN
    _claims := NULLIF(current_setting('request.jwt.claims', true), '')::jsonb;
  EXCEPTION WHEN OTHERS THEN
    RETURN;
  END;

  -- Visiteurs et serveur (service_role) : rien à vérifier ici.
  IF _claims IS NULL OR _claims->>'role' IS DISTINCT FROM 'authenticated' THEN
    RETURN;
  END IF;
  IF _claims->>'aal' = 'aal2' THEN
    RETURN;
  END IF;
  -- La seule porte ouverte sans second facteur : savoir quoi demander.
  IF current_setting('request.path', true) = '/rpc/mon_second_facteur' THEN
    RETURN;
  END IF;

  BEGIN
    _uid := (_claims->>'sub')::uuid;
    _requis := public.second_facteur_requis(_uid);
  EXCEPTION WHEN OTHERS THEN
    RETURN;   -- un jeton illisible n'est pas de notre ressort : PostgREST le refusera
  END;

  IF _requis THEN
    RAISE SQLSTATE 'PGRST' USING
      message = '{"code":"second_facteur_requis","message":"Double authentification requise","details":null,"hint":null}',
      detail  = '{"status":403,"headers":{}}';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.verifier_second_facteur() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.verifier_second_facteur() TO anon, authenticated;

COMMIT;


-- ═══════════════════════════════════════════════════════════════════════════
--  BLOC 2 — LES ESSAIS (comptes d'essai créés puis annulés)
-- ═══════════════════════════════════════════════════════════════════════════

CREATE OR REPLACE FUNCTION public.essai_second_facteur_56()
RETURNS TABLE (n int, etat text, controle text, detail text)
LANGUAGE plpgsql AS $$
DECLARE
  _org   uuid;
  _da    uuid := gen_random_uuid();
  _aud   uuid := gen_random_uuid();
  _adm   uuid;
  _r     record;
  _bloque boolean;
  _msg   text;
  _n int[] := '{}'; _e text[] := '{}'; _c text[] := '{}'; _d text[] := '{}';
BEGIN
  SELECT organization_id INTO _org FROM public.profiles WHERE organization_id IS NOT NULL LIMIT 1;
  SELECT user_id INTO _adm FROM public.platform_admins WHERE is_active LIMIT 1;

  BEGIN
    INSERT INTO auth.users (id, email) VALUES (_da, 'da-56@exemple.invalid'), (_aud, 'aud-56@exemple.invalid');
    INSERT INTO public.profiles (id, email, full_name, organization_id, grade)
    VALUES (_da, 'da-56@exemple.invalid', 'DA essai', _org, 'DA'),
           (_aud, 'aud-56@exemple.invalid', 'AUD essai', _org, 'AUD')
    ON CONFLICT (id) DO UPDATE SET organization_id = EXCLUDED.organization_id, grade = EXCLUDED.grade;

    FOR _r IN SELECT * FROM (VALUES
        (1, 'Un DA sans second facteur est bloque',                    'authenticated', _da,  'aal1', '/missions',              true),
        (2, 'Un DA avec second facteur passe',                         'authenticated', _da,  'aal2', '/missions',              false),
        (3, 'Un auditeur sans second facteur passe (facultatif)',      'authenticated', _aud, 'aal1', '/missions',              false),
        (4, 'Le DA peut toujours savoir quoi demander',                'authenticated', _da,  'aal1', '/rpc/mon_second_facteur', false),
        (5, 'Le DA sans second facteur ne peut pas appeler une fonction', 'authenticated', _da, 'aal1', '/rpc/budgets_du_cabinet', true),
        (6, 'Un administrateur de la plateforme sans second facteur est bloque', 'authenticated', _adm, 'aal1', '/organizations', true),
        (7, 'Un visiteur n''est pas concerne',                         'anon',          NULL, NULL,   '/rpc/get_invitation_by_token', false),
        (8, 'Le serveur n''est pas concerne',                          'service_role',  NULL, NULL,   '/profiles',              false)
      ) AS v(num, libelle, role, uid, aal, chemin, attendu)
    LOOP
      IF _r.role = 'authenticated' AND _r.uid IS NULL THEN
        _n := _n || _r.num; _e := _e || 'SANS OBJET'::text; _c := _c || _r.libelle::text;
        _d := _d || 'pas d''administrateur de la plateforme'::text; CONTINUE;
      END IF;
      PERFORM set_config('request.jwt.claims',
        jsonb_strip_nulls(jsonb_build_object('role', _r.role, 'sub', _r.uid, 'aal', _r.aal))::text, true);
      PERFORM set_config('request.path', _r.chemin, true);
      _bloque := false; _msg := NULL;
      BEGIN
        PERFORM public.verifier_second_facteur();
      EXCEPTION WHEN OTHERS THEN
        _bloque := true; _msg := SQLERRM;
      END;
      _n := _n || _r.num; _c := _c || _r.libelle::text;
      _e := _e || (CASE WHEN _bloque = _r.attendu
                             AND (NOT _bloque OR _msg LIKE '%second_facteur_requis%')
                        THEN 'OK' ELSE '**ECHEC**' END)::text;
      _d := _d || (CASE WHEN _bloque THEN 'refuse (403)' ELSE 'passe' END)::text;
    END LOOP;

    -- 9. Ce que l'application lit
    PERFORM set_config('request.jwt.claims', json_build_object('role','authenticated','sub',_da,'aal','aal1')::text, true);
    PERFORM set_config('request.jwt.claim.sub', _da::text, true);
    _n := _n || 9; _c := _c || 'mon_second_facteur dit au DA ce qu''il faut'::text;
    _e := _e || (CASE WHEN (public.mon_second_facteur()->>'requis')::boolean
                       AND public.mon_second_facteur()->>'niveau' = 'aal1' THEN 'OK' ELSE '**ECHEC**' END)::text;
    _d := _d || (public.mon_second_facteur())::text;

    -- 10. Un jeton malformé ne fait pas tomber le contrôle
    PERFORM set_config('request.jwt.claims', 'pas du json', true);
    _bloque := false;
    BEGIN PERFORM public.verifier_second_facteur(); EXCEPTION WHEN OTHERS THEN _bloque := true; END;
    _n := _n || 10; _c := _c || 'Un jeton illisible ne fait pas tomber le controle'::text;
    _e := _e || (CASE WHEN NOT _bloque THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    RAISE EXCEPTION 'ANNULATION_VOULUE';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'ANNULATION_VOULUE' THEN
      _n := _n || 99; _e := _e || '**ECHEC**'::text;
      _c := _c || 'Les essais se sont interrompus'::text; _d := _d || left(SQLERRM, 200);
    END IF;
  END;

  _n := _n || 11; _c := _c || 'Le controle est executable par tous ; les autres fonctions restent fermees'::text;
  _e := _e || (CASE WHEN has_function_privilege('anon', 'public.verifier_second_facteur()', 'EXECUTE')
                     AND has_function_privilege('authenticated', 'public.verifier_second_facteur()', 'EXECUTE')
                     AND NOT has_function_privilege('authenticated', 'public.second_facteur_requis(uuid)', 'EXECUTE')
                     AND NOT has_function_privilege('anon', 'public.mon_second_facteur()', 'EXECUTE')
                THEN 'OK' ELSE '**ECHEC**' END)::text;
  _d := _d || NULL::text;

  _n := _n || 12; _c := _c || 'Le controle n''est pas encore active (script 56b)'::text;
  SELECT string_agg(c, ' ') INTO _msg FROM pg_roles r, unnest(r.rolconfig) c
  WHERE r.rolname = 'authenticator' AND c LIKE 'pgrst.db_pre_request=%';
  _e := _e || 'INFO'::text;
  _d := _d || COALESCE('deja regle : ' || _msg, 'aucun pre-request en place')::text;

  _n := _n || 13; _c := _c || 'Comptes qui devront avoir le second facteur'::text;
  _e := _e || 'INFO'::text;
  SELECT string_agg(DISTINCT p.full_name || ' (' || CASE WHEN p.grade_level = 1 THEN 'DA' ELSE 'admin plateforme' END || ')', ' ; ')
    INTO _msg FROM public.profiles p
  WHERE public.second_facteur_requis(p.id) AND p.email NOT LIKE '%-56@exemple.invalid';
  _d := _d || _msg;

  FOR i IN 1 .. array_length(_n, 1) LOOP
    n := _n[i]; etat := _e[i]; controle := _c[i]; detail := _d[i];
    RETURN NEXT;
  END LOOP;
END;
$$;

-- La fonction d'essai reste en place, fermée à tous les comptes. Pour l'effacer :
--   DROP FUNCTION public.essai_second_facteur_56();
REVOKE ALL ON FUNCTION public.essai_second_facteur_56() FROM PUBLIC, anon, authenticated;

SELECT n AS "N", etat AS "Etat", controle AS "Controle", detail AS "Detail"
FROM public.essai_second_facteur_56()
ORDER BY n;
