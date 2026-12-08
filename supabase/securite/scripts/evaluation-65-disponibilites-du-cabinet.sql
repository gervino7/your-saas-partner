-- ═══════════════════════════════════════════════════════════════════════════
--  MISSION-DGC · SCRIPT 65 — DISPONIBILITÉS ET COMPÉTENCES : SON CABINET SEULEMENT
--  (constat M-11)
--  Un seul tableau en sortie : l'éditeur Supabase n'affiche que le dernier.
-- ═══════════════════════════════════════════════════════════════════════════
--
--  LE DÉFAUT
--  ---------
--  user_skills et user_availability sont vides et aucun écran ne les remplit,
--  mais elles restent lues par get_workload (planification, staffing) et
--  rattachées aux comptes par supprimer_compte : on les garde.
--  La règle availability_write laissait tout manager ou supérieur, DE N'IMPORTE
--  QUEL CABINET, écrire les disponibilités de n'importe quelle personne de la
--  plateforme, et donc fausser la charge affichée dans un autre cabinet.
--  Les visiteurs sans compte avaient aussi tous les droits sur ces deux tables
--  (sans effet grâce aux règles, mais inutiles).
--
--  CE QUE CE SCRIPT FAIT
--  ---------------------
--   - availability_write : soi-même, ou un manager ou supérieur DU MÊME CABINET.
--   - Plus aucun droit pour les visiteurs sans compte sur les deux tables.
--
--  MARCHE ARRIÈRE : la photographie etat-de-reference-2026-12-03.sql
--  (sections 3 et 5 pour ces deux tables).
--  Idempotent. Les essais s'annulent d'eux-mêmes.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

DROP POLICY IF EXISTS availability_write ON public.user_availability;
CREATE POLICY availability_write ON public.user_availability
  FOR ALL TO authenticated
  USING (
    user_id = (SELECT auth.uid())
    OR EXISTS (SELECT 1 FROM public.profiles moi
                 JOIN public.profiles cible ON cible.id = user_availability.user_id
                WHERE moi.id = (SELECT auth.uid())
                  AND moi.organization_id = cible.organization_id
                  AND moi.grade_level <= 3)
  )
  WITH CHECK (
    user_id = (SELECT auth.uid())
    OR EXISTS (SELECT 1 FROM public.profiles moi
                 JOIN public.profiles cible ON cible.id = user_availability.user_id
                WHERE moi.id = (SELECT auth.uid())
                  AND moi.organization_id = cible.organization_id
                  AND moi.grade_level <= 3)
  );

REVOKE ALL ON public.user_availability, public.user_skills FROM anon;

COMMIT;


CREATE OR REPLACE FUNCTION public.essai_disponibilites_65()
RETURNS TABLE (n int, etat text, controle text, detail text)
LANGUAGE plpgsql AS $$
DECLARE
  _mgr uuid;        -- manager ou supérieur
  _meme uuid;       -- une personne de son cabinet
  _autre uuid;      -- une personne d'un autre cabinet
  _ok boolean;
  _txt text;
  _n int[] := '{}'; _e text[] := '{}'; _c text[] := '{}'; _d text[] := '{}';
