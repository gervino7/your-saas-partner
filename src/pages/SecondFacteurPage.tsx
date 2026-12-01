import { useEffect, useRef, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { supabase } from '@/integrations/supabase/client';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import { ShieldCheck } from 'lucide-react';
import { codeErreurFonction } from '@/lib/fonctionErreur';

/**
 * Double authentification par courriel (script 57). Les DA et les
 * administrateurs de la plateforme reçoivent un code à 6 chiffres à l'adresse
 * de leur compte après le mot de passe. Le code valide CETTE session pour
 * 24 heures ; tant que ce n'est pas fait, la base refuse leurs requêtes.
 */
export default function SecondFacteurPage() {
  const navigate = useNavigate();
  const [code, setCode] = useState('');
  const [envoi, setEnvoi] = useState(false);
  const [message, setMessage] = useState<string | null>(null);
  const [erreur, setErreur] = useState<string | null>(null);
  const [attente, setAttente] = useState(0);
  const dejaEnvoye = useRef(false);

  useEffect(() => {
    if (attente <= 0) return;
    const t = setTimeout(() => setAttente((s) => s - 1), 1000);
    return () => clearTimeout(t);
  }, [attente]);

  const envoyerCode = async () => {
    setErreur(null);
    setMessage(null);
    const { error } = await supabase.functions.invoke('second-facteur-courriel', { body: { action: 'envoyer' } });
    if (error) {
      const { code: c } = await codeErreurFonction(error);
      if (c === 'trop_de_demandes') {
        setErreur('Un code vient déjà de vous être envoyé. Attendez une minute avant d’en demander un autre.');
        setAttente(60);
      } else if (c === 'non_requis') {
        navigate('/', { replace: true });
      } else {
        setErreur("Le courriel n'a pas pu être envoyé. Réessayez dans un instant.");
      }
      return;
    }
    const { data: { user } } = await supabase.auth.getUser();
    setMessage(`Un code vient d'être envoyé à ${user?.email ?? 'votre adresse'}. Il est valable 10 minutes.`);
    setAttente(60);
  };

  useEffect(() => {
    if (dejaEnvoye.current) return;
    dejaEnvoye.current = true;
    void envoyerCode();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const valider = async () => {
    setErreur(null);
    setEnvoi(true);
    const { error } = await supabase.functions.invoke('second-facteur-courriel', {
      body: { action: 'verifier', code: code.trim() },
    });
    setEnvoi(false);
    if (error) {
      setCode('');
      setErreur('Code incorrect ou expiré. Vérifiez le dernier courriel reçu, ou demandez un nouveau code.');
      return;
    }
    navigate('/', { replace: true });
  };

  return (
    <div className="flex min-h-screen items-center justify-center bg-background p-6">
      <div className="w-full max-w-md space-y-5 rounded-lg border bg-card p-6">
        <div className="flex items-center gap-2">
          <ShieldCheck className="h-5 w-5 text-primary" />
          <h1 className="text-lg font-semibold">Vérification de connexion</h1>
        </div>

        <p className="text-sm">
          Votre rôle demande une vérification supplémentaire : saisissez le code à 6 chiffres
          reçu par courriel.
        </p>
        {message && <p className="text-sm text-muted-foreground">{message}</p>}

        <form className="space-y-3" onSubmit={(e) => { e.preventDefault(); void valider(); }}>
          <div className="space-y-1">
            <Label htmlFor="code-courriel">Code</Label>
            <Input
              id="code-courriel"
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

        {erreur && <p className="text-sm text-destructive">{erreur}</p>}

        <Button variant="ghost" className="w-full" disabled={attente > 0} onClick={() => void envoyerCode()}>
          {attente > 0 ? `Renvoyer un code (${attente} s)` : 'Renvoyer un code'}
        </Button>
        <p className="text-xs text-muted-foreground">
          Pensez à regarder dans les courriers indésirables.
        </p>

        <Button variant="outline" className="w-full" onClick={() => void supabase.auth.signOut()}>
          Se déconnecter
        </Button>
      </div>
    </div>
  );
}
