// @vitest-environment jsdom
import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { render, screen, act, fireEvent } from '@testing-library/react';
import { MemoryRouter, Routes, Route } from 'react-router-dom';

const signOut = vi.fn(async () => ({ error: null }));
vi.mock('@/integrations/supabase/client', () => ({
  supabase: {
    auth: {
      getSession: async () => ({ data: { session: { user: { id: 'u' } } } }),
      onAuthStateChange: () => ({ data: { subscription: { unsubscribe: () => {} } } }),
      signOut: () => signOut(),
    },
  },
}));

import DeconnexionInactivite, { DUREE_INACTIVITE_MS, AVERTISSEMENT_MS } from './DeconnexionInactivite';

const monter = () => render(
  <MemoryRouter initialEntries={['/']}>
    <DeconnexionInactivite />
    <Routes>
      <Route path="/" element={<p>Accueil</p>} />
      <Route path="/login" element={<p>Connexion</p>} />
    </Routes>
  </MemoryRouter>,
);
const avancer = async (ms: number) => { await act(async () => { await vi.advanceTimersByTimeAsync(ms); }); };

describe('déconnexion après inactivité', () => {
  beforeEach(() => { vi.useFakeTimers(); localStorage.clear(); signOut.mockClear(); });
  afterEach(() => { vi.useRealTimers(); });

  it('avertit une minute avant, puis déconnecte et renvoie à la connexion', async () => {
    monter();
    await avancer(DUREE_INACTIVITE_MS - AVERTISSEMENT_MS + 10_000);
    expect(screen.getByText('Toujours là ?')).toBeTruthy();
    expect(signOut).not.toHaveBeenCalled();
    await avancer(AVERTISSEMENT_MS);
    expect(signOut).toHaveBeenCalledTimes(1);
    expect(screen.getByText('Connexion')).toBeTruthy();
  });

  it('« Rester connecté » repart pour 30 minutes', async () => {
    monter();
    await avancer(DUREE_INACTIVITE_MS - 30_000);
    fireEvent.click(screen.getByText('Rester connecté'));
    await avancer(DUREE_INACTIVITE_MS - AVERTISSEMENT_MS - 30_000);
    expect(signOut).not.toHaveBeenCalled();
    expect(screen.queryByText('Toujours là ?')).toBeNull();
  });

  it('une activité régulière ne déconnecte jamais', async () => {
    monter();
    for (let i = 0; i < 8; i++) {
      await avancer(10 * 60 * 1000);
      fireEvent.keyDown(window, { key: 'a' });
    }
    expect(signOut).not.toHaveBeenCalled();
  });

  it("l'activité d'un autre onglet compte", async () => {
    monter();
    for (let i = 0; i < 4; i++) {
      await avancer(10 * 60 * 1000);
      localStorage.setItem('mdgc-derniere-activite', String(Date.now()));
    }
    expect(signOut).not.toHaveBeenCalled();
  });
});