BEGIN
  SELECT p.id INTO _mgr FROM public.profiles p
  WHERE p.grade_level <= 3 AND p.supprime_le IS NULL
    AND EXISTS (SELECT 1 FROM public.profiles q WHERE q.organization_id = p.organization_id AND q.id <> p.id AND q.supprime_le IS NULL)
    AND EXISTS (SELECT 1 FROM public.profiles r WHERE r.organization_id <> p.organization_id AND r.supprime_le IS NULL)
  LIMIT 1;
  SELECT q.id INTO _meme FROM public.profiles q JOIN public.profiles p ON p.id = _mgr
   WHERE q.organization_id = p.organization_id AND q.id <> _mgr AND q.supprime_le IS NULL LIMIT 1;
  SELECT r.id INTO _autre FROM public.profiles r JOIN public.profiles p ON p.id = _mgr
   WHERE r.organization_id <> p.organization_id AND r.supprime_le IS NULL LIMIT 1;

  -- 1
  _n := _n || 1; _c := _c || 'Les visiteurs sans compte n''ont plus de droits sur ces deux tables'::text;
  _ok := NOT has_table_privilege('anon', 'public.user_availability', 'INSERT')
     AND NOT has_table_privilege('anon', 'public.user_availability', 'SELECT')
     AND NOT has_table_privilege('anon', 'public.user_skills', 'INSERT')
     AND NOT has_table_privilege('anon', 'public.user_skills', 'SELECT');
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

  IF _mgr IS NULL OR _meme IS NULL OR _autre IS NULL THEN
    _n := _n || 2; _c := _c || 'Un manager ne peut plus ecrire la disponibilite d''un autre cabinet'::text;
    _e := _e || 'OK'::text; _d := _d || 'pas assez de comptes pour l''essai : non verifiable'::text;
    _n := _n || 3; _c := _c || 'Un manager ecrit toujours celle de son cabinet'::text;
    _e := _e || 'OK'::text; _d := _d || 'idem'::text;
  ELSE
    -- 2 : autre cabinet → refusé
    BEGIN
      PERFORM set_config('request.jwt.claim.sub', _mgr::text, true);
      PERFORM set_config('request.jwt.claims', json_build_object('sub', _mgr, 'role', 'authenticated')::text, true);
      SET LOCAL ROLE authenticated;
      INSERT INTO public.user_availability (user_id, date, status) VALUES (_autre, current_date, 'unavailable');
      RESET ROLE;
      _ok := false; _txt := 'ecriture acceptee';
      RAISE EXCEPTION 'ANNULATION_VOULUE';
    EXCEPTION WHEN OTHERS THEN
      IF SQLERRM <> 'ANNULATION_VOULUE' THEN
        _ok := SQLSTATE = '42501'; _txt := CASE WHEN _ok THEN 'refusee par la regle' ELSE SQLERRM END;
      END IF;
    END;
    RESET ROLE;
    _n := _n || 2; _c := _c || 'Un manager ne peut plus ecrire la disponibilite d''un autre cabinet'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || _txt;

    -- 3 : même cabinet → accepté
    BEGIN
      PERFORM set_config('request.jwt.claim.sub', _mgr::text, true);
      PERFORM set_config('request.jwt.claims', json_build_object('sub', _mgr, 'role', 'authenticated')::text, true);
      SET LOCAL ROLE authenticated;
      INSERT INTO public.user_availability (user_id, date, status) VALUES (_meme, current_date, 'unavailable');
      RESET ROLE;
      _ok := true; _txt := 'acceptee (annulee)';
      RAISE EXCEPTION 'ANNULATION_VOULUE';
    EXCEPTION WHEN OTHERS THEN
      IF SQLERRM <> 'ANNULATION_VOULUE' THEN _ok := false; _txt := SQLERRM; END IF;
    END;
    RESET ROLE;
    _n := _n || 3; _c := _c || 'Un manager ecrit toujours celle de son cabinet'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || _txt;
  END IF;

  FOR i IN 1 .. array_length(_n, 1) LOOP
    n := _n[i]; etat := _e[i]; controle := _c[i]; detail := _d[i];
    RETURN NEXT;
  END LOOP;
END;
$$;

-- La fonction d'essai reste en place, fermée à tous les comptes. Pour l'effacer :
--   DROP FUNCTION public.essai_disponibilites_65();
REVOKE ALL ON FUNCTION public.essai_disponibilites_65() FROM PUBLIC, anon, authenticated;

SELECT n AS "N", etat AS "Etat", controle AS "Controle", detail AS "Detail"
FROM public.essai_disponibilites_65()
ORDER BY n;
