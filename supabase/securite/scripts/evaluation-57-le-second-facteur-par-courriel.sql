-- ═══════════════════════════════════════════════════════════════════════════
--  MISSION-DGC · SCRIPT 57 — LE SECOND FACTEUR PAR COURRIEL
--  Un seul tableau en sortie : l'éditeur Supabase n'affiche que le dernier.
-- ═══════════════════════════════════════════════════════════════════════════
--
--  LA DÉCISION (1er décembre 2026)
--  -------------------------------
--  L'application d'authentification (code QR) est jugée peu pratique : le
--  second facteur des DA et des administrateurs de la plateforme sera un code
--  à 6 chiffres envoyé par courriel à l'adresse du compte.
--
--  Supabase ne propose pas le courriel comme second facteur (seulement
--  l'application et le SMS). La règle est donc tenue ici :
--
--  sf_demander_code(compte, session)   — réservée au serveur
--     Code tiré par le serveur, gardé en empreinte, valable 10 minutes.
--     1 code par minute et 5 par heure ; un seul code valable à la fois.
--
--  sf_verifier_code(compte, session, code)   — réservée au serveur
--     5 essais par code. Code bon : la SESSION (identifiant de session du
--     jeton de connexion) est validée pour 24 heures.
--
--  Le contrôle exécuté avant chaque requête (script 56) accepte désormais
--  une session validée par courriel, en plus du niveau aal2. Le stockage
--  aussi. Une déconnexion termine la session : il faudra un nouveau code.
--
--  La fonction Edge « second-facteur-courriel » envoie le code et le vérifie.
--
--  Idempotent. Les essais s'annulent d'eux-mêmes.
-- ═══════════════════════════════════════════════════════════════════════════


-- ═══════════════════════════════════════════════════════════════════════════
--  BLOC 1 — LA RÈGLE
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

DO $prereq$
BEGIN
  IF to_regprocedure('public.verifier_second_facteur()') IS NULL THEN
    RAISE EXCEPTION 'Appliquez d''abord le script 56.';
  END IF;
END $prereq$;

CREATE TABLE IF NOT EXISTS public.second_facteur_codes (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  session_id  uuid NOT NULL,
  code_hash   text NOT NULL,
  expire_le   timestamptz NOT NULL,
  tentatives  integer NOT NULL DEFAULT 0,
  annule      boolean NOT NULL DEFAULT false,
  cree_le     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_sf_codes_user ON public.second_facteur_codes (user_id, cree_le DESC);

CREATE TABLE IF NOT EXISTS public.second_facteur_sessions (
  session_id    uuid PRIMARY KEY,
  user_id       uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  valide_le     timestamptz NOT NULL DEFAULT now(),
  valide_jusqu  timestamptz NOT NULL
);

-- Personne d'autre que le serveur ne touche à ces tables.
ALTER TABLE public.second_facteur_codes    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.second_facteur_sessions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.second_facteur_codes, public.second_facteur_sessions FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.second_facteur_codes, public.second_facteur_sessions TO service_role;


CREATE OR REPLACE FUNCTION public.sf_empreinte(_valeur text)
RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT encode(sha256(convert_to(_valeur, 'UTF8')), 'hex');
$$;
REVOKE ALL ON FUNCTION public.sf_empreinte(text) FROM PUBLIC, anon, authenticated;


-- La session est-elle validée par un code reçu par courriel ?
CREATE OR REPLACE FUNCTION public.sf_session_validee(_user uuid, _session uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT _user IS NOT NULL AND _session IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.second_facteur_sessions s
    WHERE s.session_id = _session AND s.user_id = _user AND s.valide_jusqu > now());
$$;
REVOKE ALL ON FUNCTION public.sf_session_validee(uuid, uuid) FROM PUBLIC, anon, authenticated;


CREATE OR REPLACE FUNCTION public.sf_demander_code(_user uuid, _session uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _code  text;
  _email text;
  _nom   text;
BEGIN
  -- Ménage
  DELETE FROM public.second_facteur_codes    WHERE cree_le < now() - interval '1 day';
  DELETE FROM public.second_facteur_sessions WHERE valide_jusqu < now();

  IF _user IS NULL OR _session IS NULL OR NOT public.second_facteur_requis(_user) THEN
    RETURN jsonb_build_object('envoyer', false, 'raison', 'non_requis');
  END IF;

  IF EXISTS (SELECT 1 FROM public.second_facteur_codes
             WHERE user_id = _user AND cree_le > now() - interval '1 minute')
     OR (SELECT count(*) FROM public.second_facteur_codes
         WHERE user_id = _user AND cree_le > now() - interval '1 hour') >= 5 THEN
    RETURN jsonb_build_object('envoyer', false, 'raison', 'trop_de_demandes');
  END IF;

  SELECT u.email INTO _email FROM auth.users u WHERE u.id = _user;
  SELECT full_name INTO _nom FROM public.profiles WHERE id = _user;
  IF _email IS NULL THEN
    RETURN jsonb_build_object('envoyer', false, 'raison', 'sans_adresse');
  END IF;

  UPDATE public.second_facteur_codes SET annule = true WHERE user_id = _user AND NOT annule;

  _code := lpad(((('x' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 8))::bit(32)::bigint)
                 % 1000000)::text, 6, '0');
  INSERT INTO public.second_facteur_codes (user_id, session_id, code_hash, expire_le)
  VALUES (_user, _session, public.sf_empreinte(_user::text || ':' || _session::text || ':' || _code),
          now() + interval '10 minutes');

  RETURN jsonb_build_object('envoyer', true, 'code', _code, 'email', _email, 'nom', _nom);
END;
$$;
REVOKE ALL ON FUNCTION public.sf_demander_code(uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.sf_demander_code(uuid, uuid) TO service_role;


CREATE OR REPLACE FUNCTION public.sf_verifier_code(_user uuid, _session uuid, _code text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _c public.second_facteur_codes;
BEGIN
  SELECT * INTO _c FROM public.second_facteur_codes
  WHERE user_id = _user AND session_id = _session AND NOT annule
    AND expire_le > now() AND tentatives < 5
  ORDER BY cree_le DESC LIMIT 1
  FOR UPDATE;

  IF _c.id IS NULL THEN
    RETURN jsonb_build_object('ok', false);
  END IF;

  IF _c.code_hash IS DISTINCT FROM
     public.sf_empreinte(_user::text || ':' || _session::text || ':' || trim(COALESCE(_code, ''))) THEN
    UPDATE public.second_facteur_codes SET tentatives = tentatives + 1 WHERE id = _c.id;
    RETURN jsonb_build_object('ok', false);
  END IF;

  DELETE FROM public.second_facteur_codes WHERE id = _c.id;
  INSERT INTO public.second_facteur_sessions (session_id, user_id, valide_jusqu)
  VALUES (_session, _user, now() + interval '24 hours')
  ON CONFLICT (session_id) DO UPDATE
    SET user_id = EXCLUDED.user_id, valide_le = now(), valide_jusqu = EXCLUDED.valide_jusqu
    WHERE second_facteur_sessions.user_id = EXCLUDED.user_id;

  RETURN jsonb_build_object('ok', true);
END;
$$;
REVOKE ALL ON FUNCTION public.sf_verifier_code(uuid, uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.sf_verifier_code(uuid, uuid, text) TO service_role;


-- Ce que l'application consulte (remplace la version du script 56).
CREATE OR REPLACE FUNCTION public.mon_second_facteur()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid     uuid := auth.uid();
  _niveau  text := COALESCE(auth.jwt()->>'aal', 'aal1');
  _session uuid;
BEGIN
  IF _uid IS NULL THEN
    RETURN jsonb_build_object('requis', false, 'valide', false, 'niveau', _niveau);
  END IF;
  BEGIN _session := (auth.jwt()->>'session_id')::uuid; EXCEPTION WHEN OTHERS THEN _session := NULL; END;
  RETURN jsonb_build_object(
    'requis',  public.second_facteur_requis(_uid),
    'valide',  _niveau = 'aal2' OR public.sf_session_validee(_uid, _session),
    'niveau',  _niveau,
    'methode', 'courriel');
END;
$$;
REVOKE ALL ON FUNCTION public.mon_second_facteur() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mon_second_facteur() TO authenticated;


-- Le stockage : même exigence.
CREATE OR REPLACE FUNCTION public.session_au_niveau()
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _session uuid;
BEGIN
  IF COALESCE(auth.jwt()->>'aal', 'aal1') = 'aal2' OR NOT public.second_facteur_requis(auth.uid()) THEN
    RETURN true;
  END IF;
  BEGIN _session := (auth.jwt()->>'session_id')::uuid; EXCEPTION WHEN OTHERS THEN RETURN false; END;
  RETURN public.sf_session_validee(auth.uid(), _session);
END;
$$;
REVOKE ALL ON FUNCTION public.session_au_niveau() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.session_au_niveau() TO anon, authenticated;


-- Le contrôle avant chaque requête (remplace la version du script 56).
CREATE OR REPLACE FUNCTION public.verifier_second_facteur()
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _claims  jsonb;
  _uid     uuid;
  _session uuid;
  _requis  boolean := false;
  _valide  boolean := false;
BEGIN
  BEGIN
    _claims := NULLIF(current_setting('request.jwt.claims', true), '')::jsonb;
  EXCEPTION WHEN OTHERS THEN
    RETURN;
  END;

  IF _claims IS NULL OR _claims->>'role' IS DISTINCT FROM 'authenticated' THEN
    RETURN;
  END IF;
  IF _claims->>'aal' = 'aal2' THEN
    RETURN;
  END IF;
  IF current_setting('request.path', true) = '/rpc/mon_second_facteur' THEN
    RETURN;
  END IF;

  BEGIN
    _uid := (_claims->>'sub')::uuid;
    _requis := public.second_facteur_requis(_uid);
    IF _requis THEN
      _session := NULLIF(_claims->>'session_id', '')::uuid;
      _valide := public.sf_session_validee(_uid, _session);
    END IF;
  EXCEPTION WHEN OTHERS THEN
    RETURN;
  END;

  IF _requis AND NOT _valide THEN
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

CREATE OR REPLACE FUNCTION public.essai_second_facteur_57()
RETURNS TABLE (n int, etat text, controle text, detail text)
LANGUAGE plpgsql AS $$
DECLARE
  _org  uuid;
  _da   uuid := gen_random_uuid();
  _aud  uuid := gen_random_uuid();
  _s1   uuid := gen_random_uuid();   -- la session où le code est saisi
  _s2   uuid := gen_random_uuid();   -- une autre session du même compte
  _r    jsonb; _code text; _faux text;
  _ok   boolean;
  _n int[] := '{}'; _e text[] := '{}'; _c text[] := '{}'; _d text[] := '{}';

BEGIN
  SELECT organization_id INTO _org FROM public.profiles WHERE organization_id IS NOT NULL LIMIT 1;

  BEGIN
    INSERT INTO auth.users (id, email) VALUES (_da, 'da-57@exemple.invalid'), (_aud, 'aud-57@exemple.invalid');
    INSERT INTO public.profiles (id, email, full_name, organization_id, grade)
    VALUES (_da, 'da-57@exemple.invalid', 'DA essai', _org, 'DA'),
           (_aud, 'aud-57@exemple.invalid', 'AUD essai', _org, 'AUD')
    ON CONFLICT (id) DO UPDATE SET organization_id = EXCLUDED.organization_id, grade = EXCLUDED.grade;

    -- 1. Un auditeur n'a pas de code
    _r := public.sf_demander_code(_aud, _s1);
    _n := _n || 1; _c := _c || 'Un auditeur ne recoit pas de code (non concerne)'::text;
    _e := _e || (CASE WHEN NOT (_r->>'envoyer')::boolean THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    -- 2. Le DA reçoit un code, à son adresse ; seule l'empreinte est gardée
    _r := public.sf_demander_code(_da, _s1);
    _code := _r->>'code';
    _ok := (_r->>'envoyer')::boolean AND _code ~ '^\d{6}$' AND _r->>'email' = 'da-57@exemple.invalid'
       AND NOT EXISTS (SELECT 1 FROM public.second_facteur_codes WHERE user_id = _da AND code_hash = _code);
    _n := _n || 2; _c := _c || 'Le DA recoit un code a son adresse ; empreinte seule gardee'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    -- 3. Pas plus d'un code par minute
    _r := public.sf_demander_code(_da, _s1);
    _n := _n || 3; _c := _c || 'Pas plus d''un code par minute'::text;
    _e := _e || (CASE WHEN _r->>'raison' = 'trop_de_demandes' THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    -- 4. Le bon code saisi depuis une autre session ne vaut rien
    _r := public.sf_verifier_code(_da, _s2, _code);
    _n := _n || 4; _c := _c || 'Le code ne vaut que pour la session qui l''a demande'::text;
    _e := _e || (CASE WHEN NOT (_r->>'ok')::boolean THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    -- 5. Cinq essais faux brûlent le code
    _faux := CASE WHEN _code = '000000' THEN '111111' ELSE '000000' END;
    FOR i IN 1..5 LOOP PERFORM public.sf_verifier_code(_da, _s1, _faux); END LOOP;
    _r := public.sf_verifier_code(_da, _s1, _code);
    _n := _n || 5; _c := _c || 'Apres 5 essais faux, le code est brule'::text;
    _e := _e || (CASE WHEN NOT (_r->>'ok')::boolean THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    -- 6. Nouveau code, bon code : la session est validée, pas l'autre
    UPDATE public.second_facteur_codes SET cree_le = cree_le - interval '2 minutes' WHERE user_id = _da;
    _code := public.sf_demander_code(_da, _s1)->>'code';
    _r := public.sf_verifier_code(_da, _s1, _code);
    _ok := (_r->>'ok')::boolean AND public.sf_session_validee(_da, _s1) AND NOT public.sf_session_validee(_da, _s2);
    _n := _n || 6; _c := _c || 'Le bon code valide cette session, et elle seule'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    -- 7. Le contrôle avant chaque requête : session validée passe, l'autre non
    PERFORM set_config('request.path', '/missions', true);
    PERFORM set_config('request.jwt.claims', json_build_object('role','authenticated','sub',_da,'aal','aal1','session_id',_s1)::text, true);
    _ok := true;
    BEGIN PERFORM public.verifier_second_facteur(); EXCEPTION WHEN OTHERS THEN _ok := false; END;
    PERFORM set_config('request.jwt.claims', json_build_object('role','authenticated','sub',_da,'aal','aal1','session_id',_s2)::text, true);
    BEGIN PERFORM public.verifier_second_facteur(); _ok := false; EXCEPTION WHEN OTHERS THEN NULL; END;
    _n := _n || 7; _c := _c || 'Avant chaque requete : session validee passe, autre session bloquee'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    -- 8. Ce que lit l'application
    PERFORM set_config('request.jwt.claims', json_build_object('role','authenticated','sub',_da,'aal','aal1','session_id',_s1)::text, true);
    PERFORM set_config('request.jwt.claim.sub', _da::text, true);
    _r := public.mon_second_facteur();
    _ok := (_r->>'requis')::boolean AND (_r->>'valide')::boolean AND public.session_au_niveau();
    PERFORM set_config('request.jwt.claims', json_build_object('role','authenticated','sub',_da,'aal','aal1','session_id',_s2)::text, true);
    _ok := _ok AND NOT (public.mon_second_facteur()->>'valide')::boolean AND NOT public.session_au_niveau();
    _n := _n || 8; _c := _c || 'mon_second_facteur et le stockage voient la meme chose'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || _r::text;

    -- 9. Session expirée : de nouveau bloquée
    UPDATE public.second_facteur_sessions SET valide_jusqu = now() - interval '1 second' WHERE session_id = _s1;
    PERFORM set_config('request.jwt.claims', json_build_object('role','authenticated','sub',_da,'aal','aal1','session_id',_s1)::text, true);
    _ok := false;
    BEGIN PERFORM public.verifier_second_facteur(); EXCEPTION WHEN OTHERS THEN _ok := true; END;
    _n := _n || 9; _c := _c || 'Apres 24 heures, il faut un nouveau code'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    RAISE EXCEPTION 'ANNULATION_VOULUE';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'ANNULATION_VOULUE' THEN
      _n := _n || 99; _e := _e || '**ECHEC**'::text;
      _c := _c || 'Les essais se sont interrompus'::text; _d := _d || left(SQLERRM, 200);
    END IF;
  END;

  _n := _n || 10; _c := _c || 'Seul le serveur touche aux codes et aux sessions'::text;
  _ok := NOT has_table_privilege('authenticated', 'public.second_facteur_codes', 'SELECT')
     AND NOT has_table_privilege('authenticated', 'public.second_facteur_sessions', 'INSERT')
     AND NOT has_table_privilege('anon', 'public.second_facteur_sessions', 'SELECT')
     AND NOT has_function_privilege('authenticated', 'public.sf_demander_code(uuid,uuid)', 'EXECUTE')
     AND NOT has_function_privilege('authenticated', 'public.sf_verifier_code(uuid,uuid,text)', 'EXECUTE')
     AND NOT has_function_privilege('anon', 'public.sf_verifier_code(uuid,uuid,text)', 'EXECUTE');
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

  _n := _n || 11; _c := _c || 'Les essais n''ont rien laisse'::text;
  _ok := NOT EXISTS (SELECT 1 FROM public.second_facteur_sessions WHERE session_id IN (_s1, _s2))
     AND NOT EXISTS (SELECT 1 FROM auth.users WHERE id IN (_da, _aud));
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

  _n := _n || 12; _c := _c || 'Controle avant chaque requete (script 56b)'::text;
  _e := _e || 'INFO'::text;
  _d := _d || COALESCE((SELECT 'ACTIVE : ' || c FROM pg_roles r, unnest(r.rolconfig) c
                        WHERE r.rolname = 'authenticator' AND c LIKE 'pgrst.db_pre_request=%'),
                       'pas encore active')::text;

  FOR i IN 1 .. array_length(_n, 1) LOOP
    n := _n[i]; etat := _e[i]; controle := _c[i]; detail := _d[i];
    RETURN NEXT;
  END LOOP;
END;
$$;

-- La fonction d'essai reste en place, fermée à tous les comptes. Pour l'effacer :
--   DROP FUNCTION public.essai_second_facteur_57();
REVOKE ALL ON FUNCTION public.essai_second_facteur_57() FROM PUBLIC, anon, authenticated;

SELECT n AS "N", etat AS "Etat", controle AS "Controle", detail AS "Detail"
FROM public.essai_second_facteur_57()
ORDER BY n;
