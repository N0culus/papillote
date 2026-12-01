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
  if keys <> 'id,image_url,kind,note,position,price,title,url' then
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

  -- 14. Limites de création de listes -----------------------------------------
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
