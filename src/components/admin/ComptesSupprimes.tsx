import { useQuery } from '@tanstack/react-query';
import { supabase } from '@/integrations/supabase/client';
import { Card, CardContent, CardHeader, CardTitle } from '@/components/ui/card';
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from '@/components/ui/table';

type Suppression = {
  id: string; nom: string | null; email: string; grade: string | null;
  supprime_par_nom: string | null; motif: string | null; supprime_le: string;
};

/**
 * Journal des comptes supprimés (script 53/60). Lecture seule : la base le
 * rend inaltérable, et ne le montre qu'au DA du cabinet et aux
 * administrateurs de la plateforme. Vide ou refusé : rien ne s'affiche.
 */
export default function ComptesSupprimes({ organizationId }: { organizationId?: string | null }) {
  const { data = [] } = useQuery({
    queryKey: ['journal_des_suppressions', organizationId],
    enabled: !!organizationId,
    queryFn: async () => {
      const { data, error } = await supabase
        .from('journal_des_suppressions' as any)
        .select('id, nom, email, grade, supprime_par_nom, motif, supprime_le')
        .eq('organization_id', organizationId!)
        .order('supprime_le', { ascending: false })
        .limit(200);
      if (error) return [];
      return (data ?? []) as unknown as Suppression[];
    },
  });

  if (data.length === 0) return null;

  return (
    <Card>
      <CardHeader className="pb-2">
        <CardTitle className="text-base">Comptes supprimés</CardTitle>
        <p className="text-xs text-muted-foreground">
          Leur historique (temps, frais, évaluations, documents) est conservé. Ce journal ne peut être ni modifié ni effacé.
        </p>
      </CardHeader>
      <CardContent className="p-0">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>Nom</TableHead>
              <TableHead>Adresse</TableHead>
              <TableHead>Grade</TableHead>
              <TableHead>Supprimé par</TableHead>
              <TableHead>Le</TableHead>
              <TableHead>Motif</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {data.map((s) => (
              <TableRow key={s.id}>
                <TableCell className="text-sm">{s.nom ?? '—'}</TableCell>
                <TableCell className="text-sm text-muted-foreground">{s.email}</TableCell>
                <TableCell className="text-sm">{s.grade ?? '—'}</TableCell>
                <TableCell className="text-sm">{s.supprime_par_nom ?? '—'}</TableCell>
                <TableCell className="text-sm">{new Date(s.supprime_le).toLocaleDateString('fr-FR')}</TableCell>
                <TableCell className="text-sm text-muted-foreground">{s.motif ?? '—'}</TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      </CardContent>
    </Card>
  );
}
