// Garde-fous des mises à jour de dépendances (zod 4, @hookform/resolvers 5, react-router 7).
import { describe, it, expect } from 'vitest';
import { render, screen, fireEvent } from '@testing-library/react';
import { z } from 'zod';
import { zodResolver } from '@hookform/resolvers/zod';
import { MemoryRouter, Routes, Route, Link, useNavigate, useParams, useSearchParams } from 'react-router-dom';

const options = { fields: {}, shouldUseNativeValidation: false } as never;

describe('formulaires : zod et son résolveur', () => {
  // Même forme que les formulaires mission, projet et tâche
  const schema = z.object({
    name: z.string().min(2, 'Le nom doit contenir au moins 2 caractères').max(200),
    budget_allocated: z.coerce.number().min(0).optional(),
    assigned_to: z.array(z.string()).default([]),
  });

  it('renvoie le message en français sur une saisie invalide', async () => {
    const r = await zodResolver(schema)({ name: 'a' } as never, undefined, options);
    expect((r.errors as Record<string, { message?: string }>).name?.message).toBe('Le nom doit contenir au moins 2 caractères');
  });

  it('convertit les nombres et applique les valeurs par défaut', async () => {
    const r = await zodResolver(schema)({ name: 'Audit', budget_allocated: '1500' } as never, undefined, options);
    expect(r.errors).toEqual({});
    expect(r.values).toEqual({ name: 'Audit', budget_allocated: 1500, assigned_to: [] });
  });
});

describe('navigation : react-router', () => {
  function Mission() {
    const { id } = useParams();
    const [params] = useSearchParams();
    const navigate = useNavigate();
    return (
      <div>
        <p>Mission {id} onglet {params.get('onglet')}</p>
        <button onClick={() => navigate(-1)}>Retour</button>
      </div>
    );
  }
  const appli = (debut: string) => render(
    <MemoryRouter initialEntries={[debut]}>
      <Routes>
        <Route path="/" element={<Link to="/missions/42?onglet=equipe">Ouvrir</Link>} />
        <Route path="/missions/:id" element={<Mission />} />
        <Route path="*" element={<p>Page introuvable</p>} />
      </Routes>
    </MemoryRouter>,
  );

  it('suit un lien avec paramètres, puis revient en arrière', async () => {
    appli('/');
    fireEvent.click(screen.getByText('Ouvrir'));
    expect(await screen.findByText('Mission 42 onglet equipe')).toBeTruthy();
    fireEvent.click(screen.getByText('Retour'));
    expect(await screen.findByText('Ouvrir')).toBeTruthy();
  });

  it('affiche la page 404 pour une adresse inconnue', async () => {
    appli('/nulle-part');
    expect(await screen.findByText('Page introuvable')).toBeTruthy();
  });
});
