// QR code du lien de partage : à montrer en famille ou à envoyer en image.
// Généré dans le navigateur (aucun service externe) ; dessiné nœud par nœud (pas d'innerHTML).
import qrcode from './vendor/qrcode/qrcode.js';
import { h, toast } from './utils.js';

const SVG_NS = 'http://www.w3.org/2000/svg';
const QUIET = 4; // marge blanche obligatoire autour du code (en modules)

function modules(text) {
  const qr = qrcode(0, 'M'); // taille automatique, correction d'erreur moyenne (~15 %)
  qr.addData(text, 'Byte');
  qr.make();
  return { n: qr.getModuleCount(), dark: (r, c) => qr.isDark(r, c) };
}

/** QR code vectoriel (net à toutes les tailles), toujours noir sur blanc pour être lisible. */
export function qrSvg(text, label) {
  const { n, dark } = modules(text);
  const size = n + 2 * QUIET;
  const svg = document.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('viewBox', `0 0 ${size} ${size}`);
  svg.setAttribute('class', 'qr');
  svg.setAttribute('role', 'img');
  svg.setAttribute('aria-label', label);
  svg.setAttribute('shape-rendering', 'crispEdges');
  const bg = document.createElementNS(SVG_NS, 'rect');
  bg.setAttribute('width', size);
  bg.setAttribute('height', size);
  bg.setAttribute('fill', '#ffffff');
  let d = '';
  for (let r = 0; r < n; r++) for (let c = 0; c < n; c++) if (dark(r, c)) d += `M${c + QUIET} ${r + QUIET}h1v1h-1z`;
  const path = document.createElementNS(SVG_NS, 'path');
  path.setAttribute('d', d);
  path.setAttribute('fill', '#000000');
  svg.append(bg, path);
  return svg;
}

/** Image PNG (avec le titre de la liste sous le code), pour l'enregistrer ou l'envoyer. */
function qrPng(text, caption, scale = 12) {
  const { n, dark } = modules(text);
  const side = (n + 2 * QUIET) * scale;
  const captionH = caption ? 64 : 0;
  const canvas = document.createElement('canvas');
  canvas.width = side;
  canvas.height = side + captionH;
  const g = canvas.getContext('2d');
  g.fillStyle = '#ffffff';
  g.fillRect(0, 0, canvas.width, canvas.height);
  g.fillStyle = '#000000';
  for (let r = 0; r < n; r++) for (let c = 0; c < n; c++) if (dark(r, c)) g.fillRect((c + QUIET) * scale, (r + QUIET) * scale, scale, scale);
  if (caption) {
    g.font = '600 30px "Nunito Sans", system-ui, sans-serif';
    g.textAlign = 'center';
    g.textBaseline = 'middle';
    g.fillText(caption.length > 40 ? `${caption.slice(0, 39)}…` : caption, side / 2, side + captionH / 2 - 12, side - 40);
  }
  return new Promise((resolve, reject) => canvas.toBlob((b) => (b ? resolve(b) : reject(new Error('png'))), 'image/png'));
}

const fileName = (title) =>
  `papillote-${(title || 'liste').normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 40) || 'liste'}-qr.png`;

/** Fenêtre « QR code » : grand code à scanner, enregistrer l'image, ou l'envoyer. */
export function showQr({ url, title }) {
  if (typeof HTMLDialogElement === 'undefined') return;
  const name = fileName(title);

  const download = async () => {
    try {
      const blob = await qrPng(url, title ? `🎁 ${title}` : '');
      const href = URL.createObjectURL(blob);
      const a = h('a', { download: name, class: 'offscreen' });
      a.href = href; // blob: généré par nous
      document.body.appendChild(a);
      a.click();
      a.remove();
      setTimeout(() => URL.revokeObjectURL(href), 1000);
      toast('Image enregistrée');
    } catch {
      toast('Impossible de créer l’image.', 'error');
    }
  };

  const share = async () => {
    try {
      const file = new File([await qrPng(url, title ? `🎁 ${title}` : '')], name, { type: 'image/png' });
      await navigator.share({ files: [file], title: title ? `Liste « ${title} »` : 'Liste Papillote', text: 'Scanne ce QR code pour ouvrir la liste 🎁' });
    } catch {
      /* partage annulé */
    }
  };
  const canShareFiles = (() => {
    try {
      return !!navigator.canShare?.({ files: [new File([''], 'a.png', { type: 'image/png' })] });
    } catch {
      return false;
    }
  })();

  const dlg = h(
    'dialog',
    { class: 'dialog qr-dialog', 'aria-labelledby': 'qr-title' },
    h('h2', { id: 'qr-title' }, '📱 QR code de la liste'),
    h('p', null, 'Tes proches le scannent avec l’appareil photo de leur téléphone pour ouvrir la liste.'),
    h('div', { class: 'qr-box' }, qrSvg(url, `QR code du lien de partage${title ? ` de « ${title} »` : ''}`)),
    title ? h('p', { class: 'qr-caption' }, `🎁 ${title}`) : null,
    h('p', { class: 'hint' }, 'C’est le lien de partage : ne le montre qu’aux personnes invitées.'),
    h(
      'div',
      { class: 'row wrap end' },
      canShareFiles ? h('button', { class: 'btn btn-ghost', type: 'button', onclick: share }, 'Envoyer l’image…') : null,
      h('button', { class: 'btn btn-ghost', type: 'button', onclick: download }, 'Enregistrer l’image'),
      h('button', { class: 'btn btn-primary', type: 'button', onclick: () => dlg.close() }, 'Fermer'),
    ),
  );
  dlg.addEventListener('close', () => dlg.remove());
  document.body.appendChild(dlg);
  dlg.showModal();
}
