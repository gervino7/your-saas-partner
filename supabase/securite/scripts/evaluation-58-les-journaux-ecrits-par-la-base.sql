-- ═══════════════════════════════════════════════════════════════════════════
--  MISSION-DGC · SCRIPT 58 — LES JOURNAUX ÉCRITS PAR LA BASE
--  Un seul tableau en sortie : l'éditeur Supabase n'affiche que le dernier.
-- ═══════════════════════════════════════════════════════════════════════════
--
--  LES DÉFAUTS (constat E-08 du rapport d'audit)
--  ---------------------------------------------
--  activity_logs (le fil d'activité de l'écran Administration et du tableau
--  de bord) : tout compte connecté pouvait y écrire ce qu'il voulait, avec
--  l'identifiant de cabinet de son choix — une fausse entrée apparaissait chez
--  le DA d'un autre cabinet. L'application, elle, n'y écrivait presque rien.
--
--  document_access_log (qui a consulté ou téléchargé quel document) : écrit
--  par le navigateur, avec l'action, le document et l'heure de son choix.
--
--  CE QUE CE SCRIPT POSE
--  ---------------------
--  1. Le fil d'activité est écrit par la base, au moment des actions qui
--     comptent, par des déclencheurs : missions (création, changement
--     d'état, suppression), équipes de mission, documents (dépôt, changement
--     d'état, suppression), invitations, budgets et taux (sans les montants),
--     grades et rattachements, validations de feuilles de temps, droits
--     d'administration de la plateforme. Auteur = le compte connecté ;
--     cabinet = celui de l'objet. Un journal ne bloque jamais l'action.
--  2. Plus personne n'écrit, ne modifie ni n'efface directement une entrée
--     du fil d'activité.
--  3. Le journal d'accès aux documents n'accepte que « view » ou « download »,
--     sur un document que la personne a le droit de voir, à son nom, à
--     l'heure du serveur.
--
--  Idempotent. Les essais s'annulent d'eux-mêmes.
-- ═══════════════════════════════════════════════════════════════════════════


-- ═══════════════════════════════════════════════════════════════════════════
--  BLOC 1 — LA RÈGLE
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

-- ── 1. Le fil d'activité ──────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.journaliser_activite()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _neuf    jsonb := CASE WHEN TG_OP <> 'DELETE' THEN to_jsonb(NEW) END;
  _ancien  jsonb := CASE WHEN TG_OP <> 'INSERT' THEN to_jsonb(OLD) END;
  _ligne   jsonb := COALESCE(_neuf, _ancien);
  _table   text  := TG_TABLE_NAME;
  _action  text;
  _entite  text;
  _id      uuid;
  _org     uuid;
  _meta    jsonb := '{}'::jsonb;
  _change  text[] := '{}';
  _k       text;
BEGIN
  BEGIN
    -- Colonnes réellement modifiées (hors horodatages techniques)
    IF TG_OP = 'UPDATE' THEN
      FOR _k IN SELECT jsonb_object_keys(_neuf) LOOP
        IF _k NOT IN ('updated_at', 'last_seen', 'is_online', 'last_activity_at')
           AND (_neuf->_k) IS DISTINCT FROM (_ancien->_k) THEN
          _change := _change || _k;
        END IF;
      END LOOP;
      IF cardinality(_change) = 0 THEN RETURN NULL; END IF;
    END IF;

    CASE _table
      WHEN 'missions' THEN
        _entite := 'mission';
        _action := CASE TG_OP WHEN 'INSERT' THEN 'mission_created' WHEN 'DELETE' THEN 'mission_deleted'
                     ELSE CASE WHEN 'status' = ANY(_change) THEN 'mission_status' ELSE 'mission_updated' END END;
        _meta := jsonb_build_object('nom', _ligne->>'name', 'code', _ligne->>'code');
        IF _action = 'mission_status' THEN
          _meta := _meta || jsonb_build_object('avant', _ancien->>'status', 'apres', _neuf->>'status');
        END IF;

      WHEN 'mission_members' THEN
        _entite := 'mission';
        IF TG_OP = 'UPDATE' AND NOT ('role' = ANY(_change)) THEN RETURN NULL; END IF;
        _action := CASE TG_OP WHEN 'INSERT' THEN 'member_added' WHEN 'DELETE' THEN 'member_removed' ELSE 'member_role_changed' END;
        _meta := jsonb_build_object('membre', _ligne->>'user_id', 'role', _ligne->>'role');

      WHEN 'documents' THEN
        _entite := 'document';
        IF TG_OP = 'UPDATE' AND NOT ('status' = ANY(_change)) THEN RETURN NULL; END IF;
        _action := CASE TG_OP WHEN 'INSERT' THEN 'document_upload' WHEN 'DELETE' THEN 'document_deleted' ELSE 'document_status' END;
        _meta := jsonb_build_object('nom', _ligne->>'name');
        IF TG_OP = 'UPDATE' THEN
          _meta := _meta || jsonb_build_object('avant', _ancien->>'status', 'apres', _neuf->>'status');
        END IF;

      WHEN 'invitations' THEN
        _entite := 'invitation';
        IF TG_OP = 'UPDATE' AND NOT ('status' = ANY(_change) OR 'expires_at' = ANY(_change)) THEN RETURN NULL; END IF;
        _action := CASE TG_OP WHEN 'INSERT' THEN 'invitation_created' WHEN 'DELETE' THEN 'invitation_deleted' ELSE 'invitation_updated' END;
        _meta := jsonb_build_object('email', _ligne->>'email', 'grade', _ligne->>'grade', 'statut', _ligne->>'status');

      WHEN 'mission_budgets' THEN
        _entite := 'mission';
        _action := CASE TG_OP WHEN 'DELETE' THEN 'budget_deleted' ELSE 'budget_set' END;
        -- jamais le montant : le budget n'est visible que de l'associé et du directeur de la mission
        _meta := jsonb_build_object('mission', _ligne->>'mission_id');

      WHEN 'daily_rates' THEN
        _entite := 'tarif';
        _action := CASE TG_OP WHEN 'DELETE' THEN 'rate_deleted' ELSE 'rate_set' END;
        _meta := jsonb_build_object('grade', _ligne->>'grade');

      WHEN 'profiles' THEN
        _entite := 'collaborateur';
        IF TG_OP = 'INSERT' THEN
          _action := 'member_joined';
        ELSIF TG_OP = 'DELETE' THEN
          _action := 'member_deleted';
        ELSIF 'grade' = ANY(_change) THEN
          _action := 'grade_changed';
          _meta := jsonb_build_object('avant', _ancien->>'grade', 'apres', _neuf->>'grade');
        ELSIF 'organization_id' = ANY(_change) OR 'supprime_le' = ANY(_change) THEN
          _action := 'member_moved';
        ELSE
          RETURN NULL;
        END IF;
        _meta := _meta || jsonb_build_object('nom', _ligne->>'full_name');

      WHEN 'time_entries' THEN
        _entite := 'temps';
        IF TG_OP <> 'UPDATE' OR NOT ('status' = ANY(_change)) THEN RETURN NULL; END IF;
        _action := 'timesheet_' || COALESCE(_neuf->>'status', 'changed');
        _meta := jsonb_build_object('collaborateur', _ligne->>'user_id', 'date', _ligne->>'date');

      WHEN 'platform_admins' THEN
        _entite := 'plateforme';
        _action := 'platform_admin_' || lower(TG_OP);
        _meta := jsonb_build_object('email', _ligne->>'email', 'role', _ligne->>'role', 'actif', _ligne->>'is_active');

      ELSE
        RETURN NULL;
    END CASE;

    BEGIN _id := (_ligne->>'id')::uuid; EXCEPTION WHEN OTHERS THEN _id := NULL; END;
    IF _table = 'mission_members' OR _table = 'mission_budgets' THEN
      BEGIN _id := (_ligne->>'mission_id')::uuid; EXCEPTION WHEN OTHERS THEN NULL; END;
    END IF;

    -- Le cabinet de l'objet ; sinon celui de sa mission ; sinon celui de la personne.
    BEGIN _org := (_ligne->>'organization_id')::uuid; EXCEPTION WHEN OTHERS THEN _org := NULL; END;
    IF _org IS NULL AND _ligne ? 'mission_id' THEN
      SELECT m.organization_id INTO _org FROM public.missions m WHERE m.id = (_ligne->>'mission_id')::uuid;
    END IF;
    IF _org IS NULL AND _ligne ? 'user_id' THEN
      SELECT p.organization_id INTO _org FROM public.profiles p WHERE p.id = (_ligne->>'user_id')::uuid;
    END IF;

    IF TG_OP = 'UPDATE' THEN
      _meta := _meta || jsonb_build_object('champs', to_jsonb(_change));
    END IF;
    IF auth.uid() IS NULL THEN
      _meta := _meta || jsonb_build_object('par', 'serveur');
    END IF;

    INSERT INTO public.activity_logs (user_id, organization_id, action, entity_type, entity_id, metadata)
    VALUES (auth.uid(), _org, _action, _entite, _id, _meta);
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'journaliser_activite (%) : %', _table, SQLERRM;   -- un journal ne bloque jamais l'action
  END;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.journaliser_activite() FROM PUBLIC, anon, authenticated;

DO $declencheurs$
DECLARE
  _t text;
BEGIN
  FOREACH _t IN ARRAY ARRAY['missions', 'mission_members', 'documents', 'invitations',
                            'mission_budgets', 'daily_rates', 'profiles', 'time_entries',
                            'platform_admins'] LOOP
    IF to_regclass('public.' || _t) IS NOT NULL THEN
      EXECUTE format('DROP TRIGGER IF EXISTS trg_journal_activite ON public.%I', _t);
      EXECUTE format('CREATE TRIGGER trg_journal_activite AFTER INSERT OR UPDATE OR DELETE ON public.%I
                      FOR EACH ROW EXECUTE FUNCTION public.journaliser_activite()', _t);
    END IF;
  END LOOP;
END $declencheurs$;

-- Personne n'écrit plus directement dans le fil d'activité.
DROP POLICY IF EXISTS "activity_logs_insert" ON public.activity_logs;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.activity_logs FROM PUBLIC, anon, authenticated;


-- ── 2. Le journal d'accès aux documents ───────────────────────────────────

-- Le document doit être visible de la personne : la sous-requête sur
-- documents s'exécute avec SES droits (règles d'accès de documents).
DROP POLICY IF EXISTS "doc_access_log_insert" ON public.document_access_log;
CREATE POLICY "doc_access_log_insert" ON public.document_access_log
  FOR INSERT TO authenticated
  WITH CHECK (
    user_id = auth.uid()
    AND action IN ('view', 'download')
    AND EXISTS (SELECT 1 FROM public.documents d WHERE d.id = document_access_log.document_id)
  );

-- L'heure et l'auteur sont ceux du serveur.
CREATE OR REPLACE FUNCTION public.encadrer_acces_document()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  NEW.created_at := now();
  IF auth.uid() IS NOT NULL THEN NEW.user_id := auth.uid(); END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS trg_encadrer_acces_document ON public.document_access_log;
CREATE TRIGGER trg_encadrer_acces_document BEFORE INSERT ON public.document_access_log
  FOR EACH ROW EXECUTE FUNCTION public.encadrer_acces_document();

REVOKE UPDATE, DELETE, TRUNCATE ON public.document_access_log FROM PUBLIC, anon, authenticated;
GRANT INSERT, SELECT ON public.document_access_log TO authenticated;

COMMIT;


-- ═══════════════════════════════════════════════════════════════════════════
--  BLOC 2 — LES ESSAIS (cabinet et comptes d'essai, annulés à la fin)
-- ═══════════════════════════════════════════════════════════════════════════

CREATE OR REPLACE FUNCTION public.essai_journaux_58()
RETURNS TABLE (n int, etat text, controle text, detail text)
LANGUAGE plpgsql AS $$
DECLARE
  _org   uuid := gen_random_uuid();
  _autre uuid := gen_random_uuid();
  _da    uuid := gen_random_uuid();
  _aud   uuid := gen_random_uuid();
  _mis   uuid := gen_random_uuid();
  _doc   uuid := gen_random_uuid();
  _cache uuid;
  _ok    boolean;
  _msg   text;
  _r     record;
  _n int[] := '{}'; _e text[] := '{}'; _c text[] := '{}'; _d text[] := '{}';
BEGIN
  BEGIN
    INSERT INTO public.organizations (id, name, slug) VALUES
      (_org, 'Essai 58', 'essai-58-' || _org), (_autre, 'Autre 58', 'autre-58-' || _autre);
    INSERT INTO auth.users (id, email) VALUES (_da, 'da-58@exemple.invalid'), (_aud, 'aud-58@exemple.invalid');
    INSERT INTO public.profiles (id, email, full_name, organization_id, grade)
    VALUES (_da, 'da-58@exemple.invalid', 'DA 58', _org, 'DA'), (_aud, 'aud-58@exemple.invalid', 'AUD 58', _org, 'AUD')
    ON CONFLICT (id) DO UPDATE SET organization_id = EXCLUDED.organization_id, grade = EXCLUDED.grade;

    -- Le DA agit : création de mission, ajout d'un membre, dépôt, changement d'état
    PERFORM set_config('request.jwt.claim.sub', _da::text, true);
    PERFORM set_config('request.jwt.claims', json_build_object('sub', _da, 'role', 'authenticated')::text, true);
    INSERT INTO public.missions (id, organization_id, name, code, status)
    VALUES (_mis, _org, 'Mission 58', 'M58-' || left(_mis::text, 8), 'active');
    -- Vos règles de staffing peuvent refuser un compte d'essai incomplet
    -- (grade, échelon) : dans ce cas, l'ajout de membre n'est pas essayé.
    BEGIN
      INSERT INTO public.mission_members (mission_id, user_id, role) VALUES (_mis, _aud, 'auditeur')
        ON CONFLICT DO NOTHING;
    EXCEPTION WHEN OTHERS THEN
      _cache := NULL;
    END;
    INSERT INTO public.documents (id, organization_id, mission_id, name, file_path, status)
    VALUES (_doc, _org, _mis, 'Rapport 58.pdf', _org || '/essai-58.pdf', 'draft');
    UPDATE public.missions SET status = 'completed' WHERE id = _mis;
    UPDATE public.profiles SET grade = 'AS' WHERE id = _aud;
    UPDATE public.profiles SET is_online = NOT COALESCE(is_online, false) WHERE id = _aud;  -- ne doit rien écrire

    SELECT string_agg(action, ',' ORDER BY action) INTO _msg FROM public.activity_logs
    WHERE organization_id = _org AND user_id = _da;
    _ok := _msg LIKE '%mission_created%' AND _msg LIKE '%mission_status%' AND _msg LIKE '%document_upload%'
       AND _msg LIKE '%grade_changed%'
       AND (NOT EXISTS (SELECT 1 FROM public.mission_members WHERE mission_id = _mis)
            OR _msg LIKE '%member_added%');
    _n := _n || 1; _c := _c || 'Les actions du DA sont journalisees, dans son cabinet, a son nom'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || _msg;

    _ok := NOT EXISTS (SELECT 1 FROM public.activity_logs WHERE organization_id = _org
                       AND metadata->'champs' ? 'is_online');
    _n := _n || 2; _c := _c || 'Un simple changement de presence n''est pas journalise'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    _ok := (SELECT metadata->>'avant' || '->' || (metadata->>'apres') FROM public.activity_logs
            WHERE organization_id = _org AND action = 'mission_status' LIMIT 1) = 'active->completed';
    _n := _n || 3; _c := _c || 'Le changement d''etat garde l''avant et l''apres'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    -- 4. Un compte ne peut plus écrire dans le fil, ni chez lui ni ailleurs
    _ok := true;
    BEGIN
      PERFORM set_config('request.jwt.claim.sub', _aud::text, true);
      PERFORM set_config('request.jwt.claims', json_build_object('sub', _aud, 'role', 'authenticated')::text, true);
      PERFORM set_config('role', 'authenticated', true);
      INSERT INTO public.activity_logs (user_id, organization_id, action) VALUES (_aud, _autre, 'faux');
      _ok := false;
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
    PERFORM set_config('role', 'postgres', true);
    _n := _n || 4; _c := _c || 'Plus personne n''ecrit directement dans le fil d''activite'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    -- 5. Journal d'accès : accepté sur un document visible, avec l'heure du serveur
    _ok := false; _msg := NULL;
    BEGIN
      PERFORM set_config('request.jwt.claim.sub', _da::text, true);
      PERFORM set_config('request.jwt.claims', json_build_object('sub', _da, 'role', 'authenticated')::text, true);
      PERFORM set_config('role', 'authenticated', true);
      INSERT INTO public.document_access_log (document_id, user_id, action, created_at)
      VALUES (_doc, _da, 'download', '2020-01-01');
      PERFORM set_config('role', 'postgres', true);
      _ok := EXISTS (SELECT 1 FROM public.document_access_log
                     WHERE document_id = _doc AND user_id = _da AND created_at > now() - interval '1 minute');
    EXCEPTION WHEN OTHERS THEN
      PERFORM set_config('role', 'postgres', true); _msg := SQLERRM;
    END;
    _n := _n || 5; _c := _c || 'Acces a un document visible : accepte, a l''heure du serveur'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' WHEN _msg ILIKE '%row-level%' THEN 'A VOIR' ELSE '**ECHEC**' END)::text;
    _d := _d || COALESCE(_msg, 'date imposee 2020 remplacee par maintenant')::text;

    -- 6. Action inventée, ou document inexistant : refusé
    _ok := true;
    FOR _r IN SELECT * FROM (VALUES ('effacer', _doc), ('view', gen_random_uuid())) AS v(action, doc) LOOP
      BEGIN
        PERFORM set_config('role', 'authenticated', true);
        INSERT INTO public.document_access_log (document_id, user_id, action) VALUES (_r.doc, _da, _r.action);
        _ok := false;
      EXCEPTION WHEN OTHERS THEN NULL;
      END;
      PERFORM set_config('role', 'postgres', true);
    END LOOP;
    _n := _n || 6; _c := _c || 'Action inventee ou document introuvable : refuse'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    -- 7. Une action côté serveur (sans compte) est marquée comme telle
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claims', '', true);
    UPDATE public.documents SET status = 'approved' WHERE id = _doc;
    _ok := EXISTS (SELECT 1 FROM public.activity_logs WHERE organization_id = _org
                   AND action = 'document_status' AND metadata->>'par' = 'serveur' AND user_id IS NULL);
    _n := _n || 7; _c := _c || 'Une action du serveur est journalisee comme telle'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    RAISE EXCEPTION 'ANNULATION_VOULUE';
  EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('role', 'postgres', true);
    IF SQLERRM <> 'ANNULATION_VOULUE' THEN
      _n := _n || 99; _e := _e || '**ECHEC**'::text;
      _c := _c || 'Les essais se sont interrompus'::text; _d := _d || left(SQLERRM, 200);
    END IF;
  END;

  _n := _n || 8; _c := _c || 'Neuf tables sous journal'::text;
  SELECT count(*), string_agg(c.relname, ', ' ORDER BY c.relname) INTO _r
  FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid WHERE t.tgname = 'trg_journal_activite';
  _e := _e || (CASE WHEN _r.count >= 8 THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || _r.string_agg;

  _n := _n || 9; _c := _c || 'Les essais n''ont rien laisse'::text;
  _ok := NOT EXISTS (SELECT 1 FROM public.organizations WHERE id IN (_org, _autre))
     AND NOT EXISTS (SELECT 1 FROM public.activity_logs WHERE organization_id IN (_org, _autre));
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

  FOR i IN 1 .. array_length(_n, 1) LOOP
    n := _n[i]; etat := _e[i]; controle := _c[i]; detail := _d[i];
    RETURN NEXT;
  END LOOP;
END;
$$;

-- La fonction d'essai reste en place, fermée à tous les comptes. Pour l'effacer :
--   DROP FUNCTION public.essai_journaux_58();
REVOKE ALL ON FUNCTION public.essai_journaux_58() FROM PUBLIC, anon, authenticated;

SELECT n AS "N", etat AS "Etat", controle AS "Controle", detail AS "Detail"
FROM public.essai_journaux_58()
ORDER BY n;
