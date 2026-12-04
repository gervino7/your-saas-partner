-- ═══════════════════════════════════════════════════════════════════════════
--  MISSION-DGC · SCRIPT 62 — LA FICHE D'UN CABINET ET LA RECHERCHE
--  D'UTILISATEURS S'AFFICHENT DE NOUVEAU DANS L'ESPACE SUPER-ADMINISTRATEUR
--  Un seul tableau en sortie : l'éditeur Supabase n'affiche que le dernier.
-- ═══════════════════════════════════════════════════════════════════════════
--
--  LE DÉFAUT
--  ---------
--  super_admin_org_detail (page « Organisations → Voir ») et
--  super_admin_search_users (page « Utilisateurs ») sont déclarées STABLE,
--  c'est-à-dire « en lecture seule ». Or chacune inscrit la consultation au
--  journal d'audit (log_super_admin_action, qui écrit). L'API de Supabase
--  exécute les fonctions STABLE dans une transaction en lecture seule : l'écriture
--  au journal est refusée (« cannot execute INSERT in a read-only
--  transaction »), la fonction échoue, et la page reste vide.
--  Depuis l'éditeur SQL, en revanche, tout fonctionne : c'est pourquoi le
--  diagnostic du 4 décembre ne voyait rien.
--
--  CE QUE CE SCRIPT FAIT
--  ---------------------
--  Il déclare les deux fonctions VOLATILE (« peut écrire »). Rien d'autre ne
--  change : mêmes contrôles d'accès (administrateurs de la plateforme seulement),
--  mêmes données renvoyées, et chaque consultation reste inscrite au journal.
--
--  MARCHE ARRIÈRE : ALTER FUNCTION ... STABLE sur les deux fonctions.
--  Idempotent. Les essais s'annulent d'eux-mêmes.
-- ═══════════════════════════════════════════════════════════════════════════

ALTER FUNCTION public.super_admin_org_detail(uuid) VOLATILE;
ALTER FUNCTION public.super_admin_search_users(text) VOLATILE;


CREATE OR REPLACE FUNCTION public.essai_fiche_cabinet_62()
RETURNS TABLE (n int, etat text, controle text, detail text)
LANGUAGE plpgsql AS $$
DECLARE
  _moi uuid := (SELECT user_id FROM public.platform_admins
                 WHERE is_active AND role = 'owner' ORDER BY granted_at LIMIT 1);
  _org uuid := (SELECT id FROM public.organizations ORDER BY created_at LIMIT 1);
  _avant bigint;
  _apres bigint;
  _ok boolean;
  _txt text;
  _n int[] := '{}'; _e text[] := '{}'; _c text[] := '{}'; _d text[] := '{}';
BEGIN
  -- 1 et 2 : plus aucune fonction en lecture seule qui écrit au journal
  _n := _n || 1; _c := _c || 'La fiche d''un cabinet peut ecrire au journal'::text;
  _ok := (SELECT provolatile FROM pg_proc WHERE oid = 'public.super_admin_org_detail(uuid)'::regprocedure) = 'v';
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

  _n := _n || 2; _c := _c || 'La recherche d''utilisateurs peut ecrire au journal'::text;
  _ok := (SELECT provolatile FROM pg_proc WHERE oid = 'public.super_admin_search_users(text)'::regprocedure) = 'v';
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

  -- 3 : aucune autre fonction « lecture seule » n'appelle le journal d'audit
  _n := _n || 3; _c := _c || 'Aucune autre fonction en lecture seule n''ecrit au journal'::text;
  SELECT string_agg(p.proname, ', ') INTO _txt
  FROM pg_proc p JOIN pg_namespace ns ON ns.oid = p.pronamespace
  WHERE ns.nspname = 'public' AND p.provolatile IN ('s', 'i')
    AND p.prosrc ~ 'log_super_admin_action';
  _e := _e || (CASE WHEN _txt IS NULL THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || _txt;

  -- 4 : appel réel, au nom du propriétaire, avec les droits d'un compte connecté
  _n := _n || 4; _c := _c || 'La fiche s''ouvre et la consultation est journalisee'::text;
  BEGIN
    _avant := (SELECT count(*) FROM public.super_admin_audit_log);
    PERFORM set_config('request.jwt.claim.sub', _moi::text, true);
    PERFORM set_config('request.jwt.claims', json_build_object('sub', _moi, 'role', 'authenticated')::text, true);
    SET LOCAL ROLE authenticated;
    _txt := jsonb_array_length(public.super_admin_org_detail(_org)->'members') || ' membre(s)';
    PERFORM public.super_admin_search_users('abc');
    RESET ROLE;
    _apres := (SELECT count(*) FROM public.super_admin_audit_log);
    _ok := _apres = _avant + 2;
    _txt := _txt || ' ; ' || (_apres - _avant) || ' ligne(s) ajoutee(s) au journal (annulees)';
    RAISE EXCEPTION 'ANNULATION_VOULUE';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'ANNULATION_VOULUE' THEN _ok := false; _txt := SQLERRM; END IF;
  END;
  RESET ROLE;
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || _txt;

  FOR i IN 1 .. array_length(_n, 1) LOOP
    n := _n[i]; etat := _e[i]; controle := _c[i]; detail := _d[i];
    RETURN NEXT;
  END LOOP;
END;
$$;

-- La fonction d'essai reste en place, fermée à tous les comptes. Pour l'effacer :
--   DROP FUNCTION public.essai_fiche_cabinet_62();
REVOKE ALL ON FUNCTION public.essai_fiche_cabinet_62() FROM PUBLIC, anon, authenticated;

SELECT n AS "N", etat AS "Etat", controle AS "Controle", detail AS "Detail"
FROM public.essai_fiche_cabinet_62()
ORDER BY n;
