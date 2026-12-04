import { useEffect, useState } from 'react';
import DOMPurify from 'dompurify';
import { Button } from '@/components/ui/button';
import type { GenreOffice } from '@/lib/genreOffice';

/**
 * Aperçu des fichiers Word, Excel et PowerPoint, converti DANS le navigateur :
 * le fichier ne quitte pas la plateforme (aucun service extérieur).
 * Les bibliothèques ne sont chargées qu'au premier aperçu.
 *
 * Limites assumées : mise en page simplifiée pour Word, valeurs seules pour
 * Excel (pas de graphiques), texte des diapositives seul pour PowerPoint,
 * formats récents uniquement (.docx, .xlsx, .pptx).
 */

const TAILLE_MAX = 15 * 1024 * 1024; // au-delà, on propose le téléchargement
const LIGNES_MAX = 500;
const COLONNES_MAX = 50;

type Feuille = { nom: string; lignes: string[][]; tronquee: boolean };
type Diapo = { numero: number; paragraphes: string[] };
type Rendu =
  | { genre: 'word'; html: string }
  | { genre: 'excel'; feuilles: Feuille[] }
  | { genre: 'powerpoint'; diapos: Diapo[] };

async function lireWord(fichier: ArrayBuffer): Promise<Rendu> {
  const mammoth = await import('mammoth');
  const { value } = await mammoth.convertToHtml({ arrayBuffer: fichier });
  // Le contenu vient d'un fichier déposé : on le nettoie avant de l'afficher.
  const html = DOMPurify.sanitize(value, { USE_PROFILES: { html: true }, FORBID_TAGS: ['style', 'form', 'input'] });
  return { genre: 'word', html };
}

async function lireExcel(fichier: ArrayBuffer): Promise<Rendu> {
  const ExcelJS = (await import('exceljs')).default;
  const classeur = new ExcelJS.Workbook();
  await classeur.xlsx.load(fichier);
  const feuilles: Feuille[] = [];
  classeur.eachSheet((ws) => {
    const lignes: string[][] = [];
    const nbLignes = Math.min(ws.actualRowCount || ws.rowCount, LIGNES_MAX);
    const nbColonnes = Math.min(ws.actualColumnCount || ws.columnCount, COLONNES_MAX);
    for (let r = 1; r <= nbLignes; r++) {
      const ligne: string[] = [];
      const row = ws.getRow(r);
      for (let c = 1; c <= nbColonnes; c++) {
        let texte = '';
        try { texte = row.getCell(c).text ?? ''; } catch { texte = ''; }
        ligne.push(texte);
      }
      lignes.push(ligne);
    }
    feuilles.push({
      nom: ws.name,
      lignes,
      tronquee: (ws.actualRowCount || ws.rowCount) > LIGNES_MAX || (ws.actualColumnCount || ws.columnCount) > COLONNES_MAX,
    });
  });
  return { genre: 'excel', feuilles };
}

async function lirePowerPoint(fichier: ArrayBuffer): Promise<Rendu> {
  const JSZip = (await import('jszip')).default;
  const zip = await JSZip.loadAsync(fichier);
  const NS_A = 'http://schemas.openxmlformats.org/drawingml/2006/main';
  const chemins = Object.keys(zip.files)
    .map((c) => ({ c, n: Number(/^ppt\/slides\/slide(\d+)\.xml$/.exec(c)?.[1]) }))
    .filter((x) => Number.isFinite(x.n) && x.n > 0)
    .sort((a, b) => a.n - b.n);
  const diapos: Diapo[] = [];
  for (const { c, n } of chemins) {
    const xml = await zip.file(c)!.async('string');
    const doc = new DOMParser().parseFromString(xml, 'application/xml');
    const paragraphes = Array.from(doc.getElementsByTagNameNS(NS_A, 'p'))
      .map((p) => Array.from(p.getElementsByTagNameNS(NS_A, 't')).map((t) => t.textContent ?? '').join(''))
      .map((t) => t.trim())
      .filter(Boolean);
    diapos.push({ numero: n, paragraphes });
  }
  return { genre: 'powerpoint', diapos };
}

