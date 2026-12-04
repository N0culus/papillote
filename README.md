# 🍬 Papillote

Une liste de souhaits (Noël, anniversaire…) **gratuite, sans compte, sans spoiler**.

> 🎁 **Projet perso, hors de mon domaine habituel (la cybersécurité).** Une petite application web faite pour offrir des cadeaux sans gâcher la surprise. J'en ai profité pour appliquer une approche *security by design* : aucun accès direct à la base (RLS), secrets de 256 bits, fonctions SQL validées, anti-SSRF, anti-spam, tests de concurrence. Voir [Comment fonctionne la sécurité](#comment-fonctionne-la-sécurité).

- Tu crées ta liste d'idées cadeaux.
- Tu envoies un lien à tes proches : ils voient la liste et cliquent **« Je le prends »**.
- Les réservations apparaissent **en direct** chez tous ceux qui ont la page ouverte.
- **Toi, tu ne vois jamais** ce qui est réservé, ni par qui.
- Cagnottes (« cadeau à plusieurs ») avec barre de progression.
- **Comptes facultatifs avec Google** : « Mes listes » et « Partagées avec moi » sur tous tes appareils, sans garder de liens.
- Sans compte, tout marche aussi avec deux liens secrets par liste.

**Stack 100 % gratuite** : HTML/CSS/JS vanilla (modules ES, aucun build) sur GitHub Pages + Supabase (Postgres, Realtime, 1 Edge Function).

---

## Sommaire

