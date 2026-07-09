-- Snapshot of schoolday/backend/schema.sql at schoolday@75d625b (2026-07-08).
-- Generated in the code repo via `pnpm db:dump`; do not edit here.

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;


CREATE SCHEMA IF NOT EXISTS "public";


ALTER SCHEMA "public" OWNER TO "pg_database_owner";


COMMENT ON SCHEMA "public" IS 'standard public schema';



CREATE TYPE "public"."alert_kind" AS ENUM (
    'schoolwork_complete',
    'behind_state_standard',
    'bypass_attempted',
    'assignment_returned',
    'limited_guardian_action',
    'invitation_received',
    'temporary_block_expired'
);


ALTER TYPE "public"."alert_kind" OWNER TO "postgres";


CREATE TYPE "public"."allowlist_decision" AS ENUM (
    'allow',
    'block'
);


ALTER TYPE "public"."allowlist_decision" OWNER TO "postgres";


CREATE TYPE "public"."allowlist_rule_kind" AS ENUM (
    'domain',
    'domain_glob',
    'url_regex',
    'app_bundle_id',
    'app_path',
    'app_signature',
    'app_name'
);


ALTER TYPE "public"."allowlist_rule_kind" OWNER TO "postgres";


CREATE TYPE "public"."assignment_event_kind" AS ENUM (
    'started',
    'moved_away',
    'returned_to',
    'finished',
    'parent_returned',
    'parent_approved'
);


ALTER TYPE "public"."assignment_event_kind" OWNER TO "postgres";


CREATE TYPE "public"."assignment_status" AS ENUM (
    'pending',
    'in_progress',
    'done',
    'returned'
);


ALTER TYPE "public"."assignment_status" OWNER TO "postgres";


CREATE TYPE "public"."bypass_event_kind" AS ENUM (
    'vpn_detected',
    'alt_browser_launched',
    'blocked_app_launch',
    'dns_override',
    'extension_disabled',
    'agent_killed',
    'hosts_modified',
    'app_inventory_tampered',
    'hosts_baseline_unfamiliar',
    'manual_parent_observed',
    'screen_capture_permission_denied',
    'doh_enabled',
    'autostart_disabled'
);


ALTER TYPE "public"."bypass_event_kind" OWNER TO "postgres";


CREATE TYPE "public"."device_platform" AS ENUM (
    'macos',
    'windows',
    'linux'
);


ALTER TYPE "public"."device_platform" OWNER TO "postgres";


CREATE TYPE "public"."guardianship_kind" AS ENUM (
    'parent',
    'teacher',
    'observer',
    'limited'
);


ALTER TYPE "public"."guardianship_kind" OWNER TO "postgres";


CREATE TYPE "public"."invitation_status" AS ENUM (
    'pending',
    'accepted',
    'declined',
    'revoked',
    'expired'
);


ALTER TYPE "public"."invitation_status" OWNER TO "postgres";


CREATE TYPE "public"."manual_hours_source" AS ENUM (
    'manual_kid',
    'manual_parent'
);


ALTER TYPE "public"."manual_hours_source" OWNER TO "postgres";


CREATE TYPE "public"."mode_kind" AS ENUM (
    'schoolwork',
    'free',
    'off_hours'
);


ALTER TYPE "public"."mode_kind" OWNER TO "postgres";


CREATE TYPE "public"."tenant_role" AS ENUM (
    'owner',
    'admin',
    'member'
);


ALTER TYPE "public"."tenant_role" OWNER TO "postgres";


CREATE TYPE "public"."url_subject_rule_kind" AS ENUM (
    'domain',
    'domain_glob',
    'url_regex'
);


ALTER TYPE "public"."url_subject_rule_kind" OWNER TO "postgres";


CREATE TYPE "public"."user_kind" AS ENUM (
    'parent',
    'teacher',
    'kid'
);


ALTER TYPE "public"."user_kind" OWNER TO "postgres";


CREATE TYPE "public"."youtube_allowlist_kind" AS ENUM (
    'video_id',
    'channel_id',
    'channel_handle',
    'playlist_id'
);


ALTER TYPE "public"."youtube_allowlist_kind" OWNER TO "postgres";

SET default_tablespace = '';

SET default_table_access_method = "heap";


CREATE TABLE IF NOT EXISTS "public"."invitations" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "kid_id" "uuid",
    "invited_email" "public"."citext" NOT NULL,
    "invited_kind" "public"."guardianship_kind" NOT NULL,
    "default_priority" integer DEFAULT 1 NOT NULL,
    "invited_by_user_id" "uuid" NOT NULL,
    "status" "public"."invitation_status" DEFAULT 'pending'::"public"."invitation_status" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "expires_at" timestamp with time zone DEFAULT ("now"() + '14 days'::interval) NOT NULL,
    "responded_at" timestamp with time zone,
    "responded_by_user_id" "uuid",
    "note" "text",
    "link_token" "text",
    CONSTRAINT "invitations_email_or_token" CHECK ((("status" <> 'pending'::"public"."invitation_status") OR (COALESCE(("invited_email")::"text", ''::"text") <> ''::"text") OR ("link_token" IS NOT NULL))),
    CONSTRAINT "invitations_kid_required_for_limited" CHECK ((("invited_kind" <> 'limited'::"public"."guardianship_kind") OR ("kid_id" IS NOT NULL)))
);


ALTER TABLE "public"."invitations" OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."_inv_target_kids"("p_inv" "public"."invitations") RETURNS TABLE("kid_id" "uuid")
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
begin
  if p_inv.kid_id is not null then
    return query select p_inv.kid_id;
  elsif exists (select 1 from invitation_kids ik where ik.invitation_id = p_inv.id) then
    return query
      select ik.kid_id from invitation_kids ik where ik.invitation_id = p_inv.id;
  else
    return query
      select k.id from public.kids k where k.tenant_id = p_inv.tenant_id;
  end if;
end;
$$;


ALTER FUNCTION "public"."_inv_target_kids"("p_inv" "public"."invitations") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."accept_invitation"("p_invitation_id" "uuid") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'auth'
    AS $$
declare
  v_auth_uid uuid := auth.uid();
  v_auth_email text;
  v_inv invitations%rowtype;
  v_user_id uuid;
  v_user_kind user_kind;
begin
  if v_auth_uid is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  select email into v_auth_email from auth.users where id = v_auth_uid;

  select * into v_inv from invitations where id = p_invitation_id for update;
  if v_inv.id is null then
    raise exception 'invitation not found' using errcode = 'P0002';
  end if;
  if lower(v_inv.invited_email) <> lower(coalesce(v_auth_email, '')) then
    raise exception 'this invitation is for someone else' using errcode = '42501';
  end if;
  if v_inv.status <> 'pending' then
    raise exception 'invitation is %', v_inv.status using errcode = '22023';
  end if;
  if v_inv.expires_at <= now() then
    update invitations set status = 'expired' where id = p_invitation_id;
    raise exception 'invitation has expired' using errcode = '22023';
  end if;

  select id into v_user_id from public.users where auth_user_id = v_auth_uid;
  if v_user_id is null then
    v_user_kind := case v_inv.invited_kind when 'parent' then 'parent' else 'teacher' end;
    insert into public.users (auth_user_id, email, display_name, kind)
    values (v_auth_uid, v_auth_email,
            split_part(v_auth_email, '@', 1), v_user_kind)
    returning id into v_user_id;
  end if;

  insert into tenant_memberships (tenant_id, user_id, role)
  values (v_inv.tenant_id, v_user_id, 'member')
  on conflict (tenant_id, user_id) do nothing;

  insert into guardianships (kid_id, user_id, kind, default_priority)
  select t.kid_id, v_user_id, v_inv.invited_kind, v_inv.default_priority
    from public._inv_target_kids(v_inv) t
  on conflict (kid_id, user_id) do update
    set kind = excluded.kind,
        default_priority = excluded.default_priority;

  update invitations
     set status = 'accepted',
         responded_at = now(),
         responded_by_user_id = v_user_id
   where id = p_invitation_id;

  insert into alerts (tenant_id, recipient_user_id, kind, payload)
  values (v_inv.tenant_id, v_inv.invited_by_user_id, 'invitation_received',
          jsonb_build_object('invitation_id', p_invitation_id,
                             'event', 'accepted',
                             'invitee_user_id', v_user_id));

  return v_user_id;
end;
$$;


