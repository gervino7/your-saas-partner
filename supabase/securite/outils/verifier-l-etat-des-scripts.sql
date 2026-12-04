-- ═══════════════════════════════════════════════════════════════════════════
--  MISSION-DGC · ÉTAT DES SCRIPTS — CE QUI EST POSÉ, CE QUI NE L'EST PAS
--  Lecture seule. Rien n'est modifié par ce fichier.
-- ═══════════════════════════════════════════════════════════════════════════
--  Chaque script laisse une signature en base : une fonction, une politique,
--  une contrainte. Ce fichier les cherche et vous dit, sans que vous ayez à
--  vous souvenir, lesquels sont passés.
-- ═══════════════════════════════════════════════════════════════════════════

SELECT script AS "Script", ce_qu_il_pose AS "Ce qu'il pose",
       CASE WHEN pose THEN 'pose' ELSE '**a faire**' END AS "Etat"
FROM (VALUES

  ('correctif-30a', 'Une mission peut etre supprimee',
   (SELECT COALESCE((SELECT prosrc FROM pg_proc WHERE proname='dossier_systeme_protege' LIMIT 1), '')
      ~ 'n''existe deja plus')),

  ('evaluation-32',  'L''onglet documents partages est retire de la base',
   NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
                WHERE n.nspname='public' AND p.proname='get_client_shared_documents')),

  ('evaluation-38',  'Le statut « Annulee » existe',
   (SELECT COALESCE((SELECT pg_get_constraintdef(oid) FROM pg_constraint
                      WHERE conname='missions_status_check'), '') ~ 'cancelled')),

  ('evaluation-39',  'La grille revient au directeur associe',
   EXISTS (SELECT 1 FROM pg_policies WHERE tablename='evaluation_grades'
            AND policyname='grille_par_le_da')),

  ('evaluation-40',  'Le code CM est devenu MGR',
   NOT EXISTS (SELECT 1 FROM pg_constraint
                WHERE conname='profiles_grade_check' AND pg_get_constraintdef(oid) ~ '''CM''')),

  ('evaluation-41',  'Le Manager domine le Superviseur',
   COALESCE((SELECT (regexp_match(e.expr, 'WHEN ''MGR''(?:::text)?\s+THEN\s+(\d+)'))[1]::int
                  < (regexp_match(e.expr, 'WHEN ''SUP''(?:::text)?\s+THEN\s+(\d+)'))[1]::int
             FROM (SELECT COALESCE(
               (SELECT pg_get_expr(d.adbin, d.adrelid) FROM pg_attrdef d
                JOIN pg_class cl ON cl.oid=d.adrelid JOIN pg_namespace n ON n.oid=cl.relnamespace
                JOIN pg_attribute a ON a.attrelid=d.adrelid AND a.attnum=d.adnum
                WHERE n.nspname='public' AND cl.relname='profiles' AND a.attname='grade_level'),
               (SELECT (regexp_match(p.prosrc, 'NEW\.grade_level := \((.*?)\);\s*RETURN'))[1]
                FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
                WHERE n.nspname='public' AND p.proname='calculer_profiles_grade_level')) AS expr) e),
            false)),

  ('evaluation-42',  'La disponibilite renvoie l''identifiant',
   to_regprocedure('public.disponibilite(date,date)') IS NOT NULL
   AND pg_get_function_result('public.disponibilite(date,date)'::regprocedure) ~ 'collaborateur_id'),

  ('correctif-42a',  'Nos fonctions sont fermees au role anon',
   to_regprocedure('public.disponibilite(date,date)') IS NOT NULL
   AND NOT has_function_privilege('anon','public.disponibilite(date,date)','EXECUTE')),

  ('correctif-42b',  'Les fonctions de purge sont fermees au role anon',
   NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
                WHERE n.nspname='public'
                  AND p.proname IN ('purge_old_activity_data','purge_old_attendance',
                                    'expire_portal_invitations')
                  AND has_function_privilege('anon', p.oid, 'EXECUTE'))),

  ('evaluation-43',  'Les quatre collaborateurs sont assis sur leur echelon',
   NOT EXISTS (
     SELECT 1 FROM profiles p
     WHERE p.grade_echelon IS NOT NULL
       AND EXISTS (SELECT 1 FROM evaluation_grades g
                    WHERE g.organization_id = p.organization_id AND g.practice = p.practice
                      AND lower(btrim(g.echelon)) = lower(btrim(p.grade_echelon))
                      AND g.maps_to_grade <> p.grade))),

  ('evaluation-44',  'Le budget ne depend plus que du role de mission',
   (SELECT COALESCE((SELECT prosrc FROM pg_proc WHERE proname='peut_voir_le_budget' LIMIT 1), 'has_role')
      !~ 'has_role')),

  ('evaluation-45',  'La disponibilite ne nomme pas les missions des autres',
   (SELECT COALESCE((SELECT prosrc FROM pg_proc WHERE proname='disponibilite' LIMIT 1), '')
      ~ 'hors de votre portee')),

  ('correctif-28a',  'Les fichiers restent accessibles (chaine du portail)',
   NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='storage'
                AND COALESCE(qual,'') ~ 'current_portal_client')),

  -- Les anciens scripts 28 et 29 (supprimer le portail client) sont remplacés
  -- par le script 61, qui le ferme en gardant les pièces déposées.
  ('evaluation-61',  'Le portail client est ferme (comptes, tables, fonctions)',
   COALESCE((SELECT prosrc FROM pg_proc WHERE proname='current_portal_client' LIMIT 1), '') ~ 'NULL::uuid'
   AND NOT EXISTS (SELECT 1 FROM public.portal_users WHERE is_active)
   AND NOT has_table_privilege('authenticated','public.client_portal_tokens','SELECT')
   AND NOT has_table_privilege('authenticated','public.portal_users','INSERT')
   AND NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
                    WHERE n.nspname='public' AND p.proname ILIKE '%portal%'
                      AND p.prorettype <> 'trigger'::regtype
                      AND has_function_privilege('authenticated', p.oid, 'EXECUTE'))),

  ('evaluation-62',  'Fiche cabinet et recherche d''utilisateurs peuvent ecrire au journal',
   NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
                WHERE n.nspname='public' AND p.provolatile IN ('s','i')
                  AND p.prosrc ~ 'log_super_admin_action')),

  ('evaluation-50',  'Seuls DA, DM et administrateur invitent ; invitation liee a l''adresse',
   to_regprocedure('public.peut_inviter(uuid,text)') IS NOT NULL
   AND EXISTS (SELECT 1 FROM pg_trigger WHERE tgname='trg_encadrer_invitation'
                AND tgrelid='public.invitations'::regclass)),

  ('evaluation-51',  'Seul l''administrateur de la plateforme cree un cabinet',
   to_regprocedure('public.super_admin_creer_cabinet(text,text,text,text,jsonb)') IS NOT NULL
   AND NOT has_function_privilege('anon','public.super_admin_creer_cabinet(text,text,text,text,jsonb)','EXECUTE')),

  ('evaluation-52',  'Ajout direct d''un membre avec mot de passe provisoire',
   to_regprocedure('public.peut_ajouter_directement(uuid,text)') IS NOT NULL
   AND EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
                WHERE n.nspname='public' AND c.relname='mots_de_passe_provisoires' AND c.relrowsecurity)),

  ('evaluation-53',  'Journal des suppressions inalterable',
   EXISTS (SELECT 1 FROM pg_trigger WHERE tgname='trg_journal_inalterable'
            AND tgrelid=to_regclass('public.journal_des_suppressions'))
   AND EXISTS (SELECT 1 FROM information_schema.columns
                WHERE table_schema='public' AND table_name='profiles' AND column_name='supprime_le')),

  ('evaluation-54',  'Portail COPIL : codes verifies par le serveur seul',
   to_regprocedure('public.copil_verifier_code(uuid,text,text)') IS NOT NULL
   AND NOT has_function_privilege('anon','public.copil_verifier_code(uuid,text,text)','EXECUTE')
   AND NOT has_function_privilege('authenticated','public.copil_verifier_code(uuid,text,text)','EXECUTE')),

  ('evaluation-55',  'Export de sauvegarde reserve au serveur',
   to_regprocedure('public.sauvegarde_table(text,bigint,integer)') IS NOT NULL
   AND NOT has_function_privilege('anon','public.sauvegarde_table(text,bigint,integer)','EXECUTE')
   AND NOT has_function_privilege('authenticated','public.sauvegarde_table(text,bigint,integer)','EXECUTE')),

  ('evaluation-56',  'Controle du second facteur present',
   to_regprocedure('public.verifier_second_facteur()') IS NOT NULL
   AND to_regprocedure('public.session_au_niveau()') IS NOT NULL),

  ('evaluation-56b', 'Second facteur exige avant chaque requete et sur le stockage',
   EXISTS (SELECT 1 FROM pg_db_role_setting s JOIN pg_roles r ON r.oid=s.setrole
            WHERE r.rolname='authenticator'
              AND array_to_string(s.setconfig, ',') ~ 'pgrst\.db_pre_request=public\.verifier_second_facteur')
   AND EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='storage' AND tablename='objects'
                AND policyname='second_facteur_stockage' AND permissive='RESTRICTIVE')),

  ('evaluation-57',  'Second facteur par courriel, verifie par le serveur seul',
   to_regclass('public.second_facteur_codes') IS NOT NULL
   AND to_regprocedure('public.sf_verifier_code(uuid,uuid,text)') IS NOT NULL
   AND NOT has_function_privilege('anon','public.sf_verifier_code(uuid,uuid,text)','EXECUTE')
   AND NOT has_function_privilege('authenticated','public.sf_verifier_code(uuid,uuid,text)','EXECUTE')),

  ('evaluation-58',  'Le fil d''activite n''est ecrit que par la base',
   (SELECT count(*) FROM pg_trigger WHERE tgname='trg_journal_activite') >= 9
   AND NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public'
                    AND tablename='activity_logs' AND policyname='activity_logs_insert')
   AND NOT has_table_privilege('authenticated','public.activity_logs','INSERT')
   AND EXISTS (SELECT 1 FROM pg_trigger WHERE tgname='trg_encadrer_acces_document')),

  ('evaluation-59',  'Limites de requetes reservees au serveur',
   to_regprocedure('public.limite_depassee(text,integer,interval)') IS NOT NULL
   AND NOT has_function_privilege('anon','public.limite_depassee(text,integer,interval)','EXECUTE')
   AND NOT has_function_privilege('authenticated','public.limite_depassee(text,integer,interval)','EXECUTE')
   AND EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
                WHERE n.nspname='public' AND c.relname='limites_requetes' AND c.relrowsecurity)),

  ('evaluation-60',  'Le compte supprime part au cabinet d''archive',
   to_regprocedure('public.cabinet_d_archive()') IS NOT NULL
   AND NOT has_function_privilege('anon','public.cabinet_d_archive()','EXECUTE')
   AND NOT has_function_privilege('authenticated','public.cabinet_d_archive()','EXECUTE')
   AND (SELECT COALESCE((SELECT prosrc FROM pg_proc WHERE proname='supprimer_compte' LIMIT 1), '')
          ~ 'cabinet_d_archive'))

) AS t(script, ce_qu_il_pose, pose)
ORDER BY pose, script;


