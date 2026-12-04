-- =============================================================================
-- Papillote — schéma Supabase (Postgres)
-- À exécuter dans Supabase > SQL Editor > New query > Run.
-- Idempotent : tu peux le relancer sans danger (create ... if not exists /
-- create or replace).
--
-- MODÈLE DE SÉCURITÉ
--  * RLS activée sur toutes les tables, AUCUNE policy => anon/authenticated
--    ne peuvent rien lire ni écrire directement.
--  * Les droits sur les tables sont aussi révoqués (double verrou).
--  * Tout passe par des fonctions SECURITY DEFINER (RPC) qui reçoivent un
--    secret (owner_secret ou share_secret) en paramètre.
--  * Chaque fonction fixe search_path = '' (tout est qualifié) et valide ses
--    entrées. EXECUTE est révoqué à PUBLIC puis accordé explicitement.
--  * owner_get_list ne renvoie JAMAIS aucune information de réservation.
-- =============================================================================

create extension if not exists pgcrypto with schema extensions;

-- -----------------------------------------------------------------------------
-- 1. Fonctions utilitaires internes (non appelables depuis l'API)
-- -----------------------------------------------------------------------------

-- Secret aléatoire url-safe : 32 octets => 43 caractères (256 bits d'entropie).
create or replace function public._gen_secret()
returns text
language sql
volatile
set search_path = ''
as $$
  select translate(
    rtrim(encode(extensions.gen_random_bytes(32), 'base64'), '='),
    '+/', '-_'
  );
$$;

-- Nettoie et valide un texte : supprime les caractères de contrôle, trim,
-- impose une longueur maximale. Lève 'invalid_input' si invalide.
create or replace function public._txt(
  p text,
  p_max int,
  p_required boolean default false,
  p_multiline boolean default false
)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v text := p;
begin
  if v is null then
    if p_required then raise exception 'invalid_input'; end if;
    return null;
  end if;

  if p_multiline then
    -- on garde tabulation et retours à la ligne
    v := regexp_replace(v, '[\x01-\x08\x0b\x0c\x0e-\x1f\x7f]', '', 'g');
  else
    v := regexp_replace(v, '[\x01-\x1f\x7f]+', ' ', 'g');
  end if;
  v := btrim(v);

  if v = '' then
    if p_required then raise exception 'invalid_input'; end if;
    return null;
  end if;
  if char_length(v) > p_max then
    raise exception 'invalid_input';
  end if;
  return v;
end;
$$;

-- Valide une URL : http(s) uniquement, sans espace ni caractère dangereux.
create or replace function public._url(p text, p_max int default 2000)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v text := public._txt(p, p_max, false);
begin
  if v is null then
    return null;
  end if;
  if v !~* '^https?://[^/\s<>"''\\]+([/?#][^\s<>"''\\]*)?$' then
    raise exception 'invalid_input';
  end if;
  return v;
end;
$$;

-- Empreinte (hachée) du visiteur, déduite des en-têtes ajoutés par Supabase.
-- cf-connecting-ip est posé par Cloudflare (non falsifiable par le client).
-- Renvoie null si l'IP est inconnue : la limite par visiteur est alors ignorée
-- (les plafonds globaux, eux, s'appliquent toujours).
create or replace function public._client_key()
returns text
language sql
stable
set search_path = ''
as $$
  -- utilisateur connecté : on limite par compte, sinon par IP hachée
  select 'u:' || auth.uid()::text where auth.uid() is not null
  union all
  select md5(h) from (
    select nullif(btrim(coalesce(
      nullif(current_setting('request.headers', true), '')::json ->> 'cf-connecting-ip',
      nullif(current_setting('request.headers', true), '')::json ->> 'x-real-ip'
    )), '') as h
  ) t
  where h is not null and auth.uid() is null;
$$;

-- -----------------------------------------------------------------------------
-- 2. Tables
-- -----------------------------------------------------------------------------

create table if not exists public.lists (
  id           uuid primary key default gen_random_uuid(),
  title        text not null check (char_length(title) between 1 and 120),
  occasion     text not null default 'autre'
                 check (occasion in ('noel', 'anniversaire', 'autre')),
  owner_secret text not null unique default public._gen_secret()
                 check (char_length(owner_secret) >= 32),
  share_secret text not null unique default public._gen_secret()
                 check (char_length(share_secret) >= 32),
  created_at   timestamptz not null default now(),
  check (owner_secret <> share_secret)
);

create table if not exists public.items (
  id         uuid primary key default gen_random_uuid(),
  list_id    uuid not null references public.lists (id) on delete cascade,
  title      text not null check (char_length(title) between 1 and 200),
  url        text check (url is null or char_length(url) <= 2000),
  price      numeric(10, 2) check (price is null or (price >= 0 and price <= 1000000)),
  note       text check (note is null or char_length(note) <= 1000),
  image_url  text check (image_url is null or char_length(image_url) <= 2000),
  kind       text not null default 'single' check (kind in ('single', 'group')),
  position   int not null default 0,
  created_at timestamptz not null default now()
);
create index if not exists items_list_position_idx on public.items (list_id, position);

create table if not exists public.reservations (
  id           uuid primary key default gen_random_uuid(),
  item_id      uuid not null references public.items (id) on delete cascade,
  taker_name   text not null check (char_length(taker_name) between 1 and 40),
  amount       numeric(10, 2) check (amount is null or (amount > 0 and amount <= 1000000)),
  -- jeton secret gardé par l'invité (dans son navigateur) pour annuler
  cancel_token text not null default public._gen_secret(),
  -- vrai pour la réservation d'un article 'single' : l'index unique ci-dessous
  -- garantit au niveau base qu'il ne peut y en avoir qu'une par article.
  is_exclusive boolean not null default false,
  created_at   timestamptz not null default now()
);
create index if not exists reservations_item_idx on public.reservations (item_id);
create unique index if not exists reservations_one_exclusive_per_item
  on public.reservations (item_id) where is_exclusive;

-- Journal des créations de listes, pour la limitation de débit (voir create_list).
-- On ne garde qu'un hachage de l'adresse IP, jamais l'IP elle-même.
create table if not exists public.rate_events (
  id         bigint generated always as identity primary key,
  kind       text not null,
  key        text not null,
  created_at timestamptz not null default now()
);
create index if not exists rate_events_lookup_idx on public.rate_events (kind, key, created_at);

-- ---- Comptes (Supabase Auth) : ajouts non destructifs -----------------------
-- Les listes créées avant les comptes ont owner_id = null : elles continuent de
-- fonctionner par lien et peuvent être rattachées à un compte (claim_list).
alter table public.lists
  add column if not exists owner_id uuid references auth.users (id) on delete set null;

-- Dernière ouverture de la liste (propriétaire ou invité), mise à jour au plus une
-- fois par jour. Sert à purger les listes abandonnées (voir _purge_inactive).
alter table public.lists
  add column if not exists last_seen_at timestamptz not null default now();
create index if not exists lists_owner_idx on public.lists (owner_id);

-- Réservation faite par un utilisateur connecté : il peut l'annuler depuis
-- n'importe quel appareil, sans jeton.
alter table public.reservations
  add column if not exists user_id uuid references auth.users (id) on delete set null;

-- "Listes partagées avec moi" : un utilisateur connecté qui ouvre un lien de
-- partage est ajouté ici. Ce n'est PAS un droit d'accès : l'accès reste le
-- share_secret, que la base renvoie au membre pour qu'il n'ait plus à le garder.
create table if not exists public.list_members (
  list_id    uuid not null references public.lists (id) on delete cascade,
  user_id    uuid not null references auth.users (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (list_id, user_id)
);
create index if not exists list_members_user_idx on public.list_members (user_id);

-- Invitations par adresse e-mail (sans envoi de mail). Converties en list_members
-- quand un compte avec cette adresse (vérifiée par Google) ouvre son tableau de bord.
create table if not exists public.list_invites (
  list_id    uuid not null references public.lists (id) on delete cascade,
  email      text not null check (char_length(email) between 3 and 254 and email = lower(email)),
  created_at timestamptz not null default now(),
  primary key (list_id, email)
);
create index if not exists list_invites_email_idx on public.list_invites (email);

-- ---- Détails des idées : coup de cœur, taille, couleur -------------------------
alter table public.items add column if not exists favorite boolean not null default false;
alter table public.items add column if not exists size  text check (size is null or char_length(size) <= 40);
alter table public.items add column if not exists color text check (color is null or char_length(color) <= 40);

-- ---- Nouveautés et notifications push ----------------------------------------
-- Dernière visite d'un membre (pastille « nouvelles idées », badges « Nouveau »)
-- et son choix d'être prévenu des ajouts sur cette liste.
alter table public.list_members
  add column if not exists last_seen_at timestamptz not null default now();
alter table public.list_members
  add column if not exists notify boolean not null default false;

-- Ajouts du propriétaire en attente de notification. On attend 15 minutes sans
-- nouvel ajout avant d'envoyer UNE notification groupée (voir _push_collect).
alter table public.lists add column if not exists notify_since timestamptz;
alter table public.lists add column if not exists notify_last  timestamptz;
create index if not exists lists_notify_idx on public.lists (notify_last) where notify_since is not null;

-- Abonnement Web Push d'un appareil (un compte peut en avoir plusieurs).
-- endpoint : adresse fournie par le service push du navigateur (Google, Mozilla,
-- Apple, Microsoft) ; p256dh/auth : clés publiques de chiffrement de l'appareil.
create table if not exists public.push_subscriptions (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references auth.users (id) on delete cascade,
  endpoint   text not null unique check (char_length(endpoint) between 20 and 1000),
  p256dh     text not null check (char_length(p256dh) between 86 and 88),
  auth       text not null check (char_length(auth) between 22 and 24),
  created_at timestamptz not null default now(),
  seen_at    timestamptz not null default now()
);
create index if not exists push_subscriptions_user_idx on public.push_subscriptions (user_id);

-- Réglages internes, jamais exposés : adresse de la fonction d'envoi, secret partagé.
create table if not exists public.app_settings (
  key   text primary key,
  value text not null
);

-- Envois en cours (identifiants pg_net), pour lire leurs réponses au passage suivant
-- et supprimer les abonnements expirés.
create table if not exists public.push_requests (
  id         bigint primary key,
  created_at timestamptz not null default now()
);

-- -----------------------------------------------------------------------------
-- 3. Row Level Security : activée, sans AUCUNE policy + droits révoqués
-- -----------------------------------------------------------------------------

alter table public.lists        enable row level security;
alter table public.items        enable row level security;
alter table public.reservations enable row level security;
alter table public.rate_events  enable row level security;
alter table public.list_members enable row level security;
alter table public.list_invites enable row level security;
alter table public.push_subscriptions enable row level security;
alter table public.app_settings       enable row level security;
alter table public.push_requests      enable row level security;

revoke all on table public.push_subscriptions from public, anon, authenticated;
revoke all on table public.app_settings       from public, anon, authenticated;
revoke all on table public.push_requests      from public, anon, authenticated;
revoke all on table public.lists        from public, anon, authenticated;
revoke all on table public.items        from public, anon, authenticated;
revoke all on table public.reservations from public, anon, authenticated;
revoke all on table public.rate_events  from public, anon, authenticated;
revoke all on table public.list_members from public, anon, authenticated;
revoke all on table public.list_invites from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 4. Résolution des secrets (internes)
-- -----------------------------------------------------------------------------

create or replace function public._list_id_by_owner(p_secret text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v uuid;
begin
  if p_secret is null or char_length(p_secret) < 32 or char_length(p_secret) > 128 then
    raise exception 'not_found';
  end if;
  select id into v from public.lists where owner_secret = p_secret;
  if v is null then
    raise exception 'not_found';
  end if;
  return v;
end;
$$;

create or replace function public._list_id_by_share(p_secret text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v uuid;
begin
  if p_secret is null or char_length(p_secret) < 32 or char_length(p_secret) > 128 then
    raise exception 'not_found';
  end if;
  select id into v from public.lists where share_secret = p_secret;
  if v is null then
    raise exception 'not_found';
  end if;
  return v;
end;
$$;

-- Vrai si l'utilisateur connecté est le propriétaire de la liste.
create or replace function public._is_list_owner(p_list_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select auth.uid() is not null
     and exists (select 1 from public.lists where id = p_list_id and owner_id = auth.uid());
$$;

-- Note l'activité d'une liste (au plus une écriture par jour).
create or replace function public._touch_list(p_list_id uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  update public.lists set last_seen_at = now()
   where id = p_list_id and last_seen_at < now() - interval '1 day';
$$;

-- Entretien automatique (lancé chaque mois par pg_cron, voir fin du fichier) :
--  * listes non ouvertes depuis 24 mois (avec articles et réservations) ;
--  * invitations jamais acceptées depuis 12 mois ;
--  * journal anti-spam de plus d'un jour.
create or replace function public._purge_inactive()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_lists int;
  v_invites int;
begin
  delete from public.lists where last_seen_at < now() - interval '24 months';
  get diagnostics v_lists = row_count;
  delete from public.list_invites where created_at < now() - interval '12 months';
  get diagnostics v_invites = row_count;
  delete from public.rate_events where created_at < now() - interval '1 day';
  -- appareils qui n'ont pas ouvert Papillote depuis 12 mois : plus de notifications
  delete from public.push_subscriptions where seen_at < now() - interval '12 months';
  delete from public.push_requests where created_at < now() - interval '1 day';
  return jsonb_build_object('lists', v_lists, 'invites', v_invites);
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. RPC publiques
-- -----------------------------------------------------------------------------

-- Petit ping pour le workflow "keepalive" (évite la mise en pause du projet).
create or replace function public.ping()
returns text
language sql
security definer
set search_path = ''
as $$
  select 'pong'::text;
$$;

-- Crée une liste et renvoie les deux secrets (seule fois où ils sont générés).
create or replace function public.create_list(p_title text, p_occasion text default 'autre')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.lists;
  v_occasion text := coalesce(p_occasion, 'autre');
  v_title text := public._txt(p_title, 120, true);
  v_client text := public._client_key();
  -- Limites : modifie ces valeurs si besoin.
  c_per_client_hour constant int := 5;     -- créations / heure / visiteur (si IP connue)
  c_global_hour     constant int := 40;    -- créations / heure, tous visiteurs
  c_global_total    constant int := 1000;  -- nombre total de listes
begin
  if v_occasion not in ('noel', 'anniversaire', 'autre') then
    raise exception 'invalid_input';
  end if;

  -- Sérialise les créations pour que les compteurs ci-dessous soient exacts.
  perform pg_advisory_xact_lock(hashtext('papillote.create_list'));

  delete from public.rate_events where created_at < now() - interval '1 day';

  if (select count(*) from public.lists) >= c_global_total then
    raise exception 'service_full';
  end if;
  if (select count(*) from public.rate_events
       where kind = 'create_list' and created_at > now() - interval '1 hour') >= c_global_hour then
    raise exception 'rate_limited';
  end if;
  if v_client is not null and (select count(*) from public.rate_events
       where kind = 'create_list' and key = v_client
         and created_at > now() - interval '1 hour') >= c_per_client_hour then
    raise exception 'rate_limited';
  end if;

  insert into public.rate_events (kind, key) values ('create_list', coalesce(v_client, '-'));

  -- connecté : la liste appartient directement au compte (null sinon)
  insert into public.lists (title, occasion, owner_id)
  values (v_title, v_occasion, auth.uid())
  returning * into v;

  return jsonb_build_object(
    'id', v.id,
    'title', v.title,
    'occasion', v.occasion,
    'owner_secret', v.owner_secret,
    'share_secret', v.share_secret,
    'created_at', v.created_at
  );
end;
$$;

-- ---- Côté propriétaire : AUCUNE donnée de réservation, pas même un booléen --

create or replace function public.owner_get_list(p_owner_secret text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := public._list_id_by_owner(p_owner_secret);
begin
  perform public._touch_list(v_id);
  return (
    select jsonb_build_object(
      'id', l.id,
      'title', l.title,
      'occasion', l.occasion,
      'share_secret', l.share_secret,
      'created_at', l.created_at,
      -- rattachement à un compte (sert à proposer "Rattacher à mon compte")
      'claimed', l.owner_id is not null,
      'owned_by_me', l.owner_id is not null and l.owner_id = auth.uid(),
      'items', coalesce((
        select jsonb_agg(
          jsonb_build_object(
            'id', i.id,
            'title', i.title,
            'url', i.url,
            'price', i.price,
            'note', i.note,
            'image_url', i.image_url,
            'kind', i.kind,
            'position', i.position,
            'favorite', i.favorite,
            'size', i.size,
            'color', i.color
          )
          order by i.position, i.created_at
        )
        from public.items i
        where i.list_id = l.id
      ), '[]'::jsonb)
    )
    from public.lists l
    where l.id = v_id
  );
end;
$$;

create or replace function public.owner_update_list(
  p_owner_secret text,
  p_title text,
  p_occasion text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := public._list_id_by_owner(p_owner_secret);
begin
  if p_occasion is null or p_occasion not in ('noel', 'anniversaire', 'autre') then
    raise exception 'invalid_input';
  end if;
  update public.lists
     set title = public._txt(p_title, 120, true),
         occasion = p_occasion
   where id = v_id;
end;
$$;

create or replace function public.owner_delete_list(p_owner_secret text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := public._list_id_by_owner(p_owner_secret);
begin
  delete from public.lists where id = v_id; -- cascade : articles + réservations
end;
$$;

-- Crée (p_item_id null) ou modifie un article.
-- Ancienne signature (avant coup de cœur / taille / couleur) : remplacée ci-dessous.
drop function if exists public.owner_upsert_item(text, text, uuid, text, numeric, text, text, text);

create or replace function public.owner_upsert_item(
  p_owner_secret text,
  p_title text,
  p_item_id uuid default null,
  p_url text default null,
  p_price numeric default null,
  p_note text default null,
  p_image_url text default null,
  p_kind text default 'single',
  p_favorite boolean default null,  -- null = inchangé (modification) / non (ajout)
  p_size text default null,
  p_color text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_list uuid := public._list_id_by_owner(p_owner_secret);
  v_title text := public._txt(p_title, 200, true);
  v_url text := public._url(p_url);
  v_image text := public._url(p_image_url);
  v_note text := public._txt(p_note, 1000, false, true);
  v_size text := public._txt(p_size, 40, false);
  v_color text := public._txt(p_color, 40, false);
  v_price numeric(10, 2);
  v_item public.items;
begin
  if p_kind is null or p_kind not in ('single', 'group') then
    raise exception 'invalid_input';
  end if;
  if p_price is not null then
    if p_price < 0 or p_price > 1000000 then
      raise exception 'invalid_input';
    end if;
    v_price := round(p_price, 2);
  end if;
  -- une cagnotte a besoin d'un montant cible
  if p_kind = 'group' and (v_price is null or v_price <= 0) then
    raise exception 'invalid_input';
  end if;

  if p_item_id is null then
    -- verrou sur la liste pour que la limite de 100 articles tienne en concurrence
    perform 1 from public.lists where id = v_list for update;
    if (select count(*) from public.items where list_id = v_list) >= 100 then
      raise exception 'limit_reached';
    end if;

    insert into public.items (list_id, title, url, price, note, image_url, kind, position, favorite, size, color)
    values (
      v_list, v_title, v_url, v_price, v_note, v_image, p_kind,
      coalesce((select max(position) from public.items where list_id = v_list), 0) + 1,
      coalesce(p_favorite, false), v_size, v_color
    )
    returning * into v_item;
    -- nouvelle idée : notification groupée aux membres abonnés (voir _push_collect)
    update public.lists
       set notify_since = coalesce(notify_since, now()), notify_last = now()
     where id = v_list;
  else
    update public.items
       set title = v_title, url = v_url, price = v_price, note = v_note,
           image_url = v_image, kind = p_kind,
           favorite = coalesce(p_favorite, favorite), size = v_size, color = v_color
     where id = p_item_id and list_id = v_list
    returning * into v_item;
    if not found then
      raise exception 'not_found';
    end if;

    -- Si le type change, on remet à jour l'exclusivité des réservations
    -- existantes (sans rien révéler au propriétaire, aucune erreur possible :
    -- au plus une ligne exclusive par article).
    update public.reservations r
       set is_exclusive = (
         p_kind = 'single'
         and r.id = (
           select r2.id from public.reservations r2
            where r2.item_id = r.item_id
            order by r2.created_at, r2.id
            limit 1
         )
       )
     where r.item_id = v_item.id;
  end if;

  return jsonb_build_object(
    'id', v_item.id,
    'title', v_item.title,
    'url', v_item.url,
    'price', v_item.price,
    'note', v_item.note,
    'image_url', v_item.image_url,
    'kind', v_item.kind,
    'position', v_item.position,
    'favorite', v_item.favorite,
    'size', v_item.size,
    'color', v_item.color
  );
end;
$$;

-- Coup de cœur ⭐ en un clic (sans rouvrir le formulaire).
create or replace function public.owner_set_favorite(p_owner_secret text, p_item_id uuid, p_on boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_list uuid := public._list_id_by_owner(p_owner_secret);
begin
  update public.items set favorite = coalesce(p_on, false)
   where id = p_item_id and list_id = v_list;
  if not found then
    raise exception 'not_found';
  end if;
end;
$$;

create or replace function public.owner_delete_item(p_owner_secret text, p_item_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_list uuid := public._list_id_by_owner(p_owner_secret);
begin
  delete from public.items where id = p_item_id and list_id = v_list;
  if not found then
    raise exception 'not_found';
  end if;
end;
$$;

-- Réordonne : p_item_ids dans le nouvel ordre souhaité.
create or replace function public.owner_reorder_items(p_owner_secret text, p_item_ids uuid[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_list uuid := public._list_id_by_owner(p_owner_secret);
begin
  if p_item_ids is null or cardinality(p_item_ids) > 200 then
    raise exception 'invalid_input';
  end if;

  update public.items i
     set position = o.ord
    from unnest(p_item_ids) with ordinality as o(id, ord)
   where i.id = o.id and i.list_id = v_list;
end;
$$;

-- ---- Côté invités : liste + articles + réservations -------------------------
-- cancel_token n'est JAMAIS renvoyé ici.

create or replace function public.shared_get_list(p_share_secret text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := public._list_id_by_share(p_share_secret);
  v_member boolean := false;
  v_seen timestamptz;   -- visite précédente du membre (null si pas membre)
  v_notify boolean := false;
begin
  -- Garde-fou "pas de spoil" vérifié par la base : le propriétaire connecté
  -- ne reçoit jamais les réservations, même en ouvrant son lien de partage.
  if public._is_list_owner(v_id) then
    raise exception 'own_list';
  end if;
  perform public._touch_list(v_id);

  -- Membre connecté : on retient sa visite précédente (badges « Nouveau »), puis on la met à jour.
  if auth.uid() is not null then
    update public.list_members m
       set last_seen_at = now()
      from (select last_seen_at, notify from public.list_members
             where list_id = v_id and user_id = auth.uid() for update) old
     where m.list_id = v_id and m.user_id = auth.uid()
    returning old.last_seen_at, old.notify into v_seen, v_notify;
    v_member := found;
  end if;

  return (
    select jsonb_build_object(
      'title', l.title,
      'occasion', l.occasion,
      'is_member', v_member,
      'notify', coalesce(v_notify, false),
      'items', coalesce((
        select jsonb_agg(
          jsonb_build_object(
            'id', i.id,
            -- ajoutée depuis la dernière visite de ce membre
            'is_new', coalesce(i.created_at > v_seen, false),
            'title', i.title,
            'url', i.url,
            'price', i.price,
            'note', i.note,
            'image_url', i.image_url,
            'kind', i.kind,
            'favorite', i.favorite,
            'size', i.size,
            'color', i.color,
            'reservations', coalesce((
              select jsonb_agg(
                jsonb_build_object(
                  'id', r.id,
                  'taker_name', r.taker_name,
                  'amount', r.amount,
                  -- "c'est ma réservation" (utilisateur connecté) ; ne révèle rien aux autres
                  'mine', r.user_id is not null and r.user_id = auth.uid()
                )
                order by r.created_at, r.id
              )
              from public.reservations r
              where r.item_id = i.id
            ), '[]'::jsonb)
          )
          order by i.position, i.created_at
        )
        from public.items i
        where i.list_id = l.id
      ), '[]'::jsonb)
    )
    from public.lists l
    where l.id = v_id
  );
end;
$$;

-- Réserve un article. Concurrence : on verrouille la ligne de l'article
-- (FOR UPDATE), ce qui sérialise les réservations d'un même article ; l'index
-- unique partiel reservations_one_exclusive_per_item sert de filet de sécurité.
create or replace function public.shared_reserve(
  p_share_secret text,
  p_item_id uuid,
  p_name text,
  p_amount numeric default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_list uuid := public._list_id_by_share(p_share_secret);
  v_name text := public._txt(p_name, 40, true);
  v_item public.items;
  v_res public.reservations;
begin
  if public._is_list_owner(v_list) then
    raise exception 'own_list';
  end if;

  select * into v_item
    from public.items
   where id = p_item_id and list_id = v_list
   for update;
  if not found then
    raise exception 'not_found';
  end if;

  if (select count(*) from public.reservations where item_id = v_item.id) >= 100 then
    raise exception 'limit_reached';
  end if;
  -- plafond par liste : un lien de partage ne doit pas pouvoir remplir la base
  if (select count(*) from public.reservations r
        join public.items i on i.id = r.item_id
       where i.list_id = v_list) >= 300 then
    raise exception 'limit_reached';
  end if;

  if v_item.kind = 'single' then
    if exists (select 1 from public.reservations where item_id = v_item.id) then
      raise exception 'already_taken';
    end if;
    insert into public.reservations (item_id, taker_name, amount, is_exclusive, user_id)
    values (v_item.id, v_name, null, true, auth.uid())
    returning * into v_res;
  else
    if p_amount is null or p_amount <= 0 or p_amount > 1000000 then
      raise exception 'invalid_input';
    end if;
    insert into public.reservations (item_id, taker_name, amount, is_exclusive, user_id)
    values (v_item.id, v_name, round(p_amount, 2), false, auth.uid())
    returning * into v_res;
  end if;

  return jsonb_build_object(
    'reservation_id', v_res.id,
    'cancel_token', v_res.cancel_token
  );
exception
  when unique_violation then
    raise exception 'already_taken';
end;
$$;

create or replace function public.shared_cancel_reservation(
  p_share_secret text,
  p_reservation_id uuid,
  p_cancel_token text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_share_secret is null or char_length(p_share_secret) > 128
     or (p_cancel_token is not null and char_length(p_cancel_token) > 128) then
    raise exception 'not_found';
  end if;

  -- Annulation autorisée avec le jeton (invité sans compte) OU par le compte
  -- qui a fait la réservation.
  delete from public.reservations r
   using public.items i, public.lists l
   where r.id = p_reservation_id
     and (
       (p_cancel_token is not null and r.cancel_token = p_cancel_token)
       or (auth.uid() is not null and r.user_id = auth.uid())
     )
     and i.id = r.item_id
     and l.id = i.list_id
     and l.share_secret = p_share_secret;

  if not found then
    raise exception 'not_found';
  end if;
end;
$$;

-- ---- Comptes ------------------------------------------------------------------

-- Mes listes (propriétaire) + listes partagées avec moi (membre).
-- Le propriétaire récupère son owner_secret : c'est ce qui ouvre l'édition,
-- comme avant. Le membre récupère le share_secret, qu'il connaissait déjà.
create or replace function public.my_lists()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_email text;
begin
  if v_uid is null then
    raise exception 'auth_required';
  end if;

  -- Invitations en attente pour l'adresse (vérifiée) de ce compte -> listes partagées
  select lower(u.email) into v_email
    from auth.users u
   where u.id = v_uid and u.email is not null and u.email_confirmed_at is not null;
  if v_email is not null then
    insert into public.list_members (list_id, user_id)
    select i.list_id, v_uid
      from public.list_invites i
      join public.lists l on l.id = i.list_id
     where i.email = v_email
       and l.owner_id is distinct from v_uid
    on conflict do nothing;
    delete from public.list_invites where email = v_email;
  end if;

  return jsonb_build_object(
    'owned', coalesce((
      select jsonb_agg(jsonb_build_object(
        'title', l.title, 'occasion', l.occasion,
        'owner_secret', l.owner_secret, 'share_secret', l.share_secret,
        'created_at', l.created_at
      ) order by l.created_at desc)
      from public.lists l where l.owner_id = v_uid
    ), '[]'::jsonb),
    'shared', coalesce((
      select jsonb_agg(jsonb_build_object(
        'title', l.title, 'occasion', l.occasion,
        'share_secret', l.share_secret, 'joined_at', m.created_at,
        'notify', m.notify,
        'new_count', (select count(*) from public.items i
                       where i.list_id = l.id and i.created_at > m.last_seen_at)
      ) order by m.created_at desc)
      from public.list_members m
      join public.lists l on l.id = m.list_id
      where m.user_id = v_uid
        and l.owner_id is distinct from v_uid
    ), '[]'::jsonb)
  );
end;
$$;

-- Rattache une liste existante (créée sans compte) au compte connecté.
-- Exige le owner_secret ; refuse si la liste appartient déjà à un autre compte.
create or replace function public.claim_list(p_owner_secret text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_id uuid;
  v_owner uuid;
begin
  if v_uid is null then
    raise exception 'auth_required';
  end if;
  v_id := public._list_id_by_owner(p_owner_secret);
  select owner_id into v_owner from public.lists where id = v_id for update;
  if v_owner is not null and v_owner <> v_uid then
    raise exception 'already_claimed';
  end if;
  update public.lists set owner_id = v_uid where id = v_id;
  -- le propriétaire ne doit pas apparaître comme invité de sa propre liste
  delete from public.list_members where list_id = v_id and user_id = v_uid;
end;
$$;

-- Ajoute la liste aux "listes partagées avec moi" (appelé à l'ouverture du lien).
create or replace function public.join_list(p_share_secret text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_id uuid := public._list_id_by_share(p_share_secret);
begin
  if v_uid is null then
    raise exception 'auth_required';
  end if;
  if public._is_list_owner(v_id) then
    raise exception 'own_list';
  end if;
  if (select count(*) from public.list_members where user_id = v_uid) >= 200 then
    raise exception 'limit_reached';
  end if;
  insert into public.list_members (list_id, user_id) values (v_id, v_uid)
  on conflict do nothing;
end;
$$;

-- Retire la liste de "partagées avec moi" (n'efface pas les réservations).
create or replace function public.leave_list(p_share_secret text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_id uuid := public._list_id_by_share(p_share_secret);
begin
  if v_uid is null then
    raise exception 'auth_required';
  end if;
  delete from public.list_members where list_id = v_id and user_id = v_uid;
end;
$$;

-- ---- Partage géré par le propriétaire (authentifié par owner_secret) ----------
-- Rien ici ne touche aux réservations : le propriétaire voit QUI a la liste dans
-- son compte, jamais ce qui est réservé.

create or replace function public.owner_get_access(p_owner_secret text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := public._list_id_by_owner(p_owner_secret);
begin
  return jsonb_build_object(
    -- comptes qui ont la liste : nom affiché seulement (pas l'adresse e-mail)
    'members', coalesce((
      select jsonb_agg(jsonb_build_object(
        'user_id', m.user_id,
        'name', left(coalesce(
          nullif(btrim(u.raw_user_meta_data ->> 'full_name'), ''),
          nullif(btrim(u.raw_user_meta_data ->> 'name'), ''),
          'Compte Papillote'), 80),
        'joined_at', m.created_at
      ) order by m.created_at)
      from public.list_members m
      join auth.users u on u.id = m.user_id
      where m.list_id = v_id
    ), '[]'::jsonb),
    -- invitations en attente : l'adresse saisie par le propriétaire lui-même
    'invites', coalesce((
      select jsonb_agg(jsonb_build_object('email', i.email, 'created_at', i.created_at) order by i.created_at)
      from public.list_invites i where i.list_id = v_id
    ), '[]'::jsonb)
  );
end;
$$;

-- Invite une adresse e-mail. Même réponse que le compte existe ou non (pas
-- d'énumération des inscrits) : l'invitation est convertie à sa connexion.
create or replace function public.owner_invite(p_owner_secret text, p_email text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := public._list_id_by_owner(p_owner_secret);
  v_email text := lower(public._txt(p_email, 254, true));
begin
  if v_email !~ '^[^@\s<>"'']+@[^@\s<>"'']+\.[a-z]{2,}$' then
    raise exception 'invalid_input';
  end if;
  if (select count(*) from public.list_invites where list_id = v_id) >= 50 then
    raise exception 'limit_reached';
  end if;
  insert into public.list_invites (list_id, email) values (v_id, v_email)
  on conflict do nothing;
end;
$$;

create or replace function public.owner_cancel_invite(p_owner_secret text, p_email text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := public._list_id_by_owner(p_owner_secret);
begin
  delete from public.list_invites where list_id = v_id and email = lower(coalesce(p_email, ''));
end;
$$;

-- Retire un compte de la liste (elle disparaît de son espace). Pour couper aussi
-- l'accès par le lien qu'il connaît, utiliser owner_rotate_share_secret.
create or replace function public.owner_remove_member(p_owner_secret text, p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := public._list_id_by_owner(p_owner_secret);
begin
  delete from public.list_members where list_id = v_id and user_id = p_user_id;
end;
$$;

-- Nouveau lien de partage : l'ancien cesse immédiatement de fonctionner. Les
-- comptes encore membres reçoivent le nouveau via my_lists ; réservations conservées.
create or replace function public.owner_rotate_share_secret(p_owner_secret text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := public._list_id_by_owner(p_owner_secret);
  v_new text;
begin
  update public.lists set share_secret = public._gen_secret()
   where id = v_id
  returning share_secret into v_new;
  return v_new;
end;
$$;

-- ---- Notifications push (comptes connectés, facultatives) ---------------------
-- Chemin d'une notification :
--   owner_upsert_item (ajout) -> lists.notify_since/notify_last
--   pg_cron toutes les 5 min -> _push_tick() -> _push_collect() (listes calmes depuis 15 min)
--   -> pg_net POST vers l'Edge Function send-notifications (secret partagé)
--   -> chiffrement RFC 8291 + signature VAPID -> service push du navigateur -> appareil.
-- L'Edge Function n'a AUCUN accès à la base : elle reçoit les messages et les envoie.

-- Seuls les services push des navigateurs sont acceptés : la fonction d'envoi ne peut
-- donc jamais être détournée vers une autre adresse (SSRF).
create or replace function public._push_endpoint_ok(p text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select p is not null
     and char_length(p) between 20 and 1000
     and p ~ '^https://(fcm\.googleapis\.com|updates\.push\.services\.mozilla\.com|web\.push\.apple\.com|[a-z0-9-]+\.notify\.windows\.com)/[!-~]+$';
$$;

-- Enregistre (ou rafraîchit) l'abonnement push de CET appareil pour le compte connecté.
create or replace function public.push_subscribe(p_endpoint text, p_p256dh text, p_auth text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'auth_required';
  end if;
  if not public._push_endpoint_ok(p_endpoint)
     or p_p256dh is null or p_p256dh !~ '^[A-Za-z0-9_-]{86,88}={0,2}$'
     or p_auth is null or p_auth !~ '^[A-Za-z0-9_-]{22,24}={0,2}$' then
    raise exception 'invalid_input';
  end if;

  perform pg_advisory_xact_lock(hashtext('papillote.push:' || v_uid::text));
  -- un même appareil peut changer de compte : l'abonnement suit le dernier compte connecté
  insert into public.push_subscriptions (user_id, endpoint, p256dh, auth)
  values (v_uid, p_endpoint, p_p256dh, p_auth)
  on conflict (endpoint) do update
    set user_id = v_uid, p256dh = excluded.p256dh, auth = excluded.auth, seen_at = now();

  -- au plus 10 appareils par compte : on oublie les plus anciens
  delete from public.push_subscriptions
   where user_id = v_uid
     and id not in (select id from public.push_subscriptions where user_id = v_uid
                     order by seen_at desc limit 10);
end;
$$;

-- Oublie l'abonnement de cet appareil (déconnexion).
create or replace function public.push_unsubscribe(p_endpoint text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'auth_required';
  end if;
  delete from public.push_subscriptions where endpoint = p_endpoint and user_id = auth.uid();
end;
$$;

-- Être prévenu (ou non) des nouvelles idées d'une liste partagée avec moi.
create or replace function public.set_list_notify(p_share_secret text, p_on boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := public._list_id_by_share(p_share_secret);
begin
  if auth.uid() is null then
    raise exception 'auth_required';
  end if;
  update public.list_members set notify = coalesce(p_on, false)
   where list_id = v_id and user_id = auth.uid();
  if not found then
    raise exception 'not_found';
  end if;
end;
$$;

-- (interne) Prépare les notifications des listes sans nouvel ajout depuis p_quiet,
-- et remet leur compteur à zéro. Un membre qui a déjà vu les nouveautés n'est pas notifié.
create or replace function public._push_collect(p_quiet interval default interval '15 minutes')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_lists uuid[];
  v_out jsonb;
begin
  select array_agg(id) into v_lists from (
    select id from public.lists
     where notify_since is not null and notify_last <= now() - p_quiet
     order by notify_last
     limit 100
     for update skip locked
  ) t;
  if v_lists is null then
    return '[]'::jsonb;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
           'sub', s.id,
           'endpoint', s.endpoint,
           'p256dh', s.p256dh,
           'auth', s.auth,
           'topic', replace(l.id::text, '-', ''),
           'title', 'Papillote 🎁',
           'body', case when c.n = 1 then '1 nouvelle idée' else c.n || ' nouvelles idées' end
                   || ' dans « ' || l.title || ' »',
           'url', '#/s/' || l.share_secret
         )), '[]'::jsonb)
    into v_out
    from public.lists l
    join public.list_members m on m.list_id = l.id and m.notify
    cross join lateral (
      select count(*) as n from public.items i
       where i.list_id = l.id and i.created_at >= l.notify_since and i.created_at > m.last_seen_at
    ) c
    join public.push_subscriptions s on s.user_id = m.user_id
   where l.id = any (v_lists)
     and c.n > 0
     and m.user_id is distinct from l.owner_id;

  update public.lists set notify_since = null, notify_last = null where id = any (v_lists);
  return v_out;
end;
$$;

-- (interne, pg_cron toutes les 5 min) Lit les réponses des envois précédents
-- (abonnements expirés -> supprimés), puis envoie les notifications prêtes.
create or replace function public._push_tick()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_url text;
  v_secret text;
  v_msgs jsonb;
  v_req bigint;
  r record;
begin
  if to_regclass('net._http_response') is null then
    return; -- pg_net absent (tests locaux) : rien à faire
  end if;

  for r in
    select q.id, x.status_code, x.content
      from public.push_requests q
      join net._http_response x on x.id = q.id
  loop
    begin
      if r.status_code = 200 then
        delete from public.push_subscriptions
         where id in (select jsonb_array_elements_text(r.content::jsonb -> 'gone')::uuid);
      end if;
    exception when others then
      null; -- réponse illisible : on l'ignore
    end;
    delete from public.push_requests where id = r.id;
  end loop;
  delete from public.push_requests where created_at < now() - interval '1 day';

  select value into v_url from public.app_settings where key = 'push_url';
  select value into v_secret from public.app_settings where key = 'push_secret';
  if v_url is null or v_secret is null then
    return;
  end if;

  v_msgs := public._push_collect();
  if jsonb_array_length(v_msgs) = 0 then
    return; -- rien à envoyer : la fonction d'envoi n'est même pas appelée
  end if;

  execute 'select net.http_post(url := $1, body := $2, headers := $3, timeout_milliseconds := 30000)'
     into v_req
    using v_url,
          jsonb_build_object('messages', v_msgs),
          jsonb_build_object('Content-Type', 'application/json', 'x-papillote-secret', v_secret);
  insert into public.push_requests (id) values (v_req);
end;
$$;

-- (interne, à lancer UNE fois dans le SQL Editor) Active l'envoi des notifications :
--   select public._push_setup('https://<projet>.supabase.co/functions/v1/send-notifications', '<secret>');
-- Le secret est le même que PUSH_CRON_SECRET dans les secrets de l'Edge Function.
create or replace function public._push_setup(p_url text, p_secret text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_url is null or p_url !~ '^https://[a-z0-9]+\.supabase\.co/functions/v1/[a-z0-9-]+$' then
    raise exception 'URL invalide (attendu : https://<projet>.supabase.co/functions/v1/send-notifications)';
  end if;
  if p_secret is null or p_secret !~ '^[A-Za-z0-9_-]{32,128}$' then
    raise exception 'Secret invalide (32 à 128 caractères A-Z a-z 0-9 _ -)';
  end if;
  create extension if not exists pg_net with schema extensions;
  create extension if not exists pg_cron with schema pg_catalog;
  insert into public.app_settings (key, value) values ('push_url', p_url), ('push_secret', p_secret)
  on conflict (key) do update set value = excluded.value;
  perform cron.unschedule(jobid) from cron.job where jobname = 'papillote-push';
  perform cron.schedule('papillote-push', '*/5 * * * *', 'select public._push_tick()');
  return 'Notifications activées : envoi vérifié toutes les 5 minutes.';
end;
$$;

-- ---- Suppression du compte (RGPD, exigée par les stores) -----------------------
-- Efface : le compte Google rattaché (auth.users + identités/sessions en cascade),
-- les listes dont il est propriétaire (avec articles et réservations), ses listes
-- « partagées avec moi », ses appareils (notifications), les invitations à son adresse.
-- Ses réservations dans les listes des AUTRES restent (le prénom saisi fait partie de
-- leur liste) mais ne sont plus liées à aucun compte.
create or replace function public.delete_my_account()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_email text;
  v_lists int;
begin
  if v_uid is null then
    raise exception 'auth_required';
  end if;
  select lower(email) into v_email from auth.users where id = v_uid;
  delete from public.lists where owner_id = v_uid;
  get diagnostics v_lists = row_count;
  if v_email is not null then
    delete from public.list_invites where email = v_email;
  end if;
  delete from auth.users where id = v_uid; -- list_members, push_subscriptions : en cascade
  return jsonb_build_object('lists', v_lists);
end;
$$;

-- -----------------------------------------------------------------------------
-- 6. Droits d'exécution
--    Supabase accorde EXECUTE à anon/authenticated par défaut sur les nouvelles
--    fonctions : on révoque tout, puis on accorde uniquement les RPC publiques.
-- -----------------------------------------------------------------------------

-- Fonctions internes : personne via l'API
revoke all on function public._gen_secret()                         from public, anon, authenticated;
revoke all on function public._txt(text, int, boolean, boolean)     from public, anon, authenticated;
revoke all on function public._url(text, int)                       from public, anon, authenticated;
revoke all on function public._client_key()                         from public, anon, authenticated;
revoke all on function public._list_id_by_owner(text)               from public, anon, authenticated;
revoke all on function public._list_id_by_share(text)               from public, anon, authenticated;
revoke all on function public._is_list_owner(uuid)                  from public, anon, authenticated;
revoke all on function public._touch_list(uuid)                     from public, anon, authenticated;
revoke all on function public._purge_inactive()                     from public, anon, authenticated;
revoke all on function public._push_endpoint_ok(text)               from public, anon, authenticated;
revoke all on function public._push_collect(interval)              from public, anon, authenticated;
revoke all on function public._push_tick()                          from public, anon, authenticated;
revoke all on function public._push_setup(text, text)               from public, anon, authenticated;

-- RPC publiques
revoke all on function public.ping()                                                      from public, anon, authenticated;
revoke all on function public.create_list(text, text)                                     from public, anon, authenticated;
revoke all on function public.owner_get_list(text)                                        from public, anon, authenticated;
revoke all on function public.owner_update_list(text, text, text)                         from public, anon, authenticated;
revoke all on function public.owner_delete_list(text)                                     from public, anon, authenticated;
revoke all on function public.owner_upsert_item(text, text, uuid, text, numeric, text, text, text, boolean, text, text) from public, anon, authenticated;
revoke all on function public.owner_set_favorite(text, uuid, boolean)                     from public, anon, authenticated;
revoke all on function public.owner_delete_item(text, uuid)                               from public, anon, authenticated;
revoke all on function public.owner_reorder_items(text, uuid[])                           from public, anon, authenticated;
revoke all on function public.shared_get_list(text)                                       from public, anon, authenticated;
revoke all on function public.shared_reserve(text, uuid, text, numeric)                   from public, anon, authenticated;
revoke all on function public.shared_cancel_reservation(text, uuid, text)                 from public, anon, authenticated;
revoke all on function public.my_lists()                                                  from public, anon, authenticated;
revoke all on function public.claim_list(text)                                            from public, anon, authenticated;
revoke all on function public.join_list(text)                                             from public, anon, authenticated;
revoke all on function public.leave_list(text)                                            from public, anon, authenticated;
revoke all on function public.owner_get_access(text)                                                     from public, anon, authenticated;
revoke all on function public.owner_invite(text, text)                                                   from public, anon, authenticated;
revoke all on function public.owner_cancel_invite(text, text)                                            from public, anon, authenticated;
revoke all on function public.owner_remove_member(text, uuid)                                            from public, anon, authenticated;
revoke all on function public.owner_rotate_share_secret(text)                                            from public, anon, authenticated;

grant execute on function public.ping()                                                      to anon, authenticated;
grant execute on function public.create_list(text, text)                                     to anon, authenticated;
grant execute on function public.owner_get_list(text)                                        to anon, authenticated;
grant execute on function public.owner_update_list(text, text, text)                         to anon, authenticated;
grant execute on function public.owner_delete_list(text)                                     to anon, authenticated;
grant execute on function public.owner_upsert_item(text, text, uuid, text, numeric, text, text, text, boolean, text, text) to anon, authenticated;
grant execute on function public.owner_set_favorite(text, uuid, boolean)                     to anon, authenticated;
grant execute on function public.owner_delete_item(text, uuid)                               to anon, authenticated;
grant execute on function public.owner_reorder_items(text, uuid[])                           to anon, authenticated;
grant execute on function public.shared_get_list(text)                                       to anon, authenticated;
grant execute on function public.shared_reserve(text, uuid, text, numeric)                   to anon, authenticated;
grant execute on function public.shared_cancel_reservation(text, uuid, text)                 to anon, authenticated;

-- Fonctions de compte : utilisateurs connectés uniquement
grant execute on function public.my_lists()                                                  to authenticated;
grant execute on function public.claim_list(text)                                            to authenticated;
grant execute on function public.join_list(text)                                             to authenticated;
grant execute on function public.leave_list(text)                                            to authenticated;
revoke all on function public.delete_my_account()                                            from public, anon, authenticated;
grant execute on function public.delete_my_account()                                         to authenticated;

-- Notifications : utilisateurs connectés uniquement
revoke all on function public.push_subscribe(text, text, text)                               from public, anon, authenticated;
revoke all on function public.push_unsubscribe(text)                                         from public, anon, authenticated;
revoke all on function public.set_list_notify(text, boolean)                                 from public, anon, authenticated;
grant execute on function public.push_subscribe(text, text, text)                            to authenticated;
grant execute on function public.push_unsubscribe(text)                                      to authenticated;
grant execute on function public.set_list_notify(text, boolean)                              to authenticated;

-- Partage (propriétaire, vérifié par owner_secret ; fonctionne aussi sans compte)
grant execute on function public.owner_get_access(text)                                                     to anon, authenticated;
grant execute on function public.owner_invite(text, text)                                                   to anon, authenticated;
grant execute on function public.owner_cancel_invite(text, text)                                            to anon, authenticated;
grant execute on function public.owner_remove_member(text, uuid)                                            to anon, authenticated;
grant execute on function public.owner_rotate_share_secret(text)                                            to anon, authenticated;

-- Aucune table n'est ajoutée à la publication supabase_realtime : le temps réel
-- passe uniquement par Realtime Broadcast (messages sans données).

-- -----------------------------------------------------------------------------
-- 7. Entretien automatique (pg_cron, inclus dans l'offre gratuite de Supabase)
--    Le 1er de chaque mois à 03:23 UTC : select public._purge_inactive().
--    Si pg_cron n'est pas disponible, le reste du schéma s'installe quand même.
-- -----------------------------------------------------------------------------
do $cron$
begin
  if not exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    raise notice 'pg_cron indisponible : purge automatique non planifiée';
    return;
  end if;
  begin
    create extension if not exists pg_cron with schema pg_catalog;
    perform cron.unschedule(jobid) from cron.job where jobname = 'papillote-purge';
    perform cron.schedule('papillote-purge', '23 3 1 * *', 'select public._purge_inactive()');
  exception when others then
    raise notice 'Planification pg_cron impossible (%), purge non planifiée', sqlerrm;
  end;
end
$cron$;
