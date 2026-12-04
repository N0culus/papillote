// Page d'accueil : créer une liste ; connecté, tableau de bord (mes listes / partagées avec moi).
import * as api from '../api.js';
import * as store from '../store.js';
import { navigate } from '../router.js';
import { setTheme, OCCASION_LABELS } from '../theme.js';
import { h, copyText, confirmDialog, toast, ownerLink } from '../utils.js';
import { shell, errorState, skeletonCards, googleButton } from './ui.js';
import { currentUser, firstName } from '../auth.js';
import { installCard } from '../install.js';

export async function homeView(root, _params, ctx) {
  setTheme('autre');
  document.title = 'Papillote — tes listes de souhaits, sans spoiler';
  const main = shell(root);
  const user = currentUser();

  main.append(
    h(
      'section',
      { class: 'hero' },
      user ? null : h('img', { class: 'hero-logo', src: 'assets/logo.svg', alt: '', width: 120, height: 80 }),
      h('h1', null, user ? `Bonjour ${firstName(user) || ''} 👋` : 'Papillote'),
      h(
        'p',
        { class: 'lead' },
        user
          ? 'Retrouve tes listes et celles de tes proches, sur tous tes appareils.'
          : 'Ta liste d’idées cadeaux, sans gâcher la surprise. Crée-la, envoie le lien à tes proches : ils réservent en direct, et toi tu ne vois jamais qui a pris quoi.',
      ),
    ),
  );

  if (user) {
    const accountBox = h('div', null, skeletonCards(2));
    main.append(installCard(), accountBox, createForm());
    await renderAccount(accountBox, ctx);
    return;
  }

  main.append(
    h(
      'section',
      { class: 'card panel login-card' },
      h('h2', null, 'Retrouve tes listes partout'),
      h('p', null, 'Avec un compte, tes listes et celles qu’on t’a partagées sont rangées au même endroit, sur ton téléphone comme sur ton ordinateur. Plus besoin de garder les liens.'),
      googleButton('Se connecter avec Google', 'btn btn-primary'),
      h('p', { class: 'hint' }, 'Facultatif : tu peux aussi tout faire sans compte, avec les liens.'),
    ),
    installCard(),
    createForm(),
    deviceLists(store.getLists()),
    openByLink(),
    h(
      'section',
      { class: 'how' },
      h('h2', null, 'Comment ça marche ?'),
      h(
        'ol',
        null,
        h('li', null, 'Tu crées une liste et ajoutes tes idées (un lien produit suffit).'),
        h('li', null, 'Tu envoies le lien de partage à tes proches.'),
        h('li', null, 'Ils cliquent « Je le prends » ou participent à une cagnotte — tout le monde le voit en direct, sauf toi.'),
      ),
    ),
  );
}

// ---- Tableau de bord (connecté) ------------------------------------------------

async function renderAccount(box, ctx) {
  let data;
  try {
    data = await api.myLists();
  } catch (e) {
    if (!ctx.alive()) return;
    box.replaceChildren(errorState({ title: 'Impossible de charger tes listes', message: e.message, retry: () => navigate('#/') }));
    return;
  }
  if (!ctx.alive()) return;

  // Garde les listes du compte en mémoire locale : sert au garde-fou "c'est ta liste"
  // même déconnecté sur cet appareil.
  for (const l of data.owned) store.saveList(l);

  const ownedSecrets = new Set(data.owned.map((l) => l.owner_secret));
  const unclaimed = store.getLists().filter((l) => !ownedSecrets.has(l.owner_secret));

  box.replaceChildren(
    listSection('Mes listes', 'mine-title', data.owned, (l) => [
      h('a', { class: 'btn btn-primary btn-small', href: `#/o/${l.owner_secret}` }, 'Modifier'),
    ], 'Tu n’as pas encore de liste. Crée la première ci-dessous !'),
    listSection('Partagées avec moi', 'shared-title', data.shared, (l) => [
      h('a', { class: 'btn btn-primary btn-small', href: `#/s/${l.share_secret}` }, 'Voir la liste'),
    ], 'Quand quelqu’un t’envoie un lien de partage, ouvre-le en étant connecté : la liste apparaîtra ici.'),
    ...(unclaimed.length ? [deviceLists(unclaimed, { claim: true })] : []), // jamais de null : replaceChildren l'afficherait
  );
}