export default function ApercuOffice({ url, genre }: { url: string; genre: GenreOffice }) {
  const [rendu, setRendu] = useState<Rendu | null>(null);
  const [erreur, setErreur] = useState<string | null>(null);
  const [feuille, setFeuille] = useState(0);

  useEffect(() => {
    let actif = true;
    setRendu(null); setErreur(null); setFeuille(0);
    (async () => {
      const rep = await fetch(url);
      if (!rep.ok) throw new Error('Le fichier n’a pas pu être lu.');
      const taille = Number(rep.headers.get('content-length') ?? 0);
      if (taille > TAILLE_MAX) throw new Error('Fichier trop volumineux pour l’aperçu : téléchargez-le.');
      const fichier = await rep.arrayBuffer();
      if (fichier.byteLength > TAILLE_MAX) throw new Error('Fichier trop volumineux pour l’aperçu : téléchargez-le.');
      if (genre === 'word') return lireWord(fichier);
      if (genre === 'excel') return lireExcel(fichier);
      return lirePowerPoint(fichier);
    })()
      .then((r) => { if (actif) setRendu(r); })
      .catch((e: Error) => {
        if (actif) setErreur(e?.message?.startsWith('Fichier trop') || e?.message?.startsWith('Le fichier')
          ? e.message
          : 'Aperçu impossible pour ce fichier (format ancien ou endommagé) : téléchargez-le.');
      });
    return () => { actif = false; };
  }, [url, genre]);

  if (erreur) return <p className="text-center py-12 text-sm text-muted-foreground">{erreur}</p>;
  if (!rendu) return <p className="text-center py-12 text-sm text-muted-foreground">Préparation de l’aperçu…</p>;

  if (rendu.genre === 'word') {
    return (
      <div
        className="prose prose-sm max-w-none max-h-[70vh] overflow-auto rounded border bg-white p-6 text-black [&_table]:border-collapse [&_td]:border [&_td]:px-2 [&_td]:py-1 [&_img]:max-w-full"
        // Contenu nettoyé par DOMPurify ci-dessus.
        dangerouslySetInnerHTML={{ __html: rendu.html || '<p><em>Document vide.</em></p>' }}
      />
    );
  }

  if (rendu.genre === 'excel') {
    const f = rendu.feuilles[feuille];
    if (!f) return <p className="text-center py-12 text-sm text-muted-foreground">Classeur vide.</p>;
    return (
      <div className="space-y-2">
        {rendu.feuilles.length > 1 && (
          <div className="flex flex-wrap gap-1">
            {rendu.feuilles.map((x, i) => (
              <Button key={x.nom + i} size="sm" variant={i === feuille ? 'default' : 'outline'} className="h-7 text-xs" onClick={() => setFeuille(i)}>
                {x.nom}
              </Button>
            ))}
          </div>
        )}
        <div className="max-h-[65vh] overflow-auto rounded border">
          <table className="text-xs border-collapse">
            <tbody>
              {f.lignes.map((ligne, r) => (
                <tr key={r}>
                  <td className="sticky left-0 bg-muted px-2 py-0.5 text-muted-foreground border-r">{r + 1}</td>
                  {ligne.map((v, c) => (
                    <td key={c} className="border px-2 py-0.5 whitespace-nowrap">{v}</td>
                  ))}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        {f.tronquee && (
          <p className="text-xs text-muted-foreground">
            Aperçu limité à {LIGNES_MAX} lignes et {COLONNES_MAX} colonnes : téléchargez le fichier pour tout voir.
          </p>
        )}
      </div>
    );
  }

  return (
    <div className="max-h-[70vh] overflow-auto space-y-3">
      {rendu.diapos.length === 0 && <p className="text-center py-12 text-sm text-muted-foreground">Présentation vide.</p>}
      {rendu.diapos.map((d) => (
        <div key={d.numero} className="rounded border bg-white p-4 text-black">
          <p className="text-xs text-muted-foreground mb-2">Diapositive {d.numero}</p>
          {d.paragraphes.length === 0
            ? <p className="text-sm italic text-muted-foreground">(pas de texte)</p>
            : d.paragraphes.map((t, i) => (
              <p key={i} className={i === 0 ? 'font-semibold' : 'text-sm'}>{t}</p>
            ))}
        </div>
      ))}
      <p className="text-xs text-muted-foreground">Aperçu du texte seulement : téléchargez le fichier pour voir la mise en page et les images.</p>
    </div>
  );
}
