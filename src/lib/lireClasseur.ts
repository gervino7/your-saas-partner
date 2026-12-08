/**
 * Lecture minimale d'un classeur .xlsx pour l'aperçu : noms des feuilles et
 * valeurs des cellules (valeur calculée pour les formules), dates au format
 * jj/mm/aaaa. Pas de mise en forme, pas de graphiques. Tout se passe dans le
 * navigateur, avec jszip (le fichier ne quitte pas la plateforme).
 */
import JSZip from 'jszip';

export type FeuilleLue = { nom: string; lignes: string[][]; tronquee: boolean };

const NS_PRINCIPAL = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
const NS_RELATIONS = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
// Formats de date intégrés à Excel (numFmtId)
const FORMATS_DATE = new Set([14, 15, 16, 17, 18, 19, 20, 21, 22, 45, 46, 47]);

const lireXml = (texte: string) => new DOMParser().parseFromString(texte, 'application/xml');
const enfants = (n: Element | Document, nom: string) => Array.from(n.getElementsByTagNameNS(NS_PRINCIPAL, nom));

/** « AB12 » → index de colonne (0 pour A). */
function colonne(ref: string): number {
  const lettres = /^[A-Z]+/.exec(ref)?.[0] ?? 'A';
  let n = 0;
  for (const l of lettres) n = n * 26 + (l.charCodeAt(0) - 64);
  return n - 1;
}

/** Numéro de série Excel → jj/mm/aaaa (système 1900). */
function dateExcel(serie: number): string {
  const ms = Math.round((serie - 25569) * 86400 * 1000);
  const d = new Date(ms);
  if (Number.isNaN(d.getTime())) return String(serie);
  const jj = String(d.getUTCDate()).padStart(2, '0');
  const mm = String(d.getUTCMonth() + 1).padStart(2, '0');
  return `${jj}/${mm}/${d.getUTCFullYear()}`;
}

function nombre(v: string): string {
  const n = Number(v);
  if (!Number.isFinite(n)) return v;
  // Arrondi d'affichage : retire le bruit des flottants (0.1+0.2) sans tronquer les entiers.
  return String(Number(n.toPrecision(15)));
}

function chemin(base: string, cible: string): string {
  if (cible.startsWith('/')) return cible.slice(1);
  const parties = base.split('/').slice(0, -1);
  for (const p of cible.split('/')) {
    if (p === '..') parties.pop();
    else if (p !== '.') parties.push(p);
  }
  return parties.join('/');
}

export async function lireClasseur(fichier: ArrayBuffer, lignesMax: number, colonnesMax: number): Promise<FeuilleLue[]> {
  const zip = await JSZip.loadAsync(fichier);
  const texte = async (nom: string) => (await zip.file(nom)?.async('string')) ?? null;

  const classeurXml = await texte('xl/workbook.xml');
  if (!classeurXml) throw new Error('Classeur illisible');
  const classeur = lireXml(classeurXml);

  // Feuilles → fichiers
  const relations = new Map<string, string>();
  const relsXml = await texte('xl/_rels/workbook.xml.rels');
  if (relsXml) {
    for (const r of Array.from(lireXml(relsXml).getElementsByTagName('Relationship'))) {
      relations.set(r.getAttribute('Id') ?? '', chemin('xl/workbook.xml', r.getAttribute('Target') ?? ''));
    }
  }

  // Textes partagés
  const textes: string[] = [];
  const partagesXml = await texte('xl/sharedStrings.xml');
  if (partagesXml) {
    for (const si of enfants(lireXml(partagesXml), 'si')) {
      // Le texte « fonétique » (rPh) n'est pas affiché.
      textes.push(enfants(si, 't').filter((t) => t.parentElement?.localName !== 'rPh').map((t) => t.textContent ?? '').join(''));
    }
  }

  // Styles : quels formats sont des dates
  const stylesDate: boolean[] = [];
  const stylesXml = await texte('xl/styles.xml');
  if (stylesXml) {
    const styles = lireXml(stylesXml);
    const perso = new Map<number, string>();
    for (const f of enfants(styles, 'numFmt')) perso.set(Number(f.getAttribute('numFmtId')), f.getAttribute('formatCode') ?? '');
    const cellXfs = enfants(styles, 'cellXfs')[0];
    if (cellXfs) {
      for (const xf of enfants(cellXfs, 'xf')) {
        const id = Number(xf.getAttribute('numFmtId') ?? 0);
        const code = (perso.get(id) ?? '').replace(/"[^"]*"|\[[^\]]*\]|\\./g, '');
        stylesDate.push(FORMATS_DATE.has(id) || (/[dy]/i.test(code) && !/^[#0.,%\s]*$/.test(code)));
      }
    }
  }

  const feuilles: FeuilleLue[] = [];
  for (const s of enfants(classeur, 'sheet')) {
    const nom = s.getAttribute('name') ?? `Feuille ${feuilles.length + 1}`;
    const cible = relations.get(s.getAttributeNS(NS_RELATIONS, 'id') ?? '');
    const feuilleXml = cible ? await texte(cible) : null;
    const lignes: string[][] = [];
    let tronquee = false;
    if (feuilleXml) {
      for (const row of enfants(lireXml(feuilleXml), 'row')) {
        const r = Number(row.getAttribute('r') ?? lignes.length + 1) - 1;
        if (r >= lignesMax) { tronquee = true; break; }
        for (const c of enfants(row, 'c')) {
          const col = colonne(c.getAttribute('r') ?? 'A');
          if (col >= colonnesMax) { tronquee = true; continue; }
          const type = c.getAttribute('t');
          const v = enfants(c, 'v')[0]?.textContent ?? '';
          let valeur: string;
          if (type === 's') valeur = textes[Number(v)] ?? '';
          else if (type === 'inlineStr') valeur = enfants(c, 't').map((t) => t.textContent ?? '').join('');
          else if (type === 'b') valeur = v === '1' ? 'VRAI' : 'FAUX';
          else if (type === 'str' || type === 'e') valeur = v;
          else if (v === '') valeur = '';
          else valeur = stylesDate[Number(c.getAttribute('s') ?? 0)] ? dateExcel(Number(v)) : nombre(v);
          while (lignes.length <= r) lignes.push([]);
          lignes[r][col] = valeur;
        }
      }
    }
    // Lignes rectangulaires, cases vides comblées
    const largeur = Math.max(0, ...lignes.map((l) => l.length));
    feuilles.push({ nom, lignes: lignes.map((l) => Array.from({ length: largeur }, (_, i) => l[i] ?? '')), tronquee });
  }
  return feuilles;
}