function listSection(title, id, lists, actions, emptyText) {
  const section = h('section', { class: 'my-lists', 'aria-labelledby': id }, h('h2', { id }, `${title} (${lists.length})`));
  if (!lists.length) {
    section.append(h('p', { class: 'muted' }, emptyText));
    return section;
  }
  section.append(h('div', { class: 'grid' }, lists.map((l) => listCard(l, actions(l)))));
  return section;
}

function listCard(l, actions) {
  const occ = OCCASION_LABELS[l.occasion] ?? OCCASION_LABELS.autre;
  return h(
    'article',
    { class: 'card list-card' },
    h('div', { class: 'list-card-title' }, h('span', { 'aria-hidden': 'true' }, occ.emoji), h('h3', null, l.title)),
    l.new_count > 0 || l.notify
      ? h(
          'div',
          { class: 'row wrap list-card-badges' },
          l.new_count > 0
            ? h('span', { class: 'badge badge-new' }, l.new_count === 1 ? '✨ 1 nouvelle idée' : `✨ ${l.new_count} nouvelles idées`)
            : null,
          l.notify ? h('span', { class: 'badge', title: 'Notifications activées pour cette liste' }, '🔔 Notifications') : null,
        )
      : null,
    h('div', { class: 'row wrap' }, actions),
  );
}

function createForm() {
  const title = h('input', {
    id: 'new-title',
    type: 'text',
    required: true,
    maxlength: 120,
    placeholder: 'Ex. Noël 2026',
    autocomplete: 'off',
  });
  const error = h('p', { class: 'form-error', role: 'alert' });
  const submit = h('button', { class: 'btn btn-primary btn-lg', type: 'submit' }, 'Créer ma liste');

  const radios = Object.entries(OCCASION_LABELS).map(([value, { emoji, label }], i) =>
    h(
      'label',
      { class: 'choice' },
      h('input', { type: 'radio', name: 'occasion', value, checked: i === 0 }),
      h('span', { class: 'choice-body' }, h('span', { 'aria-hidden': 'true' }, emoji), label),
    ),
  );

  const form = h(
    'form',
    {
      class: 'card panel create',
      novalidate: true,
      onsubmit: async (e) => {
        e.preventDefault();
        error.textContent = '';
        const value = title.value.trim();
        if (!value) {
          error.textContent = 'Donne un nom à ta liste, par exemple « Noël 2026 ».';
          title.focus();
          return;
        }
        const occasion = form.elements.occasion.value;
        submit.disabled = true;
        try {
          const list = await api.createList(value, occasion);
          store.saveList(list);
          store.markNew(list.owner_secret);
          navigate(`#/o/${list.owner_secret}`);
        } catch (err) {
          error.textContent = err.message;
          submit.disabled = false;
        }
      },
    },
    h('h2', null, 'Créer une liste'),
    h('div', { class: 'field' }, h('label', { for: 'new-title' }, 'Nom de la liste'), title),
    h('fieldset', { class: 'field' }, h('legend', null, 'Occasion'), h('div', { class: 'choices' }, radios)),
    error,
    submit,
  );
  return form;
}

