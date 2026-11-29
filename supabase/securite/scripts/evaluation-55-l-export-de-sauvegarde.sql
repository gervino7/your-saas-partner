-- ═══════════════════════════════════════════════════════════════════════════
--  MISSION-DGC · SCRIPT 55 — L'EXPORT DE SAUVEGARDE
--  Un seul tableau en sortie : l'éditeur Supabase n'affiche que le dernier.
-- ═══════════════════════════════════════════════════════════════════════════
--
--  POURQUOI
--  --------
--  Les sauvegardes de Lovable sont quotidiennes, gardées environ deux
--  semaines, chez le même fournisseur que la base (constat M-06). On ajoute
--  une copie hebdomadaire hors de Lovable, chiffrée, qui servira aussi de
--  point de départ à la migration vers votre propre serveur Supabase.
--
--  CE QUE CE SCRIPT POSE (réservé au serveur, service_role)
--  --------------------------------------------------------
--  sauvegarde_inventaire()
--     Les tables à copier avec leur nombre de lignes, et la liste des
--     fichiers déposés (compartiment, chemin, taille).
--
--  sauvegarde_table(nom, depuis, combien)
--     Une page de lignes d'une table de l'inventaire, en JSON, dans un ordre
--     stable. Toute autre table est refusée.
--
--  Les comptes de connexion (auth.users, auth.identities) sont inclus, avec
--  l'empreinte des mots de passe : c'est ce qui permettra de migrer sans
--  faire redéfinir les mots de passe. L'archive est donc chiffrée, et la
--  fonction Edge qui appelle ces fonctions est gardée par une clé.
--
--  Rien n'est modifié dans vos données. Idempotent.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

CREATE OR REPLACE FUNCTION public.sauvegarde_tables()
RETURNS TABLE (nom text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT 'public.' || c.relname
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
  UNION ALL
  SELECT x FROM unnest(ARRAY['auth.users', 'auth.identities']) AS x
  WHERE to_regclass(x) IS NOT NULL
  ORDER BY 1;
$$;
REVOKE ALL ON FUNCTION public.sauvegarde_tables() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.sauvegarde_tables() TO service_role;


CREATE OR REPLACE FUNCTION public.sauvegarde_inventaire()
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _tables  jsonb := '[]'::jsonb;
  _t       text;
  _n       bigint;
  _fichiers jsonb;
BEGIN
  FOR _t IN SELECT nom FROM public.sauvegarde_tables() LOOP
    EXECUTE format('SELECT count(*) FROM %s', _t::regclass) INTO _n;
    _tables := _tables || jsonb_build_object('nom', _t, 'lignes', _n);
  END LOOP;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'compartiment', o.bucket_id,
           'chemin',       o.name,
           'taille',       COALESCE((o.metadata->>'size')::bigint, 0))
         ORDER BY o.bucket_id, o.name), '[]'::jsonb)
    INTO _fichiers
  FROM storage.objects o
  WHERE o.name IS NOT NULL AND right(o.name, 1) <> '/'
    AND o.name !~ '(^|/)\.emptyFolderPlaceholder$';

  RETURN jsonb_build_object(
    'produit_le', now(),
    'tables',     _tables,
    'fichiers',   _fichiers);
END;
$$;
REVOKE ALL ON FUNCTION public.sauvegarde_inventaire() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.sauvegarde_inventaire() TO service_role;