ALTER FUNCTION "public"."accept_invitation"("p_invitation_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."add_app_to_schoolwork_allowlist"("p_kid_id" "uuid", "p_app_id" "uuid") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_caller uuid := public.app_user_id();
  v_allowlist_id uuid;
  v_kind allowlist_rule_kind;
  v_pattern text;
  v_display_name text;
  v_rule_id uuid;
begin
  if v_caller is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  if not public.is_guardian(p_kid_id) then
    raise exception 'not authorized' using errcode = '42501';
  end if;
  if not exists (
    select 1 from installed_apps ia
      join devices d on d.id = ia.device_id
     where ia.id = p_app_id and d.kid_id = p_kid_id
  ) then
    raise exception 'app does not belong to this kid' using errcode = '42501';
  end if;

  v_allowlist_id := public.ensure_kid_allowlist(p_kid_id, 'schoolwork');
  select o_kind, o_pattern, o_display_name
    into v_kind, v_pattern, v_display_name
  from public.pick_rule_kind_for_app(p_app_id);

  -- Idempotent: don't duplicate an existing allow for the same identifier.
  select id into v_rule_id
    from allowlist_rules
   where allowlist_id = v_allowlist_id
     and kind = v_kind
     and pattern = v_pattern
     and decision = 'allow'
     and expires_at is null
   limit 1;

  if v_rule_id is not null then
    return v_rule_id;
  end if;

  insert into allowlist_rules
    (allowlist_id, kind, pattern, decision, priority, decided_by_user_id)
  values
    (v_allowlist_id, v_kind, v_pattern, 'allow', 50, v_caller)
  returning id into v_rule_id;

  return v_rule_id;
end;
$$;


ALTER FUNCTION "public"."add_app_to_schoolwork_allowlist"("p_kid_id" "uuid", "p_app_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."add_limited_guardian"("p_kid_id" "uuid", "p_email" "text", "p_display_name" "text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'auth'
    AS $$
declare
  v_caller uuid := public.app_user_id();
  v_tenant_id uuid;
  v_auth_user_id uuid;
  v_user_id uuid;
begin
  if v_caller is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  if not exists (
    select 1 from public.guardianships g
    where g.kid_id = p_kid_id and g.user_id = v_caller and g.kind = 'parent'
  ) then
    raise exception 'only parent-kind guardians can add limited guardians'
      using errcode = '42501';
  end if;
  select tenant_id into v_tenant_id from public.kids where id = p_kid_id;
  if v_tenant_id is null then
    raise exception 'kid not found' using errcode = 'P0002';
  end if;

  select id into v_auth_user_id from auth.users where lower(email) = lower(p_email);
  if v_auth_user_id is null then
    raise exception 'invitee has not signed up yet (email %)', p_email
      using errcode = 'P0002';
  end if;

  select id into v_user_id from public.users where auth_user_id = v_auth_user_id;
  if v_user_id is null then
    insert into public.users (auth_user_id, email, display_name, kind)
    values (v_auth_user_id, p_email, p_display_name, 'teacher')
    returning id into v_user_id;
  end if;

  insert into public.tenant_memberships (tenant_id, user_id, role)
  values (v_tenant_id, v_user_id, 'member')
  on conflict (tenant_id, user_id) do nothing;

  insert into public.guardianships (kid_id, user_id, kind, default_priority)
  values (p_kid_id, v_user_id, 'limited', 0)
  on conflict (kid_id, user_id) do update
    set kind = 'limited', default_priority = 0;

  return v_user_id;
end;
$$;


ALTER FUNCTION "public"."add_limited_guardian"("p_kid_id" "uuid", "p_email" "text", "p_display_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."add_temporary_app_block"("p_kid_id" "uuid", "p_app_id" "uuid", "p_duration_seconds" integer, "p_note" "text" DEFAULT NULL::"text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_caller uuid := public.app_user_id();
  v_allowlist_id uuid;
  v_kind allowlist_rule_kind;
  v_pattern text;
  v_display_name text;
  v_rule_id uuid;
  v_expires_at timestamptz;
begin
  if v_caller is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  if not public.is_guardian(p_kid_id) then
    raise exception 'not authorized' using errcode = '42501';
  end if;
  if p_duration_seconds is null or p_duration_seconds <= 0 then
    raise exception 'duration must be positive' using errcode = '22023';
  end if;
  if p_duration_seconds > 60 * 60 * 24 * 30 then
    raise exception 'duration cannot exceed 30 days' using errcode = '22023';
  end if;
  if not exists (
    select 1 from installed_apps ia
      join devices d on d.id = ia.device_id
     where ia.id = p_app_id and d.kid_id = p_kid_id
  ) then
    raise exception 'app does not belong to this kid' using errcode = '42501';
  end if;

  v_allowlist_id := public.ensure_kid_allowlist(p_kid_id, 'free');
  select o_kind, o_pattern, o_display_name
    into v_kind, v_pattern, v_display_name
  from public.pick_rule_kind_for_app(p_app_id);

  v_expires_at := now() + make_interval(secs => p_duration_seconds);

  insert into allowlist_rules
    (allowlist_id, kind, pattern, decision, priority,
     expires_at, decided_by_user_id)
  values
    (v_allowlist_id, v_kind, v_pattern, 'block', 20,
     v_expires_at, v_caller)
  returning id into v_rule_id;

  return v_rule_id;
end;
$$;


ALTER FUNCTION "public"."add_temporary_app_block"("p_kid_id" "uuid", "p_app_id" "uuid", "p_duration_seconds" integer, "p_note" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."add_youtube_allowlist"("p_kid_id" "uuid", "p_kind" "public"."youtube_allowlist_kind", "p_value" "text", "p_label" "text" DEFAULT NULL::"text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions'
    AS $$
declare
  v_caller uuid := public.app_user_id();
  v_tenant_id uuid;
  v_id uuid;
  v_existing_id uuid;
  v_existing_decider uuid;
begin
  if v_caller is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  if not public.is_guardian(p_kid_id) then
    raise exception 'not authorized' using errcode = '42501';
  end if;
  perform public.require_can_act(v_caller, p_kid_id);

  select tenant_id into v_tenant_id from kids where id = p_kid_id;
  if v_tenant_id is null then
    raise exception 'kid not found' using errcode = 'P0002';
  end if;

  select id, decided_by_user_id into v_existing_id, v_existing_decider
  from youtube_allowlist
  where kid_id = p_kid_id and kind = p_kind and value = p_value;

  if v_existing_id is not null then
    perform public.require_priority_override(v_caller, v_existing_decider, p_kid_id);
    update youtube_allowlist
       set label = p_label,
           decided_by_user_id = v_caller
     where id = v_existing_id;
    perform public.audit_limited_action(v_caller, p_kid_id, 'add_youtube_allowlist',
      jsonb_build_object('id', v_existing_id, 'kind', p_kind, 'value', p_value));
    return v_existing_id;
  end if;

  insert into youtube_allowlist (tenant_id, kid_id, kind, value, label, decided_by_user_id)
  values (v_tenant_id, p_kid_id, p_kind, p_value, p_label, v_caller)
  returning id into v_id;
  perform public.audit_limited_action(v_caller, p_kid_id, 'add_youtube_allowlist',
    jsonb_build_object('id', v_id, 'kind', p_kind, 'value', p_value));
  return v_id;
end;
$$;


ALTER FUNCTION "public"."add_youtube_allowlist"("p_kid_id" "uuid", "p_kind" "public"."youtube_allowlist_kind", "p_value" "text", "p_label" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."app_user_id"() RETURNS "uuid"
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
  select id from public.users where auth_user_id = auth.uid() limit 1;
$$;


ALTER FUNCTION "public"."app_user_id"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."approve_assignment"("p_assignment_id" "uuid", "p_note" "text" DEFAULT NULL::"text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_caller uuid := public.app_user_id();
  v_kid_id uuid;
  v_tenant_id uuid;
  v_last_decider uuid;
begin
  if v_caller is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  select kid_id, tenant_id into v_kid_id, v_tenant_id from assignments where id = p_assignment_id;
  if v_kid_id is null then
    raise exception 'assignment not found' using errcode = 'P0002';
  end if;
  if not public.is_guardian(v_kid_id) then
    raise exception 'not authorized' using errcode = '42501';
  end if;
  perform public.require_can_act(v_caller, v_kid_id);

  select decided_by_user_id into v_last_decider
    from assignment_events
    where assignment_id = p_assignment_id
      and kind in ('parent_returned', 'parent_approved')
      and decided_by_user_id is not null
    order by occurred_at desc limit 1;
  perform public.require_priority_override(v_caller, v_last_decider, v_kid_id);

  update assignments set status = 'done', updated_at = now() where id = p_assignment_id;

  insert into assignment_events
    (tenant_id, assignment_id, kid_id, kind, note, decided_by_user_id)
  values
    (v_tenant_id, p_assignment_id, v_kid_id, 'parent_approved', p_note, v_caller);

  perform public.audit_limited_action(v_caller, v_kid_id, 'approve_assignment',
    jsonb_build_object('assignment_id', p_assignment_id));
end;
$$;


ALTER FUNCTION "public"."approve_assignment"("p_assignment_id" "uuid", "p_note" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."audit_limited_action"("p_actor" "uuid", "p_kid_id" "uuid", "p_action" "text", "p_payload" "jsonb" DEFAULT '{}'::"jsonb") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_kind guardianship_kind;
  v_tenant_id uuid;
begin
  select kind into v_kind
    from public.guardianships
   where user_id = p_actor and kid_id = p_kid_id;
  if v_kind is null or v_kind <> 'limited' then
    return;
  end if;
  select tenant_id into v_tenant_id from public.kids where id = p_kid_id;
  insert into public.alerts (tenant_id, recipient_user_id, kind, payload)
  select v_tenant_id, g.user_id, 'limited_guardian_action',
         jsonb_build_object(
           'action', p_action,
           'actor_user_id', p_actor,
           'kid_id', p_kid_id
         ) || p_payload
    from public.guardianships g
   where g.kid_id = p_kid_id
     and g.kind = 'parent';
end;
$$;


ALTER FUNCTION "public"."audit_limited_action"("p_actor" "uuid", "p_kid_id" "uuid", "p_action" "text", "p_payload" "jsonb") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."auth_email"() RETURNS "text"
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO 'public', 'auth'
    AS $$
  select email::text from auth.users where id = auth.uid();
$$;


ALTER FUNCTION "public"."auth_email"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."bootstrap_tenant"("p_tenant_name" "text", "p_display_name" "text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_auth_uid uuid := auth.uid();
  v_user_id uuid;
  v_tenant_id uuid;
  v_subj_math uuid;
  v_subj_science uuid;
  v_subj_language uuid;
  v_subj_history uuid;
  v_subj_reading uuid;
begin
  if v_auth_uid is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;

  -- Create or fetch the user row for this auth user.
  insert into users (auth_user_id, email, display_name, kind)
  values (
    v_auth_uid,
    (select email from auth.users where id = v_auth_uid),
    p_display_name,
    'parent'
  )
  on conflict (auth_user_id) do update set display_name = excluded.display_name
  returning id into v_user_id;

  -- Create the tenant and the owner membership.
  insert into tenants (name, owner_user_id)
  values (p_tenant_name, v_user_id)
  returning id into v_tenant_id;

  insert into tenant_memberships (tenant_id, user_id, role)
  values (v_tenant_id, v_user_id, 'owner');

  -- Seed default subjects.
  insert into subjects (tenant_id, name, color) values
    (v_tenant_id, 'Math',     '#2563eb'),
    (v_tenant_id, 'Science',  '#16a34a'),
    (v_tenant_id, 'Language', '#dc2626'),
    (v_tenant_id, 'History',  '#ca8a04'),
    (v_tenant_id, 'Reading',  '#9333ea'),
    (v_tenant_id, 'Writing',  '#0891b2'),
    (v_tenant_id, 'Art',      '#db2777'),
    (v_tenant_id, 'PE',       '#65a30d');

  select id into v_subj_math     from subjects where tenant_id = v_tenant_id and name = 'Math';
  select id into v_subj_science  from subjects where tenant_id = v_tenant_id and name = 'Science';
  select id into v_subj_language from subjects where tenant_id = v_tenant_id and name = 'Language';
  select id into v_subj_history  from subjects where tenant_id = v_tenant_id and name = 'History';
  select id into v_subj_reading  from subjects where tenant_id = v_tenant_id and name = 'Reading';

  -- Seed URL->subject rules from design.md examples.
  insert into url_subject_rules (tenant_id, kind, pattern, subject_id, priority) values
    (v_tenant_id, 'domain_glob', 'khanacademy.org/math/*',     v_subj_math,     10),
    (v_tenant_id, 'domain_glob', 'khanacademy.org/science/*',  v_subj_science,  10),
    (v_tenant_id, 'domain_glob', 'khanacademy.org/humanities/*', v_subj_history, 10),
    (v_tenant_id, 'domain_glob', 'khanacademy.org/ela/*',      v_subj_reading,  10),
    (v_tenant_id, 'domain_glob', 'khanacademy.org/computing/*', v_subj_math,    20),
    (v_tenant_id, 'domain_glob', 'ixl.com/math/*',             v_subj_math,     10),
    (v_tenant_id, 'domain_glob', 'ixl.com/ela/*',              v_subj_language, 10),
    (v_tenant_id, 'domain_glob', 'ixl.com/science/*',          v_subj_science,  10),
    (v_tenant_id, 'domain_glob', 'ixl.com/social-studies/*',   v_subj_history,  10),
    (v_tenant_id, 'domain',      'duolingo.com',               v_subj_language, 10),
    (v_tenant_id, 'domain',      'prodigygame.com',            v_subj_math,     20),
    (v_tenant_id, 'domain',      'beastacademy.com',           v_subj_math,     20),
    (v_tenant_id, 'domain',      'wikipedia.org',              v_subj_reading,  90);
  -- docs.google.com intentionally not seeded -- design.md says parent picks
  -- the default subject for unclassified Google Docs.

  return v_tenant_id;
end;
$$;


ALTER FUNCTION "public"."bootstrap_tenant"("p_tenant_name" "text", "p_display_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."can_override"("p_actor" "uuid", "p_decider" "uuid", "p_kid_id" "uuid") RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
  select
    p_decider is null
    or p_actor = p_decider
    or public.current_priority_for(p_actor, p_kid_id)
       > public.current_priority_for(p_decider, p_kid_id);
$$;


ALTER FUNCTION "public"."can_override"("p_actor" "uuid", "p_decider" "uuid", "p_kid_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."claim_invitation_by_token"("p_token" "text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'auth'
    AS $$
declare
  v_auth_uid uuid := auth.uid();
  v_auth_email text;
  v_inv invitations%rowtype;
  v_user_id uuid;
  v_user_kind user_kind;
begin
  if v_auth_uid is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  select email into v_auth_email from auth.users where id = v_auth_uid;

  select * into v_inv from invitations
   where link_token = p_token
   for update;
  if v_inv.id is null then
    raise exception 'invitation link is invalid' using errcode = 'P0002';
  end if;
  if v_inv.status <> 'pending' then
    raise exception 'invitation is %', v_inv.status using errcode = '22023';
  end if;
  if v_inv.expires_at <= now() then
    update invitations set status = 'expired' where id = v_inv.id;
    raise exception 'invitation has expired' using errcode = '22023';
  end if;

  select id into v_user_id from public.users where auth_user_id = v_auth_uid;
  if v_user_id is null then
    v_user_kind := case v_inv.invited_kind when 'parent' then 'parent' else 'teacher' end;
    insert into public.users (auth_user_id, email, display_name, kind)
    values (v_auth_uid, v_auth_email,
            split_part(v_auth_email, '@', 1), v_user_kind)
    returning id into v_user_id;
  end if;

  insert into tenant_memberships (tenant_id, user_id, role)
  values (v_inv.tenant_id, v_user_id, 'member')
  on conflict (tenant_id, user_id) do nothing;

  insert into guardianships (kid_id, user_id, kind, default_priority)
  select t.kid_id, v_user_id, v_inv.invited_kind, v_inv.default_priority
    from public._inv_target_kids(v_inv) t
  on conflict (kid_id, user_id) do update
    set kind = excluded.kind,
        default_priority = excluded.default_priority;

  update invitations
     set status = 'accepted',
         responded_at = now(),
         responded_by_user_id = v_user_id,
         link_token = null
   where id = v_inv.id;

  insert into alerts (tenant_id, recipient_user_id, kind, payload)
  values (v_inv.tenant_id, v_inv.invited_by_user_id, 'invitation_received',
          jsonb_build_object('invitation_id', v_inv.id,
                             'event', 'accepted_via_link',
                             'invitee_user_id', v_user_id));

  return v_user_id;
end;
$$;


ALTER FUNCTION "public"."claim_invitation_by_token"("p_token" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."clear_device_quit_pin"("p_device_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_kid_id uuid;
  v_tenant_id uuid;
  v_user_id uuid;
begin
  v_user_id := public.app_user_id();
  if v_user_id is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select d.kid_id, d.tenant_id into v_kid_id, v_tenant_id
    from devices d where d.id = p_device_id;
  if v_kid_id is null then
    raise exception 'device not found' using errcode = '42501';
  end if;
  if not exists (
    select 1 from guardianships g
    where g.kid_id = v_kid_id
      and g.user_id = v_user_id
      and g.kind = 'parent'
  ) then
    raise exception 'device not found' using errcode = '42501';
  end if;

  update devices
    set quit_pin_hash = null,
        quit_pin_set_at = null
    where id = p_device_id;

  perform public.write_audit(
    v_tenant_id, v_user_id, 'clear_device_quit_pin',
    'device', p_device_id,
    jsonb_build_object('kid_id', v_kid_id)
  );
end;
$$;


ALTER FUNCTION "public"."clear_device_quit_pin"("p_device_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."consume_install_token"("p_install_token" "text", "p_public_key" "text", "p_platform" "public"."device_platform", "p_agent_version" "text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_device_id uuid;
  v_issued_at timestamptz;
begin
  select id, install_token_issued_at into v_device_id, v_issued_at
    from devices
   where install_token = p_install_token
     and install_token_consumed_at is null
     and revoked_at is null
   for update;

  if v_device_id is null then
    raise exception 'invalid or already-consumed install token' using errcode = '42501';
  end if;

  -- TTL check. Treat a null issued_at as "rejection-safe" (the
  -- expected path always populates it via issue_install_token);
  -- if it's somehow missing the conservative move is to reject
  -- rather than honor an unbounded token.
  if v_issued_at is null
     or now() - v_issued_at > interval '24 hours' then
    raise exception 'install token expired (24h TTL)' using errcode = '42501';
  end if;

  update devices
     set public_key                = p_public_key,
         platform                  = p_platform,
         agent_version             = p_agent_version,
         install_token_consumed_at = now(),
         last_seen_at              = now()
   where id = v_device_id;

  return v_device_id;
end;
$$;


ALTER FUNCTION "public"."consume_install_token"("p_install_token" "text", "p_public_key" "text", "p_platform" "public"."device_platform", "p_agent_version" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."create_device"("p_kid_id" "uuid", "p_name" "text", "p_platform" "public"."device_platform") RETURNS TABLE("device_id" "uuid", "install_token" "text")
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions'
    AS $$
declare
  v_tenant_id uuid;
  v_token text;
  v_device_id uuid;
begin
  if not public.is_guardian(p_kid_id) then
    raise exception 'not authorized' using errcode = '42501';
  end if;

  select tenant_id into v_tenant_id from kids where id = p_kid_id;
  if v_tenant_id is null then
    raise exception 'kid not found' using errcode = 'P0002';
  end if;

  v_token := encode(gen_random_bytes(32), 'base64');

  insert into devices (tenant_id, kid_id, name, platform,
                       install_token, install_token_issued_at)
  values (v_tenant_id, p_kid_id, p_name, p_platform,
          v_token, now())
  returning id into v_device_id;

  device_id := v_device_id;
  install_token := v_token;
  return next;
end;
$$;


ALTER FUNCTION "public"."create_device"("p_kid_id" "uuid", "p_name" "text", "p_platform" "public"."device_platform") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."create_invitation"("p_invited_email" "text", "p_invited_kind" "public"."guardianship_kind", "p_default_priority" integer DEFAULT 1, "p_note" "text" DEFAULT NULL::"text", "p_via_link" boolean DEFAULT false, "p_kid_id" "uuid" DEFAULT NULL::"uuid", "p_kid_ids" "uuid"[] DEFAULT NULL::"uuid"[]) RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'auth', 'extensions'
    AS $$
declare
  v_caller uuid := public.app_user_id();
  v_tenant_id uuid;
  v_id uuid;
  v_token text;
  v_single_kid uuid;
  v_kids uuid[];
begin
  if v_caller is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  if p_invited_kind not in ('parent', 'limited', 'teacher', 'observer') then
    raise exception 'invalid invited_kind' using errcode = '22023';
  end if;
  if not p_via_link and (p_invited_email is null or p_invited_email = '') then
    raise exception 'email-bound invites require an email' using errcode = '22023';
  end if;

  -- Normalise the kid selection: collapse p_kid_id + p_kid_ids into a
  -- single canonical form.
  if p_kid_id is not null and p_kid_ids is not null
     and array_length(p_kid_ids, 1) > 0
     and not (p_kid_id = any(p_kid_ids)) then
    raise exception 'p_kid_id and p_kid_ids disagree' using errcode = '22023';
  end if;
  v_kids := coalesce(
    p_kid_ids,
    case when p_kid_id is not null then array[p_kid_id] end
  );

  if p_invited_kind = 'limited' then
    if v_kids is null or array_length(v_kids, 1) <> 1 then
      raise exception 'limited invites require exactly one kid' using errcode = '22023';
    end if;
    v_single_kid := v_kids[1];
    if not exists (
      select 1 from public.guardianships g
      where g.kid_id = v_single_kid and g.user_id = v_caller and g.kind = 'parent'
    ) then
      raise exception 'only parent-kind guardians can invite' using errcode = '42501';
    end if;
    select tenant_id into v_tenant_id from public.kids where id = v_single_kid;
  else
    -- Non-limited. Resolve the tenant from any kid in v_kids, or fall
    -- back to the caller's first parent guardianship.
    if v_kids is not null and array_length(v_kids, 1) > 0 then
      select k.tenant_id into v_tenant_id
        from public.kids k
       where k.id = v_kids[1];
      -- Validate caller is parent of every selected kid in that tenant.
      if (
        select count(*) from unnest(v_kids) k(id)
      ) <> (
        select count(*) from public.guardianships g
         join public.kids k on k.id = g.kid_id
         where g.user_id = v_caller and g.kind = 'parent'
           and k.tenant_id = v_tenant_id
           and g.kid_id = any(v_kids)
      ) then
        raise exception 'one or more kid_ids are not in your household, or you are not their parent guardian'
          using errcode = '42501';
      end if;
    else
      select k.tenant_id into v_tenant_id
        from public.guardianships g
        join public.kids k on k.id = g.kid_id
       where g.user_id = v_caller and g.kind = 'parent'
       limit 1;
      if v_tenant_id is null then
        raise exception 'caller is not a parent guardian in any household'
          using errcode = '42501';
      end if;
    end if;
  end if;

  -- Idempotency: re-sending the same email-bound invite returns the
  -- existing pending row instead of spawning a duplicate. Match on
  -- (tenant, email, kind, kid set) where kid set is normalised to a
  -- sorted uuid[] -- limited uses kid_id; non-limited uses junction
  -- (or empty for tenant-wide).
  if not p_via_link then
    if p_invited_kind = 'limited' then
      select id into v_id
        from invitations
       where tenant_id = v_tenant_id
         and kid_id = v_single_kid
         and invited_kind = 'limited'
         and lower(invited_email) = lower(p_invited_email)
         and status = 'pending';
    else
      select i.id into v_id
        from invitations i
       where i.tenant_id = v_tenant_id
         and i.kid_id is null
         and i.invited_kind = p_invited_kind
         and lower(i.invited_email) = lower(p_invited_email)
         and i.status = 'pending'
         and coalesce(
               (select array_agg(ik.kid_id order by ik.kid_id)
                  from invitation_kids ik
                 where ik.invitation_id = i.id),
               '{}'::uuid[]
             ) =
             coalesce(
               (select array_agg(k order by k) from unnest(v_kids) k),
               '{}'::uuid[]
             );
    end if;
    if v_id is not null then return v_id; end if;
  end if;

  if p_via_link then
    v_token := translate(encode(gen_random_bytes(32), 'base64'), '+/=', '-_');
  end if;

  -- For non-limited single-kid invites we still write to invitation_kids
  -- and leave invitations.kid_id NULL. Limited invites go on
  -- invitations.kid_id and skip the junction.
  insert into invitations
    (tenant_id, kid_id, invited_email, invited_kind, default_priority,
     invited_by_user_id, note, link_token)
  values
    (v_tenant_id,
     case when p_invited_kind = 'limited' then v_single_kid else null end,
     coalesce(nullif(p_invited_email, ''), ''),
     p_invited_kind, p_default_priority,
     v_caller, p_note, v_token)
  returning id into v_id;

  if p_invited_kind <> 'limited' and v_kids is not null
     and array_length(v_kids, 1) > 0 then
    insert into invitation_kids (invitation_id, kid_id)
    select v_id, k from unnest(v_kids) k;
  end if;

  if not p_via_link and p_invited_email is not null and p_invited_email <> '' then
    insert into alerts (tenant_id, recipient_user_id, kind, payload)
    select v_tenant_id, u.id, 'invitation_received',
           jsonb_build_object('invitation_id', v_id,
                              'invited_kind', p_invited_kind)
      from public.users u
     where lower(u.email) = lower(p_invited_email);
  end if;

  return v_id;
end;
$$;


ALTER FUNCTION "public"."create_invitation"("p_invited_email" "text", "p_invited_kind" "public"."guardianship_kind", "p_default_priority" integer, "p_note" "text", "p_via_link" boolean, "p_kid_id" "uuid", "p_kid_ids" "uuid"[]) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."create_kid"("p_tenant_id" "uuid", "p_name" "text", "p_dob" "date" DEFAULT NULL::"date", "p_grade_level" "text" DEFAULT NULL::"text", "p_state_code" "text" DEFAULT NULL::"text", "p_extend_to_user_ids" "uuid"[] DEFAULT NULL::"uuid"[]) RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_caller_user_id uuid := public.app_user_id();
  v_kid_id uuid;
begin
  if v_caller_user_id is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  if not public.is_tenant_member(p_tenant_id) then
    raise exception 'not a member of this tenant' using errcode = '42501';
  end if;

  insert into kids (tenant_id, name, dob, grade_level, state_code)
  values (p_tenant_id, p_name, p_dob, p_grade_level, p_state_code)
  returning id into v_kid_id;

  -- Caller is always a parent guardian of the new kid.
  insert into guardianships (kid_id, user_id, kind)
  values (v_kid_id, v_caller_user_id, 'parent');

  if p_extend_to_user_ids is null then
    -- Default behaviour: extend to every existing parent-kind guardian
    -- in the tenant. Backwards-compatible with single-household setups.
    insert into guardianships (kid_id, user_id, kind, default_priority)
    select v_kid_id, g.user_id, g.kind, g.default_priority
      from guardianships g
      join kids k on k.id = g.kid_id
     where k.tenant_id = p_tenant_id
       and g.kind = 'parent'
       and g.user_id <> v_caller_user_id
     group by g.user_id, g.kind, g.default_priority
    on conflict (kid_id, user_id) do nothing;
  elsif array_length(p_extend_to_user_ids, 1) > 0 then
    -- Selective extension: only those user_ids, but each must already
    -- be a guardian of some other kid in this tenant (so it's an
    -- explicit promotion, not a backdoor for arbitrary access).
    insert into guardianships (kid_id, user_id, kind, default_priority)
    select v_kid_id, g.user_id, g.kind, g.default_priority
      from guardianships g
      join kids k on k.id = g.kid_id
     where k.tenant_id = p_tenant_id
       and g.user_id <> v_caller_user_id
       and g.user_id = any(p_extend_to_user_ids)
     group by g.user_id, g.kind, g.default_priority
    on conflict (kid_id, user_id) do nothing;
  end if;

  return v_kid_id;
end;
$$;


ALTER FUNCTION "public"."create_kid"("p_tenant_id" "uuid", "p_name" "text", "p_dob" "date", "p_grade_level" "text", "p_state_code" "text", "p_extend_to_user_ids" "uuid"[]) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."current_priority_for"("p_user_id" "uuid", "p_kid_id" "uuid", "p_at" timestamp with time zone DEFAULT "now"()) RETURNS integer
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
  with active as (
    select b.priority
    from public.guardian_priority_blocks b
    where b.user_id = p_user_id
      and b.kid_id = p_kid_id
      and (b.weekday_mask & (1 << ((extract(isodow from p_at at time zone b.timezone))::int - 1))) <> 0
      and (p_at at time zone b.timezone)::time >= b.start_local
      and (p_at at time zone b.timezone)::time <= b.end_local
  )
  select coalesce(
    (select max(priority) from active),
    (select default_priority from public.guardianships g
       where g.user_id = p_user_id and g.kid_id = p_kid_id),
    1
  );
$$;


ALTER FUNCTION "public"."current_priority_for"("p_user_id" "uuid", "p_kid_id" "uuid", "p_at" timestamp with time zone) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."decline_invitation"("p_invitation_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'auth'
    AS $$
declare
  v_auth_email text;
  v_inv invitations%rowtype;
  v_caller_user_id uuid;
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  select email into v_auth_email from auth.users where id = auth.uid();
  select * into v_inv from invitations where id = p_invitation_id for update;
  if v_inv.id is null then return; end if;
  if lower(v_inv.invited_email) <> lower(coalesce(v_auth_email, '')) then
    raise exception 'this invitation is for someone else' using errcode = '42501';
  end if;
  if v_inv.status <> 'pending' then return; end if;

  select id into v_caller_user_id from public.users where auth_user_id = auth.uid();

  update invitations
     set status = 'declined',
         responded_at = now(),
         responded_by_user_id = v_caller_user_id
   where id = p_invitation_id;

  insert into alerts (tenant_id, recipient_user_id, kind, payload)
  values (v_inv.tenant_id, v_inv.invited_by_user_id, 'invitation_received',
          jsonb_build_object('invitation_id', p_invitation_id,
                             'event', 'declined',
                             'kid_id', v_inv.kid_id));
end;
$$;


ALTER FUNCTION "public"."decline_invitation"("p_invitation_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."delete_guardian_priority_block"("p_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_caller uuid := public.app_user_id();
  v_kid_id uuid;
  v_user_id uuid;
  v_tenant_id uuid;
begin
  if v_caller is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  select kid_id, user_id, tenant_id
    into v_kid_id, v_user_id, v_tenant_id
  from guardian_priority_blocks where id = p_id;
  if v_kid_id is null then
    return;
  end if;
  if v_user_id <> v_caller and not public.has_tenant_role(v_tenant_id, array['owner','admin']::tenant_role[]) then
    raise exception 'only owners/admins can delete another guardian''s schedule'
      using errcode = '42501';
  end if;
  delete from guardian_priority_blocks where id = p_id;
end;
$$;


ALTER FUNCTION "public"."delete_guardian_priority_block"("p_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."delete_manual_hours"("p_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_kid_id uuid;
begin
  select kid_id into v_kid_id from manual_hours where id = p_id;
  if v_kid_id is null then
    return;
  end if;
  if not public.is_guardian(v_kid_id) then
    raise exception 'not authorized' using errcode = '42501';
  end if;

  delete from manual_hours where id = p_id;
end;
$$;


ALTER FUNCTION "public"."delete_manual_hours"("p_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."devices_pin_identity_columns"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
begin
  -- Only enforce against guardian-driven UPDATEs (RLS policies bind
  -- to the 'authenticated' role). Service-role / postgres updates
  -- coming from SECURITY DEFINER RPCs go through with whatever
  -- column changes they need.
  if current_user = 'authenticated' then
    if new.tenant_id is distinct from old.tenant_id then
      raise exception 'devices.tenant_id is immutable post-enrollment';
    end if;
    if new.kid_id is distinct from old.kid_id then
      raise exception 'devices.kid_id is immutable post-enrollment';
    end if;
    if new.public_key is distinct from old.public_key then
      raise exception 'devices.public_key is rotated only by consume_install_token';
    end if;
    if new.install_token is distinct from old.install_token then
      raise exception 'devices.install_token is rotated only by reissue_install_token';
    end if;
  end if;
  return new;
end;
$$;


ALTER FUNCTION "public"."devices_pin_identity_columns"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."ensure_kid_allowlist"("p_kid_id" "uuid", "p_mode_kind" "public"."mode_kind") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_tenant_id uuid;
  v_allowlist_id uuid;
  v_created boolean := false;
begin
  select tenant_id into v_tenant_id from kids where id = p_kid_id;
  if v_tenant_id is null then
    raise exception 'kid not found' using errcode = 'P0002';
  end if;

  select id into v_allowlist_id
    from allowlists
   where kid_id = p_kid_id and mode_kind = p_mode_kind
   limit 1;

  if v_allowlist_id is not null then
    return v_allowlist_id;
  end if;

  insert into allowlists (tenant_id, kid_id, name, mode_kind)
  values (
    v_tenant_id,
    p_kid_id,
    initcap(p_mode_kind::text) || ' allowlist',
    p_mode_kind
  )
  returning id into v_allowlist_id;
  v_created := true;

  -- Seed baseline admin-tools blocks on first creation of the free-mode
  -- allowlist. The agent's hardcoded never-kill set still wins over these,
  -- so kernel processes can't be accidentally listed here.
  if v_created and p_mode_kind = 'free' then
    insert into allowlist_rules (allowlist_id, kind, pattern, decision, priority)
    values
      (v_allowlist_id, 'app_name', 'taskmgr',     'block', 10),
      (v_allowlist_id, 'app_name', 'regedit',     'block', 10),
      (v_allowlist_id, 'app_name', 'cmd',         'block', 10),
      (v_allowlist_id, 'app_name', 'powershell',  'block', 10),
      (v_allowlist_id, 'app_name', 'pwsh',        'block', 10),
      (v_allowlist_id, 'app_name', 'mmc',         'block', 10),
      (v_allowlist_id, 'app_name', 'gpedit',      'block', 10),
      (v_allowlist_id, 'app_name', 'services',    'block', 10),
      (v_allowlist_id, 'app_name', 'control',     'block', 10),
      (v_allowlist_id, 'app_name', 'wt',          'block', 10);
  end if;

  return v_allowlist_id;
end;
$$;


ALTER FUNCTION "public"."ensure_kid_allowlist"("p_kid_id" "uuid", "p_mode_kind" "public"."mode_kind") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."expected_fraction_through_year"("p_at" "date" DEFAULT CURRENT_DATE) RETURNS numeric
    LANGUAGE "sql" IMMUTABLE
    AS $$
  select greatest(
    0::numeric,
    least(
      1::numeric,
      (p_at - public.school_year_start(p_at))::numeric / 180::numeric
    )
  );
$$;


ALTER FUNCTION "public"."expected_fraction_through_year"("p_at" "date") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."expire_temporary_app_blocks"() RETURNS integer
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_expired record;
  v_count int := 0;
begin
  for v_expired in
    select r.id          as rule_id,
           r.pattern     as pattern,
           a.tenant_id   as tenant_id,
           a.kid_id      as kid_id
      from allowlist_rules r
      join allowlists a on a.id = r.allowlist_id
     where r.expires_at is not null
       and r.expires_at <= now()
  loop
    delete from allowlist_rules where id = v_expired.rule_id;

    if v_expired.kid_id is not null then
      insert into alerts (tenant_id, recipient_user_id, kind, payload)
      select v_expired.tenant_id,
             g.user_id,
             'temporary_block_expired',
             jsonb_build_object(
               'kid_id', v_expired.kid_id,
               'rule_pattern', v_expired.pattern,
               'expired_at', now()
             )
        from guardianships g
       where g.kid_id = v_expired.kid_id;
    end if;

    v_count := v_count + 1;
  end loop;

  return v_count;
end;
$$;


ALTER FUNCTION "public"."expire_temporary_app_blocks"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."file_manual_bypass_event"("p_kid_id" "uuid", "p_note" "text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions'
    AS $$
declare
  v_caller uuid := public.app_user_id();
  v_tenant uuid;
  v_event_id uuid;
begin
  if v_caller is null then
    raise exception 'not authenticated';
  end if;
  if not public.is_guardian(p_kid_id) then
    raise exception 'not a guardian of this kid';
  end if;
  if p_note is null or length(trim(p_note)) = 0 then
    raise exception 'note is required';
  end if;
  if length(p_note) > 2000 then
    raise exception 'note too long (max 2000 chars)';
  end if;

  select tenant_id into v_tenant from kids where id = p_kid_id;
  if v_tenant is null then
    raise exception 'kid not found';
  end if;

  insert into bypass_events(tenant_id, device_id, kid_id, kind, payload)
  values (
    v_tenant,
    null,
    p_kid_id,
    'manual_parent_observed',
    jsonb_build_object(
      'note', p_note,
      'filed_by_user_id', v_caller
    )
  )
  returning id into v_event_id;

  -- Drop a bypass_attempted alert in every parent guardian's inbox
  -- except the filer's, so the household sees it without spamming
  -- the person who already knows.
  insert into alerts(tenant_id, recipient_user_id, kind, payload)
  select
    v_tenant,
    g.user_id,
    'bypass_attempted',
    jsonb_build_object(
      'bypass_event_id', v_event_id,
      'bypass_kind', 'manual_parent_observed',
      'kid_id', p_kid_id,
      'note', p_note,
      'filed_by_user_id', v_caller
    )
  from guardianships g
  where g.kid_id = p_kid_id
    and g.kind = 'parent'
    and g.user_id <> v_caller;

  return v_event_id;
end;
$$;


ALTER FUNCTION "public"."file_manual_bypass_event"("p_kid_id" "uuid", "p_note" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."fire_behind_state_standard_alerts"() RETURNS integer
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_at date := current_date;
  v_year_start date := public.school_year_start(v_at);
  v_expected_fraction numeric := public.expected_fraction_through_year(v_at);
  v_tolerance numeric := 0.1;
  v_inserted int := 0;
begin
  with kid_subject_totals as (
    -- Per (kid, subject) total minutes, combining URL activity
    -- and verified manual hours, scoped to the current school
    -- year. Matches the client-side aggregation in KidReports.
    select
      k.id as kid_id,
      k.tenant_id,
      k.state_code,
      public.grade_band_for_level(k.grade_level) as grade_band,
      s.name as subject_name,
      coalesce(
        (select sum(ua.foreground_seconds) / 60.0
         from url_activity ua
         where ua.kid_id = k.id
           and ua.inferred_subject_id = s.id
           and ua.started_at >= v_year_start),
        0
      )
      + coalesce(
        (select sum(mh.minutes)
         from manual_hours mh
         where mh.kid_id = k.id
           and mh.subject_id = s.id
           and mh.verified_at is not null
           and mh.occurred_on >= v_year_start),
        0
      ) as logged_minutes
    from kids k
    cross join subjects s
    where s.tenant_id = k.tenant_id
      and k.grade_level is not null
      and k.state_code is not null
  ),
  comparisons as (
    select
      t.kid_id,
      t.tenant_id,
      t.subject_name,
      ss.hours_per_year * v_expected_fraction as expected_hours,
      t.logged_minutes / 60.0 as logged_hours
    from kid_subject_totals t
    join state_standards ss
      on ss.state_code = t.state_code
     and ss.grade_band = t.grade_band
     and ss.subject_name = t.subject_name
  ),
  behind as (
    select c.* from comparisons c
    where c.logged_hours < c.expected_hours * (1 - v_tolerance)
      and c.expected_hours > 0
  ),
  recipients as (
    -- Every parent-kind guardian of the kid gets one alert.
    -- limited-kind guardians (babysitters etc.) do not -- per
    -- design.md the state-standard signal is a parent concern.
    select
      b.kid_id,
      b.tenant_id,
      b.subject_name,
      b.expected_hours,
      b.logged_hours,
      g.user_id as recipient_user_id
    from behind b
    join guardianships g
      on g.kid_id = b.kid_id
     and g.kind = 'parent'
  ),
  inserts as (
    insert into alerts
      (tenant_id, recipient_user_id, kind, payload)
    select
      r.tenant_id,
      r.recipient_user_id,
      'behind_state_standard',
      jsonb_build_object(
        'kid_id', r.kid_id,
        'subject', r.subject_name,
        'expected_hours', round(r.expected_hours, 1),
        'logged_hours', round(r.logged_hours, 1)
      )
    from recipients r
    where not exists (
      -- 7-day dedup keyed on (recipient, kid, subject). A kid
      -- who's persistently behind on Math gets one alert per
      -- parent per week, not one per day.
      select 1 from alerts a
      where a.recipient_user_id = r.recipient_user_id
        and a.kind = 'behind_state_standard'
        and a.payload->>'kid_id' = r.kid_id::text
        and a.payload->>'subject' = r.subject_name
        and a.created_at > now() - interval '7 days'
    )
    returning 1
  )
  select count(*) into v_inserted from inserts;

  return v_inserted;
end;
$$;


ALTER FUNCTION "public"."fire_behind_state_standard_alerts"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."force_lock_device"("p_device_id" "uuid") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_caller uuid := public.app_user_id();
  v_kid_id uuid;
  v_tenant_id uuid;
  v_push_id uuid;
  v_last_decider uuid;
begin
  if v_caller is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  select kid_id, tenant_id into v_kid_id, v_tenant_id from devices where id = p_device_id;
  if v_kid_id is null then
    raise exception 'device not found' using errcode = 'P0002';
  end if;
  if not public.is_guardian(v_kid_id) then
    raise exception 'not authorized' using errcode = '42501';
  end if;
  perform public.require_can_act(v_caller, v_kid_id);

  select decided_by_user_id into v_last_decider
    from policy_pushes
    where device_id = p_device_id and decided_by_user_id is not null
    order by pushed_at desc limit 1;
  perform public.require_priority_override(v_caller, v_last_decider, v_kid_id);

  insert into policy_pushes (tenant_id, device_id, policy, decided_by_user_id)
  values (v_tenant_id, p_device_id,
          jsonb_build_object('override', 'schoolwork', 'issued_at', now()), v_caller)
  returning id into v_push_id;

  perform public.audit_limited_action(v_caller, v_kid_id, 'force_lock_device',
    jsonb_build_object('device_id', p_device_id));
  perform public.write_audit(
    v_tenant_id, v_caller, 'force_lock_device',
    'device', p_device_id,
    jsonb_build_object('kid_id', v_kid_id, 'push_id', v_push_id)
  );
  return v_push_id;
end;
$$;


ALTER FUNCTION "public"."force_lock_device"("p_device_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."force_unlock_device"("p_device_id" "uuid", "p_note" "text" DEFAULT NULL::"text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_caller uuid := public.app_user_id();
  v_kid_id uuid;
  v_tenant_id uuid;
  v_push_id uuid;
  v_last_decider uuid;
begin
  if v_caller is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  select kid_id, tenant_id into v_kid_id, v_tenant_id from devices where id = p_device_id;
  if v_kid_id is null then
    raise exception 'device not found' using errcode = 'P0002';
  end if;
  if not public.is_guardian(v_kid_id) then
    raise exception 'not authorized' using errcode = '42501';
  end if;
  perform public.require_can_act(v_caller, v_kid_id);

  select decided_by_user_id into v_last_decider
    from policy_pushes
    where device_id = p_device_id and decided_by_user_id is not null
    order by pushed_at desc limit 1;
  perform public.require_priority_override(v_caller, v_last_decider, v_kid_id);

  insert into policy_pushes (tenant_id, device_id, policy, decided_by_user_id)
  values (v_tenant_id, p_device_id,
          jsonb_build_object('override', 'free', 'note', p_note, 'issued_at', now()), v_caller)
  returning id into v_push_id;

  perform public.audit_limited_action(v_caller, v_kid_id, 'force_unlock_device',
    jsonb_build_object('device_id', p_device_id, 'note', p_note));
  perform public.write_audit(
    v_tenant_id, v_caller, 'force_unlock_device',
    'device', p_device_id,
    jsonb_build_object('kid_id', v_kid_id, 'push_id', v_push_id, 'note', p_note)
  );
  return v_push_id;
end;
$$;


ALTER FUNCTION "public"."force_unlock_device"("p_device_id" "uuid", "p_note" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."grade_band_for_level"("p_grade" "text") RETURNS "text"
    LANGUAGE "plpgsql" IMMUTABLE
    AS $$
declare
  g text;
  n int;
begin
  if p_grade is null then return null; end if;
  g := lower(trim(p_grade));
  if g in ('k', 'kindergarten') then return 'K-3'; end if;
  begin
    n := g::int;
  exception when others then
    return null;
  end;
  if n <= 3 then return 'K-3'; end if;
  if n <= 5 then return '4-5'; end if;
  if n <= 8 then return '6-8'; end if;
  if n <= 12 then return '9-12'; end if;
  return null;
end;
$$;


ALTER FUNCTION "public"."grade_band_for_level"("p_grade" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."has_tenant_role"("p_tenant_id" "uuid", "p_roles" "public"."tenant_role"[]) RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
  select exists (
    select 1 from public.tenant_memberships tm
    where tm.tenant_id = p_tenant_id
      and tm.user_id = public.app_user_id()
      and tm.role = any(p_roles)
  );
$$;


ALTER FUNCTION "public"."has_tenant_role"("p_tenant_id" "uuid", "p_roles" "public"."tenant_role"[]) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."is_catastrophic_regex"("p" "text") RETURNS boolean
    LANGUAGE "plpgsql" IMMUTABLE
    AS $$
begin
  return p ~ '\([^)]*[+*][^)]*\)[+*]';
end;
$$;


ALTER FUNCTION "public"."is_catastrophic_regex"("p" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."is_guardian"("p_kid_id" "uuid") RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
  select exists (
    select 1 from public.guardianships g
    where g.kid_id = p_kid_id
      and g.user_id = public.app_user_id()
  );
$$;


ALTER FUNCTION "public"."is_guardian"("p_kid_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."is_tenant_member"("p_tenant_id" "uuid") RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
  select exists (
    select 1 from public.tenant_memberships tm
    where tm.tenant_id = p_tenant_id
      and tm.user_id = public.app_user_id()
  );
$$;


ALTER FUNCTION "public"."is_tenant_member"("p_tenant_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."issue_install_token"("p_device_id" "uuid") RETURNS "text"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions'
    AS $$
declare
  v_token text;
  v_kid_id uuid;
  v_tenant_id uuid;
  v_caller uuid := public.app_user_id();
begin
  select kid_id, tenant_id into v_kid_id, v_tenant_id from devices where id = p_device_id;
  if v_kid_id is null then
    raise exception 'device not found' using errcode = 'P0002';
  end if;

  if not public.is_guardian(v_kid_id) then
    raise exception 'not authorized' using errcode = '42501';
  end if;

  v_token := encode(gen_random_bytes(32), 'base64');

  update devices
     set install_token            = v_token,
         install_token_issued_at  = now(),
         install_token_consumed_at = null,
         public_key               = null,
         revoked_at               = null
   where id = p_device_id;

  -- Audit payload deliberately omits the token itself. A
  -- tenant_member reading the audit log shouldn't see the
  -- bearer credential -- that's why the column exists on
  -- devices (RLS-gated) instead.
  perform public.write_audit(
    v_tenant_id, v_caller, 'issue_install_token',
    'device', p_device_id,
    jsonb_build_object('kid_id', v_kid_id)
  );
  return v_token;
end;
$$;


ALTER FUNCTION "public"."issue_install_token"("p_device_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."list_kid_allowlist"("p_kid_id" "uuid", "p_mode_kind" "public"."mode_kind") RETURNS TABLE("id" "uuid", "allowlist_id" "uuid", "kind" "public"."allowlist_rule_kind", "pattern" "text", "decision" "public"."allowlist_decision", "priority" integer, "expires_at" timestamp with time zone, "decided_by_user_id" "uuid", "created_at" timestamp with time zone)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_allowlist_id uuid;
begin
  if not public.is_guardian(p_kid_id) then
    raise exception 'not authorized' using errcode = '42501';
  end if;

  -- Run the expiry sweeper before listing so the parent app sees the
  -- accurate post-expiry view without waiting for the next agent heartbeat.
  perform public.expire_temporary_app_blocks();

  v_allowlist_id := public.ensure_kid_allowlist(p_kid_id, p_mode_kind);

  return query
    select r.id, r.allowlist_id, r.kind, r.pattern, r.decision,
           r.priority, r.expires_at, r.decided_by_user_id, r.created_at
      from allowlist_rules r
     where r.allowlist_id = v_allowlist_id
     order by r.created_at desc;
end;
$$;


ALTER FUNCTION "public"."list_kid_allowlist"("p_kid_id" "uuid", "p_mode_kind" "public"."mode_kind") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."list_my_pending_invitations"() RETURNS TABLE("id" "uuid", "tenant_id" "uuid", "tenant_name" "text", "invited_kind" "public"."guardianship_kind", "default_priority" integer, "invited_by" "text", "created_at" timestamp with time zone, "expires_at" timestamp with time zone, "note" "text", "kid_ids" "uuid"[], "kid_names" "text"[], "applies_to_all_kids" boolean)
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO 'public', 'auth'
    AS $$
  with i as (
    select
      inv.id, inv.tenant_id, inv.invited_kind, inv.default_priority,
      inv.created_at, inv.expires_at, inv.note,
      inv.kid_id, inv.invited_by_user_id
    from invitations inv
    where inv.status = 'pending'
      and inv.expires_at > now()
      and lower(inv.invited_email) = (
        select lower(email) from auth.users where id = auth.uid()
      )
  ),
  resolved as (
    select
      i.id, i.tenant_id, i.invited_kind, i.default_priority,
      i.created_at, i.expires_at, i.note, i.invited_by_user_id,
      coalesce(
        case when i.kid_id is not null then array[i.kid_id] end,
        nullif(array(select ik.kid_id from invitation_kids ik where ik.invitation_id = i.id), '{}'::uuid[]),
        '{}'::uuid[]
      ) as kid_ids,
      i.kid_id is null and not exists (
        select 1 from invitation_kids ik where ik.invitation_id = i.id
      ) as applies_to_all
    from i
  )
  select
    r.id, r.tenant_id, t.name, r.invited_kind, r.default_priority,
    coalesce(u.display_name, u.email::text, '(unknown)'),
    r.created_at, r.expires_at, r.note,
    r.kid_ids,
    array(select k.name from kids k where k.id = any(r.kid_ids) order by k.name),
    r.applies_to_all
  from resolved r
  join tenants t on t.id = r.tenant_id
  left join public.users u on u.id = r.invited_by_user_id;
$$;


ALTER FUNCTION "public"."list_my_pending_invitations"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."log_manual_hours_as_parent"("p_kid_id" "uuid", "p_subject_id" "uuid", "p_minutes" integer, "p_occurred_on" "date", "p_note" "text" DEFAULT NULL::"text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_caller uuid := public.app_user_id();
  v_tenant_id uuid;
  v_id uuid;
begin
  if v_caller is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  if not public.is_guardian(p_kid_id) then
    raise exception 'not authorized' using errcode = '42501';
  end if;
  if p_minutes <= 0 then
    raise exception 'minutes must be positive' using errcode = '22023';
  end if;

  select tenant_id into v_tenant_id from kids where id = p_kid_id;
  if v_tenant_id is null then
    raise exception 'kid not found' using errcode = 'P0002';
  end if;

  -- Subject must belong to the same tenant. Otherwise a parent could
  -- attribute hours to another household's subject id.
  if not exists (
    select 1 from subjects s
    where s.id = p_subject_id and s.tenant_id = v_tenant_id
  ) then
    raise exception 'subject not in tenant' using errcode = '22023';
  end if;

  insert into manual_hours
    (tenant_id, kid_id, subject_id, source, occurred_on, minutes, note,
     entered_by_user_id, verified_by_user_id, verified_at)
  values
    (v_tenant_id, p_kid_id, p_subject_id, 'manual_parent', p_occurred_on,
     p_minutes, p_note, v_caller, v_caller, now())
  returning id into v_id;

  return v_id;
end;
$$;


ALTER FUNCTION "public"."log_manual_hours_as_parent"("p_kid_id" "uuid", "p_subject_id" "uuid", "p_minutes" integer, "p_occurred_on" "date", "p_note" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."peek_invitation_by_token"("p_token" "text") RETURNS TABLE("id" "uuid", "tenant_name" "text", "kid_names" "text"[], "applies_to_all_kids" boolean, "invited_kind" "public"."guardianship_kind", "invited_by" "text", "expires_at" timestamp with time zone, "note" "text", "status" "public"."invitation_status")
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
  with i as (
    select inv.id, inv.tenant_id, inv.kid_id, inv.invited_kind,
           inv.invited_by_user_id, inv.expires_at, inv.note, inv.status
    from invitations inv
    where inv.link_token = p_token
  ),
  resolved as (
    select
      i.id, i.tenant_id, i.invited_kind, i.invited_by_user_id,
      i.expires_at, i.note, i.status,
      coalesce(
        case when i.kid_id is not null then array[i.kid_id] end,
        nullif(array(select ik.kid_id from invitation_kids ik where ik.invitation_id = i.id), '{}'::uuid[]),
        '{}'::uuid[]
      ) as kid_ids,
      i.kid_id is null and not exists (
        select 1 from invitation_kids ik where ik.invitation_id = i.id
      ) as applies_to_all
    from i
  )
  select
    r.id, t.name,
    array(select k.name from kids k where k.id = any(r.kid_ids) order by k.name),
    r.applies_to_all,
    r.invited_kind,
    coalesce(u.display_name, u.email::text, '(unknown)'),
    r.expires_at, r.note, r.status
  from resolved r
  join tenants t on t.id = r.tenant_id
  left join public.users u on u.id = r.invited_by_user_id;
$$;


ALTER FUNCTION "public"."peek_invitation_by_token"("p_token" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."pick_rule_kind_for_app"("p_app_id" "uuid", OUT "o_kind" "public"."allowlist_rule_kind", OUT "o_pattern" "text", OUT "o_display_name" "text") RETURNS "record"
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $_$
declare
  v_bundle_id text;
  v_executable_path text;
  v_display_name text;
begin
  select bundle_id, executable_path, display_name
    into v_bundle_id, v_executable_path, v_display_name
  from installed_apps where id = p_app_id;

  if v_display_name is null then
    raise exception 'installed app not found' using errcode = 'P0002';
  end if;

  o_display_name := v_display_name;

  if v_bundle_id is not null and length(v_bundle_id) > 0 then
    o_kind := 'app_bundle_id';
    o_pattern := v_bundle_id;
  elsif v_executable_path is not null and length(v_executable_path) > 0 then
    o_kind := 'app_path';
    o_pattern := v_executable_path;
  else
    o_kind := 'app_name';
    -- Strip extension and lowercase for loose matching.
    o_pattern := lower(regexp_replace(v_display_name, '\.[a-zA-Z0-9]+$', ''));
  end if;
end;
$_$;


ALTER FUNCTION "public"."pick_rule_kind_for_app"("p_app_id" "uuid", OUT "o_kind" "public"."allowlist_rule_kind", OUT "o_pattern" "text", OUT "o_display_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."register_parent_device"("p_platform" "text", "p_push_token" "text", "p_device_label" "text" DEFAULT NULL::"text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_user_id uuid;
  v_tenant_id uuid;
  v_device_id uuid;
begin
  v_user_id := public.app_user_id();
  if v_user_id is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if p_platform not in ('ios', 'android') then
    raise exception 'invalid platform' using errcode = '22023';
  end if;
  if length(p_push_token) = 0 or length(p_push_token) > 4096 then
    raise exception 'invalid push token' using errcode = '22023';
  end if;

  select tm.tenant_id into v_tenant_id
  from tenant_memberships tm
  where tm.user_id = v_user_id
  order by tm.created_at asc
  limit 1;

  if v_tenant_id is null then
    raise exception 'no tenant membership' using errcode = '42501';
  end if;

  insert into parent_devices (
    tenant_id, user_id, platform, push_token, device_label
  )
  values (
    v_tenant_id, v_user_id, p_platform, p_push_token, p_device_label
  )
  on conflict (platform, push_token) do update
    set user_id = excluded.user_id,
        tenant_id = excluded.tenant_id,
        device_label = coalesce(
          excluded.device_label,
          parent_devices.device_label
        ),
        last_seen_at = now(),
        -- Token coming back to life: clear any prior death marker
        -- so the dispatch path resumes targeting it.
        marked_dead_at = null,
        marked_dead_reason = null
  returning id into v_device_id;

  return v_device_id;
end;
$$;


ALTER FUNCTION "public"."register_parent_device"("p_platform" "text", "p_push_token" "text", "p_device_label" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."remove_allowlist_rule"("p_rule_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_caller uuid := public.app_user_id();
  v_allowlist_id uuid;
  v_decider uuid;
  v_kid_id uuid;
begin
  if v_caller is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  select r.allowlist_id, r.decided_by_user_id, a.kid_id
    into v_allowlist_id, v_decider, v_kid_id
  from allowlist_rules r
  join allowlists a on a.id = r.allowlist_id
  where r.id = p_rule_id;

  if v_allowlist_id is null then
    return; -- already gone
  end if;
  if v_kid_id is null then
    -- Tenant-default allowlist; require tenant membership instead.
    if not public.is_tenant_member((select tenant_id from allowlists where id = v_allowlist_id)) then
      raise exception 'not authorized' using errcode = '42501';
    end if;
  else
    if not public.is_guardian(v_kid_id) then
      raise exception 'not authorized' using errcode = '42501';
    end if;
    perform public.require_priority_override(v_caller, v_decider, v_kid_id);
  end if;

  delete from allowlist_rules where id = p_rule_id;
end;
$$;


ALTER FUNCTION "public"."remove_allowlist_rule"("p_rule_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."remove_youtube_allowlist"("p_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_caller uuid := public.app_user_id();
  v_kid_id uuid;
  v_decider uuid;
  v_value text;
begin
  if v_caller is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  select kid_id, decided_by_user_id, value
    into v_kid_id, v_decider, v_value
  from youtube_allowlist where id = p_id;
  if v_kid_id is null then
    return;
  end if;
  if not public.is_guardian(v_kid_id) then
    raise exception 'not authorized' using errcode = '42501';
  end if;
  perform public.require_can_act(v_caller, v_kid_id);
  perform public.require_priority_override(v_caller, v_decider, v_kid_id);
  delete from youtube_allowlist where id = p_id;
  perform public.audit_limited_action(v_caller, v_kid_id, 'remove_youtube_allowlist',
    jsonb_build_object('id', p_id, 'value', v_value));
end;
$$;


ALTER FUNCTION "public"."remove_youtube_allowlist"("p_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."rename_parent_device"("p_device_id" "uuid", "p_label" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_user_id uuid;
  v_clean_label text;
  v_affected integer;
begin
  v_user_id := public.app_user_id();
  if v_user_id is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  -- Trim + treat empty as null so the parent can clear the label
  -- back to the platform default by submitting whitespace.
  v_clean_label := nullif(trim(coalesce(p_label, '')), '');
  if v_clean_label is not null and length(v_clean_label) > 128 then
    raise exception 'label too long' using errcode = '22023';
  end if;

  update parent_devices
    set device_label = v_clean_label
    where id = p_device_id
      and user_id = v_user_id;
  get diagnostics v_affected = row_count;
  if v_affected = 0 then
    -- Either the id doesn't exist or it belongs to a different
    -- user. Surface the same error for both so an attacker can't
    -- probe for valid device ids.
    raise exception 'device not found' using errcode = '42501';
  end if;
end;
$$;


ALTER FUNCTION "public"."rename_parent_device"("p_device_id" "uuid", "p_label" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."require_can_act"("p_actor" "uuid", "p_kid_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_kind guardianship_kind;
begin
  select kind into v_kind
    from public.guardianships
   where user_id = p_actor and kid_id = p_kid_id;
  if v_kind is null then
    raise exception 'not a guardian of this kid' using errcode = '42501';
  end if;
  if v_kind = 'limited' then
    if public.current_priority_for(p_actor, p_kid_id) <= 0 then
      raise exception 'limited guardian has no authority right now (outside scheduled window)'
        using errcode = '42501';
    end if;
  end if;
end;
$$;


ALTER FUNCTION "public"."require_can_act"("p_actor" "uuid", "p_kid_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."require_priority_override"("p_actor" "uuid", "p_decider" "uuid", "p_kid_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_actor_p int;
  v_decider_p int;
begin
  if public.can_override(p_actor, p_decider, p_kid_id) then
    return;
  end if;
  v_actor_p := public.current_priority_for(p_actor, p_kid_id);
  v_decider_p := public.current_priority_for(p_decider, p_kid_id);
  raise exception 'priority override denied (your priority %, decider priority %)',
    v_actor_p, v_decider_p
    using errcode = '42501';
end;
$$;


ALTER FUNCTION "public"."require_priority_override"("p_actor" "uuid", "p_decider" "uuid", "p_kid_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."return_assignment"("p_assignment_id" "uuid", "p_note" "text" DEFAULT NULL::"text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_caller uuid := public.app_user_id();
  v_kid_id uuid;
  v_tenant_id uuid;
  v_last_decider uuid;
begin
  if v_caller is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  select kid_id, tenant_id into v_kid_id, v_tenant_id from assignments where id = p_assignment_id;
  if v_kid_id is null then
    raise exception 'assignment not found' using errcode = 'P0002';
  end if;
  if not public.is_guardian(v_kid_id) then
    raise exception 'not authorized' using errcode = '42501';
  end if;
  perform public.require_can_act(v_caller, v_kid_id);

  select decided_by_user_id into v_last_decider
    from assignment_events
    where assignment_id = p_assignment_id
      and kind in ('parent_returned', 'parent_approved')
      and decided_by_user_id is not null
    order by occurred_at desc limit 1;
  perform public.require_priority_override(v_caller, v_last_decider, v_kid_id);

  update assignments set status = 'returned', updated_at = now() where id = p_assignment_id;

  insert into assignment_events
    (tenant_id, assignment_id, kid_id, kind, note, decided_by_user_id)
  values
    (v_tenant_id, p_assignment_id, v_kid_id, 'parent_returned', p_note, v_caller);

  insert into alerts (tenant_id, recipient_user_id, kind, payload)
  select v_tenant_id, g.user_id, 'assignment_returned',
         jsonb_build_object('assignment_id', p_assignment_id, 'note', p_note)
    from guardianships g where g.kid_id = v_kid_id;

  perform public.audit_limited_action(v_caller, v_kid_id, 'return_assignment',
    jsonb_build_object('assignment_id', p_assignment_id));
end;
$$;


ALTER FUNCTION "public"."return_assignment"("p_assignment_id" "uuid", "p_note" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."revoke_device"("p_device_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_kid_id uuid;
  v_tenant_id uuid;
  v_caller uuid := public.app_user_id();
begin
  select kid_id, tenant_id into v_kid_id, v_tenant_id from devices where id = p_device_id;
  if v_kid_id is null then
    return;
  end if;
  if not public.is_guardian(v_kid_id) then
    raise exception 'not authorized' using errcode = '42501';
  end if;

  update devices
     set revoked_at = now(),
         install_token = null,
         install_token_consumed_at = null
   where id = p_device_id;

  perform public.write_audit(
    v_tenant_id, v_caller, 'revoke_device',
    'device', p_device_id,
    jsonb_build_object('kid_id', v_kid_id)
  );
end;
$$;


ALTER FUNCTION "public"."revoke_device"("p_device_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."revoke_invitation"("p_invitation_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_caller uuid := public.app_user_id();
  v_inv invitations%rowtype;
begin
  if v_caller is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  select * into v_inv from invitations where id = p_invitation_id for update;
  if v_inv.id is null then return; end if;
  if v_inv.status <> 'pending' then return; end if;
  if not exists (
    select 1 from guardianships g
    where g.kid_id = v_inv.kid_id and g.user_id = v_caller and g.kind = 'parent'
  ) then
    raise exception 'only parent-kind guardians can revoke' using errcode = '42501';
  end if;
  update invitations
     set status = 'revoked',
         responded_at = now(),
         responded_by_user_id = v_caller
   where id = p_invitation_id;
end;
$$;


ALTER FUNCTION "public"."revoke_invitation"("p_invitation_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."school_year_start"("p_at" "date" DEFAULT CURRENT_DATE) RETURNS "date"
    LANGUAGE "sql" IMMUTABLE
    AS $$
  select case
    when extract(month from p_at) >= 8 then make_date(extract(year from p_at)::int, 8, 1)
    else make_date(extract(year from p_at)::int - 1, 8, 1)
  end;
$$;


ALTER FUNCTION "public"."school_year_start"("p_at" "date") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."set_default_priority"("p_kid_id" "uuid", "p_user_id" "uuid", "p_priority" integer) RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_caller uuid := public.app_user_id();
  v_tenant_id uuid;
begin
  if v_caller is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  select tenant_id into v_tenant_id from kids where id = p_kid_id;
  if v_tenant_id is null then
    raise exception 'kid not found' using errcode = 'P0002';
  end if;
  if p_user_id <> v_caller and not public.has_tenant_role(v_tenant_id, array['owner','admin']::tenant_role[]) then
    raise exception 'only owners/admins can edit another guardian''s default priority'
      using errcode = '42501';
  end if;
  update guardianships
     set default_priority = p_priority
   where kid_id = p_kid_id and user_id = p_user_id;
  if not found then
    raise exception 'not a guardian of this kid' using errcode = 'P0002';
  end if;
end;
$$;


ALTER FUNCTION "public"."set_default_priority"("p_kid_id" "uuid", "p_user_id" "uuid", "p_priority" integer) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."set_device_quit_pin"("p_device_id" "uuid", "p_pin" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $_$
declare
  v_kid_id uuid;
  v_tenant_id uuid;
  v_user_id uuid;
begin
  v_user_id := public.app_user_id();
  if v_user_id is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if p_pin is null or p_pin !~ '^[0-9]{4,6}$' then
    raise exception 'pin must be 4-6 digits' using errcode = '22023';
  end if;

  select d.kid_id, d.tenant_id into v_kid_id, v_tenant_id
    from devices d where d.id = p_device_id;
  if v_kid_id is null then
    raise exception 'device not found' using errcode = '42501';
  end if;

  if not exists (
    select 1 from guardianships g
    where g.kid_id = v_kid_id
      and g.user_id = v_user_id
      and g.kind = 'parent'
  ) then
    raise exception 'device not found' using errcode = '42501';
  end if;

  update devices
    set quit_pin_hash = extensions.crypt(p_pin, extensions.gen_salt('bf', 10)),
        quit_pin_set_at = now()
    where id = p_device_id;

  -- PIN value itself NEVER goes into the audit payload. A tenant
  -- member reading the audit log shouldn't be able to read the
  -- PIN -- the whole point is that only the parent who set it
  -- knows the cleartext.
  perform public.write_audit(
    v_tenant_id, v_user_id, 'set_device_quit_pin',
    'device', p_device_id,
    jsonb_build_object('kid_id', v_kid_id)
  );
end;
$_$;


ALTER FUNCTION "public"."set_device_quit_pin"("p_device_id" "uuid", "p_pin" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."set_updated_at"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
begin
  new.updated_at := now();
  return new;
end;
$$;


ALTER FUNCTION "public"."set_updated_at"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."trigger_dispatch_push"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_url text;
  v_secret text;
  v_headers jsonb;
  v_body jsonb;
begin
  if NEW.suppress_push then
    -- Caller flagged this alert as "in-app only"; skip the
    -- pg_net.http_post round-trip entirely.
    return new;
  end if;

  v_url := current_setting('app.dispatch_push_url', true);
  if v_url is null or v_url = '' then
    return new;
  end if;

  v_secret := current_setting('app.dispatch_push_secret', true);
  v_headers := jsonb_build_object('Content-Type', 'application/json');
  if v_secret is not null and v_secret <> '' then
    v_headers := v_headers || jsonb_build_object('X-Webhook-Secret', v_secret);
  end if;

  v_body := to_jsonb(new);

  perform net.http_post(
    url := v_url,
    headers := v_headers,
    body := v_body
  );

  return new;
end;
$$;


ALTER FUNCTION "public"."trigger_dispatch_push"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."upsert_guardian_priority_block"("p_id" "uuid", "p_kid_id" "uuid", "p_user_id" "uuid", "p_name" "text", "p_weekday_mask" smallint, "p_start_local" time without time zone, "p_end_local" time without time zone, "p_timezone" "text", "p_priority" integer) RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_caller uuid := public.app_user_id();
  v_tenant_id uuid;
  v_id uuid;
begin
  if v_caller is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  if not public.is_guardian(p_kid_id) then
    raise exception 'not authorized' using errcode = '42501';
  end if;
  if p_user_id <> v_caller and not exists (
    select 1 from kids k
    where k.id = p_kid_id
      and public.has_tenant_role(k.tenant_id, array['owner','admin']::tenant_role[])
  ) then
    raise exception 'only owners/admins can edit another guardian''s schedule'
      using errcode = '42501';
  end if;

  select tenant_id into v_tenant_id from kids where id = p_kid_id;
  if v_tenant_id is null then
    raise exception 'kid not found' using errcode = 'P0002';
  end if;

  if p_id is null then
    insert into guardian_priority_blocks
      (tenant_id, kid_id, user_id, name, weekday_mask, start_local, end_local, timezone, priority)
    values
      (v_tenant_id, p_kid_id, p_user_id, p_name, p_weekday_mask, p_start_local, p_end_local,
       coalesce(p_timezone, 'UTC'), p_priority)
    returning id into v_id;
  else
    update guardian_priority_blocks
       set name = p_name,
           weekday_mask = p_weekday_mask,
           start_local = p_start_local,
           end_local = p_end_local,
           timezone = coalesce(p_timezone, 'UTC'),
           priority = p_priority
     where id = p_id and kid_id = p_kid_id and user_id = p_user_id
     returning id into v_id;
    if v_id is null then
      raise exception 'priority block not found' using errcode = 'P0002';
    end if;
  end if;

  return v_id;
end;
$$;


ALTER FUNCTION "public"."upsert_guardian_priority_block"("p_id" "uuid", "p_kid_id" "uuid", "p_user_id" "uuid", "p_name" "text", "p_weekday_mask" smallint, "p_start_local" time without time zone, "p_end_local" time without time zone, "p_timezone" "text", "p_priority" integer) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."write_audit"("p_tenant_id" "uuid", "p_actor_user_id" "uuid", "p_action" "text", "p_target_kind" "text" DEFAULT NULL::"text", "p_target_id" "uuid" DEFAULT NULL::"uuid", "p_payload" "jsonb" DEFAULT '{}'::"jsonb") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
begin
  insert into public.audit_log
    (tenant_id, actor_user_id, action, target_kind, target_id, payload)
  values
    (p_tenant_id, p_actor_user_id, p_action, p_target_kind, p_target_id, p_payload);
end;
$$;


ALTER FUNCTION "public"."write_audit"("p_tenant_id" "uuid", "p_actor_user_id" "uuid", "p_action" "text", "p_target_kind" "text", "p_target_id" "uuid", "p_payload" "jsonb") OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."alerts" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "recipient_user_id" "uuid" NOT NULL,
    "kind" "public"."alert_kind" NOT NULL,
    "payload" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "seen_at" timestamp with time zone,
    "acted_at" timestamp with time zone,
    "suppress_push" boolean DEFAULT false NOT NULL
);


ALTER TABLE "public"."alerts" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."allowlist_rules" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "allowlist_id" "uuid" NOT NULL,
    "kind" "public"."allowlist_rule_kind" NOT NULL,
    "pattern" "text" NOT NULL,
    "decision" "public"."allowlist_decision" DEFAULT 'allow'::"public"."allowlist_decision" NOT NULL,
    "priority" integer DEFAULT 100 NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "decided_by_user_id" "uuid",
    "expires_at" timestamp with time zone
);


ALTER TABLE "public"."allowlist_rules" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."allowlists" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "name" "text" NOT NULL,
    "mode_kind" "public"."mode_kind" NOT NULL,
    "rules" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "decided_by_user_id" "uuid",
    "kid_id" "uuid"
);


ALTER TABLE "public"."allowlists" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."assignment_events" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "assignment_id" "uuid" NOT NULL,
    "kid_id" "uuid" NOT NULL,
    "agent_device_id" "uuid",
    "kind" "public"."assignment_event_kind" NOT NULL,
    "occurred_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "screenshot_path" "text",
    "active_url" "text",
    "active_app" "text",
    "note" "text",
    "decided_by_user_id" "uuid"
);


ALTER TABLE "public"."assignment_events" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."assignment_links" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "assignment_id" "uuid" NOT NULL,
    "url" "text" NOT NULL,
    "label" "text",
    "sort_index" integer DEFAULT 0 NOT NULL
);


ALTER TABLE "public"."assignment_links" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."assignments" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "kid_id" "uuid" NOT NULL,
    "subject_id" "uuid",
    "time_block_id" "uuid",
    "title" "text" NOT NULL,
    "body_md" "text",
    "due_date" "date",
    "status" "public"."assignment_status" DEFAULT 'pending'::"public"."assignment_status" NOT NULL,
    "estimated_minutes" integer,
    "sort_index" integer DEFAULT 0 NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."assignments" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."audit_log" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "actor_user_id" "uuid",
    "action" "text" NOT NULL,
    "target_kind" "text",
    "target_id" "uuid",
    "payload" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "occurred_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."audit_log" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."bypass_events" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "device_id" "uuid",
    "kid_id" "uuid" NOT NULL,
    "kind" "public"."bypass_event_kind" NOT NULL,
    "occurred_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "payload" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL
);


ALTER TABLE "public"."bypass_events" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."device_nonces" (
    "device_id" "uuid" NOT NULL,
    "nonce" "text" NOT NULL,
    "seen_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."device_nonces" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."devices" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "kid_id" "uuid" NOT NULL,
    "name" "text" NOT NULL,
    "platform" "public"."device_platform" NOT NULL,
    "agent_version" "text",
    "last_seen_at" timestamp with time zone,
    "install_token" "text",
    "install_token_issued_at" timestamp with time zone,
    "install_token_consumed_at" timestamp with time zone,
    "public_key" "text",
    "revoked_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "quit_pin_hash" "text",
    "quit_pin_set_at" timestamp with time zone
);


ALTER TABLE "public"."devices" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."guardian_priority_blocks" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "kid_id" "uuid" NOT NULL,
    "user_id" "uuid" NOT NULL,
    "name" "text",
    "weekday_mask" smallint NOT NULL,
    "start_local" time without time zone NOT NULL,
    "end_local" time without time zone NOT NULL,
    "timezone" "text" DEFAULT 'UTC'::"text" NOT NULL,
    "priority" integer DEFAULT 50 NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "guardian_priority_blocks_check" CHECK (("end_local" > "start_local")),
    CONSTRAINT "guardian_priority_blocks_weekday_mask_check" CHECK ((("weekday_mask" >= 0) AND ("weekday_mask" <= 127)))
);


ALTER TABLE "public"."guardian_priority_blocks" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."guardianships" (
    "kid_id" "uuid" NOT NULL,
    "user_id" "uuid" NOT NULL,
    "kind" "public"."guardianship_kind" DEFAULT 'parent'::"public"."guardianship_kind" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "default_priority" integer DEFAULT 1 NOT NULL
);


ALTER TABLE "public"."guardianships" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."installed_apps" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "device_id" "uuid" NOT NULL,
    "bundle_id" "text",
    "executable_path" "text",
    "executable_sha256" "text",
    "display_name" "text" NOT NULL,
    "publisher" "text",
    "version" "text",
    "icon_path" "text",
    "first_seen_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "last_seen_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."installed_apps" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."invitation_kids" (
    "invitation_id" "uuid" NOT NULL,
    "kid_id" "uuid" NOT NULL
);


ALTER TABLE "public"."invitation_kids" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."kids" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "user_id" "uuid",
    "name" "text" NOT NULL,
    "dob" "date",
    "grade_level" "text",
    "state_code" "text",
    "settings" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."kids" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."manual_hours" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "kid_id" "uuid" NOT NULL,
    "subject_id" "uuid" NOT NULL,
    "source" "public"."manual_hours_source" DEFAULT 'manual_parent'::"public"."manual_hours_source" NOT NULL,
    "occurred_on" "date" NOT NULL,
    "minutes" integer NOT NULL,
    "note" "text",
    "attachment_path" "text",
    "entered_by_user_id" "uuid",
    "verified_by_user_id" "uuid",
    "verified_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "manual_hours_minutes_check" CHECK (("minutes" > 0))
);


ALTER TABLE "public"."manual_hours" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."parent_devices" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "user_id" "uuid" NOT NULL,
    "platform" "text" NOT NULL,
    "push_token" "text" NOT NULL,
    "device_label" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "last_seen_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "marked_dead_at" timestamp with time zone,
    "marked_dead_reason" "text",
    CONSTRAINT "parent_devices_platform_check" CHECK (("platform" = ANY (ARRAY['ios'::"text", 'android'::"text"])))
);


ALTER TABLE "public"."parent_devices" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."policy_pushes" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "device_id" "uuid" NOT NULL,
    "policy" "jsonb" NOT NULL,
    "pushed_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "acked_at" timestamp with time zone,
    "decided_by_user_id" "uuid"
);


ALTER TABLE "public"."policy_pushes" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."state_standards" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "state_code" "text" NOT NULL,
    "grade_band" "text" NOT NULL,
    "subject_name" "text" NOT NULL,
    "hours_per_year" numeric(6,2) NOT NULL,
    "source_url" "text",
    "last_verified_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."state_standards" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."subjects" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "name" "text" NOT NULL,
    "color" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."subjects" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."tenant_memberships" (
    "tenant_id" "uuid" NOT NULL,
    "user_id" "uuid" NOT NULL,
    "role" "public"."tenant_role" DEFAULT 'member'::"public"."tenant_role" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."tenant_memberships" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."tenants" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "name" "text" NOT NULL,
    "owner_user_id" "uuid" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."tenants" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."time_blocks" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "kid_id" "uuid" NOT NULL,
    "name" "text" NOT NULL,
    "weekday_mask" smallint NOT NULL,
    "start_local" time without time zone NOT NULL,
    "end_local" time without time zone NOT NULL,
    "timezone" "text" DEFAULT 'UTC'::"text" NOT NULL,
    "allowlist_id" "uuid",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "decided_by_user_id" "uuid",
    CONSTRAINT "time_blocks_check" CHECK (("end_local" > "start_local")),
    CONSTRAINT "time_blocks_weekday_mask_check" CHECK ((("weekday_mask" >= 0) AND ("weekday_mask" <= 127)))
);


ALTER TABLE "public"."time_blocks" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."url_activity" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "kid_id" "uuid" NOT NULL,
    "device_id" "uuid" NOT NULL,
    "url" "text" NOT NULL,
    "host" "text" NOT NULL,
    "title" "text",
    "started_at" timestamp with time zone NOT NULL,
    "ended_at" timestamp with time zone,
    "foreground_seconds" integer DEFAULT 0 NOT NULL,
    "backgrounded" boolean DEFAULT false NOT NULL,
    "inferred_subject_id" "uuid",
    "manual_subject_id" "uuid"
);


ALTER TABLE "public"."url_activity" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."url_subject_rules" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "kid_id" "uuid",
    "kind" "public"."url_subject_rule_kind" NOT NULL,
    "pattern" "text" NOT NULL,
    "subject_id" "uuid" NOT NULL,
    "priority" integer DEFAULT 100 NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "url_subject_rules_pattern_safe" CHECK ((("kind" <> 'url_regex'::"public"."url_subject_rule_kind") OR (NOT "public"."is_catastrophic_regex"("pattern"))))
);


ALTER TABLE "public"."url_subject_rules" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."users" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "auth_user_id" "uuid",
    "email" "public"."citext",
    "display_name" "text" NOT NULL,
    "kind" "public"."user_kind" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "users_kid_no_auth" CHECK ((("kind" <> 'kid'::"public"."user_kind") OR ("auth_user_id" IS NULL)))
);


ALTER TABLE "public"."users" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."youtube_allowlist" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "tenant_id" "uuid" NOT NULL,
    "kid_id" "uuid" NOT NULL,
    "kind" "public"."youtube_allowlist_kind" NOT NULL,
    "value" "text" NOT NULL,
    "label" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "decided_by_user_id" "uuid"
);


ALTER TABLE "public"."youtube_allowlist" OWNER TO "postgres";


ALTER TABLE ONLY "public"."alerts"
    ADD CONSTRAINT "alerts_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."allowlist_rules"
    ADD CONSTRAINT "allowlist_rules_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."allowlists"
    ADD CONSTRAINT "allowlists_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."assignment_events"
    ADD CONSTRAINT "assignment_events_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."assignment_links"
    ADD CONSTRAINT "assignment_links_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."assignments"
    ADD CONSTRAINT "assignments_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."audit_log"
    ADD CONSTRAINT "audit_log_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."bypass_events"
    ADD CONSTRAINT "bypass_events_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."device_nonces"
    ADD CONSTRAINT "device_nonces_pkey" PRIMARY KEY ("device_id", "nonce");



ALTER TABLE ONLY "public"."devices"
    ADD CONSTRAINT "devices_install_token_key" UNIQUE ("install_token");



ALTER TABLE ONLY "public"."devices"
    ADD CONSTRAINT "devices_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."guardian_priority_blocks"
    ADD CONSTRAINT "guardian_priority_blocks_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."guardianships"
    ADD CONSTRAINT "guardianships_pkey" PRIMARY KEY ("kid_id", "user_id");



ALTER TABLE ONLY "public"."installed_apps"
    ADD CONSTRAINT "installed_apps_device_identity_key" UNIQUE NULLS NOT DISTINCT ("device_id", "bundle_id", "executable_path");



ALTER TABLE ONLY "public"."installed_apps"
    ADD CONSTRAINT "installed_apps_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."invitation_kids"
    ADD CONSTRAINT "invitation_kids_pkey" PRIMARY KEY ("invitation_id", "kid_id");



ALTER TABLE ONLY "public"."invitations"
    ADD CONSTRAINT "invitations_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."kids"
    ADD CONSTRAINT "kids_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."kids"
    ADD CONSTRAINT "kids_user_id_key" UNIQUE ("user_id");



ALTER TABLE ONLY "public"."manual_hours"
    ADD CONSTRAINT "manual_hours_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."parent_devices"
    ADD CONSTRAINT "parent_devices_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."policy_pushes"
    ADD CONSTRAINT "policy_pushes_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."state_standards"
    ADD CONSTRAINT "state_standards_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."subjects"
    ADD CONSTRAINT "subjects_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."tenant_memberships"
    ADD CONSTRAINT "tenant_memberships_pkey" PRIMARY KEY ("tenant_id", "user_id");



ALTER TABLE ONLY "public"."tenants"
    ADD CONSTRAINT "tenants_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."time_blocks"
    ADD CONSTRAINT "time_blocks_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."url_activity"
    ADD CONSTRAINT "url_activity_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."url_subject_rules"
    ADD CONSTRAINT "url_subject_rules_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."users"
    ADD CONSTRAINT "users_auth_user_id_key" UNIQUE ("auth_user_id");



ALTER TABLE ONLY "public"."users"
    ADD CONSTRAINT "users_email_key" UNIQUE ("email");



ALTER TABLE ONLY "public"."users"
    ADD CONSTRAINT "users_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."youtube_allowlist"
    ADD CONSTRAINT "youtube_allowlist_pkey" PRIMARY KEY ("id");



CREATE INDEX "alerts_recipient_unread_idx" ON "public"."alerts" USING "btree" ("recipient_user_id", "created_at" DESC) WHERE ("seen_at" IS NULL);



CREATE INDEX "allowlist_rules_allowlist_idx" ON "public"."allowlist_rules" USING "btree" ("allowlist_id", "priority");



CREATE INDEX "allowlist_rules_expiry_idx" ON "public"."allowlist_rules" USING "btree" ("expires_at") WHERE ("expires_at" IS NOT NULL);



CREATE INDEX "allowlists_kid_mode_idx" ON "public"."allowlists" USING "btree" ("kid_id", "mode_kind") WHERE ("kid_id" IS NOT NULL);



CREATE INDEX "allowlists_tenant_idx" ON "public"."allowlists" USING "btree" ("tenant_id");



CREATE INDEX "assignment_events_assignment_idx" ON "public"."assignment_events" USING "btree" ("assignment_id", "occurred_at");



CREATE INDEX "assignment_events_kid_time_idx" ON "public"."assignment_events" USING "btree" ("kid_id", "occurred_at" DESC);



CREATE INDEX "assignment_links_assignment_idx" ON "public"."assignment_links" USING "btree" ("assignment_id", "sort_index");



CREATE INDEX "assignments_kid_due_idx" ON "public"."assignments" USING "btree" ("kid_id", "due_date");



CREATE INDEX "assignments_kid_status_idx" ON "public"."assignments" USING "btree" ("kid_id", "status");



CREATE INDEX "audit_log_action_time_idx" ON "public"."audit_log" USING "btree" ("tenant_id", "action", "occurred_at" DESC);



CREATE INDEX "audit_log_target_idx" ON "public"."audit_log" USING "btree" ("target_kind", "target_id") WHERE ("target_id" IS NOT NULL);



CREATE INDEX "audit_log_tenant_time_idx" ON "public"."audit_log" USING "btree" ("tenant_id", "occurred_at" DESC);



CREATE INDEX "bypass_events_kid_time_idx" ON "public"."bypass_events" USING "btree" ("kid_id", "occurred_at" DESC);



CREATE INDEX "device_nonces_seen_at_idx" ON "public"."device_nonces" USING "btree" ("seen_at");



CREATE INDEX "devices_last_seen_idx" ON "public"."devices" USING "btree" ("last_seen_at" DESC NULLS LAST);



CREATE INDEX "devices_tenant_kid_idx" ON "public"."devices" USING "btree" ("tenant_id", "kid_id");



CREATE INDEX "guardian_priority_blocks_kid_user_idx" ON "public"."guardian_priority_blocks" USING "btree" ("kid_id", "user_id");



CREATE INDEX "guardianships_user_idx" ON "public"."guardianships" USING "btree" ("user_id");



CREATE INDEX "installed_apps_tenant_idx" ON "public"."installed_apps" USING "btree" ("tenant_id");



CREATE INDEX "invitation_kids_kid_idx" ON "public"."invitation_kids" USING "btree" ("kid_id");



CREATE INDEX "invitations_email_pending_idx" ON "public"."invitations" USING "btree" ("invited_email") WHERE ("status" = 'pending'::"public"."invitation_status");



CREATE INDEX "invitations_kid_status_idx" ON "public"."invitations" USING "btree" ("kid_id", "status");



CREATE UNIQUE INDEX "invitations_link_token_idx" ON "public"."invitations" USING "btree" ("link_token") WHERE ("link_token" IS NOT NULL);



CREATE INDEX "kids_tenant_idx" ON "public"."kids" USING "btree" ("tenant_id");



CREATE INDEX "manual_hours_kid_date_idx" ON "public"."manual_hours" USING "btree" ("kid_id", "occurred_on");



CREATE INDEX "parent_devices_alive_lookup" ON "public"."parent_devices" USING "btree" ("tenant_id", "user_id") WHERE ("marked_dead_at" IS NULL);



CREATE UNIQUE INDEX "parent_devices_platform_token_uniq" ON "public"."parent_devices" USING "btree" ("platform", "push_token");



CREATE INDEX "parent_devices_tenant_user_idx" ON "public"."parent_devices" USING "btree" ("tenant_id", "user_id");



CREATE INDEX "policy_pushes_device_idx" ON "public"."policy_pushes" USING "btree" ("device_id", "pushed_at" DESC);



CREATE UNIQUE INDEX "state_standards_unique_row_idx" ON "public"."state_standards" USING "btree" ("state_code", "grade_band", "subject_name");



CREATE UNIQUE INDEX "subjects_tenant_name_idx" ON "public"."subjects" USING "btree" ("tenant_id", "name");



CREATE INDEX "tenant_memberships_user_idx" ON "public"."tenant_memberships" USING "btree" ("user_id");



CREATE INDEX "time_blocks_kid_idx" ON "public"."time_blocks" USING "btree" ("kid_id");



CREATE INDEX "url_activity_device_time_idx" ON "public"."url_activity" USING "btree" ("device_id", "started_at" DESC);



CREATE INDEX "url_activity_kid_time_idx" ON "public"."url_activity" USING "btree" ("kid_id", "started_at" DESC);



CREATE INDEX "url_activity_open_session_idx" ON "public"."url_activity" USING "btree" ("device_id", "kid_id") WHERE ("ended_at" IS NULL);



CREATE INDEX "url_subject_rules_tenant_priority_idx" ON "public"."url_subject_rules" USING "btree" ("tenant_id", "priority");



CREATE UNIQUE INDEX "youtube_allowlist_kid_value_idx" ON "public"."youtube_allowlist" USING "btree" ("kid_id", "kind", "value");



CREATE OR REPLACE TRIGGER "alerts_dispatch_push_trg" AFTER INSERT ON "public"."alerts" FOR EACH ROW EXECUTE FUNCTION "public"."trigger_dispatch_push"();



CREATE OR REPLACE TRIGGER "devices_pin_identity_columns_trg" BEFORE UPDATE ON "public"."devices" FOR EACH ROW EXECUTE FUNCTION "public"."devices_pin_identity_columns"();



CREATE OR REPLACE TRIGGER "trg_allowlists_updated_at" BEFORE UPDATE ON "public"."allowlists" FOR EACH ROW EXECUTE FUNCTION "public"."set_updated_at"();



CREATE OR REPLACE TRIGGER "trg_assignments_updated_at" BEFORE UPDATE ON "public"."assignments" FOR EACH ROW EXECUTE FUNCTION "public"."set_updated_at"();



CREATE OR REPLACE TRIGGER "trg_devices_updated_at" BEFORE UPDATE ON "public"."devices" FOR EACH ROW EXECUTE FUNCTION "public"."set_updated_at"();



CREATE OR REPLACE TRIGGER "trg_gpb_updated_at" BEFORE UPDATE ON "public"."guardian_priority_blocks" FOR EACH ROW EXECUTE FUNCTION "public"."set_updated_at"();



CREATE OR REPLACE TRIGGER "trg_kids_updated_at" BEFORE UPDATE ON "public"."kids" FOR EACH ROW EXECUTE FUNCTION "public"."set_updated_at"();



CREATE OR REPLACE TRIGGER "trg_tenants_updated_at" BEFORE UPDATE ON "public"."tenants" FOR EACH ROW EXECUTE FUNCTION "public"."set_updated_at"();



CREATE OR REPLACE TRIGGER "trg_time_blocks_updated_at" BEFORE UPDATE ON "public"."time_blocks" FOR EACH ROW EXECUTE FUNCTION "public"."set_updated_at"();



CREATE OR REPLACE TRIGGER "trg_users_updated_at" BEFORE UPDATE ON "public"."users" FOR EACH ROW EXECUTE FUNCTION "public"."set_updated_at"();



ALTER TABLE ONLY "public"."alerts"
    ADD CONSTRAINT "alerts_recipient_user_id_fkey" FOREIGN KEY ("recipient_user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."alerts"
    ADD CONSTRAINT "alerts_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."allowlist_rules"
    ADD CONSTRAINT "allowlist_rules_allowlist_id_fkey" FOREIGN KEY ("allowlist_id") REFERENCES "public"."allowlists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."allowlist_rules"
    ADD CONSTRAINT "allowlist_rules_decided_by_user_id_fkey" FOREIGN KEY ("decided_by_user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."allowlists"
    ADD CONSTRAINT "allowlists_decided_by_user_id_fkey" FOREIGN KEY ("decided_by_user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."allowlists"
    ADD CONSTRAINT "allowlists_kid_id_fkey" FOREIGN KEY ("kid_id") REFERENCES "public"."kids"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."allowlists"
    ADD CONSTRAINT "allowlists_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."assignment_events"
    ADD CONSTRAINT "assignment_events_agent_device_id_fkey" FOREIGN KEY ("agent_device_id") REFERENCES "public"."devices"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."assignment_events"
    ADD CONSTRAINT "assignment_events_assignment_id_fkey" FOREIGN KEY ("assignment_id") REFERENCES "public"."assignments"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."assignment_events"
    ADD CONSTRAINT "assignment_events_decided_by_user_id_fkey" FOREIGN KEY ("decided_by_user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."assignment_events"
    ADD CONSTRAINT "assignment_events_kid_id_fkey" FOREIGN KEY ("kid_id") REFERENCES "public"."kids"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."assignment_events"
    ADD CONSTRAINT "assignment_events_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."assignment_links"
    ADD CONSTRAINT "assignment_links_assignment_id_fkey" FOREIGN KEY ("assignment_id") REFERENCES "public"."assignments"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."assignments"
    ADD CONSTRAINT "assignments_kid_id_fkey" FOREIGN KEY ("kid_id") REFERENCES "public"."kids"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."assignments"
    ADD CONSTRAINT "assignments_subject_id_fkey" FOREIGN KEY ("subject_id") REFERENCES "public"."subjects"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."assignments"
    ADD CONSTRAINT "assignments_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."assignments"
    ADD CONSTRAINT "assignments_time_block_id_fkey" FOREIGN KEY ("time_block_id") REFERENCES "public"."time_blocks"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."audit_log"
    ADD CONSTRAINT "audit_log_actor_user_id_fkey" FOREIGN KEY ("actor_user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."audit_log"
    ADD CONSTRAINT "audit_log_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."bypass_events"
    ADD CONSTRAINT "bypass_events_device_id_fkey" FOREIGN KEY ("device_id") REFERENCES "public"."devices"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."bypass_events"
    ADD CONSTRAINT "bypass_events_kid_id_fkey" FOREIGN KEY ("kid_id") REFERENCES "public"."kids"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."bypass_events"
    ADD CONSTRAINT "bypass_events_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."device_nonces"
    ADD CONSTRAINT "device_nonces_device_id_fkey" FOREIGN KEY ("device_id") REFERENCES "public"."devices"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."devices"
    ADD CONSTRAINT "devices_kid_id_fkey" FOREIGN KEY ("kid_id") REFERENCES "public"."kids"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."devices"
    ADD CONSTRAINT "devices_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."guardian_priority_blocks"
    ADD CONSTRAINT "guardian_priority_blocks_kid_id_fkey" FOREIGN KEY ("kid_id") REFERENCES "public"."kids"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."guardian_priority_blocks"
    ADD CONSTRAINT "guardian_priority_blocks_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."guardian_priority_blocks"
    ADD CONSTRAINT "guardian_priority_blocks_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."guardianships"
    ADD CONSTRAINT "guardianships_kid_id_fkey" FOREIGN KEY ("kid_id") REFERENCES "public"."kids"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."guardianships"
    ADD CONSTRAINT "guardianships_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."installed_apps"
    ADD CONSTRAINT "installed_apps_device_id_fkey" FOREIGN KEY ("device_id") REFERENCES "public"."devices"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."installed_apps"
    ADD CONSTRAINT "installed_apps_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."invitation_kids"
    ADD CONSTRAINT "invitation_kids_invitation_id_fkey" FOREIGN KEY ("invitation_id") REFERENCES "public"."invitations"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."invitation_kids"
    ADD CONSTRAINT "invitation_kids_kid_id_fkey" FOREIGN KEY ("kid_id") REFERENCES "public"."kids"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."invitations"
    ADD CONSTRAINT "invitations_invited_by_user_id_fkey" FOREIGN KEY ("invited_by_user_id") REFERENCES "public"."users"("id") ON DELETE RESTRICT;



ALTER TABLE ONLY "public"."invitations"
    ADD CONSTRAINT "invitations_kid_id_fkey" FOREIGN KEY ("kid_id") REFERENCES "public"."kids"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."invitations"
    ADD CONSTRAINT "invitations_responded_by_user_id_fkey" FOREIGN KEY ("responded_by_user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."invitations"
    ADD CONSTRAINT "invitations_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."kids"
    ADD CONSTRAINT "kids_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."kids"
    ADD CONSTRAINT "kids_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."manual_hours"
    ADD CONSTRAINT "manual_hours_entered_by_user_id_fkey" FOREIGN KEY ("entered_by_user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."manual_hours"
    ADD CONSTRAINT "manual_hours_kid_id_fkey" FOREIGN KEY ("kid_id") REFERENCES "public"."kids"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."manual_hours"
    ADD CONSTRAINT "manual_hours_subject_id_fkey" FOREIGN KEY ("subject_id") REFERENCES "public"."subjects"("id") ON DELETE RESTRICT;



ALTER TABLE ONLY "public"."manual_hours"
    ADD CONSTRAINT "manual_hours_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."manual_hours"
    ADD CONSTRAINT "manual_hours_verified_by_user_id_fkey" FOREIGN KEY ("verified_by_user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."parent_devices"
    ADD CONSTRAINT "parent_devices_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."parent_devices"
    ADD CONSTRAINT "parent_devices_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."policy_pushes"
    ADD CONSTRAINT "policy_pushes_decided_by_user_id_fkey" FOREIGN KEY ("decided_by_user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."policy_pushes"
    ADD CONSTRAINT "policy_pushes_device_id_fkey" FOREIGN KEY ("device_id") REFERENCES "public"."devices"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."policy_pushes"
    ADD CONSTRAINT "policy_pushes_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."subjects"
    ADD CONSTRAINT "subjects_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."tenant_memberships"
    ADD CONSTRAINT "tenant_memberships_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."tenant_memberships"
    ADD CONSTRAINT "tenant_memberships_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."tenants"
    ADD CONSTRAINT "tenants_owner_user_id_fkey" FOREIGN KEY ("owner_user_id") REFERENCES "public"."users"("id") ON DELETE RESTRICT;



ALTER TABLE ONLY "public"."time_blocks"
    ADD CONSTRAINT "time_blocks_allowlist_id_fkey" FOREIGN KEY ("allowlist_id") REFERENCES "public"."allowlists"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."time_blocks"
    ADD CONSTRAINT "time_blocks_decided_by_user_id_fkey" FOREIGN KEY ("decided_by_user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."time_blocks"
    ADD CONSTRAINT "time_blocks_kid_id_fkey" FOREIGN KEY ("kid_id") REFERENCES "public"."kids"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."time_blocks"
    ADD CONSTRAINT "time_blocks_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."url_activity"
    ADD CONSTRAINT "url_activity_device_id_fkey" FOREIGN KEY ("device_id") REFERENCES "public"."devices"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."url_activity"
    ADD CONSTRAINT "url_activity_inferred_subject_id_fkey" FOREIGN KEY ("inferred_subject_id") REFERENCES "public"."subjects"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."url_activity"
    ADD CONSTRAINT "url_activity_kid_id_fkey" FOREIGN KEY ("kid_id") REFERENCES "public"."kids"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."url_activity"
    ADD CONSTRAINT "url_activity_manual_subject_id_fkey" FOREIGN KEY ("manual_subject_id") REFERENCES "public"."subjects"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."url_activity"
    ADD CONSTRAINT "url_activity_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."url_subject_rules"
    ADD CONSTRAINT "url_subject_rules_kid_id_fkey" FOREIGN KEY ("kid_id") REFERENCES "public"."kids"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."url_subject_rules"
    ADD CONSTRAINT "url_subject_rules_subject_id_fkey" FOREIGN KEY ("subject_id") REFERENCES "public"."subjects"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."url_subject_rules"
    ADD CONSTRAINT "url_subject_rules_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."users"
    ADD CONSTRAINT "users_auth_user_id_fkey" FOREIGN KEY ("auth_user_id") REFERENCES "auth"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."youtube_allowlist"
    ADD CONSTRAINT "youtube_allowlist_decided_by_user_id_fkey" FOREIGN KEY ("decided_by_user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."youtube_allowlist"
    ADD CONSTRAINT "youtube_allowlist_kid_id_fkey" FOREIGN KEY ("kid_id") REFERENCES "public"."kids"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."youtube_allowlist"
    ADD CONSTRAINT "youtube_allowlist_tenant_id_fkey" FOREIGN KEY ("tenant_id") REFERENCES "public"."tenants"("id") ON DELETE CASCADE;



ALTER TABLE "public"."alerts" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "alerts_recipient_select" ON "public"."alerts" FOR SELECT TO "authenticated" USING (("recipient_user_id" = "public"."app_user_id"()));



CREATE POLICY "alerts_recipient_update" ON "public"."alerts" FOR UPDATE TO "authenticated" USING (("recipient_user_id" = "public"."app_user_id"())) WITH CHECK (("recipient_user_id" = "public"."app_user_id"()));



ALTER TABLE "public"."allowlist_rules" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "allowlist_rules_select" ON "public"."allowlist_rules" FOR SELECT TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."allowlists" "a"
  WHERE (("a"."id" = "allowlist_rules"."allowlist_id") AND "public"."is_tenant_member"("a"."tenant_id")))));



CREATE POLICY "allowlist_rules_write" ON "public"."allowlist_rules" TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."allowlists" "a"
  WHERE (("a"."id" = "allowlist_rules"."allowlist_id") AND "public"."is_tenant_member"("a"."tenant_id"))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM "public"."allowlists" "a"
  WHERE (("a"."id" = "allowlist_rules"."allowlist_id") AND "public"."is_tenant_member"("a"."tenant_id")))));



ALTER TABLE "public"."allowlists" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "allowlists_member_write" ON "public"."allowlists" TO "authenticated" USING (("public"."is_tenant_member"("tenant_id") AND (("kid_id" IS NULL) OR "public"."is_guardian"("kid_id")))) WITH CHECK (("public"."is_tenant_member"("tenant_id") AND (("kid_id" IS NULL) OR "public"."is_guardian"("kid_id"))));



CREATE POLICY "allowlists_tenant_select" ON "public"."allowlists" FOR SELECT TO "authenticated" USING ("public"."is_tenant_member"("tenant_id"));



ALTER TABLE "public"."assignment_events" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "assignment_events_select" ON "public"."assignment_events" FOR SELECT TO "authenticated" USING ("public"."is_tenant_member"("tenant_id"));



ALTER TABLE "public"."assignment_links" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "assignment_links_select" ON "public"."assignment_links" FOR SELECT TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."assignments" "a"
  WHERE (("a"."id" = "assignment_links"."assignment_id") AND "public"."is_tenant_member"("a"."tenant_id")))));



CREATE POLICY "assignment_links_write" ON "public"."assignment_links" TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."assignments" "a"
  WHERE (("a"."id" = "assignment_links"."assignment_id") AND "public"."is_guardian"("a"."kid_id"))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM "public"."assignments" "a"
  WHERE (("a"."id" = "assignment_links"."assignment_id") AND "public"."is_guardian"("a"."kid_id")))));



ALTER TABLE "public"."assignments" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "assignments_guardian_write" ON "public"."assignments" TO "authenticated" USING ("public"."is_guardian"("kid_id")) WITH CHECK ("public"."is_guardian"("kid_id"));



CREATE POLICY "assignments_tenant_select" ON "public"."assignments" FOR SELECT TO "authenticated" USING ("public"."is_tenant_member"("tenant_id"));



ALTER TABLE "public"."audit_log" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "audit_log_tenant_select" ON "public"."audit_log" FOR SELECT TO "authenticated" USING ("public"."is_tenant_member"("tenant_id"));



ALTER TABLE "public"."bypass_events" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "bypass_events_tenant_select" ON "public"."bypass_events" FOR SELECT TO "authenticated" USING ("public"."is_tenant_member"("tenant_id"));



ALTER TABLE "public"."device_nonces" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."devices" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "devices_guardian_update" ON "public"."devices" FOR UPDATE TO "authenticated" USING ("public"."is_guardian"("kid_id")) WITH CHECK ("public"."is_guardian"("kid_id"));



CREATE POLICY "devices_tenant_select" ON "public"."devices" FOR SELECT TO "authenticated" USING ("public"."is_tenant_member"("tenant_id"));



CREATE POLICY "gpb_tenant_select" ON "public"."guardian_priority_blocks" FOR SELECT TO "authenticated" USING ("public"."is_tenant_member"("tenant_id"));



ALTER TABLE "public"."guardian_priority_blocks" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."guardianships" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "guardianships_admin_write" ON "public"."guardianships" TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."kids" "k"
  WHERE (("k"."id" = "guardianships"."kid_id") AND "public"."has_tenant_role"("k"."tenant_id", ARRAY['owner'::"public"."tenant_role", 'admin'::"public"."tenant_role"]))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM "public"."kids" "k"
  WHERE (("k"."id" = "guardianships"."kid_id") AND "public"."has_tenant_role"("k"."tenant_id", ARRAY['owner'::"public"."tenant_role", 'admin'::"public"."tenant_role"])))));



CREATE POLICY "guardianships_select" ON "public"."guardianships" FOR SELECT TO "authenticated" USING ((("user_id" = "public"."app_user_id"()) OR (EXISTS ( SELECT 1
   FROM "public"."kids" "k"
  WHERE (("k"."id" = "guardianships"."kid_id") AND "public"."is_tenant_member"("k"."tenant_id"))))));



ALTER TABLE "public"."installed_apps" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "installed_apps_tenant_select" ON "public"."installed_apps" FOR SELECT TO "authenticated" USING ("public"."is_tenant_member"("tenant_id"));



ALTER TABLE "public"."invitation_kids" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "invitation_kids_invitee_select" ON "public"."invitation_kids" FOR SELECT TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."invitations" "i"
  WHERE (("i"."id" = "invitation_kids"."invitation_id") AND ("lower"(("i"."invited_email")::"text") = "lower"(COALESCE("public"."auth_email"(), ''::"text")))))));



CREATE POLICY "invitation_kids_tenant_select" ON "public"."invitation_kids" FOR SELECT TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."invitations" "i"
  WHERE (("i"."id" = "invitation_kids"."invitation_id") AND "public"."is_tenant_member"("i"."tenant_id")))));



ALTER TABLE "public"."invitations" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "invitations_invitee_select" ON "public"."invitations" FOR SELECT TO "authenticated" USING (("lower"(("invited_email")::"text") = "lower"(COALESCE("public"."auth_email"(), ''::"text"))));



CREATE POLICY "invitations_tenant_member_select" ON "public"."invitations" FOR SELECT TO "authenticated" USING ("public"."is_tenant_member"("tenant_id"));



ALTER TABLE "public"."kids" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "kids_tenant_admin_write" ON "public"."kids" TO "authenticated" USING ("public"."has_tenant_role"("tenant_id", ARRAY['owner'::"public"."tenant_role", 'admin'::"public"."tenant_role", 'member'::"public"."tenant_role"])) WITH CHECK ("public"."has_tenant_role"("tenant_id", ARRAY['owner'::"public"."tenant_role", 'admin'::"public"."tenant_role", 'member'::"public"."tenant_role"]));



CREATE POLICY "kids_tenant_select" ON "public"."kids" FOR SELECT TO "authenticated" USING ("public"."is_tenant_member"("tenant_id"));



ALTER TABLE "public"."manual_hours" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "manual_hours_guardian_write" ON "public"."manual_hours" TO "authenticated" USING ("public"."is_guardian"("kid_id")) WITH CHECK ("public"."is_guardian"("kid_id"));



CREATE POLICY "manual_hours_tenant_select" ON "public"."manual_hours" FOR SELECT TO "authenticated" USING ("public"."is_tenant_member"("tenant_id"));



ALTER TABLE "public"."parent_devices" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "parent_devices_self_delete" ON "public"."parent_devices" FOR DELETE TO "authenticated" USING ((("user_id" = "public"."app_user_id"()) AND "public"."is_tenant_member"("tenant_id")));



CREATE POLICY "parent_devices_self_select" ON "public"."parent_devices" FOR SELECT TO "authenticated" USING ((("user_id" = "public"."app_user_id"()) AND "public"."is_tenant_member"("tenant_id")));



ALTER TABLE "public"."policy_pushes" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "policy_pushes_tenant_select" ON "public"."policy_pushes" FOR SELECT TO "authenticated" USING ("public"."is_tenant_member"("tenant_id"));



ALTER TABLE "public"."state_standards" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "state_standards_read" ON "public"."state_standards" FOR SELECT TO "authenticated" USING (true);



ALTER TABLE "public"."subjects" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "subjects_member_write" ON "public"."subjects" TO "authenticated" USING ("public"."is_tenant_member"("tenant_id")) WITH CHECK ("public"."is_tenant_member"("tenant_id"));



CREATE POLICY "subjects_tenant_select" ON "public"."subjects" FOR SELECT TO "authenticated" USING ("public"."is_tenant_member"("tenant_id"));



ALTER TABLE "public"."tenant_memberships" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "tenant_memberships_admin_write" ON "public"."tenant_memberships" TO "authenticated" USING ("public"."has_tenant_role"("tenant_id", ARRAY['owner'::"public"."tenant_role", 'admin'::"public"."tenant_role"])) WITH CHECK ("public"."has_tenant_role"("tenant_id", ARRAY['owner'::"public"."tenant_role", 'admin'::"public"."tenant_role"]));



CREATE POLICY "tenant_memberships_self_or_co_select" ON "public"."tenant_memberships" FOR SELECT TO "authenticated" USING ("public"."is_tenant_member"("tenant_id"));



ALTER TABLE "public"."tenants" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "tenants_member_select" ON "public"."tenants" FOR SELECT TO "authenticated" USING ("public"."is_tenant_member"("id"));



CREATE POLICY "tenants_owner_update" ON "public"."tenants" FOR UPDATE TO "authenticated" USING ("public"."has_tenant_role"("id", ARRAY['owner'::"public"."tenant_role", 'admin'::"public"."tenant_role"])) WITH CHECK ("public"."has_tenant_role"("id", ARRAY['owner'::"public"."tenant_role", 'admin'::"public"."tenant_role"]));



ALTER TABLE "public"."time_blocks" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "time_blocks_guardian_write" ON "public"."time_blocks" TO "authenticated" USING ("public"."is_guardian"("kid_id")) WITH CHECK ("public"."is_guardian"("kid_id"));



CREATE POLICY "time_blocks_tenant_select" ON "public"."time_blocks" FOR SELECT TO "authenticated" USING ("public"."is_tenant_member"("tenant_id"));



ALTER TABLE "public"."url_activity" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "url_activity_guardian_update" ON "public"."url_activity" FOR UPDATE TO "authenticated" USING ("public"."is_guardian"("kid_id")) WITH CHECK ("public"."is_guardian"("kid_id"));



CREATE POLICY "url_activity_tenant_select" ON "public"."url_activity" FOR SELECT TO "authenticated" USING ("public"."is_tenant_member"("tenant_id"));



ALTER TABLE "public"."url_subject_rules" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "url_subject_rules_select" ON "public"."url_subject_rules" FOR SELECT TO "authenticated" USING ("public"."is_tenant_member"("tenant_id"));



CREATE POLICY "url_subject_rules_write" ON "public"."url_subject_rules" TO "authenticated" USING ("public"."is_tenant_member"("tenant_id")) WITH CHECK ("public"."is_tenant_member"("tenant_id"));



ALTER TABLE "public"."users" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "users_co_member_select" ON "public"."users" FOR SELECT TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM ("public"."tenant_memberships" "me"
     JOIN "public"."tenant_memberships" "them" ON (("them"."tenant_id" = "me"."tenant_id")))
  WHERE (("me"."user_id" = "public"."app_user_id"()) AND ("them"."user_id" = "users"."id")))));



CREATE POLICY "users_self_select" ON "public"."users" FOR SELECT TO "authenticated" USING (("auth_user_id" = "auth"."uid"()));



ALTER TABLE "public"."youtube_allowlist" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "youtube_allowlist_select" ON "public"."youtube_allowlist" FOR SELECT TO "authenticated" USING ("public"."is_guardian"("kid_id"));



GRANT USAGE ON SCHEMA "public" TO "postgres";
GRANT USAGE ON SCHEMA "public" TO "anon";
GRANT USAGE ON SCHEMA "public" TO "authenticated";
GRANT USAGE ON SCHEMA "public" TO "service_role";



GRANT ALL ON TABLE "public"."invitations" TO "anon";
GRANT ALL ON TABLE "public"."invitations" TO "authenticated";
GRANT ALL ON TABLE "public"."invitations" TO "service_role";



GRANT ALL ON FUNCTION "public"."_inv_target_kids"("p_inv" "public"."invitations") TO "anon";
GRANT ALL ON FUNCTION "public"."_inv_target_kids"("p_inv" "public"."invitations") TO "authenticated";
GRANT ALL ON FUNCTION "public"."_inv_target_kids"("p_inv" "public"."invitations") TO "service_role";



REVOKE ALL ON FUNCTION "public"."accept_invitation"("p_invitation_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."accept_invitation"("p_invitation_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."accept_invitation"("p_invitation_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."accept_invitation"("p_invitation_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."add_app_to_schoolwork_allowlist"("p_kid_id" "uuid", "p_app_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."add_app_to_schoolwork_allowlist"("p_kid_id" "uuid", "p_app_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."add_app_to_schoolwork_allowlist"("p_kid_id" "uuid", "p_app_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."add_app_to_schoolwork_allowlist"("p_kid_id" "uuid", "p_app_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."add_limited_guardian"("p_kid_id" "uuid", "p_email" "text", "p_display_name" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."add_limited_guardian"("p_kid_id" "uuid", "p_email" "text", "p_display_name" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."add_limited_guardian"("p_kid_id" "uuid", "p_email" "text", "p_display_name" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."add_limited_guardian"("p_kid_id" "uuid", "p_email" "text", "p_display_name" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."add_temporary_app_block"("p_kid_id" "uuid", "p_app_id" "uuid", "p_duration_seconds" integer, "p_note" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."add_temporary_app_block"("p_kid_id" "uuid", "p_app_id" "uuid", "p_duration_seconds" integer, "p_note" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."add_temporary_app_block"("p_kid_id" "uuid", "p_app_id" "uuid", "p_duration_seconds" integer, "p_note" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."add_temporary_app_block"("p_kid_id" "uuid", "p_app_id" "uuid", "p_duration_seconds" integer, "p_note" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."add_youtube_allowlist"("p_kid_id" "uuid", "p_kind" "public"."youtube_allowlist_kind", "p_value" "text", "p_label" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."add_youtube_allowlist"("p_kid_id" "uuid", "p_kind" "public"."youtube_allowlist_kind", "p_value" "text", "p_label" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."add_youtube_allowlist"("p_kid_id" "uuid", "p_kind" "public"."youtube_allowlist_kind", "p_value" "text", "p_label" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."add_youtube_allowlist"("p_kid_id" "uuid", "p_kind" "public"."youtube_allowlist_kind", "p_value" "text", "p_label" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."app_user_id"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."app_user_id"() TO "anon";
GRANT ALL ON FUNCTION "public"."app_user_id"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."app_user_id"() TO "service_role";



REVOKE ALL ON FUNCTION "public"."approve_assignment"("p_assignment_id" "uuid", "p_note" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."approve_assignment"("p_assignment_id" "uuid", "p_note" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."approve_assignment"("p_assignment_id" "uuid", "p_note" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."approve_assignment"("p_assignment_id" "uuid", "p_note" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."audit_limited_action"("p_actor" "uuid", "p_kid_id" "uuid", "p_action" "text", "p_payload" "jsonb") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."audit_limited_action"("p_actor" "uuid", "p_kid_id" "uuid", "p_action" "text", "p_payload" "jsonb") TO "anon";
GRANT ALL ON FUNCTION "public"."audit_limited_action"("p_actor" "uuid", "p_kid_id" "uuid", "p_action" "text", "p_payload" "jsonb") TO "authenticated";
GRANT ALL ON FUNCTION "public"."audit_limited_action"("p_actor" "uuid", "p_kid_id" "uuid", "p_action" "text", "p_payload" "jsonb") TO "service_role";



REVOKE ALL ON FUNCTION "public"."auth_email"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."auth_email"() TO "anon";
GRANT ALL ON FUNCTION "public"."auth_email"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."auth_email"() TO "service_role";



REVOKE ALL ON FUNCTION "public"."bootstrap_tenant"("p_tenant_name" "text", "p_display_name" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."bootstrap_tenant"("p_tenant_name" "text", "p_display_name" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."bootstrap_tenant"("p_tenant_name" "text", "p_display_name" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."bootstrap_tenant"("p_tenant_name" "text", "p_display_name" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."can_override"("p_actor" "uuid", "p_decider" "uuid", "p_kid_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."can_override"("p_actor" "uuid", "p_decider" "uuid", "p_kid_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."can_override"("p_actor" "uuid", "p_decider" "uuid", "p_kid_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."can_override"("p_actor" "uuid", "p_decider" "uuid", "p_kid_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."claim_invitation_by_token"("p_token" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."claim_invitation_by_token"("p_token" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."claim_invitation_by_token"("p_token" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."claim_invitation_by_token"("p_token" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."clear_device_quit_pin"("p_device_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."clear_device_quit_pin"("p_device_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."clear_device_quit_pin"("p_device_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."clear_device_quit_pin"("p_device_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."consume_install_token"("p_install_token" "text", "p_public_key" "text", "p_platform" "public"."device_platform", "p_agent_version" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."consume_install_token"("p_install_token" "text", "p_public_key" "text", "p_platform" "public"."device_platform", "p_agent_version" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."consume_install_token"("p_install_token" "text", "p_public_key" "text", "p_platform" "public"."device_platform", "p_agent_version" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."consume_install_token"("p_install_token" "text", "p_public_key" "text", "p_platform" "public"."device_platform", "p_agent_version" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."create_device"("p_kid_id" "uuid", "p_name" "text", "p_platform" "public"."device_platform") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."create_device"("p_kid_id" "uuid", "p_name" "text", "p_platform" "public"."device_platform") TO "anon";
GRANT ALL ON FUNCTION "public"."create_device"("p_kid_id" "uuid", "p_name" "text", "p_platform" "public"."device_platform") TO "authenticated";
GRANT ALL ON FUNCTION "public"."create_device"("p_kid_id" "uuid", "p_name" "text", "p_platform" "public"."device_platform") TO "service_role";



REVOKE ALL ON FUNCTION "public"."create_invitation"("p_invited_email" "text", "p_invited_kind" "public"."guardianship_kind", "p_default_priority" integer, "p_note" "text", "p_via_link" boolean, "p_kid_id" "uuid", "p_kid_ids" "uuid"[]) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."create_invitation"("p_invited_email" "text", "p_invited_kind" "public"."guardianship_kind", "p_default_priority" integer, "p_note" "text", "p_via_link" boolean, "p_kid_id" "uuid", "p_kid_ids" "uuid"[]) TO "anon";
GRANT ALL ON FUNCTION "public"."create_invitation"("p_invited_email" "text", "p_invited_kind" "public"."guardianship_kind", "p_default_priority" integer, "p_note" "text", "p_via_link" boolean, "p_kid_id" "uuid", "p_kid_ids" "uuid"[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."create_invitation"("p_invited_email" "text", "p_invited_kind" "public"."guardianship_kind", "p_default_priority" integer, "p_note" "text", "p_via_link" boolean, "p_kid_id" "uuid", "p_kid_ids" "uuid"[]) TO "service_role";



REVOKE ALL ON FUNCTION "public"."create_kid"("p_tenant_id" "uuid", "p_name" "text", "p_dob" "date", "p_grade_level" "text", "p_state_code" "text", "p_extend_to_user_ids" "uuid"[]) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."create_kid"("p_tenant_id" "uuid", "p_name" "text", "p_dob" "date", "p_grade_level" "text", "p_state_code" "text", "p_extend_to_user_ids" "uuid"[]) TO "anon";
GRANT ALL ON FUNCTION "public"."create_kid"("p_tenant_id" "uuid", "p_name" "text", "p_dob" "date", "p_grade_level" "text", "p_state_code" "text", "p_extend_to_user_ids" "uuid"[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."create_kid"("p_tenant_id" "uuid", "p_name" "text", "p_dob" "date", "p_grade_level" "text", "p_state_code" "text", "p_extend_to_user_ids" "uuid"[]) TO "service_role";



REVOKE ALL ON FUNCTION "public"."current_priority_for"("p_user_id" "uuid", "p_kid_id" "uuid", "p_at" timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."current_priority_for"("p_user_id" "uuid", "p_kid_id" "uuid", "p_at" timestamp with time zone) TO "anon";
GRANT ALL ON FUNCTION "public"."current_priority_for"("p_user_id" "uuid", "p_kid_id" "uuid", "p_at" timestamp with time zone) TO "authenticated";
GRANT ALL ON FUNCTION "public"."current_priority_for"("p_user_id" "uuid", "p_kid_id" "uuid", "p_at" timestamp with time zone) TO "service_role";



REVOKE ALL ON FUNCTION "public"."decline_invitation"("p_invitation_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."decline_invitation"("p_invitation_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."decline_invitation"("p_invitation_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."decline_invitation"("p_invitation_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."delete_guardian_priority_block"("p_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."delete_guardian_priority_block"("p_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."delete_guardian_priority_block"("p_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."delete_guardian_priority_block"("p_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."delete_manual_hours"("p_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."delete_manual_hours"("p_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."delete_manual_hours"("p_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."delete_manual_hours"("p_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."devices_pin_identity_columns"() TO "anon";
GRANT ALL ON FUNCTION "public"."devices_pin_identity_columns"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."devices_pin_identity_columns"() TO "service_role";



REVOKE ALL ON FUNCTION "public"."ensure_kid_allowlist"("p_kid_id" "uuid", "p_mode_kind" "public"."mode_kind") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."ensure_kid_allowlist"("p_kid_id" "uuid", "p_mode_kind" "public"."mode_kind") TO "anon";
GRANT ALL ON FUNCTION "public"."ensure_kid_allowlist"("p_kid_id" "uuid", "p_mode_kind" "public"."mode_kind") TO "authenticated";
GRANT ALL ON FUNCTION "public"."ensure_kid_allowlist"("p_kid_id" "uuid", "p_mode_kind" "public"."mode_kind") TO "service_role";



GRANT ALL ON FUNCTION "public"."expected_fraction_through_year"("p_at" "date") TO "anon";
GRANT ALL ON FUNCTION "public"."expected_fraction_through_year"("p_at" "date") TO "authenticated";
GRANT ALL ON FUNCTION "public"."expected_fraction_through_year"("p_at" "date") TO "service_role";



REVOKE ALL ON FUNCTION "public"."expire_temporary_app_blocks"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."expire_temporary_app_blocks"() TO "anon";
GRANT ALL ON FUNCTION "public"."expire_temporary_app_blocks"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."expire_temporary_app_blocks"() TO "service_role";



GRANT ALL ON FUNCTION "public"."file_manual_bypass_event"("p_kid_id" "uuid", "p_note" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."file_manual_bypass_event"("p_kid_id" "uuid", "p_note" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."file_manual_bypass_event"("p_kid_id" "uuid", "p_note" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."fire_behind_state_standard_alerts"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."fire_behind_state_standard_alerts"() TO "anon";
GRANT ALL ON FUNCTION "public"."fire_behind_state_standard_alerts"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."fire_behind_state_standard_alerts"() TO "service_role";



REVOKE ALL ON FUNCTION "public"."force_lock_device"("p_device_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."force_lock_device"("p_device_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."force_lock_device"("p_device_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."force_lock_device"("p_device_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."force_unlock_device"("p_device_id" "uuid", "p_note" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."force_unlock_device"("p_device_id" "uuid", "p_note" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."force_unlock_device"("p_device_id" "uuid", "p_note" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."force_unlock_device"("p_device_id" "uuid", "p_note" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."grade_band_for_level"("p_grade" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."grade_band_for_level"("p_grade" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."grade_band_for_level"("p_grade" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."has_tenant_role"("p_tenant_id" "uuid", "p_roles" "public"."tenant_role"[]) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."has_tenant_role"("p_tenant_id" "uuid", "p_roles" "public"."tenant_role"[]) TO "anon";
GRANT ALL ON FUNCTION "public"."has_tenant_role"("p_tenant_id" "uuid", "p_roles" "public"."tenant_role"[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."has_tenant_role"("p_tenant_id" "uuid", "p_roles" "public"."tenant_role"[]) TO "service_role";



GRANT ALL ON FUNCTION "public"."is_catastrophic_regex"("p" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."is_catastrophic_regex"("p" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."is_catastrophic_regex"("p" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."is_guardian"("p_kid_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."is_guardian"("p_kid_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."is_guardian"("p_kid_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."is_guardian"("p_kid_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."is_tenant_member"("p_tenant_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."is_tenant_member"("p_tenant_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."is_tenant_member"("p_tenant_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."is_tenant_member"("p_tenant_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."issue_install_token"("p_device_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."issue_install_token"("p_device_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."issue_install_token"("p_device_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."issue_install_token"("p_device_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."list_kid_allowlist"("p_kid_id" "uuid", "p_mode_kind" "public"."mode_kind") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."list_kid_allowlist"("p_kid_id" "uuid", "p_mode_kind" "public"."mode_kind") TO "anon";
GRANT ALL ON FUNCTION "public"."list_kid_allowlist"("p_kid_id" "uuid", "p_mode_kind" "public"."mode_kind") TO "authenticated";
GRANT ALL ON FUNCTION "public"."list_kid_allowlist"("p_kid_id" "uuid", "p_mode_kind" "public"."mode_kind") TO "service_role";



GRANT ALL ON FUNCTION "public"."list_my_pending_invitations"() TO "anon";
GRANT ALL ON FUNCTION "public"."list_my_pending_invitations"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."list_my_pending_invitations"() TO "service_role";



REVOKE ALL ON FUNCTION "public"."log_manual_hours_as_parent"("p_kid_id" "uuid", "p_subject_id" "uuid", "p_minutes" integer, "p_occurred_on" "date", "p_note" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."log_manual_hours_as_parent"("p_kid_id" "uuid", "p_subject_id" "uuid", "p_minutes" integer, "p_occurred_on" "date", "p_note" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."log_manual_hours_as_parent"("p_kid_id" "uuid", "p_subject_id" "uuid", "p_minutes" integer, "p_occurred_on" "date", "p_note" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."log_manual_hours_as_parent"("p_kid_id" "uuid", "p_subject_id" "uuid", "p_minutes" integer, "p_occurred_on" "date", "p_note" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."peek_invitation_by_token"("p_token" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."peek_invitation_by_token"("p_token" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."peek_invitation_by_token"("p_token" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."pick_rule_kind_for_app"("p_app_id" "uuid", OUT "o_kind" "public"."allowlist_rule_kind", OUT "o_pattern" "text", OUT "o_display_name" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."pick_rule_kind_for_app"("p_app_id" "uuid", OUT "o_kind" "public"."allowlist_rule_kind", OUT "o_pattern" "text", OUT "o_display_name" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."pick_rule_kind_for_app"("p_app_id" "uuid", OUT "o_kind" "public"."allowlist_rule_kind", OUT "o_pattern" "text", OUT "o_display_name" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."pick_rule_kind_for_app"("p_app_id" "uuid", OUT "o_kind" "public"."allowlist_rule_kind", OUT "o_pattern" "text", OUT "o_display_name" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."register_parent_device"("p_platform" "text", "p_push_token" "text", "p_device_label" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."register_parent_device"("p_platform" "text", "p_push_token" "text", "p_device_label" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."register_parent_device"("p_platform" "text", "p_push_token" "text", "p_device_label" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."register_parent_device"("p_platform" "text", "p_push_token" "text", "p_device_label" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."remove_allowlist_rule"("p_rule_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."remove_allowlist_rule"("p_rule_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."remove_allowlist_rule"("p_rule_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."remove_allowlist_rule"("p_rule_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."remove_youtube_allowlist"("p_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."remove_youtube_allowlist"("p_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."remove_youtube_allowlist"("p_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."remove_youtube_allowlist"("p_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."rename_parent_device"("p_device_id" "uuid", "p_label" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."rename_parent_device"("p_device_id" "uuid", "p_label" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."rename_parent_device"("p_device_id" "uuid", "p_label" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."rename_parent_device"("p_device_id" "uuid", "p_label" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."require_can_act"("p_actor" "uuid", "p_kid_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."require_can_act"("p_actor" "uuid", "p_kid_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."require_can_act"("p_actor" "uuid", "p_kid_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."require_can_act"("p_actor" "uuid", "p_kid_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."require_priority_override"("p_actor" "uuid", "p_decider" "uuid", "p_kid_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."require_priority_override"("p_actor" "uuid", "p_decider" "uuid", "p_kid_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."require_priority_override"("p_actor" "uuid", "p_decider" "uuid", "p_kid_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."require_priority_override"("p_actor" "uuid", "p_decider" "uuid", "p_kid_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."return_assignment"("p_assignment_id" "uuid", "p_note" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."return_assignment"("p_assignment_id" "uuid", "p_note" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."return_assignment"("p_assignment_id" "uuid", "p_note" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."return_assignment"("p_assignment_id" "uuid", "p_note" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."revoke_device"("p_device_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."revoke_device"("p_device_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."revoke_device"("p_device_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."revoke_device"("p_device_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."revoke_invitation"("p_invitation_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."revoke_invitation"("p_invitation_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."revoke_invitation"("p_invitation_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."revoke_invitation"("p_invitation_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."school_year_start"("p_at" "date") TO "anon";
GRANT ALL ON FUNCTION "public"."school_year_start"("p_at" "date") TO "authenticated";
GRANT ALL ON FUNCTION "public"."school_year_start"("p_at" "date") TO "service_role";



REVOKE ALL ON FUNCTION "public"."set_default_priority"("p_kid_id" "uuid", "p_user_id" "uuid", "p_priority" integer) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."set_default_priority"("p_kid_id" "uuid", "p_user_id" "uuid", "p_priority" integer) TO "anon";
GRANT ALL ON FUNCTION "public"."set_default_priority"("p_kid_id" "uuid", "p_user_id" "uuid", "p_priority" integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."set_default_priority"("p_kid_id" "uuid", "p_user_id" "uuid", "p_priority" integer) TO "service_role";



REVOKE ALL ON FUNCTION "public"."set_device_quit_pin"("p_device_id" "uuid", "p_pin" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."set_device_quit_pin"("p_device_id" "uuid", "p_pin" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."set_device_quit_pin"("p_device_id" "uuid", "p_pin" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."set_device_quit_pin"("p_device_id" "uuid", "p_pin" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."set_updated_at"() TO "anon";
GRANT ALL ON FUNCTION "public"."set_updated_at"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."set_updated_at"() TO "service_role";



REVOKE ALL ON FUNCTION "public"."trigger_dispatch_push"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."trigger_dispatch_push"() TO "anon";
GRANT ALL ON FUNCTION "public"."trigger_dispatch_push"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."trigger_dispatch_push"() TO "service_role";



REVOKE ALL ON FUNCTION "public"."upsert_guardian_priority_block"("p_id" "uuid", "p_kid_id" "uuid", "p_user_id" "uuid", "p_name" "text", "p_weekday_mask" smallint, "p_start_local" time without time zone, "p_end_local" time without time zone, "p_timezone" "text", "p_priority" integer) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."upsert_guardian_priority_block"("p_id" "uuid", "p_kid_id" "uuid", "p_user_id" "uuid", "p_name" "text", "p_weekday_mask" smallint, "p_start_local" time without time zone, "p_end_local" time without time zone, "p_timezone" "text", "p_priority" integer) TO "anon";
GRANT ALL ON FUNCTION "public"."upsert_guardian_priority_block"("p_id" "uuid", "p_kid_id" "uuid", "p_user_id" "uuid", "p_name" "text", "p_weekday_mask" smallint, "p_start_local" time without time zone, "p_end_local" time without time zone, "p_timezone" "text", "p_priority" integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."upsert_guardian_priority_block"("p_id" "uuid", "p_kid_id" "uuid", "p_user_id" "uuid", "p_name" "text", "p_weekday_mask" smallint, "p_start_local" time without time zone, "p_end_local" time without time zone, "p_timezone" "text", "p_priority" integer) TO "service_role";



REVOKE ALL ON FUNCTION "public"."write_audit"("p_tenant_id" "uuid", "p_actor_user_id" "uuid", "p_action" "text", "p_target_kind" "text", "p_target_id" "uuid", "p_payload" "jsonb") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."write_audit"("p_tenant_id" "uuid", "p_actor_user_id" "uuid", "p_action" "text", "p_target_kind" "text", "p_target_id" "uuid", "p_payload" "jsonb") TO "anon";
GRANT ALL ON FUNCTION "public"."write_audit"("p_tenant_id" "uuid", "p_actor_user_id" "uuid", "p_action" "text", "p_target_kind" "text", "p_target_id" "uuid", "p_payload" "jsonb") TO "authenticated";
GRANT ALL ON FUNCTION "public"."write_audit"("p_tenant_id" "uuid", "p_actor_user_id" "uuid", "p_action" "text", "p_target_kind" "text", "p_target_id" "uuid", "p_payload" "jsonb") TO "service_role";



GRANT ALL ON TABLE "public"."alerts" TO "anon";
GRANT ALL ON TABLE "public"."alerts" TO "authenticated";
GRANT ALL ON TABLE "public"."alerts" TO "service_role";



GRANT ALL ON TABLE "public"."allowlist_rules" TO "anon";
GRANT ALL ON TABLE "public"."allowlist_rules" TO "authenticated";
GRANT ALL ON TABLE "public"."allowlist_rules" TO "service_role";



GRANT ALL ON TABLE "public"."allowlists" TO "anon";
GRANT ALL ON TABLE "public"."allowlists" TO "authenticated";
GRANT ALL ON TABLE "public"."allowlists" TO "service_role";



GRANT ALL ON TABLE "public"."assignment_events" TO "anon";
GRANT ALL ON TABLE "public"."assignment_events" TO "authenticated";
GRANT ALL ON TABLE "public"."assignment_events" TO "service_role";



GRANT ALL ON TABLE "public"."assignment_links" TO "anon";
GRANT ALL ON TABLE "public"."assignment_links" TO "authenticated";
GRANT ALL ON TABLE "public"."assignment_links" TO "service_role";



GRANT ALL ON TABLE "public"."assignments" TO "anon";
GRANT ALL ON TABLE "public"."assignments" TO "authenticated";
GRANT ALL ON TABLE "public"."assignments" TO "service_role";



GRANT ALL ON TABLE "public"."audit_log" TO "anon";
GRANT ALL ON TABLE "public"."audit_log" TO "authenticated";
GRANT ALL ON TABLE "public"."audit_log" TO "service_role";



GRANT ALL ON TABLE "public"."bypass_events" TO "anon";
GRANT ALL ON TABLE "public"."bypass_events" TO "authenticated";
GRANT ALL ON TABLE "public"."bypass_events" TO "service_role";



GRANT ALL ON TABLE "public"."device_nonces" TO "anon";
GRANT ALL ON TABLE "public"."device_nonces" TO "authenticated";
GRANT ALL ON TABLE "public"."device_nonces" TO "service_role";



GRANT ALL ON TABLE "public"."devices" TO "anon";
GRANT ALL ON TABLE "public"."devices" TO "authenticated";
GRANT ALL ON TABLE "public"."devices" TO "service_role";



GRANT ALL ON TABLE "public"."guardian_priority_blocks" TO "anon";
GRANT ALL ON TABLE "public"."guardian_priority_blocks" TO "authenticated";
GRANT ALL ON TABLE "public"."guardian_priority_blocks" TO "service_role";



GRANT ALL ON TABLE "public"."guardianships" TO "anon";
GRANT ALL ON TABLE "public"."guardianships" TO "authenticated";
GRANT ALL ON TABLE "public"."guardianships" TO "service_role";



GRANT ALL ON TABLE "public"."installed_apps" TO "anon";
GRANT ALL ON TABLE "public"."installed_apps" TO "authenticated";
GRANT ALL ON TABLE "public"."installed_apps" TO "service_role";



GRANT ALL ON TABLE "public"."invitation_kids" TO "anon";
GRANT ALL ON TABLE "public"."invitation_kids" TO "authenticated";
GRANT ALL ON TABLE "public"."invitation_kids" TO "service_role";



GRANT ALL ON TABLE "public"."kids" TO "anon";
GRANT ALL ON TABLE "public"."kids" TO "authenticated";
GRANT ALL ON TABLE "public"."kids" TO "service_role";



GRANT ALL ON TABLE "public"."manual_hours" TO "anon";
GRANT ALL ON TABLE "public"."manual_hours" TO "authenticated";
GRANT ALL ON TABLE "public"."manual_hours" TO "service_role";



GRANT ALL ON TABLE "public"."parent_devices" TO "anon";
GRANT ALL ON TABLE "public"."parent_devices" TO "authenticated";
GRANT ALL ON TABLE "public"."parent_devices" TO "service_role";



GRANT ALL ON TABLE "public"."policy_pushes" TO "anon";
GRANT ALL ON TABLE "public"."policy_pushes" TO "authenticated";
GRANT ALL ON TABLE "public"."policy_pushes" TO "service_role";



GRANT ALL ON TABLE "public"."state_standards" TO "anon";
GRANT ALL ON TABLE "public"."state_standards" TO "authenticated";
GRANT ALL ON TABLE "public"."state_standards" TO "service_role";



GRANT ALL ON TABLE "public"."subjects" TO "anon";
GRANT ALL ON TABLE "public"."subjects" TO "authenticated";
GRANT ALL ON TABLE "public"."subjects" TO "service_role";



GRANT ALL ON TABLE "public"."tenant_memberships" TO "anon";
GRANT ALL ON TABLE "public"."tenant_memberships" TO "authenticated";
GRANT ALL ON TABLE "public"."tenant_memberships" TO "service_role";



GRANT ALL ON TABLE "public"."tenants" TO "anon";
GRANT ALL ON TABLE "public"."tenants" TO "authenticated";
GRANT ALL ON TABLE "public"."tenants" TO "service_role";



GRANT ALL ON TABLE "public"."time_blocks" TO "anon";
GRANT ALL ON TABLE "public"."time_blocks" TO "authenticated";
GRANT ALL ON TABLE "public"."time_blocks" TO "service_role";



GRANT ALL ON TABLE "public"."url_activity" TO "anon";
GRANT ALL ON TABLE "public"."url_activity" TO "authenticated";
GRANT ALL ON TABLE "public"."url_activity" TO "service_role";



GRANT ALL ON TABLE "public"."url_subject_rules" TO "anon";
GRANT ALL ON TABLE "public"."url_subject_rules" TO "authenticated";
GRANT ALL ON TABLE "public"."url_subject_rules" TO "service_role";



GRANT ALL ON TABLE "public"."users" TO "anon";
GRANT ALL ON TABLE "public"."users" TO "authenticated";
GRANT ALL ON TABLE "public"."users" TO "service_role";



GRANT ALL ON TABLE "public"."youtube_allowlist" TO "anon";
GRANT ALL ON TABLE "public"."youtube_allowlist" TO "authenticated";
GRANT ALL ON TABLE "public"."youtube_allowlist" TO "service_role";



ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES  TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES  TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES  TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES  TO "service_role";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS  TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS  TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS  TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS  TO "service_role";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES  TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES  TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES  TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES  TO "service_role";






