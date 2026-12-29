#!/usr/bin/env bash
# Behaviour tests for the migrations, on a plain local Postgres (15+), NOT Supabase.
# Creates a scratch database "t", loads a stub of Supabase's auth schema and roles
# (auth_stub.sql), applies every file in supabase/migrations in order, then runs
# the cases. Each case prints what it expects next to what happened; read the output.
# Usage: PGHOST=... PGPORT=... PGUSER=<superuser> bash supabase/tests/local/run_tests.sh
# WARNING: drops and recreates the database "t" on that server. Never point it
# at a Supabase project.
DIR=$(cd "$(dirname "$0")" && pwd)
MIG_DIR="$DIR/../../migrations"
P="psql -d t -q -At"
psql -d postgres -q -c "drop database if exists t" -c "create database t"
psql -d t -q -v ON_ERROR_STOP=1 -f "$DIR/auth_stub.sql" || { echo "STUB LOAD FAILED"; exit 1; }
for m in "$MIG_DIR"/*.sql; do
  psql -d t -q -v ON_ERROR_STOP=1 -1 -f "$m" || { echo "MIGRATION FAILED: $m"; exit 1; }
done
echo "schema loaded"
as() { local who=$1; shift; local pre
  if [ "$who" = anon ]; then pre="set role anon;"; else pre="set role authenticated; set request.jwt.claim.sub='00000000-0000-0000-0000-00000000000$who';"; fi
  $P -c "$pre $*" 2>&1 | grep -v '^CONTEXT\|^LINE\|^ *\^' | sed "s/^/   [$who] /"; }
q() { $P -c "$*"; }
t() { echo "-- $*"; }
U=00000000-0000-0000-0000-00000000000
V=10000000-0000-0000-0000-000000000001; T1=20000000-0000-0000-0000-000000000001; T2=20000000-0000-0000-0000-000000000002

q "insert into auth.users (id,email,raw_user_meta_data, raw_app_meta_data) values
 ('${U}a','admin@x','{\"full_name\":\"adminuser\",\"provider_id\":\"111\",\"custom_claims\":{\"global_name\":\"Ada\"}}','{\"provider\":\"discord\"}'),
 ('${U}d','dm@x','{\"full_name\":\"dmuser\",\"provider_id\":\"222\"}','{\"provider\":\"discord\"}');
 update profiles set role='admin' where id='${U}a'; update profiles set role='dm' where id='${U}d';
 insert into venues(id,name,timezone) values ('$V','Guild','America/New_York');
 insert into game_tables(id,venue_id,name) values ('$T1','$V','Table 1'),('$T2','$V','Table 2');"

echo "=== CAMPAIGN TYPES"
t "seeded types (expect 5)"; as anon "select string_agg(key, ',' order by sort_order) from campaign_types"
t "DM creates campaign with type seasonal (expect Curse)"; as d "insert into campaigns(name,type_id,priority_open_days_before,priority_open_time,general_open_days_before,general_open_time) select 'Curse', id,3,'00:00',0,'10:01' from campaign_types where key='seasonal' returning name"
t "DM adds a type (expect RLS error)"; as d "insert into campaign_types(key,label) values ('x','X')"
t "admin adds a type (expect 1 row)"; as a "insert into campaign_types(key,label) values ('west_marches','West Marches') returning key"
t "player creates campaign (expect RLS error)"; as 1 "insert into campaigns(name,type_id) select 'X', id from campaign_types limit 1"
CID=$(q "select id from campaigns where name='Curse'")

echo "=== IMPORT (rows loaded before players log in)"
q "insert into character_import(source_row,campaign_name,character_name,total_level,species,class1_level,class1,subclass1,class2_level,class2,subclass2,participation_status,discord_name,display_name) values
 (1,'Curse','Brin',5,'Halfling',3,'Fighter','Battle Master',2,'Rogue',null,'Regular','P1User','Pat'),
 (2,'curse','Mira',4,'Elf',null,'Wizard',null,null,null,null,'Irregular','p1user','Pat'),
 (3,'Nope','Lost',1,null,1,'Bard',null,null,null,null,null,'p1user','Pat'),
 (4,'Curse','Ghosty',2,null,2,'Monk',null,null,null,null,'TBD','ghost','G'),
 (5,'Curse','Odd',4,null,3,'Cleric','Life',null,null,null,'Weird','p2user','Quinn'),
 (6,'Curse','Half',3,null,2,'Ranger',null,null,'Druid',null,null,'p2user','Quinn'),
 (8,'Curse','Faded',2,null,2,'Sorcerer',null,null,null,null,'Inactive','p2user','Quinn')"
q "insert into auth.users (id,email,raw_user_meta_data, raw_app_meta_data) values
 ('${U}1','p1@x','{\"full_name\":\"p1user\",\"provider_id\":\"333\"}','{\"provider\":\"discord\"}'),
 ('${U}2','p2@x','{\"full_name\":\"p2user\",\"provider_id\":\"444\"}','{\"provider\":\"discord\"}'),
 ('${U}3','p3@x',null,'{\"provider\":\"discord\"}')"
t "import results after login"; psql -d t -c "select source_row, state, attached_profile_id is not null as attached, message from character_import order by source_row"
t "player reads import table (expect 0)"; as 1 "select count(*) from character_import"
t "player calls attach_import_row (expect NOT_ALLOWED)"; as 1 "select attach_import_row((select id from character_import where source_row=4),'${U}3')"
t "player calls internal attach (expect permission denied)"; as 1 "select private.attach_import_row_internal((select id from character_import where source_row=4),'${U}1')"
t "admin attaches ghost row to p3 by hand (expect attached)"; as a "select attach_import_row((select id from character_import where source_row=4),'${U}3')"
q "insert into character_import(source_row,campaign_name,character_name,class1_level,class1,participation_status,discord_name) values (7,'Curse','Late',1,'Paladin','TBD','P2USER')"
t "late row: player runs attach_pending_imports (expect NOT_ALLOWED)"; as 1 "select attach_pending_imports()"
t "late row: admin runs attach_pending_imports (expect 1)"; as a "select attach_pending_imports()"
t "Inactive row: character inactive, no player status from it (expect Faded|f, p2 status tbd only)"; as a "select name, active from characters where name='Faded'"; as a "select ps.key from campaign_players cp join participation_statuses ps on ps.id=cp.participation_status_id where cp.player_id='${U}2'"
t "p1 character_summary"; as 1 "select name, total_level, classes_text from character_summary order by name"

echo "=== CHARACTER CLASSES"
C1=$(q "select id from characters where name='Brin'"); C5=$(q "select id from characters where name='Odd'")
t "p1 adds Warlock 1 to Brin (expect ok)"; as 1 "insert into character_classes(character_id,position,class_name,class_level) values ('$C1',3,'Warlock',1) returning class_name"
t "p1 sets Fighter to 18, total 21 (expect TOTAL_LEVEL_OVER_20)"; as 1 "update character_classes set class_level=18 where character_id='$C1' and position=1"
t "p1 adds class to p2's character (expect RLS error)"; as 1 "insert into character_classes(character_id,position,class_name,class_level) values ('$C5',2,'Rogue',1)"
t "p1 changes subclass (expect 1)"; as 1 "update character_classes set subclass='Champion' where character_id='$C1' and position=1 returning subclass"
t "p1 swaps positions 1 and 2 in one statement (deferred unique; expect 2 rows)"; as 1 "update character_classes set position = case position when 1 then 2 else 1 end where character_id='$C1' and position in (1,2) returning class_name, position"
t "p1 deletes a class row (expect 1)"; as 1 "delete from character_classes where character_id='$C1' and class_name='Warlock' returning 1"
t "p1 deletes a character (expect permission denied)"; as 1 "delete from characters where id='$C1'"
t "p2 sees p1's classes (expect 0)"; as 2 "select count(*) from character_classes where character_id='$C1'"

echo "=== CHARACTER ACTIVE / INACTIVE"
CF=$(q "select id from characters where name='Faded'")
t "DM reads characters in own campaign (expect >= 5)"; as d "select count(*) from characters"
t "p1 reads p2's characters (expect 0)"; as 1 "select count(*) from characters where owner_id='${U}2'"
t "DM updates a character directly (expect permission/RLS: 0 rows or error)"; as d "update characters set name='X' where id='$C1' returning 1"
t "DM marks Brin inactive via function (expect f, changed_by dm)"; as d "select active, active_changed_by from set_character_active('$C1', false)"
t "p2 tries to change p1's character (expect NOT_ALLOWED)"; as 2 "select set_character_active('$C1', true)"
t "p1 changes active with plain UPDATE (expect permission denied; only set_character_active may)"; as 1 "update characters set active=true where id='$C1' returning 1"
t "p1 reactivates own character via function (expect t, changed_by p1)"; as 1 "select active, active_changed_by from set_character_active('$C1', true)"
t "p2 reactivates Faded via function (expect t)"; as 2 "select active from set_character_active('$CF', true)"
q "update characters set active=false where id='$CF'"
t "a DM of another campaign cannot (expect NOT_ALLOWED)"
q "insert into auth.users(id,raw_user_meta_data, raw_app_meta_data) values ('${U}e','{\"full_name\":\"dm2\"}','{\"provider\":\"discord\"}'); update profiles set role='dm' where id='${U}e'"
as e "insert into campaigns(name,type_id) select 'Other', id from campaign_types where key='one_shot' returning name"
as e "select set_character_active('$CF', true)"
t "other DM reads Curse characters (expect 0)"; as e "select count(*) from characters"
echo "=== DM BLOCK"
t "player blocks/unblocks own character via function (expect NOT_ALLOWED)"; as 1 "select set_character_dm_block('$C1', false)"
t "player sets dm_blocked by UPDATE (expect permission denied)"; as 1 "update characters set dm_blocked=false where id='$C1'"
t "other campaign's DM blocks (expect NOT_ALLOWED)"; as e "select set_character_dm_block('$C1', true)"
t "DM blocks Brin (expect t, dm id)"; as d "select dm_blocked, dm_blocked_by from set_character_dm_block('$C1', true)"
t "player deactivates blocked character (expect f|t)"; as 1 "select active, dm_blocked from set_character_active('$C1', false)"
t "player reactivates blocked character (expect CHARACTER_BLOCKED)"; as 1 "select set_character_active('$C1', true)"
t "DM reactivates blocked character; block stays (expect t|t)"; as d "select active, dm_blocked from set_character_active('$C1', true)"
q "insert into sessions(id,campaign_id,venue_id,table_id,starts_at,ends_at,seat_cap,status) values ('30000000-0000-0000-0000-0000000000b1','$CID','$V','$T2', (date_trunc('day', now()) + interval '17 hours' + interval '40 days'), (date_trunc('day', now()) + interval '17 hours' + interval '40 days 4 hours'),3,'published'); update sessions set priority_open_at='2025-01-01', general_open_at='2025-01-01' where id='30000000-0000-0000-0000-0000000000b1'"
t "blocked character claims (expect CHARACTER_BLOCKED)"; as 1 "select claim_seat('30000000-0000-0000-0000-0000000000b1','$C1')"
t "admin lifts block (expect f)"; as a "select dm_blocked from set_character_dm_block('$C1', false)"
q "delete from sessions where id='30000000-0000-0000-0000-0000000000b1'"
echo "=== PARTICIPATION STATUS"
t "p1 sees own status"; as 1 "select ps.label from campaign_players cp join participation_statuses ps on ps.id=cp.participation_status_id"
t "p2 sees p1's status (expect 0)"; as 2 "select count(*) from campaign_players where player_id='${U}1'"
t "anon reads campaign_players (expect permission denied)"; as anon "select count(*) from campaign_players"
t "DM sees all for campaign (expect 3: p1 regular, p2 tbd from late row, p3 tbd)"; as d "select count(*) from campaign_players"
t "p1 sets own status (expect RLS: 0 rows updated)"; as 1 "update campaign_players set participation_status_id=(select id from participation_statuses where key='regular') where player_id='${U}1' returning 1"
t "DM changes p1 to semi_regular; set_by stamped (expect dm id)"; as d "update campaign_players set participation_status_id=(select id from participation_statuses where key='semi_regular') where player_id='${U}1' returning status_set_by"

echo "=== SESSIONS: LEVELS"
t "min 5 > max 3 (expect check violation)"; as d "insert into sessions(campaign_id,venue_id,table_id,starts_at,ends_at,seat_cap,min_level,max_level) values ('$CID','$V','$T2','2028-01-01','2028-01-01 04:00',4,5,3)"
t "DM creates S1 lvl 3-6, table 1, cap 2, published"
as d "insert into sessions(id,campaign_id,venue_id,table_id,starts_at,ends_at,seat_cap,status,min_level,max_level) values
 ('30000000-0000-0000-0000-000000000001','$CID','$V','$T1', (date_trunc('day', now()) + interval '17 hours' + interval '2 days'), (date_trunc('day', now()) + interval '17 hours' + interval '2 days 4 hours'), 2,'published',3,6) returning title, min_level, max_level"
t "same table overlap (expect exclusion violation)"; as d "insert into sessions(campaign_id,venue_id,table_id,starts_at,ends_at,seat_cap,status) values ('$CID','$V','$T1', (date_trunc('day', now()) + interval '17 hours' + interval '2 days 1 hour'), (date_trunc('day', now()) + interval '17 hours' + interval '2 days 5 hours'), 4,'published')"
as d "insert into sessions(id,campaign_id,title,venue_id,table_id,starts_at,ends_at,seat_cap,status) values ('30000000-0000-0000-0000-000000000002','$CID','Side game','$V','$T2', (date_trunc('day', now()) + interval '17 hours' + interval '2 days 1 hour'), (date_trunc('day', now()) + interval '17 hours' + interval '2 days 5 hours'), 4,'published') returning title"
t "default open times, Sunday 2027-03-14 17:00 New York (expect Thu 00:00 / Sun 10:01)"
as d "insert into sessions(campaign_id,venue_id,table_id,starts_at,ends_at,seat_cap) values ('$CID','$V','$T2','2027-03-14 17:00 America/New_York','2027-03-14 21:00 America/New_York',5) returning (priority_open_at at time zone 'America/New_York'), (general_open_at at time zone 'America/New_York')"
t "morning game: 09:00 New York with 10:01 default (expect OPEN_TIME_AFTER_START)"
as d "insert into sessions(campaign_id,venue_id,table_id,starts_at,ends_at,seat_cap) values ('$CID','$V','$T2','2027-03-21 09:00 America/New_York','2027-03-21 12:00 America/New_York',5)"
t "same, with explicit open time (expect ok)"
as d "insert into sessions(campaign_id,venue_id,table_id,starts_at,ends_at,seat_cap,general_open_at) values ('$CID','$V','$T2','2027-03-21 09:00 America/New_York','2027-03-21 12:00 America/New_York',5,'2027-03-20 10:00 America/New_York') returning (priority_open_at at time zone 'America/New_York'), (general_open_at at time zone 'America/New_York')"
t "player creates session (expect RLS error)"; as 1 "insert into sessions(campaign_id,venue_id,table_id,starts_at,ends_at,seat_cap) values ('$CID','$V','$T2','2028-01-01','2028-01-02',3)"
t "player edits session (expect 0 rows)"; as 1 "update sessions set seat_cap=9 returning id"
t "drafts: player 0, DM 2"; as 1 "select count(*) from sessions where status='draft'"; as d "select count(*) from sessions where status='draft'"

echo "=== CLAIMS"
S1=30000000-0000-0000-0000-000000000001; S2=30000000-0000-0000-0000-000000000002
C2=$(q "select id from characters where name='Odd'"); C3=$(q "select id from characters where name='Ghosty'")
q "update sessions set priority_open_at=general_open_at where id='$S1'"  # nobody is a regular yet: everyone could sign up from the priority time
t "claim before general open (expect SIGNUPS_NOT_OPEN_YET)"; as 1 "select claim_seat('$S1','$C1')"
q "update sessions set priority_open_at='2025-01-01', general_open_at='2025-01-01' where id in ('$S1','$S2')"
t "someone else's character (expect CHARACTER_INVALID)"; as 1 "select claim_seat('$S1','$C2')"
t "direct insert (expect permission denied)"; as 1 "insert into signups(session_id,player_id,character_id,status) values ('$S1',auth.uid(),'$C1','confirmed')"
t "anon claim (expect permission denied)"; as anon "select claim_seat('$S1','$C1')"
t "p1 claims (confirmed)"; as 1 "select status from claim_seat('$S1','$C1','hi DM')"
t "p1 again (ALREADY_SIGNED_UP)"; as 1 "select claim_seat('$S1','$C1')"
t "p1 overlapping S2 (OVERLAPPING_SEAT)"; as 1 "select claim_seat('$S2','$C1')"
t "p2 last seat (confirmed)"; as 2 "select status from claim_seat('$S1','$C2')"
t "p3 full (SESSION_FULL)"; as 3 "select claim_seat('$S1','$C3')"
t "alternatives (Side game, 4)"; as 3 "select title, seats_left from open_overlapping_sessions('$S1')"
t "DM lowers cap to 1 (CAP_BELOW_CONFIRMED)"; as d "update sessions set seat_cap=1 where id='$S1'"
t "anon board"; as anon "select title, campaign_type_label, min_level, max_level, seats_taken, seats_left from session_board order by starts_at"
t "anon roster (no notes, no Discord names)"; as anon "select * from session_roster"
t "anon base signups (permission denied)"; as anon "select * from signups"
t "DM sees notes"; as d "select note_to_dm from signups where note_to_dm is not null"
SU1=$(q "select id from signups where player_id='${U}1'")
t "p2 cancels p1's signup (SIGNUP_NOT_FOUND)"; as 2 "select cancel_signup('$SU1')"
t "p1 cancels; p3 claims; p1 re-claims (cancelled, confirmed, SESSION_FULL)"; as 1 "select status from cancel_signup('$SU1')"; as 3 "select status from claim_seat('$S1','$C3')"; as 1 "select claim_seat('$S1','$C1')"
t "p1 takes S2 now (confirmed)"; as 1 "select status from claim_seat('$S2','$C1')"
t "cancel after start (expect SESSION_STARTED, row still confirmed)"
q "insert into sessions(id,campaign_id,venue_id,table_id,starts_at,ends_at,seat_cap,status) values ('30000000-0000-0000-0000-0000000000f9','$CID','$V','$T2', (date_trunc('day', now()) + interval '17 hours' + interval '50 days'), (date_trunc('day', now()) + interval '17 hours' + interval '50 days 4 hours'),3,'published'); update sessions set priority_open_at='2025-01-01', general_open_at='2025-01-01' where id='30000000-0000-0000-0000-0000000000f9'"
as 2 "select status from claim_seat('30000000-0000-0000-0000-0000000000f9','$C2')"
q "update sessions set starts_at=now() - interval '1 hour', ends_at=now() + interval '3 hours' where id='30000000-0000-0000-0000-0000000000f9'"
SUC=$(q "select id from signups where session_id='30000000-0000-0000-0000-0000000000f9'")
as 2 "select cancel_signup('$SUC')"; q "select status from signups where id='$SUC'"
t "cancel an already-cancelled signup (expect ALREADY_CANCELLED)"; as 1 "select cancel_signup('$SU1')"
t "inactive character (CHARACTER_INVALID)"; as 3 "select active from set_character_active('$C3', false)"; as 3 "select claim_seat('$S2','$C3')"; q "update characters set active=true"

echo "=== CAMPAIGN STATUS AND CAMPAIGN RULES (migration 20261218221020)"
t "seeded statuses (expect active:t,paused:f,inactive:f,completed:f)"; as anon "select string_agg(key||':'||allows_signups, ',' order by sort_order) from campaign_statuses"
t "existing campaign got active (expect active)"; as anon "select cs.key from campaigns c join campaign_statuses cs on cs.id=c.status_id where c.id='$CID'"
t "new campaign defaults to active (expect active)"; as d "insert into campaigns(name,type_id) select 'Fresh', id from campaign_types where key='one_shot' returning (select key from campaign_statuses where id=status_id)"
t "DM adds a status (expect RLS error)"; as d "insert into campaign_statuses(key,label) values ('x','X')"
t "admin adds a status (expect recruiting)"; as a "insert into campaign_statuses(key,label,allows_signups) values ('recruiting','Recruiting',true) returning key"
t "status in use can't be deleted (expect foreign key error)"; as a "delete from campaign_statuses where key='active'"
FRESH=$(q "select id from campaigns where name='Fresh'")
t "player adds character with no campaign (expect Drifter)"; as 1 "insert into characters(name) values ('Drifter') returning name"
t "player adds character in Fresh (expect Nomad)"; as 1 "insert into characters(name,campaign_id) values ('Nomad','$FRESH') returning name"
t "player adds same name in Curse (expect Nomad)"; as 1 "insert into characters(name,campaign_id) values ('Nomad','$CID') returning name"
t "player moves a character to another campaign (expect permission denied)"; as 1 "update characters set campaign_id='$FRESH' where name='Nomad' and campaign_id='$CID' returning 1"
q "insert into sessions(id,campaign_id,venue_id,table_id,starts_at,ends_at,seat_cap,status) values ('30000000-0000-0000-0000-0000000000e1','$CID','$V','$T2', (date_trunc('day', now()) + interval '17 hours' + interval '50 days'), (date_trunc('day', now()) + interval '17 hours' + interval '50 days 4 hours'),4,'published'); update sessions set priority_open_at='2025-01-01', general_open_at='2025-01-01' where id='30000000-0000-0000-0000-0000000000e1'"
t "Fresh character claims a Curse session (expect CHARACTER_WRONG_CAMPAIGN)"; as 1 "select claim_seat('30000000-0000-0000-0000-0000000000e1',(select id from characters where name='Nomad' and campaign_id='$FRESH'))"
t "DM pauses Curse (expect paused)"; as d "update campaigns set status_id=(select id from campaign_statuses where key='paused') where id='$CID' returning (select key from campaign_statuses where id=status_id)"
t "claim in a paused campaign (expect CAMPAIGN_NOT_OPEN)"; as 1 "select claim_seat('30000000-0000-0000-0000-0000000000e1',(select id from characters where name='Nomad' and campaign_id='$CID'))"
t "player changes campaign status (expect 0 rows)"; as 1 "update campaigns set status_id=(select id from campaign_statuses where key='active') where id='$CID' returning 1"
t "DM reactivates Curse; claim works (expect active, confirmed)"; as d "update campaigns set status_id=(select id from campaign_statuses where key='active') where id='$CID' returning (select key from campaign_statuses where id=status_id)"; as 1 "select status from claim_seat('30000000-0000-0000-0000-0000000000e1',(select id from characters where name='Nomad' and campaign_id='$CID'))"
q "delete from signups where session_id='30000000-0000-0000-0000-0000000000e1'; delete from sessions where id='30000000-0000-0000-0000-0000000000e1'"

echo "=== CONCURRENCY"
q "insert into sessions(id,campaign_id,venue_id,table_id,starts_at,ends_at,seat_cap,status) values
('30000000-0000-0000-0000-000000000003','$CID','$V','$T1', (date_trunc('day', now()) + interval '17 hours' + interval '10 days'), (date_trunc('day', now()) + interval '17 hours' + interval '10 days 4 hours'),1,'published'),
('30000000-0000-0000-0000-000000000004','$CID','$V','$T1', (date_trunc('day', now()) + interval '17 hours' + interval '20 days'), (date_trunc('day', now()) + interval '17 hours' + interval '20 days 4 hours'),5,'published'),
('30000000-0000-0000-0000-000000000005','$CID','$V','$T2', (date_trunc('day', now()) + interval '17 hours' + interval '20 days 2 hours'), (date_trunc('day', now()) + interval '17 hours' + interval '20 days 6 hours'),5,'published'),
('30000000-0000-0000-0000-000000000006','$CID','$V','$T1', (date_trunc('day', now()) + interval '17 hours' + interval '30 days'), (date_trunc('day', now()) + interval '17 hours' + interval '30 days 4 hours'),6,'published');
update sessions set priority_open_at='2025-01-01', general_open_at='2025-01-01';"
tx() { echo "begin; set local role authenticated; set local request.jwt.claim.sub='${U}$1'; select 'claimed', status from claim_seat('$2','$3'); select pg_sleep($4); commit;" | $P 2>&1 | grep -E 'claimed|ERROR' | sed "s/^/   [$1] /"; }
t "last-seat race: p2 holds lock 3s, p3 tries (expect p2 claimed, p3 SESSION_FULL)"
tx 2 30000000-0000-0000-0000-000000000003 $C2 3 & sleep 1; tx 3 30000000-0000-0000-0000-000000000003 $C3 0; wait
t "same player, overlapping sessions at once (expect claimed, OVERLAPPING_SEAT)"
tx 2 30000000-0000-0000-0000-000000000004 $C2 3 & sleep 1; tx 2 30000000-0000-0000-0000-000000000005 $C2 0; wait
q "insert into auth.users(id) select ('00000000-0000-0000-0001-'||lpad(g::text,12,'0'))::uuid from generate_series(1,40) g;
   insert into characters(owner_id,name,campaign_id) select id,'Hero','$CID' from profiles where id::text like '00000000-0000-0000-0001-%';"
t "40 simultaneous claims on 6 seats (expect 6 confirmed, 34 SESSION_FULL)"
for g in $(seq 1 40); do UU=00000000-0000-0000-0001-$(printf %012d $g)
 ( $P -c "set role authenticated; set request.jwt.claim.sub='$UU'; select status from claim_seat('30000000-0000-0000-0000-000000000006',(select id from characters where owner_id='$UU'));" 2>&1 | grep -oE 'confirmed|ERROR: .*' ) &
done | sort | uniq -c; wait
t "confirmed rows in DB (expect 6)"; q "select count(*) from signups where session_id='30000000-0000-0000-0000-000000000006' and status='confirmed'"
