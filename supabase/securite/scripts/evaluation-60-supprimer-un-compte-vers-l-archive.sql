-- ═══════════════════════════════════════════════════════════════════════════
--  MISSION-DGC · SCRIPT 60 — SUPPRIMER UN COMPTE, LA FICHE VA À L'ARCHIVE
--  Remplace la suppression du script 53. Un seul tableau en sortie.
-- ═══════════════════════════════════════════════════════════════════════════
--
--  LA FAILLE (constat E-07 du rapport d'audit)
--  -------------------------------------------
--  Aujourd'hui un DM peut supprimer un DA ; la suppression efface le journal
--  d'accès aux documents, les feuilles de temps et les évaluations, sans
--  trace de qui a supprimé qui. Elle échoue aussi dès que la personne a
--  déposé un document, créé une tâche ou envoyé un message.
--
--  LA RÈGLE (vos décisions du 26 novembre, inchangées)
--  ---------------------------------------------------
--  Qui supprime : le DA, dans son cabinet, un grade inférieur au sien ;
--  l'administrateur de la plateforme, partout — lui seul retire un DA.
--  Personne ne se supprime soi-même ; le compte d'un administrateur de la
--  plateforme n'est retiré que par un propriétaire (owner).
--
--  Ce que fait la suppression :
--    - le compte ne peut plus se connecter, son adresse est libérée ;
--    - ses rattachements (missions, projets, comités, conversations,
--      réunions, listes, partages, rôles) et ses données personnelles
--      (notifications, notes, compétences, disponibilités, téléphone, photo)
--      sont effacés ;
--    - sa fiche part dans le cabinet d'archive « Comptes supprimés » : elle
--      quitte ainsi toutes les listes de son cabinet, y compris celles que
--      calcule la base ; ses feuilles de temps, notes de frais, évaluations,
--      documents et traces restent rattachés à elle ;
--    - le journal des suppressions (inaltérable) garde le nom, l'adresse,
--      le grade, le cabinet d'origine, l'auteur, la date et le motif.
--
--  POURQUOI L'ARCHIVE
--  ------------------
--  Le script 53 vidait le cabinet de la fiche ; en production une fiche doit
--  obligatoirement avoir un cabinet. Le cabinet d'archive résout cela sans
--  toucher à aucun écran ni à aucune règle existante.
--
--  Prérequis : script 53 (journal, colonnes supprime_le / supprime_par).
--  Idempotent. Les essais s'annulent d'eux-mêmes.
-- ═══════════════════════════════════════════════════════════════════════════


BEGIN;

DO $prereq$
BEGIN
  IF to_regclass('public.journal_des_suppressions') IS NULL
     OR to_regprocedure('public.peut_supprimer_compte_par(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION 'Le bloc 1 du script 53 doit être en place.';
  END IF;
END $prereq$;


-- Le cabinet d'archive, créé à la première suppression.
CREATE OR REPLACE FUNCTION public.cabinet_d_archive()
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _id uuid;
BEGIN
  -- Un verrou : deux suppressions simultanées ne créent pas deux archives.
  PERFORM pg_advisory_xact_lock(hashtextextended('cabinet_d_archive', 60));
  SELECT id INTO _id FROM public.organizations WHERE slug = 'comptes-supprimes';
  IF _id IS NULL THEN
    INSERT INTO public.organizations (name, slug, settings)
    VALUES ('Comptes supprimés', 'comptes-supprimes',
            jsonb_build_object('archive', true,
                               'note', 'Cabinet technique : fiches des comptes supprimés, gardées pour l''historique.'))
    RETURNING id INTO _id;
  END IF;
  RETURN _id;
END;
$$;
REVOKE ALL ON FUNCTION public.cabinet_d_archive() FROM PUBLIC, anon, authenticated;


-- La règle : inchangée, mais une fiche déjà à l'archive ne se supprime plus.
CREATE OR REPLACE FUNCTION public.peut_supprimer_compte_par(_par uuid, _cible uuid)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _a public.profiles;
  _c public.profiles;
  _rang_a integer := public.rang_plateforme(_par);
  _rang_c integer := public.rang_plateforme(_cible);
BEGIN
  IF _par IS NULL OR _cible IS NULL OR _par = _cible THEN RETURN false; END IF;

  SELECT * INTO _c FROM public.profiles WHERE id = _cible;
  IF _c.id IS NULL OR _c.supprime_le IS NOT NULL THEN RETURN false; END IF;
  IF EXISTS (SELECT 1 FROM public.organizations o
             WHERE o.id = _c.organization_id AND o.slug = 'comptes-supprimes') THEN
    RETURN false;
  END IF;

  IF _rang_c IS NOT NULL THEN
    RETURN COALESCE(_rang_a = 1, false);
  END IF;
  IF _rang_a IS NOT NULL THEN RETURN true; END IF;

  SELECT * INTO _a FROM public.profiles WHERE id = _par;
  RETURN COALESCE(_a.supprime_le IS NULL
                  AND _a.grade_level = 1
                  AND _a.organization_id = _c.organization_id
                  AND _c.grade_level > 1, false);
END;
$$;
REVOKE ALL ON FUNCTION public.peut_supprimer_compte_par(uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.peut_supprimer_compte_par(uuid, uuid) TO service_role;


-- La suppression elle-même. Réservée au serveur.
CREATE OR REPLACE FUNCTION public.supprimer_compte(_cible uuid, _par uuid, _motif text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _c        public.profiles;
  _par_nom  text;
  _archive  text;
  _rattache record;
  _efface   jsonb := '{}'::jsonb;
  _nb       integer;
BEGIN
  -- Un « oui » explicite est exigé : un résultat inconnu vaut refus.
  IF public.peut_supprimer_compte_par(_par, _cible) IS NOT TRUE THEN
    RAISE EXCEPTION 'interdit';
  END IF;

  SELECT * INTO _c FROM public.profiles WHERE id = _cible FOR UPDATE;
  SELECT full_name INTO _par_nom FROM public.profiles WHERE id = _par;
  _archive := 'compte-supprime-' || replace(_cible::text, '-', '') || '@supprime.invalid';

  INSERT INTO public.journal_des_suppressions
    (user_id, organization_id, email, nom, grade, supprime_par, supprime_par_nom, motif)
  VALUES
    (_c.id, _c.organization_id, _c.email, _c.full_name, _c.grade, _par, _par_nom, NULLIF(trim(_motif), ''));

  FOR _rattache IN
    SELECT * FROM (VALUES
      ('mission_members', 'user_id'), ('project_members', 'user_id'),
      ('committee_members', 'user_id'), ('conversation_members', 'user_id'),
      ('meeting_participants', 'user_id'), ('mailing_group_recipients', 'user_id'),
      ('document_shares', 'shared_with'), ('notifications', 'user_id'),
      ('notes', 'user_id'), ('user_skills', 'user_id'),
      ('user_availability', 'user_id'), ('user_sessions', 'user_id'),
      ('user_roles', 'user_id'), ('mots_de_passe_provisoires', 'user_id'),
      ('second_facteur_sessions', 'user_id'), ('second_facteur_codes', 'user_id')
    ) AS t(nom_table, colonne)
  LOOP
    IF to_regclass('public.' || _rattache.nom_table) IS NOT NULL
       AND EXISTS (SELECT 1 FROM information_schema.columns
                   WHERE table_schema = 'public' AND table_name = _rattache.nom_table
                     AND column_name = _rattache.colonne) THEN
      EXECUTE format('DELETE FROM public.%I WHERE %I = $1', _rattache.nom_table, _rattache.colonne)
        USING _cible;
      GET DIAGNOSTICS _nb = ROW_COUNT;
      IF _nb > 0 THEN _efface := _efface || jsonb_build_object(_rattache.nom_table, _nb); END IF;
    END IF;
  END LOOP;

  UPDATE public.invitations SET expires_at = now()
  WHERE invited_by = _cible AND status = 'pending' AND (expires_at IS NULL OR expires_at > now());

  UPDATE public.profiles SET
    organization_id = public.cabinet_d_archive(),
    email           = _archive,
    phone           = NULL,
    avatar_url      = NULL,
    skills          = '[]'::jsonb,
    is_online       = false,
    supprime_le     = now(),
    supprime_par    = _par
  WHERE id = _cible;

  RETURN jsonb_build_object('email_archive', _archive, 'efface', _efface);
END;
$$;
REVOKE ALL ON FUNCTION public.supprimer_compte(uuid, uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.supprimer_compte(uuid, uuid, text) TO service_role;

COMMIT;


-- ═══════════════════════════════════════════════════════════════════════════
--  LES ESSAIS (cabinets et comptes d'essai, annulés à la fin)
-- ═══════════════════════════════════════════════════════════════════════════

CREATE OR REPLACE FUNCTION public.essai_suppression_60()
RETURNS TABLE (n int, etat text, controle text, detail text)
LANGUAGE plpgsql AS $$
DECLARE
  _org1  uuid := gen_random_uuid();
  _org2  uuid := gen_random_uuid();
  _da    uuid := gen_random_uuid();
  _da2   uuid := gen_random_uuid();
  _dm    uuid := gen_random_uuid();
  _aud   uuid := gen_random_uuid();
  _loin  uuid := gen_random_uuid();
  _owner uuid;
  _r     record;
  _ok    boolean;
  _msg   text;
  _res   jsonb;
  _ts_avant integer; _ts_apres integer;
  _n int[] := '{}'; _e text[] := '{}'; _c text[] := '{}'; _d text[] := '{}';
BEGIN
  SELECT pa.user_id INTO _owner FROM public.platform_admins pa
  JOIN public.profiles p ON p.id = pa.user_id
  WHERE pa.is_active AND pa.role = 'owner' LIMIT 1;

  BEGIN
    INSERT INTO public.organizations (id, name, slug) VALUES
      (_org1, 'Essai 60 A', 'essai-60-a-' || _org1), (_org2, 'Essai 60 B', 'essai-60-b-' || _org2);
    INSERT INTO auth.users (id, email) VALUES
      (_da, 'da-60@exemple.invalid'), (_da2, 'da2-60@exemple.invalid'), (_dm, 'dm-60@exemple.invalid'),
      (_aud, 'aud-60@exemple.invalid'), (_loin, 'loin-60@exemple.invalid');
    INSERT INTO public.profiles (id, email, full_name, organization_id, grade) VALUES
      (_da,   'da-60@exemple.invalid',   'DA 60',   _org1, 'DA'),
      (_da2,  'da2-60@exemple.invalid',  'DA2 60',  _org1, 'DA'),
      (_dm,   'dm-60@exemple.invalid',   'DM 60',   _org1, 'DM'),
      (_aud,  'aud-60@exemple.invalid',  'AUD 60',  _org1, 'AUD'),
      (_loin, 'loin-60@exemple.invalid', 'LOIN 60', _org2, 'AUD')
    ON CONFLICT (id) DO UPDATE SET organization_id = EXCLUDED.organization_id, grade = EXCLUDED.grade,
                                   email = EXCLUDED.email, full_name = EXCLUDED.full_name;

    FOR _r IN SELECT * FROM (VALUES
        (1, 'Le DA supprime un collaborateur de son cabinet',              _da,    _aud,   true),
        (2, 'Le DA ne supprime pas un autre DA',                           _da,    _da2,   false),
        (3, 'Le DA ne supprime pas dans un autre cabinet',                 _da,    _loin,  false),
        (4, 'Le DM ne supprime personne',                                  _dm,    _aud,   false),
        (5, 'Un collaborateur de terrain ne supprime personne',            _aud,   _loin,  false),
        (6, 'Personne ne se supprime soi-meme',                            _da,    _da,    false),
        (7, 'L''administrateur de la plateforme retire un DA',             _owner, _da,    true),
        (8, 'Le compte de l''administrateur de la plateforme est protege', _da,    _owner, false)
      ) AS v(num, libelle, par, cible, attendu)
    LOOP
      IF _r.par IS NULL OR _r.cible IS NULL THEN
        _n := _n || _r.num; _e := _e || 'SANS OBJET'::text; _c := _c || _r.libelle::text;
        _d := _d || 'pas de proprietaire de la plateforme avec profil'::text; CONTINUE;
      END IF;
      BEGIN
        PERFORM set_config('request.jwt.claim.sub', _r.par::text, true);
        PERFORM set_config('request.jwt.claims', json_build_object('sub', _r.par, 'role', 'authenticated')::text, true);
        PERFORM set_config('role', 'authenticated', true);
        _ok := public.peut_supprimer_compte(_r.cible);
        PERFORM set_config('role', 'postgres', true);
      EXCEPTION WHEN OTHERS THEN
        PERFORM set_config('role', 'postgres', true); _ok := NULL;
      END;
      _n := _n || _r.num; _c := _c || _r.libelle::text;
      _e := _e || (CASE WHEN _ok IS NOT DISTINCT FROM _r.attendu THEN 'OK' ELSE '**ECHEC**' END)::text;
      _d := _d || (CASE WHEN _ok THEN 'autorise' WHEN NOT _ok THEN 'refuse' ELSE 'reponse inconnue' END)::text;
    END LOOP;

    -- 9. Le serveur refuse une suppression interdite, même appelé directement
    _ok := false; _msg := NULL;
    BEGIN
      PERFORM public.supprimer_compte(_da2, _dm, 'essai interdit');
      _msg := 'suppression acceptee !';
    EXCEPTION WHEN OTHERS THEN
      IF SQLERRM = 'interdit' THEN _ok := true; ELSE _msg := SQLERRM; END IF;
    END;
    _n := _n || 9; _c := _c || 'Le serveur refuse une suppression interdite, meme appele directement'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || _msg;

    -- 10. La suppression elle-même
    INSERT INTO public.user_roles (user_id, role, organization_id) VALUES (_aud, 'member', _org1)
      ON CONFLICT DO NOTHING;
    BEGIN
      INSERT INTO public.time_entries (user_id, date, week_start)
      VALUES (_aud, current_date, date_trunc('week', current_date)::date);
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
    SELECT count(*) INTO _ts_avant FROM public.time_entries WHERE user_id = _aud;
    _res := public.supprimer_compte(_aud, _da, 'essai du script 60');
    SELECT count(*) INTO _ts_apres FROM public.time_entries WHERE user_id = _aud;
    _ok := EXISTS (SELECT 1 FROM public.profiles p JOIN public.organizations o ON o.id = p.organization_id
                   WHERE p.id = _aud AND o.slug = 'comptes-supprimes' AND p.supprime_le IS NOT NULL
                     AND p.supprime_par = _da AND p.grade = 'AUD'
                     AND p.email = _res->>'email_archive')
       AND NOT EXISTS (SELECT 1 FROM public.profiles WHERE organization_id = _org1 AND id = _aud)
       AND NOT EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = _aud)
       AND _ts_apres = _ts_avant
       AND EXISTS (SELECT 1 FROM public.journal_des_suppressions
                   WHERE user_id = _aud AND email = 'aud-60@exemple.invalid'
                     AND organization_id = _org1 AND supprime_par = _da AND motif = 'essai du script 60');
    _n := _n || 10; _c := _c || 'Suppression : fiche a l''archive, hors du cabinet, adresse liberee, journal ecrit'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text;
    _d := _d || ('feuilles de temps gardees : ' || _ts_apres || '/' || _ts_avant
                 || ' ; efface : ' || COALESCE((_res->'efface')::text, '{}'))::text;

    -- 11. Le journal ne se modifie pas et ne s'efface pas
    _ok := true;
    BEGIN UPDATE public.journal_des_suppressions SET motif = 'falsifie' WHERE user_id = _aud; _ok := false;
    EXCEPTION WHEN OTHERS THEN NULL; END;
    BEGIN DELETE FROM public.journal_des_suppressions WHERE user_id = _aud; _ok := false;
    EXCEPTION WHEN OTHERS THEN NULL; END;
    _n := _n || 11; _c := _c || 'Le journal ne se modifie pas et ne s''efface pas'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    -- 12. Une fiche archivée ne se supprime pas deux fois
    _ok := public.peut_supprimer_compte_par(_da, _aud) IS FALSE;
    _n := _n || 12; _c := _c || 'Un compte supprime ne se supprime pas deux fois'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    -- 13. Le DA lit le journal de son cabinet ; un autre cabinet non
    BEGIN
      PERFORM set_config('request.jwt.claim.sub', _da::text, true);
      PERFORM set_config('request.jwt.claims', json_build_object('sub', _da, 'role', 'authenticated')::text, true);
      PERFORM set_config('role', 'authenticated', true);
      _ok := EXISTS (SELECT 1 FROM public.journal_des_suppressions WHERE user_id = _aud);
      PERFORM set_config('request.jwt.claim.sub', _loin::text, true);
      PERFORM set_config('request.jwt.claims', json_build_object('sub', _loin, 'role', 'authenticated')::text, true);
      _ok := _ok AND NOT EXISTS (SELECT 1 FROM public.journal_des_suppressions WHERE user_id = _aud);
      PERFORM set_config('role', 'postgres', true);
    EXCEPTION WHEN OTHERS THEN
      PERFORM set_config('role', 'postgres', true); _ok := false; _msg := SQLERRM;
    END;
    _n := _n || 13; _c := _c || 'Le DA lit le journal de son cabinet ; les autres non'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    RAISE EXCEPTION 'ANNULATION_VOULUE';
  EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('role', 'postgres', true);
    IF SQLERRM <> 'ANNULATION_VOULUE' THEN
      _n := _n || 99; _e := _e || '**ECHEC**'::text;
      _c := _c || 'Les essais se sont interrompus'::text; _d := _d || left(SQLERRM, 200);
    END IF;
  END;

  _n := _n || 14; _c := _c || 'Les essais n''ont rien laisse'::text;
  _e := _e || (CASE WHEN NOT EXISTS (SELECT 1 FROM public.organizations WHERE id IN (_org1, _org2))
                     AND NOT EXISTS (SELECT 1 FROM public.journal_des_suppressions WHERE motif LIKE 'essai%')
                    THEN 'OK' ELSE '**ECHEC**' END)::text;
  _d := _d || NULL::text;

  _n := _n || 15; _c := _c || 'Seul le serveur supprime ; le navigateur lit le journal sans l''ecrire'::text;
  _ok := NOT has_function_privilege('authenticated', 'public.supprimer_compte(uuid,uuid,text)', 'EXECUTE')
     AND NOT has_function_privilege('anon', 'public.supprimer_compte(uuid,uuid,text)', 'EXECUTE')
     AND NOT has_function_privilege('authenticated', 'public.peut_supprimer_compte_par(uuid,uuid)', 'EXECUTE')
     AND NOT has_function_privilege('authenticated', 'public.cabinet_d_archive()', 'EXECUTE')
     AND NOT has_table_privilege('authenticated', 'public.journal_des_suppressions', 'INSERT')
     AND NOT has_table_privilege('anon', 'public.journal_des_suppressions', 'SELECT');
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

  FOR i IN 1 .. array_length(_n, 1) LOOP
    n := _n[i]; etat := _e[i]; controle := _c[i]; detail := _d[i];
    RETURN NEXT;
  END LOOP;
END;
$$;

-- La fonction d'essai reste en place, fermée à tous les comptes. Pour l'effacer :
--   DROP FUNCTION public.essai_suppression_60();
REVOKE ALL ON FUNCTION public.essai_suppression_60() FROM PUBLIC, anon, authenticated;
DROP FUNCTION IF EXISTS public.essai_suppression_53();

SELECT n AS "N", etat AS "Etat", controle AS "Controle", detail AS "Detail"
FROM public.essai_suppression_60()
ORDER BY n;
