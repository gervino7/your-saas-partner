// @vitest-environment jsdom
import { describe, it, expect } from 'vitest';
import { nettoyerHtmlCourriel } from './htmlCourriel';

describe('nettoyage du HTML des courriels groupés (F-04)', () => {
  it('retire scripts, gestionnaires d\'événements et liens javascript:', () => {
    const sale = '<p onclick="vol()">Bonjour</p><img src=x onerror="vol()"><script>vol()</script><a href="javascript:vol()">ici</a><iframe src="https://x"></iframe>';
    const propre = nettoyerHtmlCourriel(sale);
    expect(propre).not.toMatch(/onclick|onerror|<script|javascript:|<iframe|<img/i);
    expect(propre).toContain('Bonjour');
    expect(propre).toContain('ici');
  });

  it('garde la mise en forme de l\'éditeur', () => {
    const html = '<p><strong>Ordre du jour</strong></p><ul><li><em>Point 1</em></li></ul><a href="https://exemple.ci">lien</a>';
    expect(nettoyerHtmlCourriel(html)).toBe(html);
  });
});