CREATE OR REPLACE FUNCTION public.sauvegarde_table(_nom text, _depuis bigint DEFAULT 0, _combien integer DEFAULT 1000)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _lignes jsonb;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.sauvegarde_tables() WHERE nom = _nom) THEN
    RAISE EXCEPTION 'table hors inventaire';
  END IF;
  IF _depuis < 0 OR _combien < 1 OR _combien > 5000 THEN
    RAISE EXCEPTION 'page invalide';
  END IF;

  -- ctid : un ordre stable tant que la table ne bouge pas pendant l'export.
  EXECUTE format(
    'SELECT COALESCE(jsonb_agg(to_jsonb(t)), ''[]''::jsonb)
     FROM (SELECT * FROM %s ORDER BY ctid OFFSET $1 LIMIT $2) t', _nom::regclass)
    INTO _lignes USING _depuis, _combien;

  RETURN _lignes;
END;
$$;
REVOKE ALL ON FUNCTION public.sauvegarde_table(text, bigint, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.sauvegarde_table(text, bigint, integer) TO service_role;

COMMIT;


-- ═══════════════════════════════════════════════════════════════════════════
--  BLOC 2 — LES CONTRÔLES
-- ═══════════════════════════════════════════════════════════════════════════

CREATE OR REPLACE FUNCTION public.essai_sauvegarde_55()
RETURNS TABLE (n int, etat text, controle text, detail text)
LANGUAGE plpgsql AS $$
DECLARE
  _inv  jsonb;
  _ok   boolean;
  _msg  text;
  _t    text;
  _page jsonb;
BEGIN
  _inv := public.sauvegarde_inventaire();

  n := 1; controle := 'Inventaire : tables et fichiers';
  etat := CASE WHEN jsonb_array_length(_inv->'tables') > 0 THEN 'OK' ELSE '**ECHEC**' END;
  detail := jsonb_array_length(_inv->'tables') || ' tables, '
         || (SELECT sum((x->>'lignes')::bigint) FROM jsonb_array_elements(_inv->'tables') x) || ' lignes ; '
         || jsonb_array_length(_inv->'fichiers') || ' fichiers, '
         || pg_size_pretty(COALESCE((SELECT sum((x->>'taille')::bigint) FROM jsonb_array_elements(_inv->'fichiers') x), 0));
  RETURN NEXT;

  n := 2; controle := 'Les comptes de connexion sont inclus';
  etat := CASE WHEN EXISTS (SELECT 1 FROM jsonb_array_elements(_inv->'tables') x WHERE x->>'nom' = 'auth.users')
               THEN 'OK' ELSE '**ECHEC**' END;
  detail := (SELECT x->>'lignes' FROM jsonb_array_elements(_inv->'tables') x WHERE x->>'nom' = 'auth.users') || ' comptes';
  RETURN NEXT;

  n := 3; controle := 'Une page de table se lit, dans un ordre stable';
  SELECT x->>'nom' INTO _t FROM jsonb_array_elements(_inv->'tables') x
  WHERE (x->>'lignes')::bigint > 1 AND x->>'nom' LIKE 'public.%' LIMIT 1;
  _page := public.sauvegarde_table(_t, 0, 2);
  etat := CASE WHEN jsonb_array_length(_page) = 2
                AND _page = public.sauvegarde_table(_t, 0, 2) THEN 'OK' ELSE '**ECHEC**' END;
  detail := _t;
  RETURN NEXT;

  n := 4; controle := 'Une table hors inventaire est refusee';
  _ok := false;
  BEGIN
    PERFORM public.sauvegarde_table('auth.sessions', 0, 1);
  EXCEPTION WHEN OTHERS THEN _ok := SQLERRM = 'table hors inventaire'; _msg := SQLERRM;
  END;
  etat := CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END; detail := _msg;
  RETURN NEXT;

  n := 5; controle := 'Seul le serveur peut lancer l''export';
  _ok := NOT has_function_privilege('anon', 'public.sauvegarde_inventaire()', 'EXECUTE')
     AND NOT has_function_privilege('authenticated', 'public.sauvegarde_inventaire()', 'EXECUTE')
     AND NOT has_function_privilege('anon', 'public.sauvegarde_table(text,bigint,integer)', 'EXECUTE')
     AND NOT has_function_privilege('authenticated', 'public.sauvegarde_table(text,bigint,integer)', 'EXECUTE')
     AND NOT has_function_privilege('authenticated', 'public.sauvegarde_tables()', 'EXECUTE');
  etat := CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END; detail := NULL;
  RETURN NEXT;
END;
$$;

-- La fonction d'essai reste en place, fermée à tous les comptes. Pour l'effacer :
--   DROP FUNCTION public.essai_sauvegarde_55();
REVOKE ALL ON FUNCTION public.essai_sauvegarde_55() FROM PUBLIC, anon, authenticated;

SELECT n AS "N", etat AS "Etat", controle AS "Controle", detail AS "Detail"
FROM public.essai_sauvegarde_55()
ORDER BY n;
