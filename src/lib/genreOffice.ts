/** Fichiers Office dont l'aperçu est converti dans le navigateur (ApercuOffice). */
export type GenreOffice = 'word' | 'excel' | 'powerpoint';

export function genreOffice(mime: string | null | undefined, nom: string | null | undefined): GenreOffice | null {
  const m = (mime ?? '').toLowerCase();
  const ext = (nom ?? '').toLowerCase().split('.').pop() ?? '';
  if (m.includes('wordprocessingml') || ext === 'docx') return 'word';
  if (m.includes('spreadsheetml') || ext === 'xlsx') return 'excel';
  if (m.includes('presentationml') || ext === 'pptx') return 'powerpoint';
  return null;
}
