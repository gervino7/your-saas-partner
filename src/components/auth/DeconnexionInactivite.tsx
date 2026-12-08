import { useCallback, useEffect, useRef, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { supabase } from '@/integrations/supabase/client';
import {
  AlertDialog, AlertDialogAction, AlertDialogContent, AlertDialogDescription,
  AlertDialogFooter, AlertDialogHeader, AlertDialogTitle,
} from '@/components/ui/alert-dialog';

/**
 * Déconnexion automatique après une période sans activité (constat F-06).
 * L'activité d'un onglet compte pour tous les onglets ouverts (stockage local
 * partagé). Une minute avant la fin, une fenêtre propose de rester connecté.
 */
export const DUREE_INACTIVITE_MS = 30 * 60 * 1000;
export const AVERTISSEMENT_MS = 60 * 1000;
const CLE = 'mdgc-derniere-activite';
const PAS_VERIFICATION_MS = 5 * 1000;
const PAS_ECRITURE_MS = 15 * 1000;

function lire(): number {
  try { return Number(localStorage.getItem(CLE)) || 0; } catch { return 0; }
}
function ecrire(t: number) {
  try { localStorage.setItem(CLE, String(t)); } catch { /* navigation privée : on garde la mémoire locale */ }
}

export default function DeconnexionInactivite() {
  const navigate = useNavigate();
  const [connecte, setConnecte] = useState(false);
  const [resteSecondes, setResteSecondes] = useState<number | null>(null);
  const derniere = useRef<number>(Date.now());
  const derniereEcriture = useRef<number>(0);
  const enCours = useRef(false);

  const noterActivite = useCallback((forcer = false) => {
    const t = Date.now();
    derniere.current = t;
    if (forcer || t - derniereEcriture.current > PAS_ECRITURE_MS) {
      derniereEcriture.current = t;
      ecrire(t);
    }
  }, []);

  // Session ouverte ou non
  useEffect(() => {
    let actif = true;
    supabase.auth.getSession().then(({ data }) => {
      if (!actif) return;
      setConnecte(!!data.session);
      if (data.session) noterActivite(true);
    });
    const { data: { subscription } } = supabase.auth.onAuthStateChange((evenement, session) => {
      setConnecte(!!session);
      if (evenement === 'SIGNED_IN') { enCours.current = false; noterActivite(true); }
      if (!session) setResteSecondes(null);
    });
    return () => { actif = false; subscription.unsubscribe(); };
  }, [noterActivite]);

  useEffect(() => {
    if (!connecte) return;
    const surActivite = () => { if (resteSecondes === null) noterActivite(); };
    const evenements = ['pointerdown', 'keydown', 'wheel', 'touchstart'] as const;
    evenements.forEach((e) => window.addEventListener(e, surActivite, { passive: true }));

    const verifier = async () => {
      const derniereConnue = Math.max(derniere.current, lire());
      const ecoule = Date.now() - derniereConnue;
      if (ecoule >= DUREE_INACTIVITE_MS) {
        if (enCours.current) return;
        enCours.current = true;
        setResteSecondes(null);
        await supabase.auth.signOut();
        navigate('/login?raison=inactivite', { replace: true });
        return;
      }
      const reste = DUREE_INACTIVITE_MS - ecoule;
      setResteSecondes(reste <= AVERTISSEMENT_MS ? Math.ceil(reste / 1000) : null);
    };
    const minuterie = window.setInterval(() => { void verifier(); }, PAS_VERIFICATION_MS);
    const auRetour = () => { if (document.visibilityState === 'visible') void verifier(); };
    document.addEventListener('visibilitychange', auRetour);
    void verifier();

    return () => {
      evenements.forEach((e) => window.removeEventListener(e, surActivite));
      window.clearInterval(minuterie);
      document.removeEventListener('visibilitychange', auRetour);
    };
  }, [connecte, navigate, noterActivite, resteSecondes]);

  // Décompte affiché d'une seconde à l'autre pendant l'avertissement
  useEffect(() => {
    if (resteSecondes === null) return;
    const t = window.setTimeout(() => setResteSecondes((s) => (s !== null && s > 1 ? s - 1 : s)), 1000);
    return () => window.clearTimeout(t);
  }, [resteSecondes]);

  return (
    <AlertDialog open={connecte && resteSecondes !== null}>
      <AlertDialogContent>
        <AlertDialogHeader>
          <AlertDialogTitle>Toujours là ?</AlertDialogTitle>
          <AlertDialogDescription>
            Sans activité depuis presque 30 minutes, vous serez déconnecté dans {resteSecondes ?? 0} seconde(s),
            pour protéger les données du cabinet.
          </AlertDialogDescription>
        </AlertDialogHeader>
        <AlertDialogFooter>
          <AlertDialogAction onClick={() => { noterActivite(true); setResteSecondes(null); }}>
            Rester connecté
          </AlertDialogAction>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}
