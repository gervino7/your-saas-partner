import DOMPurify from 'dompurify';

/**
 * Nettoyage du HTML des courriels groupés (constat F-04) : la même liste de
 * balises pour l'aperçu et pour le brouillon réinjecté dans l'éditeur.
 */
const OPTIONS = {
  ALLOWED_TAGS: ['p', 'br', 'strong', 'em', 'u', 'ul', 'ol', 'li', 'b', 'i', 'h1', 'h2', 'h3', 'h4', 'blockquote', 'a', 'span', 'div'],
  ALLOWED_ATTR: ['href', 'target', 'rel', 'class', 'style'],
};

export function nettoyerHtmlCourriel(html: string): string {
  return DOMPurify.sanitize(html ?? '', OPTIONS);
}
