// @vitest-environment jsdom
import { describe, it, expect, vi, afterEach } from 'vitest';
import { render, screen, waitFor, cleanup } from '@testing-library/react';
import { readFileSync } from 'node:fs';
import ApercuOffice from './ApercuOffice';

// Dans le navigateur, Vite prend la version « browser » de mammoth (lecture d'un
// ArrayBuffer) ; sous Node, on lui donne la même pour que l'essai soit fidèle.
vi.mock('mammoth', async () => {
  const m = (await import('mammoth/mammoth.browser.js')) as unknown as { default: Record<string, unknown> };
  return { ...m.default, default: m.default };
});
import { genreOffice } from '@/lib/genreOffice';

const DOSSIER = process.env.ECHANTILLONS ?? '/tmp/echantillons';
const servir = (nom: string) => {
  const octets = readFileSync(`${DOSSIER}/${nom}`);
  vi.stubGlobal('fetch', vi.fn(async () => new Response(octets, { status: 200 })));
};
afterEach(() => { cleanup(); vi.unstubAllGlobals(); });

describe.skipIf(!process.env.ECHANTILLONS)('ApercuOffice', { timeout: 30000 }, () => {
  it('reconnaît les formats', () => {
    expect(genreOffice(null, 'a.DOCX')).toBe('word');
    expect(genreOffice('application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', 'x')).toBe('excel');
    expect(genreOffice(null, 'p.pptx')).toBe('powerpoint');
    expect(genreOffice('application/msword', 'ancien.doc')).toBeNull();
  });

  it('affiche un document Word', async () => {
    servir('essai.docx');
    render(<ApercuOffice url="https://x/essai" genre="word" />);
    await waitFor(() => expect(screen.getByText('Rapport de mission')).toBeTruthy(), { timeout: 25000 });
    expect(screen.getByText('1 200')).toBeTruthy();
  });

  it('neutralise un lien javascript dans un document Word', async () => {
    servir('piege.docx');
    const { container } = render(<ApercuOffice url="https://x/piege" genre="word" />);
    await waitFor(() => expect(screen.getByText('clic')).toBeTruthy(), { timeout: 25000 });
    expect(container.innerHTML).not.toMatch(/javascript:/i);
  });

  it('affiche un classeur Excel et ses feuilles', async () => {
    servir('essai.xlsx');
    render(<ApercuOffice url="https://x/essai" genre="excel" />);
    await waitFor(() => expect(screen.getByText('Compte')).toBeTruthy(), { timeout: 25000 });
    expect(screen.getByText('1500.5')).toBeTruthy();
    expect(screen.getByText('Annexe')).toBeTruthy();
  });

  it('lit les dates, booléens, accents et signale la troncature', async () => {
    servir('formats.xlsx');
    render(<ApercuOffice url="https://x/formats" genre="excel" />);
    await waitFor(() => expect(screen.getByText('08/12/2026')).toBeTruthy(), { timeout: 25000 });
    expect(screen.getByText('0.3')).toBeTruthy();
    expect(screen.getByText('VRAI')).toBeTruthy();
    expect(screen.getByText('Été')).toBeTruthy();
    expect(screen.getByText('1234567')).toBeTruthy();
    expect(screen.getByText('loin')).toBeTruthy();
    expect(screen.getByText(/Aperçu limité à 500 lignes/)).toBeTruthy();
  });

  it('affiche le texte des diapositives', async () => {
    servir('essai.pptx');
    render(<ApercuOffice url="https://x/essai" genre="powerpoint" />);
    await waitFor(() => expect(screen.getByText('Synthèse')).toBeTruthy(), { timeout: 25000 });
    expect(screen.getByText('Point 2')).toBeTruthy();
    expect(screen.getByText('Diapositive 2')).toBeTruthy();
  });

  it('dit clairement quand le fichier est illisible', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => new Response(new Uint8Array([1, 2, 3]), { status: 200 })));
    render(<ApercuOffice url="https://x/abime" genre="word" />);
    await waitFor(() => expect(screen.getByText(/Aperçu impossible/)).toBeTruthy(), { timeout: 25000 });
  });
});
