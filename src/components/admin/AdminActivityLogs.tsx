import { useState } from 'react';
import { Card, CardContent } from '@/components/ui/card';
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from '@/components/ui/table';
import { Badge } from '@/components/ui/badge';
import { Input } from '@/components/ui/input';
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select';
import { Avatar, AvatarFallback, AvatarImage } from '@/components/ui/avatar';
import { useActivityLogs } from '@/hooks/useAdmin';
import { useOrganizationUsers } from '@/hooks/useMissions';
import { format } from 'date-fns';
import { fr } from 'date-fns/locale';
import ExportMenu from '@/components/common/ExportMenu';
import { useTableSort } from '@/hooks/useTableSort';
import { SortableTableHead } from '@/components/ui/sortable-table-head';

const ACTION_LABELS: Record<string, string> = {
  login: 'Connexion',
  logout: 'Déconnexion',
  task_complete: 'Tâche terminée',
  task_submit: 'Tâche soumise',
  task_validate: 'Tâche validée',
  document_view: 'Document consulté',
  document_upload: 'Document uploadé',
  message_sent: 'Message envoyé',
  meeting_join: 'Réunion rejointe',
  mission_created: 'Mission créée',
  mission_updated: 'Mission modifiée',
  mission_status: 'Mission : changement d’état',
  mission_deleted: 'Mission supprimée',
  member_added: 'Membre ajouté à une mission',
  member_removed: 'Membre retiré d’une mission',
  member_role_changed: 'Rôle de mission modifié',
  document_status: 'Document : changement d’état',
  document_deleted: 'Document supprimé',
  invitation_created: 'Invitation envoyée',
  invitation_updated: 'Invitation modifiée',
  invitation_deleted: 'Invitation supprimée',
  budget_set: 'Budget fixé',
  budget_deleted: 'Budget supprimé',
  rate_set: 'Taux journalier fixé',
  rate_deleted: 'Taux journalier supprimé',
  member_joined: 'Nouveau collaborateur',
  grade_changed: 'Grade modifié',
  member_moved: 'Rattachement modifié',
  member_deleted: 'Collaborateur supprimé',
  timesheet_submitted: 'Feuille de temps soumise',
  timesheet_approved: 'Feuille de temps validée',
  timesheet_rejected: 'Feuille de temps refusée',
};

const ENTITY_TYPES = ['mission', 'document', 'invitation', 'collaborateur', 'temps', 'tarif', 'project', 'task', 'meeting'];
const ACTIONS = Object.keys(ACTION_LABELS);

