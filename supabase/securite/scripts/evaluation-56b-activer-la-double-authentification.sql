-- ═══════════════════════════════════════════════════════════════════════════
--  MISSION-DGC · SCRIPT 56b — ACTIVER LA DOUBLE AUTHENTIFICATION
--  Un seul tableau en sortie : l'éditeur Supabase n'affiche que le dernier.
-- ═══════════════════════════════════════════════════════════════════════════
--
--  À EXÉCUTER SEULEMENT QUAND :
--    1. les scripts 56 et 57 sont en place (contrôles OK) ;
--    2. l'application avec la page /second-facteur par courriel est publiée
--       (demande de fusion « Second facteur par courriel », puis Publish →
--       Update) ;
--    3. vous avez reçu et validé au moins un code par courriel depuis cette
--       page : la preuve que l'envoi fonctionne.
--
--  CE QU'IL FAIT
--  -------------
--  1. Branche verifier_second_facteur() avant chaque requête de l'application
--     (pgrst.db_pre_request) : dès lors, un DA ou un administrateur de la
--     plateforme sans second facteur ne peut plus rien lire ni écrire.
--  2. Applique la même exigence au stockage des fichiers (règle restrictive
--     sur storage.objects).
--
--  MARCHE ARRIÈRE (en cas de problème, exécuter ces trois lignes) :
--     ALTER ROLE authenticator RESET pgrst.db_pre_request;
--     NOTIFY pgrst, 'reload config';
--     DROP POLICY IF EXISTS "second_facteur_stockage" ON storage.objects;
--
--  Idempotent.
-- ═══════════════════════════════════════════════════════════════════════════

DO $avant$
DECLARE
  _existant text;
BEGIN
  IF to_regprocedure('public.sf_session_validee(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION 'Appliquez d''abord les scripts 56 et 57.';
  END IF;

  -- Ne jamais écraser un autre contrôle déjà branché.
  SELECT split_part(c, '=', 2) INTO _existant
  FROM pg_roles r, unnest(r.rolconfig) c
  WHERE r.rolname = 'authenticator' AND c LIKE 'pgrst.db_pre_request=%';
  IF _existant IS NOT NULL AND _existant <> 'public.verifier_second_facteur' THEN
    RAISE EXCEPTION 'Un autre contrôle est déjà branché (%) : ne rien activer, me le signaler.', _existant;
  END IF;
END $avant$;

ALTER ROLE authenticator SET pgrst.db_pre_request = 'public.verifier_second_facteur';
NOTIFY pgrst, 'reload config';

DROP POLICY IF EXISTS "second_facteur_stockage" ON storage.objects;
CREATE POLICY "second_facteur_stockage" ON storage.objects
  AS RESTRICTIVE FOR ALL TO authenticated
  USING (public.session_au_niveau())
  WITH CHECK (public.session_au_niveau());


-- ═══════════════════════════════════════════════════════════════════════════
--  LE RÉSULTAT
-- ═══════════════════════════════════════════════════════════════════════════

SELECT n AS "N", etat AS "Etat", controle AS "Controle", detail AS "Detail" FROM (
  SELECT 1 AS n,
         CASE WHEN EXISTS (SELECT 1 FROM pg_roles r, unnest(r.rolconfig) c
                           WHERE r.rolname = 'authenticator'
                             AND c = 'pgrst.db_pre_request=public.verifier_second_facteur')
              THEN 'OK' ELSE '**ECHEC**' END AS etat,
         'Le controle est branche avant chaque requete' AS controle,
         NULL::text AS detail
  UNION ALL
  SELECT 2,
         CASE WHEN EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'storage' AND tablename = 'objects'
                             AND policyname = 'second_facteur_stockage' AND permissive = 'RESTRICTIVE')
              THEN 'OK' ELSE '**ECHEC**' END,
         'Le stockage exige aussi le second facteur', NULL
  UNION ALL
  SELECT 3, 'INFO', 'Comptes concernes : code par courriel deja valide ?',
         (SELECT string_agg(p.full_name || ' : '
                  || COALESCE('oui, le ' || to_char((SELECT max(s.valide_le) FROM public.second_facteur_sessions s
                                                     WHERE s.user_id = p.id), 'DD/MM HH24:MI'),
                              'pas encore (le fera a sa prochaine connexion)'), ' ; ')
          FROM public.profiles p WHERE public.second_facteur_requis(p.id))
) t ORDER BY n;
