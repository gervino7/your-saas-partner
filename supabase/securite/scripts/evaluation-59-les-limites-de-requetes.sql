-- ═══════════════════════════════════════════════════════════════════════════
--  MISSION-DGC · SCRIPT 59 — LES LIMITES DE REQUÊTES
--  Un seul tableau en sortie : l'éditeur Supabase n'affiche que le dernier.
-- ═══════════════════════════════════════════════════════════════════════════
--
--  LE DÉFAUT (constat M-02 du rapport d'audit)
--  -------------------------------------------
--  Les fonctions ouvertes sans compte n'avaient aucune limite. Exemple :
--  « mot de passe oublié » pouvait être appelé en boucle et inonder de
--  courriels n'importe quel collaborateur. (Le portail COPIL et le second
--  facteur ont déjà leurs propres limites : scripts 54 et 57.)
--
--  CE QUE CE SCRIPT POSE
--  ---------------------
--  limite_depassee(clé, maximum, fenêtre)  — réservée au serveur
--     Compte les appels d'une même clé (par exemple « reset:courriel:x@y »
--     ou « reset:ip:1.2.3.4 ») sur la fenêtre donnée. Renvoie vrai si le
--     maximum est déjà atteint ; sinon enregistre l'appel et renvoie faux.
--     Atomique : deux appels simultanés ne passent pas tous les deux.
--  Les fonctions Edge s'en servent (demande de fusion « En-têtes, CORS et
--  limites »). Les traces de plus de 2 jours sont effacées au passage.
--
--  Idempotent. Les essais s'annulent d'eux-mêmes.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

CREATE TABLE IF NOT EXISTS public.limites_requetes (
  id      bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  cle     text NOT NULL,
  moment  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_limites_requetes_cle ON public.limites_requetes (cle, moment DESC);

ALTER TABLE public.limites_requetes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.limites_requetes FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.limites_requetes TO service_role;

CREATE OR REPLACE FUNCTION public.limite_depassee(_cle text, _maximum integer, _fenetre interval)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _n integer;
BEGIN
  IF _cle IS NULL OR length(_cle) = 0 OR _maximum < 1 THEN
    RETURN true;
  END IF;
  -- Un verrou par clé : les appels simultanés d'une même clé passent l'un après l'autre.
  PERFORM pg_advisory_xact_lock(hashtextextended(_cle, 59));

  -- Ménage, de temps en temps
  IF random() < 0.02 THEN
    DELETE FROM public.limites_requetes WHERE moment < now() - interval '2 days';
  END IF;

  SELECT count(*) INTO _n FROM public.limites_requetes
  WHERE cle = _cle AND moment > now() - _fenetre;
  IF _n >= _maximum THEN
    RETURN true;
  END IF;

  INSERT INTO public.limites_requetes (cle) VALUES (_cle);
  RETURN false;
END;
$$;
REVOKE ALL ON FUNCTION public.limite_depassee(text, integer, interval) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.limite_depassee(text, integer, interval) TO service_role;

COMMIT;


CREATE OR REPLACE FUNCTION public.essai_limites_59()
RETURNS TABLE (n int, etat text, controle text, detail text)
LANGUAGE plpgsql AS $$
DECLARE
  _cle text := 'essai-59:' || gen_random_uuid();
  _res boolean[] := '{}';
  _ok  boolean;
  _n int[] := '{}'; _e text[] := '{}'; _c text[] := '{}'; _d text[] := '{}';
BEGIN
  BEGIN
    FOR i IN 1..4 LOOP _res := _res || public.limite_depassee(_cle, 3, interval '1 hour'); END LOOP;
    _ok := _res = ARRAY[false, false, false, true];
    _n := _n || 1; _c := _c || 'Trois appels passent, le quatrieme est refuse'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || _res::text;

    _ok := NOT public.limite_depassee(_cle || ':autre', 3, interval '1 hour');
    _n := _n || 2; _c := _c || 'Une autre cle a son propre compte'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    UPDATE public.limites_requetes SET moment = moment - interval '2 hours' WHERE cle = _cle;
    _ok := NOT public.limite_depassee(_cle, 3, interval '1 hour');
    _n := _n || 3; _c := _c || 'Une fois la fenetre passee, les appels reprennent'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    _ok := public.limite_depassee('', 3, interval '1 hour');
    _n := _n || 4; _c := _c || 'Une cle vide est refusee'::text;
    _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

    RAISE EXCEPTION 'ANNULATION_VOULUE';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'ANNULATION_VOULUE' THEN
      _n := _n || 99; _e := _e || '**ECHEC**'::text; _c := _c || 'Les essais se sont interrompus'::text; _d := _d || SQLERRM;
    END IF;
  END;

  _n := _n || 5; _c := _c || 'Seul le serveur compte les appels'::text;
  _ok := NOT has_function_privilege('anon', 'public.limite_depassee(text,integer,interval)', 'EXECUTE')
     AND NOT has_function_privilege('authenticated', 'public.limite_depassee(text,integer,interval)', 'EXECUTE')
     AND NOT has_table_privilege('authenticated', 'public.limites_requetes', 'SELECT');
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

  _n := _n || 6; _c := _c || 'Les essais n''ont rien laisse'::text;
  _ok := NOT EXISTS (SELECT 1 FROM public.limites_requetes WHERE cle LIKE 'essai-59:%');
  _e := _e || (CASE WHEN _ok THEN 'OK' ELSE '**ECHEC**' END)::text; _d := _d || NULL::text;

  FOR i IN 1 .. array_length(_n, 1) LOOP
    n := _n[i]; etat := _e[i]; controle := _c[i]; detail := _d[i];
    RETURN NEXT;
  END LOOP;
END;
$$;

-- La fonction d'essai reste en place, fermée à tous les comptes. Pour l'effacer :
--   DROP FUNCTION public.essai_limites_59();
REVOKE ALL ON FUNCTION public.essai_limites_59() FROM PUBLIC, anon, authenticated;

SELECT n AS "N", etat AS "Etat", controle AS "Controle", detail AS "Detail"
FROM public.essai_limites_59()
ORDER BY n;
