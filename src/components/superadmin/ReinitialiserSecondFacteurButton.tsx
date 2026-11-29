import { useState } from 'react';
import { supabase } from '@/integrations/supabase/client';
import { Button } from '@/components/ui/button';
import { toast } from 'sonner';
import { codeErreurFonction } from '@/lib/fonctionErreur';

/**
 * Téléphone perdu : retire les facteurs de double authentification d'un compte.
 * La personne en enregistrera un nouveau à sa prochaine connexion.
 * Réservé aux administrateurs de la plateforme (contrôlé par le serveur).
 */
export default function ReinitialiserSecondFacteurButton({ userId, nom }: { userId: string; nom: string }) {
  const [envoi, setEnvoi] = useState(false);

  const reinitialiser = async () => {
    if (!window.confirm(`Réinitialiser la double authentification de ${nom} ? Il devra enregistrer une nouvelle application à sa prochaine connexion.`)) return;
    setEnvoi(true);
    const { data, error } = await supabase.functions.invoke('reinitialiser-second-facteur', { body: { userId } });
    setEnvoi(false);
    if (error) {
      const { code } = await codeErreurFonction(error);
      const messages: Record<string, string> = {
        interdit: 'Réservé aux administrateurs de la plateforme.',
        pas_soi_meme: 'Vous ne pouvez pas réinitialiser votre propre double authentification : demandez-le à un autre administrateur.',
        compte_introuvable: 'Compte introuvable.',
      };
      toast.error(messages[code] ?? "La réinitialisation n'a pas abouti.");
      return;
    }
    const n = (data as { facteurs_retires?: number } | null)?.facteurs_retires ?? 0;
    toast.success(n > 0 ? `Double authentification de ${nom} réinitialisée.` : `${nom} n'avait pas de double authentification enregistrée.`);
  };

  return (
    <Button variant="outline" size="sm" disabled={envoi} onClick={() => void reinitialiser()}>
      {envoi ? '…' : 'Réinitialiser'}
    </Button>
  );
}