// Listes mémorisées dans ce navigateur (créées sans compte).
// claim : connecté, on propose de les rattacher au compte.
function deviceLists(lists, { claim = false } = {}) {
  const section = h('section', { class: 'my-lists', 'aria-labelledby': 'device-title' });
  section.append(h('h2', { id: 'device-title' }, claim ? 'Sur cet appareil, pas encore dans ton compte' : 'Mes listes sur cet appareil'));

  if (lists.length === 0) {
    section.append(
      h(
        'div',
        { class: 'empty small' },
        h('div', { class: 'empty-emoji', 'aria-hidden': 'true' }, '🎁'),
        h('p', null, 'Aucune liste ici pour l’instant. Crée la première ci-dessus, ou ouvre un lien propriétaire que tu as déjà.'),
      ),
    );
    return section;
  }

  section.append(
    h(
      'p',
      { class: claim ? 'notice notice-info' : 'notice notice-warn' },
      claim
        ? 'Ces listes ont été créées sans compte. Rattache-les pour les retrouver sur tous tes appareils (rien n’est perdu : articles, liens et réservations restent identiques).'
        : '⚠️ Ces listes ne sont mémorisées que dans ce navigateur. Garde ton lien propriétaire de côté (bouton « Copier mon lien »), ou connecte-toi pour les rattacher à ton compte.',
    ),
  );

  const grid = h('div', { class: 'grid' });
  const claimOne = async (l, btn) => {
    btn.disabled = true;
    try {
      await api.claimList(l.owner_secret);
      return true;
    } catch (e) {
      if (e.code === 'not_found') store.removeList(l.owner_secret); // liste supprimée entre-temps
      toast(`« ${l.title} » : ${e.message}`, 'error');
      btn.disabled = false;
      return false;
    }
  };

  if (claim && lists.length > 1) {
    const all = h('button', { class: 'btn btn-primary', type: 'button' }, `Tout rattacher (${lists.length})`);
    all.addEventListener('click', async () => {
      let ok = 0;
      for (const l of lists) if (await claimOne(l, all)) ok++;
      toast(`${ok} liste(s) rattachée(s) à ton compte 🎉`, 'success');
      navigate('#/');
    });
    section.append(all);
  }

  for (const l of lists) {
    const occ = OCCASION_LABELS[l.occasion] ?? OCCASION_LABELS.autre;
    const claimBtn = claim ? h('button', { class: 'btn btn-primary btn-small', type: 'button' }, 'Rattacher à mon compte') : null;
    claimBtn?.addEventListener('click', async () => {
      if (await claimOne(l, claimBtn)) {
        toast('Liste rattachée à ton compte 🎉', 'success');
        navigate('#/');
      }
    });
    const card = h(
      'article',
      { class: 'card list-card' },
      h('div', { class: 'list-card-title' }, h('span', { 'aria-hidden': 'true' }, occ.emoji), h('h3', null, l.title)),
      h(
        'div',
        { class: 'row wrap' },
        claimBtn,
        h('a', { class: `btn ${claim ? 'btn-ghost' : 'btn-primary'} btn-small`, href: `#/o/${l.owner_secret}` }, 'Modifier'),
        claim
          ? null
          : h(
              'button',
              {
                class: 'btn btn-ghost btn-small',
                type: 'button',
                onclick: async () => {
                  toast((await copyText(ownerLink(l.owner_secret))) ? 'Lien propriétaire copié 🔑' : 'Copie impossible, ouvre la liste et copie-le à la main.');
                },
              },
              'Copier mon lien',
            ),
        h(
          'button',
          {
            class: 'btn btn-ghost btn-small',
            type: 'button',
            onclick: async () => {
              const ok = await confirmDialog({
                title: 'Oublier cette liste sur cet appareil ?',
                message:
                  'Elle ne sera pas supprimée en ligne, mais tu ne pourras plus la modifier d’ici sans ton lien propriétaire.',
                confirmLabel: 'Oublier',
                danger: true,
              });
              if (!ok) return;
              store.removeList(l.owner_secret);
              card.remove();
              if (!grid.children.length) navigate('#/');
            },
          },
          'Oublier',
        ),
      ),
    );
    grid.append(card);
  }
  section.append(grid);
  return section;
}

function openByLink() {
  const input = h('input', {
    id: 'open-link',
    type: 'text',
    placeholder: 'Colle ici ton lien propriétaire',
    autocomplete: 'off',
    spellcheck: 'false',
  });
  const msg = h('p', { class: 'form-error', role: 'alert' });
  return h(
    'form',
    {
      class: 'card panel',
      onsubmit: (e) => {
        e.preventDefault();
        msg.textContent = '';
        const v = input.value.trim();
        const owner = v.match(/#\/o\/([\w-]{32,128})/) ?? v.match(/^([\w-]{32,128})$/);
        if (owner) return navigate(`#/o/${owner[1]}`);
        msg.textContent = /#\/s\//.test(v)
          ? 'Ceci est un lien de partage. Ici, il faut ton lien propriétaire (celui qui permet de modifier).'
          : 'Lien non reconnu. Il doit ressembler à …#/o/xxxxxxxx.';
      },
    },
    h('h2', null, 'J’ai déjà un lien propriétaire'),
    h('div', { class: 'field' }, h('label', { for: 'open-link' }, 'Lien propriétaire'), input),
    msg,
    h('button', { class: 'btn btn-ghost', type: 'submit' }, 'Ouvrir ma liste'),
  );
}

export async function notFoundView(root) {
  setTheme('autre');
  document.title = 'Page introuvable — Papillote';
  shell(root).append(
    errorState({ title: 'Page introuvable', message: 'Ce lien ne ressemble à aucune page de Papillote. Vérifie qu’il est complet.' }),
  );
}