export default function AdminActivityLogs() {
  const { data: users = [] } = useOrganizationUsers();
  const [filterUser, setFilterUser] = useState('all');
  const [filterAction, setFilterAction] = useState('all');
  const [filterEntity, setFilterEntity] = useState('all');
  const [dateFrom, setDateFrom] = useState('');
  const [dateTo, setDateTo] = useState('');

  const { data: logs = [], isLoading } = useActivityLogs({
    userId: filterUser !== 'all' ? filterUser : undefined,
    action: filterAction !== 'all' ? filterAction : undefined,
    entityType: filterEntity !== 'all' ? filterEntity : undefined,
    dateFrom: dateFrom || undefined,
    dateTo: dateTo || undefined,
  });

  return (
    <div className="space-y-4">
      <div className="flex items-center gap-3 flex-wrap">
        <Select value={filterUser} onValueChange={setFilterUser}>
          <SelectTrigger className="w-[200px] h-9"><SelectValue placeholder="Utilisateur" /></SelectTrigger>
          <SelectContent>
            <SelectItem value="all">Tous les utilisateurs</SelectItem>
            {users.map((u: any) => <SelectItem key={u.id} value={u.id}>{u.full_name}</SelectItem>)}
          </SelectContent>
        </Select>
        <Select value={filterAction} onValueChange={setFilterAction}>
          <SelectTrigger className="w-[160px] h-9"><SelectValue placeholder="Action" /></SelectTrigger>
          <SelectContent>
            <SelectItem value="all">Toutes les actions</SelectItem>
            {ACTIONS.map((a) => <SelectItem key={a} value={a}>{ACTION_LABELS[a]}</SelectItem>)}
          </SelectContent>
        </Select>
        <Select value={filterEntity} onValueChange={setFilterEntity}>
          <SelectTrigger className="w-[140px] h-9"><SelectValue placeholder="Entité" /></SelectTrigger>
          <SelectContent>
            <SelectItem value="all">Toutes</SelectItem>
            {ENTITY_TYPES.map((e) => <SelectItem key={e} value={e}>{e.charAt(0).toUpperCase() + e.slice(1)}</SelectItem>)}
          </SelectContent>
        </Select>
        <Input type="date" value={dateFrom} onChange={(e) => setDateFrom(e.target.value)} className="w-[150px] h-9" placeholder="Du" />
        <Input type="date" value={dateTo} onChange={(e) => setDateTo(e.target.value)} className="w-[150px] h-9" placeholder="Au" />
        <ExportMenu
          data={logs.map((log: any) => ({
            date: log.created_at ? format(new Date(log.created_at), 'dd/MM/yy HH:mm', { locale: fr }) : '',
            utilisateur: log.user?.full_name ?? '',
            action: ACTION_LABELS[log.action] || log.action,
            entite: log.entity_type ?? '',
            details: log.metadata ? JSON.stringify(log.metadata).slice(0, 100) : '',
          }))}
          filename="journal-activites"
          columns={[
            { key: 'date', label: 'Date' },
            { key: 'utilisateur', label: 'Utilisateur' },
            { key: 'action', label: 'Action' },
            { key: 'entite', label: 'Entité' },
            { key: 'details', label: 'Détails' },
          ]}
          title="Journal d'activités"
        />
      </div>

      <SortableActivityTable logs={logs} isLoading={isLoading} />
    </div>
  );
}

function SortableActivityTable({ logs, isLoading }: { logs: any[]; isLoading: boolean }) {
  const { sorted, sort, handleSort } = useTableSort(logs);

  return (
    <Card>
      <CardContent className="p-0">
        <Table>
          <TableHeader>
            <TableRow>
              <SortableTableHead sortKey="created_at" currentSort={sort} onSort={handleSort}>Date</SortableTableHead>
              <SortableTableHead sortKey="user.full_name" currentSort={sort} onSort={handleSort}>Utilisateur</SortableTableHead>
              <SortableTableHead sortKey="action" currentSort={sort} onSort={handleSort}>Action</SortableTableHead>
              <SortableTableHead sortKey="entity_type" currentSort={sort} onSort={handleSort}>Entité</SortableTableHead>
              <TableHead>Détails</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {isLoading ? (
              <TableRow><TableCell colSpan={5} className="text-center py-8 text-muted-foreground">Chargement...</TableCell></TableRow>
            ) : sorted.length === 0 ? (
              <TableRow><TableCell colSpan={5} className="text-center py-8 text-muted-foreground">Aucun journal trouvé</TableCell></TableRow>
            ) : (
              sorted.map((log: any) => (
                <TableRow key={log.id}>
                  <TableCell className="text-xs text-muted-foreground whitespace-nowrap">
                    {format(new Date(log.created_at), 'dd/MM/yy HH:mm', { locale: fr })}
                  </TableCell>
                  <TableCell>
                    <div className="flex items-center gap-2">
                      <Avatar className="h-6 w-6">
                        <AvatarImage src={log.user?.avatar_url} />
                        <AvatarFallback className="text-[10px]">{log.user?.full_name?.charAt(0)}</AvatarFallback>
                      </Avatar>
                      <span className="text-sm">{log.user?.full_name || '-'}</span>
                    </div>
                  </TableCell>
                  <TableCell>
                    <Badge variant="outline" className="text-[10px]">{ACTION_LABELS[log.action] || log.action}</Badge>
                  </TableCell>
                  <TableCell className="text-sm text-muted-foreground">{log.entity_type || '-'}</TableCell>
                  <TableCell className="text-xs text-muted-foreground max-w-[200px] truncate">
                    {log.metadata ? JSON.stringify(log.metadata).slice(0, 80) : '-'}
                  </TableCell>
                </TableRow>
              ))
            )}
          </TableBody>
        </Table>
      </CardContent>
    </Card>
  );
}
