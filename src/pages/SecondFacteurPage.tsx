import { useEffect, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { supabase } from '@/integrations/supabase/client';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import { ShieldCheck } from 'lucide-react';

/**
 * Double authentification (script 56). Les DA et les administrateurs de la
 * plateforme y passent après le mot de passe :
 *  - la première fois, ils enregistrent une application d'authentification
 *    (code QR), puis confirment avec un premier code ;
 *  - ensuite, ils saisissent le code à 6 chiffres affiché par l'application.
 * Tant que ce n'est pas fait, la base refuse toutes leurs requêtes.
 */

type Etape =
  | { type: 'chargement' }
  | { type: 'enregistrement'; factorId: string; qr: string; secret: string }
  | { type: 'verification'; factorId: string };

export default function SecondFacteurPage() {
  const navigate = useNavigate();
  const [etape, setEtape] = useState<Etape>({ type: 'chargement' });
  const [code, setCode] = useState('');
  const [envoi, setEnvoi] = useState(false);
  const [erreur, setErreur] = useState<string | null>(null);

  useEffect(() => {
    let annule = false;
    (async () => {
      const { data, error } = await supabase.auth.mfa.listFactors();
      if (annule) return;
      if (error) {
        setErreur("Impossible de lire vos facteurs d'authentification. Rechargez la page.");
        return;
      }
      const verifie = data.totp.find((f) => f.status === 'verified');
      if (verifie) {
        setEtape({ type: 'verification', factorId: verifie.id });
        return;
      }
      // Un enregistrement commencé puis abandonné bloque le suivant : on le retire.
      for (const f of data.all.filter((f) => f.status !== 'verified')) {
        await supabase.auth.mfa.unenroll({ factorId: f.id });
      }
      const { data: nouveau, error: errEnr } = await supabase.auth.mfa.enroll({
        factorType: 'totp',
        friendlyName: `Mission-DGC ${new Date().toISOString().slice(0, 10)}`,
      });
      if (annule) return;
      if (errEnr || !nouveau) {
        setErreur("L'enregistrement n'a pas pu commencer. Rechargez la page ou contactez l'administrateur de la plateforme.");
        return;
      }
      setEtape({
        type: 'enregistrement',
        factorId: nouveau.id,
        qr: nouveau.totp.qr_code,
        secret: nouveau.totp.secret,
      });
    })();
    return () => { annule = true; };
  }, []);

  const valider = async () => {
    if (etape.type === 'chargement') return;
    setErreur(null);
    setEnvoi(true);
    const { error } = await supabase.auth.mfa.challengeAndVerify({
      factorId: etape.factorId,
      code: code.trim(),
    });
    setEnvoi(false);
    if (error) {
      setCode('');
      setErreur('Code incorrect ou expiré. Saisissez le code affiché maintenant par votre application.');
      return;
    }
    navigate('/', { replace: true });
  };

  return (
    <div className="flex min-h-screen items-center justify-center bg-background p-6">
      <div className="w-full max-w-md space-y-5 rounded-lg border bg-card p-6">
        <div className="flex items-center gap-2">
          <ShieldCheck className="h-5 w-5 text-primary" />
          <h1 className="text-lg font-semibold">Double authentification</h1>
        </div>

        {etape.type === 'chargement' && !erreur && (
          <p className="text-sm text-muted-foreground">Préparation…</p>
        )}

        {etape.type === 'enregistrement' && (
          <div className="space-y-3 text-sm">
            <p>
              Votre rôle demande une double authentification. Installez une application
              d'authentification sur votre téléphone (Google Authenticator, Microsoft
              Authenticator…), puis scannez ce code :
            </p>
            <div className="flex justify-center rounded-md bg-white p-3">
              <img src={etape.qr} alt="Code QR à scanner avec l'application d'authentification" className="h-48 w-48" />
            </div>
            <p className="text-muted-foreground">
              Impossible de scanner ? Saisissez cette clé dans l'application :
            </p>
            <code className="block break-all rounded bg-muted p-2 text-xs">{etape.secret}</code>
            <p>Saisissez ensuite le code à 6 chiffres affiché par l'application.</p>
          </div>
        )}

        {etape.type === 'verification' && (
          <p className="text-sm">
            Saisissez le code à 6 chiffres affiché par votre application d'authentification.
          </p>
        )}

        {etape.type !== 'chargement' && (
          <form
            className="space-y-3"
            onSubmit={(e) => { e.preventDefault(); void valider(); }}
          >
            <div className="space-y-1">
              <Label htmlFor="code-2fa">Code</Label>
              <Input
                id="code-2fa"
                inputMode="numeric"
                autoComplete="one-time-code"
                maxLength={6}
                value={code}
                onChange={(e) => setCode(e.target.value.replace(/\D/g, ''))}
                autoFocus
              />
            </div>
            <Button type="submit" className="w-full" disabled={code.length !== 6 || envoi}>
              {envoi ? 'Vérification…' : 'Valider'}
            </Button>
          </form>
        )}

        {erreur && <p className="text-sm text-destructive">{erreur}</p>}

        {etape.type === 'verification' && (
          <p className="text-xs text-muted-foreground">
            Téléphone perdu ? Demandez à l'administrateur de la plateforme de réinitialiser
            votre double authentification.
          </p>
        )}

        <Button variant="outline" className="w-full" onClick={() => void supabase.auth.signOut()}>
          Se déconnecter
        </Button>
      </div>
    </div>
  );
}
