# Politique de sécurité

Papillote est un projet personnel, mais la sécurité y est prise au sérieux
(modèle détaillé dans le [README](README.md#comment-fonctionne-la-sécurité)).

## Signaler une vulnérabilité

Merci de **ne pas ouvrir d'issue publique**. Utilise le signalement privé de GitHub :
onglet **Security → Report a vulnerability** de ce dépôt.

Indique si possible : la description, les étapes pour reproduire, l'impact estimé.
Je réponds dès que possible et je te tiens au courant du correctif.

## Périmètre

- Le code de ce dépôt (site, schéma SQL, Edge Function, workflows).
- Hors périmètre : l'infrastructure de GitHub, Supabase et Google ; les attaques par déni de service ;
  le fait qu'un propriétaire puisse, volontairement, ouvrir son propre lien de partage déconnecté
  (limite connue et documentée).