1. [Ce qu'il te faut](#1-ce-quil-te-faut)
2. [Créer le projet Supabase](#2-créer-le-projet-supabase)
3. [Exécuter le schéma SQL](#3-exécuter-le-schéma-sql)
4. [Déployer l'Edge Function (Linux)](#4-déployer-ledge-function-linux)
5. [Remplir config.js](#5-remplir-configjs)
6. [Tester en local](#6-tester-en-local)
7. [Pousser sur GitHub et activer Pages](#7-pousser-sur-github-et-activer-pages)
8. [Secrets du keepalive](#8-secrets-du-keepalive)
9. [Tester que tout est sûr](#9-tester-que-tout-est-sûr)
10. [Activer les comptes (connexion Google)](#10-activer-les-comptes-connexion-google)
11. [Entretien et pérennité](#entretien-et-pérennité)
10. [Comment fonctionne la sécurité](#comment-fonctionne-la-sécurité)
11. [Choix faits pour toi](#choix-faits-pour-toi)
12. [Dépannage](#dépannage)

---

## 1. Ce qu'il te faut

- Un compte [Supabase](https://supabase.com) (gratuit) et un compte [GitHub](https://github.com) (gratuit).
- Sur ton PC Linux : `git` et `curl` (`sudo apt install git curl`). Python 3 sert à tester en local (déjà installé sur la plupart des distributions).

## 2. Créer le projet Supabase

1. Sur supabase.com : **New project**. Choisis un nom (`papillote`), un mot de passe de base de données (garde-le dans ton gestionnaire de mots de passe, tu n'en auras pas besoin pour l'appli) et la région la plus proche (ex. *West EU (Paris)* ou *Frankfurt*).
2. Attends 1-2 minutes que le projet démarre.
3. Note deux choses, dans **Project Settings → API** (ou *Connect*) :
   - **Project URL** : `https://xxxxxxxx.supabase.co`
   - **Clé publique** : la clé `anon` (longue, commence par `eyJ…`) **ou** la clé `publishable` (`sb_publishable_…`). Les deux fonctionnent.
   - ⚠️ Ne copie **jamais** la clé `service_role` / `secret` dans l'appli.
4. Vérifie que le temps réel public est autorisé : **Project Settings → Realtime** (ou *Realtime → Settings*) → l'option *Allow public access* doit être activée (c'est le cas par défaut). Papillote n'envoie que des signaux vides sur des canaux au nom secret.

## 3. Exécuter le schéma SQL

1. Dans Supabase : **SQL Editor → New query**.
2. Ouvre [supabase/schema.sql](supabase/schema.sql), copie **tout** le contenu, colle-le, clique **Run**.
3. Résultat attendu : « Success. No rows returned ». Tu peux relancer le script sans risque (il est idempotent).
4. Contrôle : **Table Editor** doit montrer 3 tables (`lists`, `items`, `reservations`) avec le badge **RLS enabled**, et chacune sans aucune policy.

## 4. Déployer l'Edge Function (Linux)

Cette fonction lit le titre/l'image/le prix d'une page produit quand tu colles un lien. Elle est **facultative** : sans elle, tu remplis les champs à la main.

```bash
# 1) Installer la CLI Supabase (binaire officiel, sans Node.js)
#    (sur un PC ARM, remplace amd64 par arm64)
cd /tmp
curl -fsSL https://github.com/supabase/cli/releases/latest/download/supabase_linux_amd64.tar.gz -o supabase.tar.gz
tar -xzf supabase.tar.gz supabase
sudo mv supabase /usr/local/bin/
supabase --version

# 2) Te connecter (ouvre le navigateur) puis lier le dossier au projet
cd ~/Documents/Papillote
supabase login
supabase link --project-ref xxxxxxxx      # xxxxxxxx = la partie avant .supabase.co de ton URL

# 3) Déployer la fonction
supabase functions deploy fetch-product-info --no-verify-jwt
```

Pourquoi `--no-verify-jwt` ? Les nouvelles clés `sb_publishable_…` ne sont pas des JWT et seraient refusées. Ça ne change rien à la sécurité : la clé anon est publique de toute façon, et la fonction se protège elle-même (anti-SSRF, limite de débit, timeout, taille limitée).

*(Facultatif)* Pour n'autoriser que ton site : `supabase secrets set ALLOWED_ORIGIN=https://TON-PSEUDO.github.io`.

## 5. Remplir config.js

```bash
cd ~/Documents/Papillote
cp config.example.js config.js
nano config.js        # remplace l'URL et la clé, Ctrl+O, Entrée, Ctrl+X
```

`config.js` est **commité volontairement** (GitHub Pages en a besoin). Il ne contient que des valeurs publiques par conception.

## 6. Tester en local

```bash
cd ~/Documents/Papillote
python3 -m http.server 8080
```

Ouvre <http://localhost:8080>, crée une liste, ajoute une idée. Ouvre le **lien de partage** dans une fenêtre de navigation privée (sinon Papillote te prévient « c'est ta liste ») et réserve : tu dois voir le point vert « En direct ».

> Pour tester en vrai la partie « invité » depuis le même PC, utilise une fenêtre privée *dans laquelle tu n'as jamais ouvert le lien propriétaire*.

## 7. Pousser sur GitHub et activer Pages

1. Sur github.com : **New repository** → nom `papillote` → *Public* (Pages gratuit) → **ne coche rien** (ni README, ni licence) → *Create*.
2. Dans le terminal :

```bash
cd ~/Documents/Papillote
git init -b main
git add .
git commit -m "Papillote : première version"
git remote add origin https://github.com/TON-PSEUDO/papillote.git
git push -u origin main
```

*(GitHub demande un identifiant : utilise un [Personal Access Token](https://github.com/settings/tokens) comme mot de passe, ou configure `gh auth login` si tu as la CLI GitHub.)*

3. Sur GitHub : **Settings → Pages → Build and deployment → Source : GitHub Actions**.
4. Onglet **Actions** : le workflow *Déploiement GitHub Pages* tourne. Une minute plus tard, ton site est sur `https://TON-PSEUDO.github.io/papillote/`.

À chaque `git push` sur `main`, le site se met à jour.

## 8. Secrets du keepalive

Le plan gratuit de Supabase **met en pause** un projet après 7 jours sans activité. Le workflow [keepalive.yml](.github/workflows/keepalive.yml) l'appelle chaque jour.

Sur GitHub : **Settings → Secrets and variables → Actions → New repository secret** :

| Nom | Valeur |
|---|---|
| `SUPABASE_URL` | `https://xxxxxxxx.supabase.co` |
| `SUPABASE_ANON_KEY` | ta clé publique (anon / publishable) |

Puis onglet **Actions → Keepalive Supabase → Run workflow** pour vérifier : il doit finir en vert.

> GitHub désactive les workflows planifiés d'un dépôt public sans aucune activité pendant 60 jours. Si tu reçois un mail à ce sujet, clique « Enable ».

## 9. Tester que tout est sûr

**Test SQL** (le plus simple) : colle [tests/security.sql](tests/security.sql) dans le SQL Editor et clique Run. Il tourne avec le rôle `anon`, dans une transaction annulée à la fin, et affiche `TOUS LES TESTS SONT PASSÉS`. Il prouve notamment :

- aucun accès direct aux tables ;
- `owner_get_list` ne contient aucun nom, aucun champ de réservation ;
- une seconde réservation d'un article `single` est refusée ;
- les mauvais secrets / jetons sont refusés, les entrées invalides rejetées.

**Test de concurrence** contre ton vrai projet (nécessite Node 18+ : `sudo apt install nodejs`) :

```bash
SUPABASE_URL=https://xxxxxxxx.supabase.co \
SUPABASE_ANON_KEY=ta_cle_publique \
node tests/security.test.mjs
```

Il lance **25 réservations simultanées** du même article et vérifie qu'**une seule** réussit, que la cagnotte accepte plusieurs participations parallèles, et que le propriétaire ne voit rien. Il crée une liste temporaire et la supprime ensuite.

*(Sans Node ni Supabase, tu peux tout rejouer dans Docker avec Postgres : voir l'en-tête de [tests/local-postgres-shim.sql](tests/local-postgres-shim.sql).)*

## 10. Activer les comptes (connexion Google)

Gratuit, sans nom de domaine et sans envoi de mail : c'est Google qui vérifie l'identité.

**a) Mettre à jour la base** : SQL Editor → colle tout [supabase/schema.sql](supabase/schema.sql) → Run, puis [tests/security.sql](tests/security.sql) → Run (`TOUS LES TESTS SONT PASSÉS`). Les listes existantes sont conservées (voir « Migration » plus bas).

**b) Créer l'identifiant Google** sur <https://console.cloud.google.com> :
1. Crée un projet (ex. `papillote`).
2. **APIs & Services → OAuth consent screen** (ou *Google Auth Platform*) : type **External**, nom `Papillote`, ton adresse en contact. Garde uniquement les accès de base (`email`, `profile`, `openid`) : aucune validation Google n'est alors nécessaire. Dans *Audience*, clique **Publish app** (passer « In production »), sinon seuls les comptes de test pourront se connecter.
3. **Credentials → Create credentials → OAuth client ID** → *Web application* :
   - *Authorized JavaScript origins* : `https://n0culus.github.io`
   - *Authorized redirect URIs* : `https://guoeawadhvimpnkqeutj.supabase.co/auth/v1/callback`
4. Copie le **Client ID** et le **Client secret**.

**c) Dans Supabase** :
1. **Authentication → Sign In / Providers → Google** : active, colle Client ID et Client secret, enregistre.
2. **Authentication → URL Configuration** :
   - *Site URL* : `https://n0culus.github.io/papillote/`
   - *Redirect URLs* : ajoute `https://n0culus.github.io/papillote/` et `http://localhost:8080/` (tests en local).
3. **Authentication → Sign In / Providers → Email** : désactive-le (on ne l'utilise pas ; ça réduit la surface d'attaque). Laisse *Anonymous sign-ins* désactivé.

**d) Tester** : sur le site, « Se connecter » → choisis ton compte Google → tu reviens sur Papillote connecté. Tes listes de cet appareil apparaissent dans « Sur cet appareil, pas encore dans ton compte » : clique **Tout rattacher**.

> L'écran Google affiche « continuer vers guoeawadhvimpnkqeutj.supabase.co » : c'est normal (un domaine personnalisé Supabase est payant).

### Partager avec un compte, voir qui a la liste

Dans la page de ta liste, section **👥 Partage** :
- **Inviter par e-mail** : saisis l'adresse du compte Google de la personne. Papillote n'envoie pas de mail : préviens-la. Dès qu'elle se connecte avec ce compte, la liste apparaît dans « Partagées avec moi ». La réponse est la même que l'adresse ait un compte ou non (impossible de tester qui est inscrit).
- **Personnes qui ont la liste dans leur compte** : leur nom Google (jamais leur adresse, jamais ce qu'elles ont réservé). Les invités qui n'utilisent que le lien, sans compte, n'y apparaissent pas.
- **Retirer** quelqu'un enlève la liste de son espace ; **Générer un nouveau lien de partage** coupe réellement l'accès : l'ancien lien meurt, les comptes encore membres reçoivent le nouveau automatiquement, les réservations sont conservées.

### Migration des listes existantes

Rien n'est supprimé : le schéma ajoute seulement des colonnes facultatives (`lists.owner_id`, `reservations.user_id`) et une table `list_members`.
- Une liste créée sans compte reste utilisable par ses liens. Une fois connecté, **Rattacher à mon compte** (sur l'accueil ou dans la page de la liste) la lie à ton compte ; il faut le lien propriétaire (le navigateur le connaît déjà) et la liste ne doit appartenir à aucun autre compte.
- Les anciens liens de partage, réservations et jetons d'annulation continuent de fonctionner.
- Un invité connecté qui ouvre un lien de partage voit la liste s'ajouter à « Partagées avec moi ».
- Par prudence, fais une sauvegarde avant : *Database → Backups*, ou un export du *Table Editor*.

### Détails des idées, QR code, suppression de compte

- **⭐ Coup de cœur** : bouton étoile sur chaque idée (ou case dans le formulaire) ; tes proches la voient mise en évidence. Champs **Taille** et **Couleur** (40 caractères max) affichés sous le titre.
- **📱 QR code** du lien de partage (page de ta liste, et dans la liste côté invités) : à scanner avec l'appareil photo, à enregistrer ou envoyer en image. Généré dans le navigateur par [qrcode-generator](js/vendor/qrcode/) hébergé dans le dépôt (intégrité npm vérifiée), aucun service externe.
- **Supprimer mon compte** (bas de l'accueil, connecté) : confirmation en écrivant SUPPRIMER. Efface le compte Google rattaché, ses listes (idées et réservations comprises), ses listes partagées, ses appareils et les invitations à son adresse ; ses réservations chez les autres restent, détachées du compte. Fonction `delete_my_account()`, testée dans `tests/security.sql`. C'est aussi ce qu'exigent le Play Store et l'App Store.

### Nouveautés et notifications

Pour les personnes connectées qui ont une liste dans « Partagées avec moi » :
- **Pastille « ✨ 3 nouvelles idées »** sur le tableau de bord, et badge **✨ Nouveau** sur chaque idée ajoutée depuis leur dernière visite. Rien à configurer.
- **🔔 Me prévenir des nouvelles idées** (bouton dans la liste) : une vraie notification sur le téléphone ou l'ordinateur. Elle est **groupée** : si tu ajoutes 8 idées d'affilée, tes proches reçoivent *une* notification « 8 nouvelles idées dans « Noël 2026 » », 15 à 20 minutes après ton dernier ajout. Le propriétaire n'en reçoit jamais, et les réservations ne déclenchent rien (pas de spoil).
- **iPhone / iPad** : les notifications web ne marchent que si Papillote est **ajoutée à l'écran d'accueil** (iOS 16.4 ou plus récent). Android, Windows, Mac et Linux : directement dans le navigateur.
- Se déconnecter arrête les notifications sur cet appareil ; « Retirer de mes listes » les arrête pour cette liste.

**Activation (une seule fois, ≈ 5 minutes)** — tout est gratuit :

```bash
cd ~/Documents/Papillote
# 1. Clés (une seule fois ! les régénérer obligerait chacun à réactiver la cloche)
umask 077
docker run --rm -v "$PWD/scripts":/s:ro denoland/deno:latest run /s/push-keys.ts > ~/papillote-push.env
grep VAPID_PUBLIC_KEY ~/papillote-push.env     # -> à mettre dans config.js (VAPID_PUBLIC_KEY)
# 2. Secrets de la fonction d'envoi, puis déploiement
supabase secrets set --env-file ~/papillote-push.env
supabase functions deploy send-notifications --no-verify-jwt
```
3. Supabase → **SQL Editor** : exécute `supabase/schema.sql`, puis (en remplaçant le secret par la valeur `PUSH_CRON_SECRET` du fichier) :
   ```sql
   select public._push_setup('https://TON_REF.supabase.co/functions/v1/send-notifications', 'PUSH_CRON_SECRET');
   ```
   Réponse attendue : « Notifications activées… ». Vérifie avec `select jobname, schedule from cron.job;` (`papillote-push` toutes les 5 minutes).
4. Pousse `config.js` sur GitHub.

Garde `~/papillote-push.env` avec ta clé de sauvegarde (gestionnaire de mots de passe) : il contient la clé privée.

**Comment ça marche** : à chaque ajout, la base note la liste. Toutes les 5 minutes, `pg_cron` regarde s'il y a des listes « calmes depuis 15 minutes » ; s'il y en a (et seulement dans ce cas), la base appelle la fonction `send-notifications` via `pg_net`, avec un secret. La fonction chiffre chaque message pour l'appareil destinataire et l'envoie au service push de son navigateur. Les abonnements expirés (appareil changé, notifications coupées) sont supprimés automatiquement.

## Entretien et pérennité

### Ce qui tourne tout seul

| Quand | Workflow / mécanisme | Ce qu'il fait |
|---|---|---|
| À chaque push | **Tests** | Installe le schéma dans un Postgres jetable (2 fois : idempotence), lance `tests/security.sql`, vérifie la syntaxe JS, l'absence d'`innerHTML`/`eval`, et l'Edge Function. |
| Chaque jour | **Surveillance quotidienne** | Garde Supabase éveillé ; vérifie que le site répond et que les fichiers en ligne sont identiques au dépôt ; revérifie en production que les tables sont fermées, les fonctions internes interdites et que seule la connexion Google est active ; réactive les tâches planifiées (GitHub les coupe après 60 jours sans commit). |
| Chaque dimanche | **Sauvegarde chiffrée** | Exporte les données, les chiffre avec ta clé publique `age`, les garde 30 jours (Actions → Artifacts). |
| Le 1er du mois | **Entretien mensuel** | Ouvre une issue (= un e-mail) avec la checklist ci-dessous et signale une nouvelle version de supabase-js. |
| Le 1er du mois | **pg_cron** (dans Supabase) | `_purge_inactive()` : supprime les listes non ouvertes depuis 24 mois, les invitations de plus de 12 mois, les appareils inactifs depuis 12 mois, le journal anti-spam. |
| Toutes les 5 min | **pg_cron** `papillote-push` | Envoie les notifications prêtes (n'appelle la fonction d'envoi que s'il y a quelque chose à envoyer). |
| Chaque mois | **Dependabot** | Propose une PR quand une action GitHub a une mise à jour ; les Tests tournent dessus. |

Tout échec déclenche un e-mail de GitHub.

### À configurer une fois

1. **Base** : exécute le dernier [supabase/schema.sql](supabase/schema.sql) puis [tests/security.sql](tests/security.sql). Vérifie la purge planifiée dans le SQL Editor : `select jobname, schedule from cron.job;` doit afficher `papillote-purge`. Si ce n'est pas le cas, active l'extension **pg_cron** (Database → Extensions) et relance le schéma.
2. **Sauvegardes** (sur ton PC) :
   ```bash
   sudo apt install age
   age-keygen -o ~/papillote-sauvegarde.key     # affiche "Public key: age1..."
   ```
   - Range `~/papillote-sauvegarde.key` en lieu sûr (gestionnaire de mots de passe + clé USB) : **sans elle, les sauvegardes sont illisibles**, et elle ne doit jamais aller sur GitHub.
   - Secret GitHub `BACKUP_AGE_RECIPIENT` = la clé publique `age1...`.
   - Secret GitHub `SUPABASE_DB_URL` = Supabase → **Connect** → **Session pooler** → l'URI, en remplaçant `[YOUR-PASSWORD]` par le mot de passe de la base (oublié ? *Project Settings → Database → Reset database password*). Le pooler est nécessaire : les serveurs GitHub n'ont pas d'IPv6.
   - Actions → **Sauvegarde chiffrée** → *Run workflow* : doit finir en vert avec un artefact.
   - Ce secret donne un accès complet à la base : il n'est utilisé que par ce workflow, jamais sur les Pull Requests.
3. **GitHub → Settings → Advanced Security** : *Private vulnerability reporting* → **Enable** ; *Dependabot alerts* et *Malware alerts* → On ; *Dependabot security updates* → On ; *CodeQL analysis* → **Set up → Default** ; *Secret Protection* activée avec *Push protection* → On. Laisse *AI Scan* désactivé (consomme des crédits payants).
4. **Double authentification (2FA)** sur GitHub, Google et Supabase, avec les codes de secours rangés : celui qui prend ton compte GitHub prend ton site.
5. **Notifications** : GitHub → Settings → Notifications → *Actions* : « Only notify for failed workflows », par e-mail.

### De temps en temps

| Fréquence | À faire |
|---|---|
| Chaque mois (l'issue te le rappelle) | Vérifier que tout est vert ; se connecter une fois au site avec Google (Google peut désactiver un client OAuth inutilisé longtemps) ; Supabase **Advisors** et **Usage** ; GitHub **Security** ; fusionner les PR Dependabot si les Tests sont verts. |
| Quand une nouvelle supabase-js sort | Lire les notes de version ; mettre à jour si correctif de sécurité (procédure : [js/vendor/supabase/README.md](js/vendor/supabase/README.md)). |
| Une fois par an, avant Noël | Tester une restauration ; parcours complet avec un 2ᵉ compte ; changer le mot de passe de la base (et le secret `SUPABASE_DB_URL`). |

### Restaurer une sauvegarde

```bash
# 1. Télécharger l'artefact (Actions → Sauvegarde chiffrée → Artifacts), puis :
unzip sauvegarde-*.zip
age -d -i ~/papillote-sauvegarde.key papillote-AAAA-MM-JJ.sql.gz.age | gunzip > restauration.sql
# 2. Dans le projet Supabase cible : exécuter supabase/schema.sql, puis
psql "URI_SESSION_POOLER" -c "set session_replication_role = replica" -f restauration.sql
```
Pour un simple test, sans toucher à la production : `docker run --rm -d --name pg -e POSTGRES_PASSWORD=pw -p 54329:5432 postgres:17`, puis appliquer `tests/local-postgres-shim.sql`, `supabase/schema.sql` et `restauration.sql` sur `postgresql://postgres:pw@localhost:54329/postgres`.

> Limite : la restauration des **comptes** dans un *nouveau* projet Supabase est « au mieux » (les identités Google sont sauvegardées, mais le comportement à la reconnexion n'est pas garanti). Les listes, elles, restent toujours récupérables par leur lien propriétaire, puis « Rattacher à mon compte ».

### Ce qui pourrait faire disparaître le projet, et la parade

| Risque | Parade |
|---|---|
| Supabase met le projet en pause (7 jours sans activité), puis peut le supprimer | Surveillance quotidienne + e-mail en cas d'échec |
| GitHub coupe les tâches planifiées après 60 jours sans commit | Réactivation automatique chaque jour |
| Client OAuth Google inactif désactivé | Connexion mensuelle (checklist) |
| Quotas gratuits atteints (500 Mo, 1000 listes...) | Purge des listes inactives, limites anti-spam, suivi *Usage* |
| Les offres gratuites changent | Lire les e-mails de Supabase/GitHub ; les sauvegardes permettent de migrer |
| Perte ou piratage d'un compte (GitHub, Google, Supabase) | 2FA + codes de secours |
| Action GitHub obsolète (fin de Node 20...) | Dependabot |

---

## Installer Papillote sur smartphone

Papillote est une **PWA** : elle s'installe depuis le navigateur, gratuitement, sans store.

Le site le propose tout seul : un bouton **📲 Installer** dans l'en-tête et une carte « Papillote sur ton écran d'accueil » (sur l'accueil et dans les listes partagées, masquable 30 jours avec « Plus tard »). Quand le navigateur le permet (Chrome, Edge, Samsung Internet), le bouton ouvre directement sa fenêtre d'installation ; sinon (iPhone, Firefox), il affiche le mode d'emploi pas à pas. Rien ne s'affiche une fois l'appli installée.

- **Android (Chrome)** : ouvre le site → menu ⋮ → **Installer l'application** (ou « Ajouter à l'écran d'accueil »).
- **iPhone / iPad (Safari)** : ouvre le site → bouton Partager ⬆️ → **Sur l'écran d'accueil**.

À savoir :
- **Sur iPhone, l'appli installée a son propre stockage**, séparé de Safari. Une liste créée dans Safari n'apparaît pas dans l'appli installée : ouvre ton **lien propriétaire** depuis l'appli (ou crée la liste directement dedans). Pense donc à sauvegarder ce lien.
- Hors connexion, seule l'interface s'affiche : les listes et réservations nécessitent internet. Aucune donnée n'est mise en cache par le service worker ([sw.js](sw.js)).
- Après une mise à jour du site, ferme et rouvre l'appli pour récupérer la nouvelle version.
- Une vraie application des stores (APK / App Store) serait possible plus tard en enveloppant ce site (Capacitor), mais elle demande des outils et, pour iOS, un compte développeur payant : la PWA est le choix gratuit.

## Comment fonctionne la sécurité

**Deux secrets par liste, et des comptes facultatifs.** À la création, la base génère (avec `gen_random_bytes`, 32 octets = 256 bits, encodés url-safe) :

| Secret | Qui l'a | Ce qu'il permet |
|---|---|---|
| `owner_secret` (🔑 lien propriétaire) | toi seul | modifier la liste |
| `share_secret` (🎁 lien de partage) | tes proches | voir la liste, réserver, annuler *sa* réservation |

Les liens utilisent la partie `#…` de l'URL : elle n'est **jamais envoyée au serveur** ni dans le `Referer`. En plus : `<meta name="referrer" content="no-referrer">`, `robots noindex`, et une Content-Security-Policy.

**Comptes.** La connexion passe par Google (Supabase Auth, flux PKCE) : pas de mot de passe stocké chez nous, pas de mail à envoyer. Le compte sert à **ranger** les listes (`my_lists`) ; l'accès à une liste reste protégé par ses secrets. Ce que le compte ajoute :
- le propriétaire connecté reçoit l'erreur `own_list` de la base s'il ouvre son lien de partage, s'il tente de réserver ou de rejoindre sa propre liste : **le garde-fou anti-spoil est vérifié côté serveur**, plus seulement par le navigateur ;
- une réservation faite connecté est liée au compte et ne peut être annulée que par lui (ou par le jeton, pour les réservations sans compte) ;
- `claim_list` exige le `owner_secret` et refuse une liste déjà rattachée à un autre compte ;
- les fonctions de compte ne sont exécutables que par le rôle `authenticated`.
La session est conservée dans le `localStorage` du navigateur (fonctionnement standard de supabase-js) : la protection contre le XSS (aucun `innerHTML`, CSP) la protège.

**Aucun accès direct à la base.** La RLS est activée sur `lists`, `items`, `reservations` **sans aucune policy**, et les droits `SELECT/INSERT/…` sont révoqués à `anon` et `authenticated`. La clé `anon` publique ne permet donc de rien lire ni écrire directement.

**Tout passe par des fonctions SQL `SECURITY DEFINER`** (`owner_*`, `shared_*`, `create_list`) :
- elles reçoivent le secret en paramètre et le vérifient ;
- `search_path` est fixé à vide (tout est qualifié `public.`), ce qui bloque les détournements de schéma ;
- les entrées sont validées (longueurs max, prix, URL `http(s)` uniquement) ;
- `EXECUTE` est révoqué à tout le monde puis accordé uniquement aux fonctions publiques. Les fonctions internes (`_txt`, `_url`, `_list_id_by_*`…) ne sont pas appelables depuis l'API.

**Le propriétaire ne voit rien.** `owner_get_list` ne renvoie que la liste et les articles : pas de nom, pas de montant, pas même un booléen « réservé ». Les erreurs ne divulguent rien non plus (changer le type d'un article ne produit aucune erreur, que des réservations existent ou non). Et si tu ouvres par erreur ton propre lien de partage, Papillote le détecte (ton navigateur connaît tes listes), affiche **« Attention, c'est ta liste : la surprise serait gâchée »** et ne télécharge même pas les réservations.

**Réservations concurrentes.** `shared_reserve` verrouille la ligne de l'article (`SELECT … FOR UPDATE`) : deux personnes qui cliquent en même temps sont départagées, la seconde reçoit « quelqu'un vient de le prendre ». Un **index unique partiel** (`reservations_one_exclusive_per_item`) garantit en plus, au niveau base, qu'un article `single` n'a qu'une réservation. Annuler exige le **jeton d'annulation** (secret, gardé dans le navigateur de l'invité, jamais renvoyé par `shared_get_list`).

**Temps réel sans fuite.** Pas de `postgres_changes` (il exposerait des données). Papillote utilise **Realtime Broadcast** sur un canal dont le nom est `SHA-256(share_secret)` : le message est **vide**, c'est juste un signal « refresh », et chaque client re-télécharge via les RPC. Secours : rafraîchissement toutes les 30 s et au retour sur l'onglet. Le propriétaire n'écoute jamais ce canal (il l'alimente seulement, pour que les invités voient ses modifications).

**Edge Function `fetch-product-info`** : refuse tout sauf `http(s)` sur les ports 80/443, sans identifiants dans l'URL ; refuse `localhost`, les noms internes et les IP privées/loopback/link-local/CGNAT/multicast (IPv4 et IPv6, y compris `::ffff:127.0.0.1`, NAT64, 6to4) ; résout le DNS et vérifie **chaque IP à chaque redirection** (redirections suivies à la main, 3 max) ; timeout de 6 s ; 600 Ko max ; HTML uniquement ; 20 requêtes/minute/IP.

**Notifications push.**
- La fonction `send-notifications` n'a **aucun accès à la base** (pas de clé `service_role`) : elle reçoit les messages préparés par la base et les envoie.
- Elle exige un secret partagé (comparé en temps constant).
- Elle n'envoie **qu'aux services push des navigateurs** (Google, Mozilla, Apple, Microsoft) : la base comme la fonction refusent toute autre adresse, donc pas de SSRF possible. Testé dans `tests/security.sql`.
- Chaque message est **chiffré de bout en bout** pour l'appareil (RFC 8291 ; implémentation testée contre le vecteur officiel de la RFC) : les services push ne peuvent pas le lire.
- Il ne contient que le nom de la liste, le nombre d'idées et le lien de partage, que le destinataire connaît déjà.
- Les abonnements ne sont ni lisibles ni modifiables via l'API (table fermée). Un compte ne peut abonner que ses appareils, et seulement aux listes dont il est membre (10 appareils max).

**XSS.** Aucun `innerHTML` dans le code : tout contenu utilisateur est inséré comme nœud texte. Les `href`/`src` sont filtrés (`http`/`https` seulement) et les liens externes portent `rel="noopener noreferrer nofollow"`.

### Limites honnêtes (à connaître)

- **Le « pas de spoil » protège contre l'accident, pas contre la triche.** Connecté, la base refuse au propriétaire l'accès aux réservations. Mais il connaît forcément son lien de partage : en l'ouvrant déconnecté (ou dans une fenêtre privée), il pourrait voir les réservations. Papillote protège contre l'accident et la curiosité, pas contre un propriétaire qui veut absolument tricher. Si quelqu'un d'autre que toi obtient ton lien de partage, il voit aussi les réservations : envoie-le seulement aux bonnes personnes.
- **Qui a le lien de partage peut réserver sous n'importe quel prénom** (pas de compte = pas de vérification d'identité). Chacun ne peut annuler que ses propres réservations.
- **Anti-spam** : comme l'URL et la clé publique sont visibles, n'importe qui peut appeler la création de listes. La base limite donc : 40 créations/heure au total, 5/heure par visiteur (selon son IP hachée, si Supabase la fournit) et 1000 listes au maximum. Par liste : 100 articles, 100 réservations par article, 300 au total. Conséquence : un attaquant motivé peut t'empêcher de créer une liste pendant une heure, mais ne peut ni toucher aux listes existantes ni saturer le quota gratuit. Les valeurs (`c_per_client_hour`, `c_global_hour`, `c_global_total`) se changent dans `create_list` de [supabase/schema.sql](supabase/schema.sql) ; relance le script après modification.
- **Perdre le lien propriétaire = perdre l'édition.** Pas de « mot de passe oublié » possible. Utilise « Copier » ou « Enregistrer en fichier » dans la page de ta liste.
- La limite de débit de l'Edge Function est en mémoire (par instance) : c'est un garde-fou simple, pas un pare-feu.
- `supabase-js` (2.45.4) est **hébergé dans le dépôt** ([js/vendor/supabase](js/vendor/supabase/)), avec une intégrité vérifiée contre le registre npm : aucun script tiers ne s'exécute sur le site (CSP `script-src 'self'`).

## Choix faits pour toi

- **Routes** : `#/` accueil · `#/o/<secret>` propriétaire · `#/s/<secret>` invité.
- **Occasions** : Noël (rouge/vert/or + flocons), Anniversaire (couleurs vives + confettis), Autre (palette neutre). Les décors respectent « réduire les animations ».
- **Cagnotte** : le prix de l'article est l'objectif ; le montant d'une participation est obligatoire ; on peut dépasser l'objectif.
- **Réordonner** : glisser-déposer à la souris, plus des boutons ↑ ↓ (clavier, lecteur d'écran et tactile).
- **Monnaie** : euro.
- **Aperçu de lien** : il ne remplace jamais ce que tu as déjà tapé ; en cas d'échec, simple message discret.
- **`config.js` commité** : valeurs publiques, nécessaires à GitHub Pages. Seuls `index.html`, `config.js`, `css/`, `js/` et `assets/` sont publiés (pas `supabase/` ni `tests/`).
- **Annuler une réservation** : connecté, depuis n'importe quel appareil ; sans compte, uniquement depuis le navigateur où l'on a réservé (le jeton y est stocké).
- **Comptes** : Google uniquement (gratuit, aucun mail à envoyer). Les invités sans compte gardent le lien de partage (256 bits, impossible à deviner). Les listes restent accessibles par lien même pour les comptes : c'est ce qui permet d'inviter sans gérer d'adresses mail.

## Dépannage

| Symptôme | Piste |
|---|---|
| Pas de bouton 🔔 dans une liste partagée | Il faut être connecté et avoir la liste dans « Partagées avec moi » ; et `VAPID_PUBLIC_KEY` doit être rempli dans `config.js`. |
| « Sur iPhone et iPad, ajoute d'abord Papillote à l'écran d'accueil » | Limite d'Apple : Partager → « Sur l'écran d'accueil », puis ouvrir Papillote depuis l'icône et réactiver la cloche. |
| La cloche est activée mais aucune notification | Attendre 20 min après le dernier ajout. Puis Supabase → SQL : `select * from cron.job_run_details where command like '%_push_tick%' order by start_time desc limit 5;` et *Edge Functions → send-notifications → Logs* (« N envoyées / expirées / en échec »). `403` = secret différent entre `_push_setup` et `PUSH_CRON_SECRET` ; `not_configured` = secrets VAPID manquants. |
| « Se connecter » renvoie une erreur `provider is not enabled` | Le fournisseur Google n'est pas activé dans Supabase (étape 10c). |
| Après Google : `redirect_uri_mismatch` | L'URI de redirection dans Google Cloud doit être exactement `https://<ref>.supabase.co/auth/v1/callback`. |
| Retour sur le site mais pas connecté / arrive sur une autre adresse | Ajoute l'adresse exacte du site (avec `/papillote/` à la fin) dans *Redirect URLs* (étape 10c). |
| « Accès bloqué : cette appli n'a pas été validée » | Publie l'écran de consentement (« In production ») dans Google Cloud (étape 10b). |
| `Could not find the function public.my_lists` | Le nouveau `schema.sql` n'a pas été exécuté (étape 10a). |
| Écran « Papillote n'est pas encore configuré » | `config.js` absent ou non rempli : voir [étape 5](#5-remplir-configjs). |
| `Could not find the function public.create_list` / erreur 404 sur `/rpc/` | `schema.sql` n'a pas été exécuté (ou a échoué). Relance-le entièrement. Si besoin : SQL Editor → `notify pgrst, 'reload schema';`. |
| « Lien introuvable » sur un lien valide | Lien tronqué à la copie (il doit faire plus de 40 caractères après `#/o/` ou `#/s/`), ou liste supprimée. |
| Pas de point vert « En direct » | Vérifie *Allow public access* dans les réglages Realtime (étape 2). L'appli reste utilisable : elle se rafraîchit toutes les 30 s et au retour sur l'onglet. Un bloqueur de pubs agressif peut aussi couper les WebSockets. |
| Les autres ne voient mes modifications qu'après 30 s | Même cause : le signal temps réel n'arrive pas (surtout si tu utilises une clé `sb_publishable_…` : essaie la clé `anon` classique `eyJ…`). |
| Le préremplissage d'un lien ne marche pas | Fonction non déployée (étape 4) ou site qui bloque les robots/utilise du JavaScript pour afficher le produit. Remplis à la main, c'est prévu. Logs : Supabase → Edge Functions → fetch-product-info → Logs. |
| Le site GitHub Pages affiche une page blanche | Ouvre la console du navigateur (F12). Vérifie que `config.js` est bien commité (`git ls-files config.js`) et que Pages est en mode *GitHub Actions*. |
| Le workflow Pages échoue sur « config.js est absent » | `cp config.example.js config.js`, remplis, `git add config.js && git commit && git push`. |
| Le keepalive échoue (HTTP 401/404) | Secrets mal copiés, ou `schema.sql` non exécuté (la fonction `ping` n'existe pas encore). |
| Projet Supabase « Paused » | Clique *Restore project* dans le tableau de bord, puis vérifie le keepalive. |
| Écran bloqué après avoir copié `config.js` | Le navigateur a mis l'ancien en cache : recharge avec Ctrl+Maj+R. |
| Content-Security-Policy dans la console | Si tu utilises un domaine Supabase personnalisé, ajoute-le dans `connect-src` de la balise CSP de `index.html`. |

---

Licence MIT — voir [LICENSE](LICENSE).