-- ═══════════════════════════════════════════════════════════════════════════
--  LES PETITES DETTES
-- ═══════════════════════════════════════════════════════════════════════════

SELECT sujet AS "Sujet", etat AS "Etat"
FROM (VALUES
  ('La table timesheets, doublon vide',
   CASE WHEN NOT EXISTS (SELECT 1 FROM pg_tables WHERE schemaname='public' AND tablename='timesheets')
        THEN 'supprimee'
        ELSE (xpath('/row/n/text()', query_to_xml('SELECT count(*) AS n FROM public.timesheets', false, true, '')))[1]::text
             ||' ligne(s) — rien ne la lit' END),
  ('Missions sans associe dans leur equipe',
   (SELECT count(*)::text FROM missions m
     WHERE m.status <> 'cancelled'
       AND NOT EXISTS (SELECT 1 FROM mission_members mm
                        WHERE mm.mission_id = m.id AND mm.role = 'associe'))),
  ('Collaborateurs sans echelon',
   (SELECT count(*)::text FROM profiles WHERE grade_echelon IS NULL)),
  ('Collaborateurs dont le grade contredit l''echelon',
   (SELECT count(*)::text FROM profiles p
     WHERE p.grade_echelon IS NOT NULL
       AND EXISTS (SELECT 1 FROM evaluation_grades g
                    WHERE g.organization_id = p.organization_id AND g.practice = p.practice
                      AND lower(btrim(g.echelon)) = lower(btrim(p.grade_echelon))
                      AND g.maps_to_grade <> p.grade))),
  ('Budgets enregistres',
   (SELECT count(*)::text FROM mission_budgets WHERE amount IS NOT NULL)),
  ('Taux journaliers officiels',
   (SELECT count(*)::text FROM daily_rates))
) AS t(sujet, etat) ORDER BY sujet;
