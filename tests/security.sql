-- =============================================================================
-- Papillote — test de sécurité côté base (SQL)
-- Lance-le dans Supabase > SQL Editor (colle tout et clique Run) ou avec psql.
-- Tout est exécuté dans une transaction annulée à la fin (ROLLBACK) : rien ne reste.
-- Les requêtes tournent avec le rôle "anon", exactement comme un navigateur.
-- Résultat attendu : un NOTICE "TOUS LES TESTS SONT PASSÉS" et aucune erreur.
-- =============================================================================

begin;

-- Comptes de test (supprimés par le ROLLBACK final)
insert into auth.users (id, email, email_confirmed_at, raw_user_meta_data) values
  ('11111111-1111-4111-8111-111111111111', 'proprio@test.invalid', now(), '{"full_name":"Proprio Test"}'),
  ('22222222-2222-4222-8222-222222222222', 'lea@test.invalid',     now(), '{"full_name":"Léa Test"}'),
  ('33333333-3333-4333-8333-333333333333', 'paul@test.invalid',    now(), '{"full_name":"Paul Test"}');

-- Purge des listes inactives (fonction interne, testée en administrateur)
do $$
declare
  old_l jsonb := public.create_list('Liste abandonnée', 'autre');
  new_l jsonb := public.create_list('Liste active', 'autre');
begin
  update public.lists set last_seen_at = now() - interval '25 months' where owner_secret = old_l->>'owner_secret';
  perform public._purge_inactive();
  if exists (select 1 from public.lists where owner_secret = old_l->>'owner_secret') then
    raise exception 'ECHEC: liste inactive non purgée';
  end if;
  if not exists (select 1 from public.lists where owner_secret = new_l->>'owner_secret') then
    raise exception 'ECHEC: liste active purgée par erreur';
  end if;
  -- ouvrir une liste rafraîchit son activité
  update public.lists set last_seen_at = now() - interval '23 months' where owner_secret = new_l->>'owner_secret';
  perform public.owner_get_list(new_l->>'owner_secret');
  if (select last_seen_at from public.lists where owner_secret = new_l->>'owner_secret') < now() - interval '1 hour' then
    raise exception 'ECHEC: l''ouverture ne met pas à jour l''activité';
  end if;
  delete from public.lists where owner_secret = new_l->>'owner_secret';
  delete from public.rate_events;
end $$;

-- Nouveautés et notifications push (logique interne, testée en administrateur ;
-- auth.uid() est simulé avec request.jwt.claims). now() est figé dans une transaction :
-- on recule donc les dates à la main pour simuler le temps qui passe.
do $$
declare
  l jsonb := public.create_list('Liste notif', 'noel');
  ow text := l->>'owner_secret';
  sh text := l->>'share_secret';
  v_list uuid := (l->>'id')::uuid;
  u_owner constant uuid := '11111111-1111-4111-8111-111111111111';
  u_guest constant uuid := '22222222-2222-4222-8222-222222222222';
  u_other constant uuid := '33333333-3333-4333-8333-333333333333';
  ep_guest constant text := 'https://fcm.googleapis.com/fcm/send/test-lea-appareil-1';
  ep_other constant text := 'https://updates.push.services.mozilla.com/wpush/v2/test-paul';
  k_p256 constant text := 'B' || repeat('A', 86);
  k_auth constant text := repeat('A', 22);
  bad text;
  msgs jsonb;
  v_shared jsonb;
  v_view jsonb;
  n int;
