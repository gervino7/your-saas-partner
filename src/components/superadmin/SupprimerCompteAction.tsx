import { useState } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { Trash2 } from 'lucide-react';
import { supabase } from '@/integrations/supabase/client';
import { Button } from '@/components/ui/button';
import { Label } from '@/components/ui/label';
import { Textarea } from '@/components/ui/textarea';
import {
  AlertDialog, AlertDialogAction, AlertDialogCancel, AlertDialogContent,
  AlertDialogDescription, AlertDialogFooter, AlertDialogHeader, AlertDialogTitle,
} from '@/components/ui/alert-dialog';
import { useDeleteUser } from '@/hooks/useAdmin';

/**
 * Bouton « Supprimer » de l'espace super-administrateur, pour un compte de
 * n'importe quel cabinet. Il ne s'affiche que si la base l'autorise
 * (peut_supprimer_compte, script 60) ; la suppression passe par delete-user,
 * qui revérifie tout côté serveur.
 */
export default function SupprimerCompteAction({ userId, nom }: { userId: string; nom: string }) {
  const qc = useQueryClient();
  const deleteUser = useDeleteUser();
  const [ouvert, setOuvert] = useState(false);
  const [motif, setMotif] = useState('');

  const { data: autorise = false } = useQuery({
    queryKey: ['peut_supprimer_compte', userId],
    queryFn: async () => {
      const { data, error } = await supabase.rpc('peut_supprimer_compte', { _cible: userId });
      return !error && data === true;
    },
  });

  if (!autorise) return null;

  const confirmer = () => {
    deleteUser.mutate(
      { userId, motif },
      {
        onSuccess: () => {
          setOuvert(false);
          setMotif('');
          qc.invalidateQueries({ queryKey: ['sa-org-detail'] });
          qc.invalidateQueries({ queryKey: ['sa-search-users'] });
        },
      },
    );
  };

  return (
    <>
      <Button
        size="icon"
        variant="ghost"
        className="h-7 w-7 text-destructive hover:text-destructive"
        onClick={() => setOuvert(true)}
        title="Supprimer le compte"
      >
        <Trash2 className="h-3.5 w-3.5" />
      </Button>

      <AlertDialog open={ouvert} onOpenChange={(o) => { if (!deleteUser.isPending) setOuvert(o); }}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>Supprimer le compte</AlertDialogTitle>
            <AlertDialogDescription>
              <strong>{nom}</strong> ne pourra plus se connecter et sortira de son cabinet. Ses feuilles de temps,
              notes de frais, évaluations et documents sont conservés. La suppression est inscrite au journal des
              comptes supprimés.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <div className="space-y-1">
            <Label htmlFor={`motif-${userId}`}>Motif (facultatif)</Label>
            <Textarea
              id={`motif-${userId}`}
              value={motif}
              maxLength={500}
              onChange={(e) => setMotif(e.target.value)}
              placeholder="Demande du cabinet, compte créé par erreur…"
            />
          </div>
          <AlertDialogFooter>
            <AlertDialogCancel disabled={deleteUser.isPending}>Annuler</AlertDialogCancel>
            <AlertDialogAction
              onClick={(e) => { e.preventDefault(); confirmer(); }}
              className="bg-destructive text-destructive-foreground hover:bg-destructive/90"
              disabled={deleteUser.isPending}
            >
              {deleteUser.isPending ? 'Suppression…' : 'Supprimer le compte'}
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </>
  );
}