begin
  -- Léa a la liste et veut être prévenue ; Paul a la liste mais pas les notifications
  perform set_config('request.jwt.claims', json_build_object('sub', u_guest)::text, true);
  perform public.join_list(sh);
  perform public.push_subscribe(ep_guest, k_p256, k_auth);
  perform public.push_subscribe(ep_guest, k_p256, k_auth); -- idempotent
  perform public.set_list_notify(sh, true);

  -- Adresses push refusées : uniquement les services push des navigateurs (anti-SSRF)
  foreach bad in array array[
    'http://fcm.googleapis.com/fcm/send/abcdefghij',
    'https://169.254.169.254/latest/meta-data/iam',
    'https://localhost/fcm/send/abcdefghijklmnop',
    'https://fcm.googleapis.com.evil.example/fcm/send/x',
    'https://evil.example/?u=https://fcm.googleapis.com/',
    'https://user@fcm.googleapis.com/fcm/send/abcdef',
    'https://fcm.googleapis.com:8443/fcm/send/abcdef',
    'https://x.notify.windows.com.evil.example/w/abc',
    'https://fcm.googleapis.com/fcm/send/a b c d e f'
  ] loop
    begin
      perform public.push_subscribe(bad, k_p256, k_auth);
      raise exception 'ECHEC: adresse push acceptée : %', bad;
    exception when others then
      if sqlerrm <> 'invalid_input' then raise; end if;
    end;
  end loop;
  begin
    perform public.push_subscribe(ep_guest || '-2', 'B' || repeat('A', 10), k_auth);
    raise exception 'ECHEC: clé p256dh invalide acceptée';
  exception when others then
    if sqlerrm <> 'invalid_input' then raise; end if;
  end;

  perform set_config('request.jwt.claims', json_build_object('sub', u_other)::text, true);
  perform public.join_list(sh);
  perform public.push_subscribe(ep_other, k_p256, k_auth);
  -- Paul ne peut pas désabonner l'appareil de Léa
  perform public.push_unsubscribe(ep_guest);
  if not exists (select 1 from public.push_subscriptions where endpoint = ep_guest and user_id = u_guest) then
    raise exception 'ECHEC: un compte supprime l''abonnement d''un autre';
  end if;
  -- Au plus 10 appareils par compte
  for n in 1..12 loop
    perform public.push_subscribe('https://fcm.googleapis.com/fcm/send/paul-' || n, k_p256, k_auth);
  end loop;
  if (select count(*) from public.push_subscriptions where user_id = u_other) <> 10 then
    raise exception 'ECHEC: plus de 10 appareils par compte';
  end if;
  delete from public.push_subscriptions where user_id = u_other and endpoint <> ep_other;

  -- Un compte qui n'a pas la liste ne peut pas s'y abonner
  perform set_config('request.jwt.claims', json_build_object('sub', u_owner)::text, true);
  begin
    perform public.set_list_notify(sh, true);
    raise exception 'ECHEC: abonnement à une liste dont on n''est pas membre';
  exception when others then
    if sqlerrm <> 'not_found' then raise; end if;
  end;
  perform set_config('request.jwt.claims', '', true);

  -- Dernière visite des membres : il y a une heure. Le propriétaire ajoute 2 idées.
  update public.list_members set last_seen_at = now() - interval '1 hour' where list_id = v_list;
  perform public.owner_upsert_item(ow, 'Idée 1');
  perform public.owner_upsert_item(ow, 'Idée 2');
  if (select notify_since from public.lists where id = v_list) is null then
    raise exception 'ECHEC: ajout non enregistré pour notification';
  end if;

  -- Pas encore 15 minutes de calme : rien n'est envoyé
  if jsonb_array_length(public._push_collect()) <> 0 then
    raise exception 'ECHEC: notification envoyée sans attendre le regroupement';
  end if;

  -- 20 minutes plus tard : UNE notification, pour Léa seulement (Paul n'est pas abonné)
  update public.lists set notify_last = now() - interval '20 minutes' where id = v_list;
  msgs := public._push_collect();
  if jsonb_array_length(msgs) <> 1 then
    raise exception 'ECHEC: % notifications au lieu de 1 : %', jsonb_array_length(msgs), msgs;
  end if;
  if msgs->0->>'endpoint' <> ep_guest
     or msgs->0->>'body' <> '2 nouvelles idées dans « Liste notif »'
     or msgs->0->>'url' <> '#/s/' || sh then
    raise exception 'ECHEC: contenu de notification inattendu : %', msgs->0;
  end if;
  if msgs::text ~ ow then
    raise exception 'ECHEC: le lien propriétaire fuit dans une notification';
  end if;
  if jsonb_array_length(public._push_collect()) <> 0 then
    raise exception 'ECHEC: notification envoyée deux fois';
  end if;

  -- Pastille « nouvelles idées » et badges « Nouveau » pour Léa
  perform set_config('request.jwt.claims', json_build_object('sub', u_guest)::text, true);
  select x into v_shared from jsonb_array_elements(public.my_lists()->'shared') x where x->>'share_secret' = sh;
  if (v_shared->>'new_count')::int <> 2 or not (v_shared->>'notify')::boolean then
    raise exception 'ECHEC: pastille incorrecte : %', v_shared;
  end if;
  v_view := public.shared_get_list(sh);
  if (select count(*) from jsonb_array_elements(v_view->'items') i where (i->>'is_new')::boolean) <> 2
     or not (v_view->>'notify')::boolean then
    raise exception 'ECHEC: badges « Nouveau » incorrects : %', v_view;
  end if;
  select x into v_shared from jsonb_array_elements(public.my_lists()->'shared') x where x->>'share_secret' = sh;
  if (v_shared->>'new_count')::int <> 0 then
    raise exception 'ECHEC: la pastille ne disparaît pas après la visite';
  end if;
  -- Un invité sans compte ne voit ni badge ni réglage
  perform set_config('request.jwt.claims', '', true);
  v_view := public.shared_get_list(sh);
  if v_view::text ~ '"is_new": true' or (v_view->>'notify')::boolean or (v_view->>'is_member')::boolean then
    raise exception 'ECHEC: infos de membre pour un invité sans compte';
  end if;

  -- Léa a déjà vu la nouvelle idée avant l'envoi : pas de notification inutile
  perform public.owner_upsert_item(ow, 'Idée 3');
  update public.list_members set last_seen_at = now() + interval '1 second' where list_id = v_list and user_id = u_guest;
  update public.lists set notify_last = now() - interval '20 minutes' where id = v_list;
  if jsonb_array_length(public._push_collect()) <> 0 then
    raise exception 'ECHEC: notification pour une idée déjà vue';
  end if;
  if (select notify_since from public.lists where id = v_list) is not null then
    raise exception 'ECHEC: compteur de notification non remis à zéro';
  end if;

  -- Désabonnement de la liste, puis de l'appareil
  perform set_config('request.jwt.claims', json_build_object('sub', u_guest)::text, true);
  perform public.set_list_notify(sh, false);
  perform public.owner_upsert_item(ow, 'Idée 4');
  update public.lists set notify_last = now() - interval '20 minutes' where id = v_list;
  if jsonb_array_length(public._push_collect()) <> 0 then
    raise exception 'ECHEC: notification après désabonnement';
  end if;
  perform public.push_unsubscribe(ep_guest);
  if exists (select 1 from public.push_subscriptions where endpoint = ep_guest) then
    raise exception 'ECHEC: push_unsubscribe sans effet';
  end if;
  perform set_config('request.jwt.claims', '', true);

  -- Envoi sans pg_net (tests locaux) : sans effet ni erreur ; réglage invalide refusé
  perform public._push_tick();
  begin
    perform public._push_setup('https://evil.example/functions/v1/x', repeat('a', 40));
    raise exception 'ECHEC: _push_setup accepte une adresse quelconque';
  exception when others then
    if sqlerrm !~ '^URL invalide' then raise; end if;
  end;

  -- Purge : appareil inactif depuis 12 mois oublié
  update public.push_subscriptions set seen_at = now() - interval '13 months' where endpoint = ep_other;
  perform public._purge_inactive();
  if exists (select 1 from public.push_subscriptions where endpoint = ep_other) then
    raise exception 'ECHEC: abonnement inactif non purgé';
  end if;

  delete from public.lists where id = v_list;
  delete from public.rate_events;
end $$;

-- Coup de cœur / taille / couleur, et suppression de compte (en administrateur,
-- auth.uid() simulé avec request.jwt.claims)
insert into auth.users (id, email, email_confirmed_at, raw_user_meta_data) values
  ('44444444-4444-4444-8444-444444444444', 'Partant@Test.invalid', now(), '{"full_name":"Partant Test"}');

do $$
declare
  u_leaving constant uuid := '44444444-4444-4444-8444-444444444444';
  u_guest   constant uuid := '22222222-2222-4222-8222-222222222222';
  other jsonb;   -- liste de quelqu'un d'autre (sans compte)
  mine jsonb;    -- liste du compte qui part
  it jsonb;
  it2 jsonb;
  res jsonb;
  v jsonb;
begin
  -- Détails d'une idée
  other := public.create_list('Liste d''un autre', 'autre');
  it := public.owner_upsert_item(other->>'owner_secret', 'Pull', p_size => ' M ', p_color => 'Bleu nuit', p_favorite => true);
  if not (it->>'favorite')::boolean or it->>'size' <> 'M' or it->>'color' <> 'Bleu nuit' then
    raise exception 'ECHEC: coup de cœur / taille / couleur non enregistrés : %', it;
  end if;
  -- modification sans préciser le coup de cœur : il est conservé
  it := public.owner_upsert_item(other->>'owner_secret', 'Pull', (it->>'id')::uuid, p_size => 'L');
  if not (it->>'favorite')::boolean or it->>'size' <> 'L' or it->>'color' is not null then
    raise exception 'ECHEC: modification incorrecte : %', it;
  end if;
  begin
    perform public.owner_upsert_item(other->>'owner_secret', 'Pull', p_size => repeat('x', 41));
    raise exception 'ECHEC: taille de plus de 40 caractères acceptée';
  exception when others then
    if sqlerrm <> 'invalid_input' then raise; end if;
  end;
  perform public.owner_set_favorite(other->>'owner_secret', (it->>'id')::uuid, false);
  v := public.shared_get_list(other->>'share_secret');
  if (v->'items'->0->>'favorite')::boolean or v->'items'->0->>'size' <> 'L' then
    raise exception 'ECHEC: vue invité sans les détails : %', v->'items'->0;
  end if;
  if (public.owner_get_list(other->>'owner_secret')->'items'->0->>'favorite')::boolean then
    raise exception 'ECHEC: coup de cœur non retiré';
  end if;
  -- coup de cœur sur l'idée d'une autre liste : refusé
  mine := public.create_list('Autre liste', 'autre');
  begin
    perform public.owner_set_favorite(mine->>'owner_secret', (it->>'id')::uuid, true);
    raise exception 'ECHEC: coup de cœur sur une idée d''une autre liste';
  exception when others then
    if sqlerrm <> 'not_found' then raise; end if;
  end;
  delete from public.lists where id = (mine->>'id')::uuid;

  -- Un compte crée une liste, rejoint celle d'un autre, réserve, active les notifications
  perform set_config('request.jwt.claims', json_build_object('sub', u_leaving)::text, true);
  mine := public.create_list('Ma liste à moi', 'noel');
  it2 := public.owner_upsert_item(mine->>'owner_secret', 'Livre');
  perform public.join_list(other->>'share_secret');
  res := public.shared_reserve(other->>'share_secret', (it->>'id')::uuid, 'Partant');
  perform public.push_subscribe('https://fcm.googleapis.com/fcm/send/partant-1', 'B' || repeat('A', 86), repeat('A', 22));
  -- une invitation à son adresse traîne, et Léa a la liste du compte
  insert into public.list_invites (list_id, email) values ((other->>'id')::uuid, 'partant@test.invalid');
  perform set_config('request.jwt.claims', json_build_object('sub', u_guest)::text, true);
  perform public.join_list(mine->>'share_secret');

  -- Suppression du compte
  perform set_config('request.jwt.claims', json_build_object('sub', u_leaving)::text, true);
  v := public.delete_my_account();
  if (v->>'lists')::int <> 1 then raise exception 'ECHEC: listes supprimées : %', v; end if;
  perform set_config('request.jwt.claims', '', true);

  if exists (select 1 from auth.users where id = u_leaving) then
    raise exception 'ECHEC: le compte existe encore';
  end if;
  if exists (select 1 from public.lists where id = (mine->>'id')::uuid)
     or exists (select 1 from public.items where id = (it2->>'id')::uuid) then
    raise exception 'ECHEC: les listes du compte n''ont pas été supprimées';
  end if;
  if exists (select 1 from public.list_members where user_id = u_leaving)
     or exists (select 1 from public.push_subscriptions where user_id = u_leaving)
     or exists (select 1 from public.list_invites where email = 'partant@test.invalid') then
    raise exception 'ECHEC: des données du compte subsistent';
  end if;
  -- la liste de l'autre et la réservation restent, mais détachées du compte
  if not exists (select 1 from public.reservations
                  where id = (res->>'reservation_id')::uuid and user_id is null) then
    raise exception 'ECHEC: réservation chez un autre perdue ou encore liée au compte';
  end if;
  if not exists (select 1 from public.lists where id = (other->>'id')::uuid) then
    raise exception 'ECHEC: la liste d''un autre a été supprimée';
  end if;

  delete from public.lists where id = (other->>'id')::uuid;
  delete from public.rate_events;
end $$;

set local role anon;

do $$
declare
  l jsonb;
  owner_s text;
  share_s text;
  item jsonb;
  item_id uuid;
  group_item_id uuid;
  r jsonb;
  r2 jsonb;
  owner_view jsonb;
  guest_view jsonb;
  keys text;
  n int;
  u_owner constant uuid := '11111111-1111-4111-8111-111111111111';
  u_guest constant uuid := '22222222-2222-4222-8222-222222222222';
  u_other constant uuid := '33333333-3333-4333-8333-333333333333';
  ow2 text;
  sh2 text;
  it_a uuid;
  it_b uuid;
  old_res jsonb;
  acc_res jsonb;
  mine jsonb;
  access jsonb;
  new_sh text;
begin
  -- 1. Aucun accès direct aux tables ------------------------------------------
  begin
    perform 1 from public.lists;
    raise exception 'ECHEC: lecture directe de lists possible';
  exception when insufficient_privilege then null; end;
  begin
    perform 1 from public.items;
    raise exception 'ECHEC: lecture directe de items possible';
  exception when insufficient_privilege then null; end;
  begin
    perform 1 from public.reservations;
    raise exception 'ECHEC: lecture directe de reservations possible';
  exception when insufficient_privilege then null; end;
  begin
    insert into public.lists (title) values ('pirate');
    raise exception 'ECHEC: insertion directe possible';
  exception when insufficient_privilege then null; end;
  begin
    perform public._txt('a', 5);
    raise exception 'ECHEC: fonction interne appelable par anon';
  exception when insufficient_privilege then null; end;
  begin
    perform public._list_id_by_owner('x');
    raise exception 'ECHEC: _list_id_by_owner appelable par anon';
  exception when insufficient_privilege then null; end;
  begin
    perform public._purge_inactive();
    raise exception 'ECHEC: _purge_inactive appelable par anon';
  exception when insufficient_privilege then null; end;

  -- 2. Création de liste + secrets longs --------------------------------------
  l := public.create_list('Noël test', 'noel');
  owner_s := l->>'owner_secret';
  share_s := l->>'share_secret';
  if length(owner_s) < 32 or length(share_s) < 32 or owner_s = share_s then
    raise exception 'ECHEC: secrets trop courts ou identiques';
  end if;
  if owner_s !~ '^[A-Za-z0-9_-]+$' or share_s !~ '^[A-Za-z0-9_-]+$' then
    raise exception 'ECHEC: secrets non url-safe';
  end if;

  -- 3. Articles ---------------------------------------------------------------
  item := public.owner_upsert_item(owner_s, 'Casque audio', null, 'https://example.com/casque', 59.9, 'Noir', null, 'single');
  item_id := (item->>'id')::uuid;
  item := public.owner_upsert_item(owner_s, 'Vélo', null, null, 300, null, null, 'group');
  group_item_id := (item->>'id')::uuid;

  -- validations
  begin
    perform public.owner_upsert_item(owner_s, 'x', null, 'javascript:alert(1)');
    raise exception 'ECHEC: URL javascript: acceptée';
  exception when others then
    if sqlerrm <> 'invalid_input' then raise; end if;
  end;
  begin
    perform public.owner_upsert_item(owner_s, repeat('a', 201));
    raise exception 'ECHEC: titre trop long accepté';
  exception when others then
    if sqlerrm <> 'invalid_input' then raise; end if;
  end;
  begin
    perform public.owner_upsert_item(owner_s, 'Cagnotte sans prix', null, null, null, null, null, 'group');
    raise exception 'ECHEC: cagnotte sans prix acceptée';
  exception when others then
    if sqlerrm <> 'invalid_input' then raise; end if;
  end;

  -- 4. Mauvais secret ---------------------------------------------------------
  begin
    perform public.owner_get_list(share_s);
    raise exception 'ECHEC: le share_secret ouvre la vue propriétaire';
  exception when others then
    if sqlerrm <> 'not_found' then raise; end if;
  end;
  begin
    perform public.shared_get_list(owner_s);
    raise exception 'ECHEC: l''owner_secret ouvre la vue invité';
  exception when others then
    if sqlerrm <> 'not_found' then raise; end if;
  end;

  -- 5. Réservation d'un article 'single' --------------------------------------
  r := public.shared_reserve(share_s, item_id, 'Alice');
  if r->>'cancel_token' is null then raise exception 'ECHEC: pas de jeton d''annulation'; end if;

  begin
    perform public.shared_reserve(share_s, item_id, 'Bob');
    raise exception 'ECHEC: double réservation acceptée';
  exception when others then
    if sqlerrm <> 'already_taken' then raise; end if;
  end;

  -- 6. Le propriétaire ne voit RIEN des réservations --------------------------
  owner_view := public.owner_get_list(owner_s);
  if owner_view::text ~* 'alice' or owner_view::text ~* 'bob' then
    raise exception 'ECHEC: un nom d''invité fuit vers le propriétaire';
  end if;
  if owner_view::text ~* 'reserv' or owner_view::text ~* 'taken' or owner_view::text ~* 'cancel' then
    raise exception 'ECHEC: une information de réservation fuit vers le propriétaire';
  end if;
  select string_agg(k, ',' order by k) into keys from jsonb_object_keys(owner_view->'items'->0) k;
  if keys <> 'color,favorite,id,image_url,kind,note,position,price,size,title,url' then
    raise exception 'ECHEC: champs inattendus côté propriétaire: %', keys;
  end if;

  -- 7. Les invités voient la réservation, jamais le jeton ---------------------
  guest_view := public.shared_get_list(share_s);
  if guest_view::text !~ 'Alice' then raise exception 'ECHEC: la réservation est invisible des invités'; end if;
  if guest_view::text ~* 'cancel_token' then raise exception 'ECHEC: le jeton d''annulation fuit'; end if;

  -- 8. Annulation : mauvais jeton refusé, bon jeton accepté --------------------
  begin
    perform public.shared_cancel_reservation(share_s, (r->>'reservation_id')::uuid, 'mauvais-jeton');
    raise exception 'ECHEC: annulation avec un mauvais jeton';
  exception when others then
    if sqlerrm <> 'not_found' then raise; end if;
  end;
  perform public.shared_cancel_reservation(share_s, (r->>'reservation_id')::uuid, r->>'cancel_token');
  r2 := public.shared_reserve(share_s, item_id, 'Bob');  -- de nouveau disponible

  -- 9. Cagnotte -----------------------------------------------------------------
  begin
    perform public.shared_reserve(share_s, group_item_id, 'Carole');  -- montant manquant
    raise exception 'ECHEC: participation sans montant acceptée';
  exception when others then
    if sqlerrm <> 'invalid_input' then raise; end if;
  end;
  perform public.shared_reserve(share_s, group_item_id, 'Carole', 50);
  perform public.shared_reserve(share_s, group_item_id, 'David', 25.5);
  guest_view := public.shared_get_list(share_s);
  if (select count(*) from jsonb_array_elements(guest_view->'items') i,
        jsonb_array_elements(i->'reservations') x where i->>'kind' = 'group') <> 2 then
    raise exception 'ECHEC: la cagnotte devrait avoir 2 participations';
  end if;

  -- 10. Changement de type sans erreur ni fuite pour le propriétaire ------------
  perform public.owner_upsert_item(owner_s, 'Vélo', group_item_id, null, 300, null, null, 'single');
  perform public.owner_upsert_item(owner_s, 'Vélo', group_item_id, null, 300, null, null, 'group');

  -- 11. Suppression / cascade ---------------------------------------------------
  perform public.owner_delete_item(owner_s, item_id);
  perform public.owner_delete_list(owner_s);
  begin
    perform public.shared_get_list(share_s);
    raise exception 'ECHEC: la liste supprimée est encore accessible';
  exception when others then
    if sqlerrm <> 'not_found' then raise; end if;
  end;

  -- 12. Comptes : migration d'une ancienne liste et règles d'accès -----------
  -- Ancienne liste, créée sans compte, avec une réservation par jeton
  l := public.create_list('Ancienne liste', 'noel');
  ow2 := l->>'owner_secret';
  sh2 := l->>'share_secret';
  it_a := (public.owner_upsert_item(ow2, 'Livre')->>'id')::uuid;
  it_b := (public.owner_upsert_item(ow2, 'Jeu')->>'id')::uuid;
  old_res := public.shared_reserve(sh2, it_a, 'Mamie');
  if (public.owner_get_list(ow2)->>'claimed')::boolean then
    raise exception 'ECHEC: une liste sans compte apparaît rattachée';
  end if;

  -- anon ne peut pas appeler les fonctions de compte
  begin
    perform public.my_lists();
    raise exception 'ECHEC: my_lists appelable sans être connecté';
  exception when insufficient_privilege then null; end;

  -- Le propriétaire se connecte et rattache sa liste
  perform set_config('role', 'authenticated', true);
  perform set_config('request.jwt.claims', json_build_object('sub', u_owner, 'role', 'authenticated')::text, true);
  perform public.claim_list(ow2);
  perform public.claim_list(ow2); -- idempotent
  if not (public.owner_get_list(ow2)->>'owned_by_me')::boolean then
    raise exception 'ECHEC: rattachement non pris en compte';
  end if;
  if jsonb_array_length(public.my_lists()->'owned') <> 1 then
    raise exception 'ECHEC: la liste rattachée n''apparaît pas dans mes listes';
  end if;
  -- ... et la base lui refuse la vue invité (pas de spoil), même avec le bon lien
  begin
    perform public.shared_get_list(sh2);
    raise exception 'ECHEC: le propriétaire connecté voit les réservations';
  exception when others then
    if sqlerrm <> 'own_list' then raise; end if;
  end;
  begin
    perform public.shared_reserve(sh2, it_b, 'Moi');
    raise exception 'ECHEC: le propriétaire peut réserver dans sa liste';
  exception when others then
    if sqlerrm <> 'own_list' then raise; end if;
  end;
  begin
    perform public.join_list(sh2);
    raise exception 'ECHEC: le propriétaire peut rejoindre sa liste comme invité';
  exception when others then
    if sqlerrm <> 'own_list' then raise; end if;
  end;
  -- une liste créée connecté appartient directement au compte
  l := public.create_list('Liste du compte', 'autre');
  if not (public.owner_get_list(l->>'owner_secret')->>'owned_by_me')::boolean then
    raise exception 'ECHEC: une liste créée connecté n''appartient pas au compte';
  end if;

  -- Un autre compte ne peut pas voler la liste, même avec le owner_secret
  perform set_config('request.jwt.claims', json_build_object('sub', u_guest, 'role', 'authenticated')::text, true);
  begin
    perform public.claim_list(ow2);
    raise exception 'ECHEC: une liste déjà rattachée peut être volée';
  exception when others then
    if sqlerrm <> 'already_claimed' then raise; end if;
  end;

  -- Invité connecté : rejoint la liste, la retrouve, voit l'ancienne réservation
  perform public.join_list(sh2);
  perform public.join_list(sh2); -- idempotent
  if jsonb_array_length(public.my_lists()->'shared') <> 1 then
    raise exception 'ECHEC: la liste n''apparaît pas dans "partagées avec moi"';
  end if;
  if public.my_lists()::text ~ ow2 then
    raise exception 'ECHEC: le owner_secret fuit vers un invité';
  end if;
  guest_view := public.shared_get_list(sh2);
  if guest_view::text !~ 'Mamie' then raise exception 'ECHEC: ancienne réservation perdue'; end if;
  if not (guest_view->>'is_member')::boolean then raise exception 'ECHEC: is_member faux'; end if;

  -- Réservation liée au compte, annulable sans jeton par ce compte seulement
  acc_res := public.shared_reserve(sh2, it_b, 'Léa');
  select x into mine from jsonb_array_elements(public.shared_get_list(sh2)->'items') i,
    jsonb_array_elements(i->'reservations') x where x->>'id' = acc_res->>'reservation_id';
  if not (mine->>'mine')::boolean then raise exception 'ECHEC: réservation non marquée "mine"'; end if;

  perform set_config('request.jwt.claims', json_build_object('sub', u_other, 'role', 'authenticated')::text, true);
  begin
    perform public.shared_cancel_reservation(sh2, (acc_res->>'reservation_id')::uuid, null);
    raise exception 'ECHEC: un autre compte annule la réservation';
  exception when others then
    if sqlerrm <> 'not_found' then raise; end if;
  end;
  select x into mine from jsonb_array_elements(public.shared_get_list(sh2)->'items') i,
    jsonb_array_elements(i->'reservations') x where x->>'id' = acc_res->>'reservation_id';
  if (mine->>'mine')::boolean then raise exception 'ECHEC: "mine" vrai pour un autre compte'; end if;

  perform set_config('request.jwt.claims', json_build_object('sub', u_guest, 'role', 'authenticated')::text, true);
  perform public.shared_cancel_reservation(sh2, (acc_res->>'reservation_id')::uuid, null);
  perform public.leave_list(sh2);
  if jsonb_array_length(public.my_lists()->'shared') <> 0 then
    raise exception 'ECHEC: leave_list sans effet';
  end if;

  -- Retour en invité sans compte : l'ancien jeton d'annulation marche toujours
  perform set_config('request.jwt.claims', '', true);
  perform set_config('role', 'anon', true);
  perform public.shared_cancel_reservation(sh2, (old_res->>'reservation_id')::uuid, old_res->>'cancel_token');
  perform public.owner_delete_list(ow2);

  -- 13. Partage géré par le propriétaire --------------------------------------
  perform set_config('request.jwt.claims', json_build_object('sub', u_owner, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);
  l := public.create_list('Liste partagée', 'noel');
  ow2 := l->>'owner_secret';
  sh2 := l->>'share_secret';
  it_a := (public.owner_upsert_item(ow2, 'Montre')->>'id')::uuid;

  -- invitation : même réponse pour une adresse inscrite ou non (pas d'énumération)
  perform public.owner_invite(ow2, 'Lea@Test.invalid');
  perform public.owner_invite(ow2, 'inconnu@test.invalid');
  begin
    perform public.owner_invite(ow2, 'pas-une-adresse');
    raise exception 'ECHEC: adresse invalide acceptée';
  exception when others then
    if sqlerrm <> 'invalid_input' then raise; end if;
  end;
  access := public.owner_get_access(ow2);
  if jsonb_array_length(access->'invites') <> 2 then raise exception 'ECHEC: invitations non enregistrées'; end if;

  -- Léa se connecte : l'invitation devient une liste partagée
  perform set_config('request.jwt.claims', json_build_object('sub', u_guest, 'role', 'authenticated')::text, true);
  if not exists (select 1 from jsonb_array_elements(public.my_lists()->'shared') x where x->>'share_secret' = sh2) then
    raise exception 'ECHEC: l''invitation n''a pas été convertie';
  end if;
  acc_res := public.shared_reserve(sh2, it_a, 'Léa');

  -- Le propriétaire voit QUI a la liste, sans e-mail des membres ni réservation
  perform set_config('request.jwt.claims', json_build_object('sub', u_owner, 'role', 'authenticated')::text, true);
  access := public.owner_get_access(ow2);
  if access::text !~ 'Léa Test' then raise exception 'ECHEC: membre absent de la liste d''accès'; end if;
  if access::text ~* 'lea@test' then raise exception 'ECHEC: l''e-mail d''un membre est exposé'; end if;
  if access::text ~* 'reserv|amount|taker|Montre' then raise exception 'ECHEC: info de réservation dans la liste d''accès'; end if;
  if jsonb_array_length(access->'invites') <> 1 then raise exception 'ECHEC: invitation convertie toujours en attente'; end if;
  perform public.owner_cancel_invite(ow2, 'inconnu@test.invalid');

  -- Paul a reçu le lien (membre), puis le propriétaire le retire et renouvelle le lien
  perform set_config('request.jwt.claims', json_build_object('sub', u_other, 'role', 'authenticated')::text, true);
  perform public.join_list(sh2);
  perform set_config('request.jwt.claims', json_build_object('sub', u_owner, 'role', 'authenticated')::text, true);
  perform public.owner_remove_member(ow2, u_other);
  new_sh := public.owner_rotate_share_secret(ow2);
  if new_sh = sh2 or length(new_sh) < 32 then raise exception 'ECHEC: nouveau lien invalide'; end if;

  perform set_config('request.jwt.claims', json_build_object('sub', u_other, 'role', 'authenticated')::text, true);
  begin
    perform public.shared_get_list(sh2);
    raise exception 'ECHEC: l''ancien lien fonctionne encore';
  exception when others then
    if sqlerrm <> 'not_found' then raise; end if;
  end;
  if public.my_lists()::text ~ new_sh then raise exception 'ECHEC: un membre retiré reçoit le nouveau lien'; end if;

  -- Léa (toujours membre) reçoit le nouveau lien ; sa réservation est conservée
  perform set_config('request.jwt.claims', json_build_object('sub', u_guest, 'role', 'authenticated')::text, true);
  if public.my_lists()::text !~ new_sh then raise exception 'ECHEC: le membre ne reçoit pas le nouveau lien'; end if;
  if public.shared_get_list(new_sh)::text !~ 'Léa' then raise exception 'ECHEC: réservation perdue au renouvellement'; end if;

  -- Seul le owner_secret donne accès à ces fonctions
  perform set_config('request.jwt.claims', '', true);
  perform set_config('role', 'anon', true);
  begin
    perform public.owner_get_access(new_sh);
    raise exception 'ECHEC: le lien de partage ouvre la gestion du partage';
  exception when others then
    if sqlerrm <> 'not_found' then raise; end if;
  end;
  perform public.owner_delete_list(ow2);

  -- 14. Notifications : rien d'accessible sans compte, rien d'interne -----------
  begin
    perform 1 from public.push_subscriptions;
    raise exception 'ECHEC: push_subscriptions lisible par anon';
  exception when insufficient_privilege then null; end;
  begin
    perform 1 from public.app_settings;
    raise exception 'ECHEC: app_settings lisible par anon';
  exception when insufficient_privilege then null; end;
  begin
    perform 1 from public.push_requests;
    raise exception 'ECHEC: push_requests lisible par anon';
  exception when insufficient_privilege then null; end;
  begin
    perform public.push_subscribe('https://fcm.googleapis.com/fcm/send/anon-test', 'B' || repeat('A', 86), repeat('A', 22));
    raise exception 'ECHEC: push_subscribe appelable sans compte';
  exception when insufficient_privilege then null; end;
  begin
    perform public.delete_my_account();
    raise exception 'ECHEC: delete_my_account appelable sans compte';
  exception when insufficient_privilege then null; end;
  begin
    perform public.set_list_notify(repeat('x', 43), true);
    raise exception 'ECHEC: set_list_notify appelable sans compte';
  exception when insufficient_privilege then null; end;
  perform set_config('role', 'authenticated', true);
  perform set_config('request.jwt.claims', json_build_object('sub', u_guest, 'role', 'authenticated')::text, true);
  begin
    perform public._push_collect();
    raise exception 'ECHEC: _push_collect appelable';
  exception when insufficient_privilege then null; end;
  begin
    perform public._push_tick();
    raise exception 'ECHEC: _push_tick appelable';
  exception when insufficient_privilege then null; end;
  begin
    perform public._push_setup('https://x.supabase.co/functions/v1/x', repeat('a', 40));
    raise exception 'ECHEC: _push_setup appelable';
  exception when insufficient_privilege then null; end;
  begin
    perform 1 from public.app_settings;
    raise exception 'ECHEC: app_settings lisible par un compte';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claims', '', true);
  perform set_config('role', 'anon', true);

  -- 15. Limites de création de listes -----------------------------------------
  -- Par visiteur (IP simulée via l'en-tête que Supabase fournit) : 5 par heure.
  perform set_config('request.headers', '{"cf-connecting-ip":"203.0.113.7"}', true);
  for n in 1..5 loop
    perform public.create_list('spam ' || n, 'autre');
  end loop;
  begin
    perform public.create_list('spam 6', 'autre');
    raise exception 'ECHEC: la limite par visiteur ne s''applique pas';
  exception when others then
    if sqlerrm <> 'rate_limited' then raise; end if;
  end;
  -- Un autre visiteur n'est pas bloqué...
  perform set_config('request.headers', '{"cf-connecting-ip":"203.0.113.8"}', true);
  perform public.create_list('autre visiteur', 'autre');
  -- ... mais le plafond global (40/heure) s'applique à tout le monde.
  for n in 1..60 loop
    perform set_config('request.headers', json_build_object('cf-connecting-ip', '198.51.100.' || n)::text, true);
    begin
      perform public.create_list('global ' || n, 'autre');
    exception when others then
      if sqlerrm <> 'rate_limited' then raise; end if;
      exit;
    end;
    if n = 60 then raise exception 'ECHEC: le plafond global ne s''applique pas'; end if;
  end loop;
  -- La table du journal reste inaccessible
  begin
    perform 1 from public.rate_events;
    raise exception 'ECHEC: rate_events lisible par anon';
  exception when insufficient_privilege then null; end;

  raise notice 'TOUS LES TESTS SONT PASSÉS';
end $$;

rollback;
