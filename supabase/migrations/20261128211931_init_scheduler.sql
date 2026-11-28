-- Altar-server scheduler schema.
--
-- Apply this to a new Supabase database later. It does not insert a parish
-- name, create a project, or connect to an existing database.
--
-- Draft and published Masses are different rows. Editing a template, editing
-- a draft, or deleting a draft does not update a published row. Publishing
-- either promotes a draft that has never been published, or inserts a new
-- published copy and moves service_publication_heads. The previous published
-- row is left as it was.
--
-- Phone and email exist only on family_contacts (parents). servers has first
-- name, last name, family, and rank. Families read the current published
-- schedule, which shows server first names and roles, not another household's
-- contacts.

create schema if not exists private;

revoke all on schema private from public;
grant usage on schema private to authenticated;

comment on schema private is
  'Helpers for row level security. Not exposed by the Data API. security definer functions here only answer who the caller is.';

create type public.app_role as enum ('admin', 'parent');

comment on type public.app_role is
  'admin runs the parish. parent is one household. There is no third role.';

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------

create table public.parish_settings (
  id smallint primary key default 1,
  parish_name text not null,
  timezone text,
  created_at timestamptz not null default pg_catalog.now(),
  updated_at timestamptz not null default pg_catalog.now(),
  constraint parish_settings_singleton check (id = 1),
  constraint parish_settings_name_not_blank check (length(btrim(parish_name)) > 0),
  constraint parish_settings_timezone_not_blank check (
    timezone is null or length(btrim(timezone)) > 0
  )
);

comment on table public.parish_settings is
  'One row, inserted by an admin after deploy. This migration does not seed a parish name or a timezone.';

create table public.serving_roles (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  sort_order integer not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default pg_catalog.now(),
  updated_at timestamptz not null default pg_catalog.now(),
  constraint serving_roles_name_not_blank check (length(btrim(name)) > 0)
);

create unique index serving_roles_name_lower_idx
  on public.serving_roles (lower(name));

comment on table public.serving_roles is
  'Training, Assistant, Cross Bearer, and Thurifer are inserted below as a starting set. Admins can insert more. Renaming a role does not rewrite instance_slots.role_name or published roster rows.';

create table public.user_roles (
  user_id uuid not null references auth.users (id) on delete cascade,
  role public.app_role not null,
  created_at timestamptz not null default pg_catalog.now(),
  primary key (user_id, role)
);

comment on table public.user_roles is
  'Authorization lives here, not in user_metadata. The first admin is inserted from the SQL editor, which bypasses row level security. A signed-in parent cannot grant roles.';

create table public.families (
  id uuid primary key default gen_random_uuid(),
  family_name text not null,
  active boolean not null default true,
  created_at timestamptz not null default pg_catalog.now(),
  updated_at timestamptz not null default pg_catalog.now(),
  constraint families_name_not_blank check (length(btrim(family_name)) > 0)
);

comment on table public.families is
  'A household. No phone and no email on this table. Parent contact data is family_contacts. The login is auth.users, linked from family_users.';

create table public.family_users (
  user_id uuid primary key references auth.users (id) on delete cascade,
  family_id uuid not null references public.families (id) on delete cascade,
  created_at timestamptz not null default pg_catalog.now()
);

create index family_users_family_id_idx on public.family_users (family_id);

comment on table public.family_users is
  'Which login belongs to which household. One login, one household. A household may have more than one login. No phone or email column.';

create table public.family_contacts (
  id uuid primary key default gen_random_uuid(),
  family_id uuid not null references public.families (id) on delete cascade,
  title text,
  first_name text not null,
  last_name text not null,
  phone text,
  email text,
  created_at timestamptz not null default pg_catalog.now(),
  updated_at timestamptz not null default pg_catalog.now(),
  constraint family_contacts_first_name_not_blank check (length(btrim(first_name)) > 0),
  constraint family_contacts_last_name_not_blank check (length(btrim(last_name)) > 0),
  constraint family_contacts_title_not_blank check (
    title is null or length(btrim(title)) > 0
  ),
  constraint family_contacts_phone_not_blank check (
    phone is null or length(btrim(phone)) > 0
  ),
  constraint family_contacts_email_not_blank check (
    email is null or length(btrim(email)) > 0
  )
);

create index family_contacts_family_id_idx on public.family_contacts (family_id);

comment on table public.family_contacts is
  'Parent contacts only. phone and email on this table are the only contact columns in the schema. A parent can read and edit the contacts for their own household. Another household''s parent phone and email are not readable.';

comment on column public.family_contacts.phone is
  'Parent phone. Never copy this onto a schedule, roster, or server row.';

comment on column public.family_contacts.email is
  'Parent email for the household. The Auth login address stays in auth.users. Neither is a child''s email.';

create table public.servers (
  id uuid primary key default gen_random_uuid(),
  family_id uuid not null references public.families (id) on delete restrict,
  first_name text not null,
  last_name text not null,
  rank_id uuid not null references public.serving_roles (id) on delete restrict,
  active boolean not null default true,
  created_at timestamptz not null default pg_catalog.now(),
  updated_at timestamptz not null default pg_catalog.now(),
  constraint servers_first_name_not_blank check (length(btrim(first_name)) > 0),
  constraint servers_last_name_not_blank check (length(btrim(last_name)) > 0)
);

create index servers_family_id_idx on public.servers (family_id);
create index servers_rank_id_idx on public.servers (rank_id);

comment on table public.servers is
  'A server is a first name, a last name, a family, and a rank. Do not add phone or email here, and do not add a child contact table. Other households do not get a select policy on this table. Their view of the schedule is published_roster_entries, which stores a first name and a role.';

comment on column public.servers.rank_id is
  'The server''s rank (Training, Assistant, Cross Bearer, Thurifer, or a role an admin adds later).';

create table public.mass_templates (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  -- 0 = Sunday through 6 = Saturday, matching PostgreSQL extract(dow).
  weekday smallint not null,
  -- Wall-clock time in the parish, with no time zone, so a session TimeZone
  -- cannot move 9:00 onto the previous evening.
  start_time time not null,
  end_time time,
  liturgy_kind text not null,
  location text,
  notes text,
  active boolean not null default true,
  created_at timestamptz not null default pg_catalog.now(),
  updated_at timestamptz not null default pg_catalog.now(),
  constraint mass_templates_name_not_blank check (length(btrim(name)) > 0),
  constraint mass_templates_weekday_range check (weekday between 0 and 6),
  constraint mass_templates_liturgy_not_blank check (length(btrim(liturgy_kind)) > 0),
  constraint mass_templates_end_after_start check (end_time is null or end_time > start_time),
  constraint mass_templates_location_not_blank check (
    location is null or length(btrim(location)) > 0
  )
);

comment on table public.mass_templates is
  'A repeating Mass: weekday, time, liturgy kind, and required slots. Dated services are service_instances. Nothing in this table updates those rows. Generation copies the values.';

comment on column public.mass_templates.weekday is
  '0 = Sunday through 6 = Saturday. Same numbering as extract(dow from service_date).';

create table public.template_slots (
  id uuid primary key default gen_random_uuid(),
  template_id uuid not null references public.mass_templates (id) on delete cascade,
  role_id uuid not null references public.serving_roles (id) on delete restrict,
  quantity integer not null,
  created_at timestamptz not null default pg_catalog.now(),
  updated_at timestamptz not null default pg_catalog.now(),
  constraint template_slots_quantity_positive check (quantity >= 1),
  constraint template_slots_one_row_per_role unique (template_id, role_id)
);

create index template_slots_role_id_idx on public.template_slots (role_id);

comment on table public.template_slots is
  'One row per role. quantity is how many people that role needs: two Assistants is quantity 2, not a second label. Generation expands quantity into that many instance_slots. Changing quantity later does not add or remove slots on instances that already exist. There is no foreign key from instance_slots back here.';

comment on column public.template_slots.quantity is
  'Number of seats for this role. Two Assistants is 2. Each seat becomes its own instance_slots row.';

create table public.service_instances (
  id uuid primary key default gen_random_uuid(),
  template_id uuid references public.mass_templates (id) on delete restrict,
  occurrence_key uuid not null default gen_random_uuid(),
  -- Calendar date in the parish. Not a UTC timestamp.
  service_date date not null,
  start_time time not null,
  end_time time,
  liturgy_kind text not null,
  title text,
  location text,
  notes text,
  status text not null,
  published_at timestamptz,
  -- Not a foreign key. A foreign key with ON DELETE SET NULL would update the
  -- published row when the draft it was copied from is deleted.
  copied_from_id uuid,
  created_at timestamptz not null default pg_catalog.now(),
  updated_at timestamptz not null default pg_catalog.now(),
  constraint service_instances_status_check check (status in ('draft', 'published')),
  constraint service_instances_published_at_check check (
    (status = 'draft' and published_at is null)
    or (status = 'published' and published_at is not null)
  ),
  constraint service_instances_liturgy_not_blank check (length(btrim(liturgy_kind)) > 0),
  constraint service_instances_end_after_start check (end_time is null or end_time > start_time),
  constraint service_instances_title_not_blank check (
    title is null or length(btrim(title)) > 0
  ),
  constraint service_instances_location_not_blank check (
    location is null or length(btrim(location)) > 0
  ),
  constraint service_instances_not_copied_from_self check (
    copied_from_id is null or copied_from_id <> id
  )
);

create index service_instances_template_date_idx
  on public.service_instances (template_id, service_date);

create index service_instances_occurrence_key_idx
  on public.service_instances (occurrence_key);

create index service_instances_copied_from_id_idx
  on public.service_instances (copied_from_id);

create unique index service_instances_one_draft_per_occurrence_idx
  on public.service_instances (occurrence_key)
  where status = 'draft';

create unique index service_instances_one_generated_draft_per_date_idx
  on public.service_instances (template_id, service_date)
  where status = 'draft' and template_id is not null;

comment on table public.service_instances is
  'A dated service. status is draft or published. Times and the liturgy kind are stored on this row, copied from the template at generation, so a later template edit does not change them. A template cannot be deleted while an instance points at it; set mass_templates.active false instead, which does not touch instances. Families select only the current published row (see service_publication_heads). Older published rows stay in the table unchanged and are not rewritten to hide them.';

comment on column public.service_instances.occurrence_key is
  'Groups the draft and every published version of one dated service. It does not change. A new occurrence gets a new key.';

comment on column public.service_instances.copied_from_id is
  'Uuid of the row this one was copied from. Not a foreign key, so deleting that draft does not update this published row.';

comment on column public.service_instances.notes is
  'Schedule note copied onto the published row families can read. Not a place for a parent phone number.';

create table public.instance_slots (
  id uuid primary key default gen_random_uuid(),
  service_instance_id uuid not null references public.service_instances (id) on delete cascade,
  role_id uuid not null references public.serving_roles (id) on delete restrict,
  role_name text not null,
  seat_number integer not null,
  created_at timestamptz not null default pg_catalog.now(),
  constraint instance_slots_role_name_not_blank check (length(btrim(role_name)) > 0),
  constraint instance_slots_seat_positive check (seat_number >= 1),
  constraint instance_slots_one_seat unique (service_instance_id, role_id, seat_number)
);

create index instance_slots_role_id_idx on public.instance_slots (role_id);

comment on table public.instance_slots is
  'One seat on one dated service. Two Assistants are two rows (seat_number 1 and 2), expanded from template_slots.quantity. role_name is a snapshot. These rows are not updated when the template or the role catalog changes. Slots on a published instance are frozen; the next publish copies them onto a new instance.';

create table public.assignments (
  id uuid primary key default gen_random_uuid(),
  instance_slot_id uuid not null references public.instance_slots (id) on delete cascade,
  server_id uuid not null references public.servers (id) on delete restrict,
  replaces_assignment_id uuid references public.assignments (id) on delete restrict,
  created_at timestamptz not null default pg_catalog.now(),
  constraint assignments_not_self_replace check (
    replaces_assignment_id is null or replaces_assignment_id <> id
  )
);

create index assignments_instance_slot_id_idx on public.assignments (instance_slot_id);
create index assignments_server_id_idx on public.assignments (server_id);
create index assignments_replaces_assignment_id_idx
  on public.assignments (replaces_assignment_id);

create unique index assignments_one_original_per_slot_idx
  on public.assignments (instance_slot_id)
  where replaces_assignment_id is null;

create unique index assignments_one_replacement_idx
  on public.assignments (replaces_assignment_id)
  where replaces_assignment_id is not null;

comment on table public.assignments is
  'Fills one seat. A substitute is a new row with replaces_assignment_id pointing at the assignment it covers. That insert does not delete or update the original row. There is no substitute badge column. Assignments on a published instance are frozen; add the substitute on a draft, then publish a new copy. The original remains on the previous published instance.';

comment on column public.assignments.replaces_assignment_id is
  'Null on the original assignment. Set on a substitute. The referenced row stays.';

create table public.service_publication_heads (
  occurrence_key uuid primary key,
  published_instance_id uuid not null unique
    references public.service_instances (id) on delete restrict,
  published_at timestamptz not null
);

comment on table public.service_publication_heads is
  'Which published row families currently see for an occurrence. Republishing updates this pointer only. It does not update the previous service_instances row.';

create table public.published_roster_entries (
  id uuid primary key default gen_random_uuid(),
  service_instance_id uuid not null references public.service_instances (id) on delete restrict,
  instance_slot_id uuid not null unique references public.instance_slots (id) on delete restrict,
  role_name text not null,
  seat_number integer not null,
  server_first_name text not null,
  is_substitute boolean not null,
  created_at timestamptz not null default pg_catalog.now(),
  constraint published_roster_entries_role_name_not_blank check (length(btrim(role_name)) > 0),
  constraint published_roster_entries_first_name_not_blank check (
    length(btrim(server_first_name)) > 0
  ),
  constraint published_roster_entries_seat_positive check (seat_number >= 1)
);

create index published_roster_entries_service_instance_id_idx
  on public.published_roster_entries (service_instance_id);

comment on table public.published_roster_entries is
  'The family-visible schedule. publish_service_draft writes it from the signed-in admin, copying server first names only. There is no last name, family id, server id, phone, or email, so this table cannot be joined back to another household''s contacts. Do not add those columns. Do not read it with the service-role key.';

comment on column public.published_roster_entries.server_first_name is
  'Snapshot of servers.first_name at publish. Last name is not copied.';

comment on column public.published_roster_entries.is_substitute is
  'True when the person on this seat is a substitute assignment. The original assignment row is still in assignments.';

create table public.training_resources (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  kind text not null,
  role_id uuid references public.serving_roles (id) on delete restrict,
  body text not null default '',
  status text not null default 'draft',
  published_at timestamptz,
  created_at timestamptz not null default pg_catalog.now(),
  updated_at timestamptz not null default pg_catalog.now(),
  constraint training_resources_title_not_blank check (length(btrim(title)) > 0),
  constraint training_resources_kind_check check (kind in ('rubric', 'role_instructions')),
  constraint training_resources_role_instructions_have_role check (
    kind <> 'role_instructions' or role_id is not null
  ),
  constraint training_resources_status_check check (status in ('draft', 'published')),
  constraint training_resources_published_at_check check (
    (status = 'draft' and published_at is null)
    or (status = 'published' and published_at is not null)
  )
);

create index training_resources_role_id_idx on public.training_resources (role_id);
create index training_resources_status_idx on public.training_resources (status);

comment on table public.training_resources is
  'A rubric (role optional) or per-role instructions. Drafts are admin-only. Signed-in parents can select rows whose status is published.';

-- ---------------------------------------------------------------------------
-- Identity helpers. security definer so policies can read user_roles and
-- family_users without recursive row level security. Each one uses auth.uid()
-- and takes no user id argument, so a caller cannot ask about someone else.
-- They do not read family_contacts, servers, or the schedule.
-- ---------------------------------------------------------------------------

create function private.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $fn$
  select exists (
    select 1
    from public.user_roles
    where user_id = (select auth.uid())
      and role = 'admin'
  );
$fn$;

create function private.is_parent()
returns boolean
language sql
stable
security definer
set search_path = ''
as $fn$
  select exists (
    select 1
    from public.user_roles
    where user_id = (select auth.uid())
      and role = 'parent'
  );
$fn$;

create function private.current_family_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $fn$
  select family_id
  from public.family_users
  where user_id = (select auth.uid());
$fn$;

-- Volatile on purpose: the publish flag is set mid-transaction, and a stable
-- function could cache the old value inside the publish statement.
create function private.is_publishing()
returns boolean
language sql
volatile
security invoker
set search_path = ''
as $fn$
  select pg_catalog.current_setting('app.publishing', true) = 'on';
$fn$;

comment on function private.is_admin() is
  'True when the signed-in user has the admin role. security definer only to read user_roles despite RLS. Not a service-role path, and not a schedule or contact read.';

comment on function private.is_parent() is
  'True when the signed-in user has the parent role. Same boundary as private.is_admin.';

comment on function private.current_family_id() is
  'The caller''s household. Null when the caller has no family_users row. Does not accept another user id.';

revoke all on function private.is_admin() from public, anon, service_role;
revoke all on function private.is_parent() from public, anon, service_role;
revoke all on function private.current_family_id() from public, anon, service_role;
revoke all on function private.is_publishing() from public, anon, service_role;
grant execute on function private.is_admin() to authenticated;
grant execute on function private.is_parent() to authenticated;
grant execute on function private.current_family_id() to authenticated;
grant execute on function private.is_publishing() to authenticated;

-- ---------------------------------------------------------------------------
-- Triggers
-- ---------------------------------------------------------------------------

create function private.touch_updated_at()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $fn$
begin
  new.updated_at = pg_catalog.now();
  return new;
end;
$fn$;

create function private.api_session()
returns boolean
language sql
stable
security invoker
set search_path = ''
as $fn$
  select current_user in ('anon', 'authenticated', 'authenticator', 'service_role');
$fn$;

revoke all on function private.api_session() from public, anon, service_role;
grant execute on function private.api_session() to authenticated;

-- Blocks API roles, including service_role, unless the JWT belongs to an admin.
-- The database owner (SQL editor) is not an API role and can still insert the
-- first admin. This is the backstop if a policy is later written too wide.
create function private.guard_admin_only()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $fn$
begin
  if private.api_session() and not private.is_admin() then
    raise exception 'only an admin can change this row'
      using errcode = '42501';
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$fn$;

create function private.guard_family_contact_write()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $fn$
declare
  v_family uuid;
begin
  if private.api_session() then
    if private.is_admin() then
      null;
    elsif private.is_parent() then
      v_family := private.current_family_id();
      if tg_op = 'DELETE' then
        if old.family_id is distinct from v_family then
          raise exception 'you can only change contacts in your own household'
            using errcode = '42501';
        end if;
      elsif new.family_id is distinct from v_family
        or (tg_op = 'UPDATE' and old.family_id is distinct from v_family) then
        raise exception 'you can only change contacts in your own household'
          using errcode = '42501';
      end if;
    else
      raise exception 'only a parent or an admin can change contacts'
        using errcode = '42501';
    end if;
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$fn$;

create function private.guard_server_write()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $fn$
declare
  v_family uuid;
begin
  if private.api_session() then
    if tg_op = 'INSERT' or tg_op = 'DELETE' then
      if not private.is_admin() then
        raise exception 'only an admin can add or remove a server'
          using errcode = '42501';
      end if;
    elsif private.is_admin() then
      null;
    elsif private.is_parent() then
      v_family := private.current_family_id();
      if old.family_id is distinct from v_family
        or new.family_id is distinct from v_family then
        raise exception 'you can only edit servers in your own household'
          using errcode = '42501';
      end if;
      if new.rank_id is distinct from old.rank_id
        or new.active is distinct from old.active then
        raise exception 'only an admin can change a server rank or active flag'
          using errcode = '42501';
      end if;
    else
      raise exception 'only a parent or an admin can edit a server'
        using errcode = '42501';
    end if;
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$fn$;

-- security definer so the status check sees the row even when the caller
-- cannot select it. The function returns the trigger row or raises. It does
-- not return contact data.
create function private.guard_service_instance()
returns trigger
language plpgsql
security definer
set search_path = ''
as $fn$
begin
  if tg_op = 'INSERT' then
    if new.status = 'published' and not private.is_publishing() then
      raise exception 'new instances are drafts; call publish_service_draft() to publish';
    end if;
    return new;
  end if;

  if tg_op = 'DELETE' then
    if old.status = 'published' then
      raise exception 'published service instances cannot be deleted';
    end if;
    return old;
  end if;

  if old.status = 'published' then
    raise exception 'published service instances cannot be changed in place';
  end if;

  if new.occurrence_key is distinct from old.occurrence_key then
    raise exception 'occurrence_key cannot change';
  end if;

  if new.status = 'published' then
    if not private.is_publishing() then
      raise exception 'call publish_service_draft() to publish';
    end if;
    if exists (
      select 1
      from public.service_instances as existing
      where existing.occurrence_key = old.occurrence_key
        and existing.status = 'published'
        and existing.id <> old.id
    ) then
      raise exception 'this occurrence already has a published instance; publishing inserts a new copy';
    end if;
  end if;

  return new;
end;
$fn$;

create function private.fill_slot_role_name()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $fn$
begin
  if tg_op = 'INSERT' and (new.role_name is null or length(btrim(new.role_name)) = 0) then
    select name into new.role_name
    from public.serving_roles
    where id = new.role_id;
  end if;
  return new;
end;
$fn$;

create function private.guard_instance_slot()
returns trigger
language plpgsql
security definer
set search_path = ''
as $fn$
declare
  v_instance uuid;
  v_status text;
begin
  v_instance := case
    when tg_op = 'DELETE' then old.service_instance_id
    else new.service_instance_id
  end;

  select status into v_status
  from public.service_instances
  where id = v_instance;

  if v_status = 'published' and not private.is_publishing() then
    raise exception 'slots on a published instance are frozen';
  end if;

  if tg_op = 'UPDATE' and new.service_instance_id is distinct from old.service_instance_id then
    raise exception 'a slot cannot move to another instance';
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$fn$;

create function private.guard_assignment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $fn$
declare
  v_slot uuid;
  v_status text;
  v_target_slot uuid;
begin
  if tg_op = 'UPDATE' then
    if new.instance_slot_id is distinct from old.instance_slot_id
      or new.replaces_assignment_id is distinct from old.replaces_assignment_id then
      raise exception 'an assignment stays on its slot; a substitute is a new row';
    end if;
  end if;

  if tg_op <> 'DELETE' and new.replaces_assignment_id is not null then
    select instance_slot_id into v_target_slot
    from public.assignments
    where id = new.replaces_assignment_id;

    if v_target_slot is null then
      raise exception 'the assignment a substitute replaces does not exist';
    end if;
    if v_target_slot is distinct from new.instance_slot_id then
      raise exception 'a substitute fills the same slot as the assignment it replaces';
    end if;
  end if;

  v_slot := case
    when tg_op = 'DELETE' then old.instance_slot_id
    else new.instance_slot_id
  end;

  select instance.status into v_status
  from public.instance_slots as slot
  join public.service_instances as instance
    on instance.id = slot.service_instance_id
  where slot.id = v_slot;

  if v_status = 'published' and not private.is_publishing() then
    raise exception 'assignments on a published instance are frozen; add a substitute on a draft and publish a new copy';
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$fn$;

create function private.guard_publication_head()
returns trigger
language plpgsql
security definer
set search_path = ''
as $fn$
declare
  v_status text;
begin
  if not private.is_publishing() then
    raise exception 'the publication head moves only inside publish_service_draft()';
  end if;

  if tg_op <> 'DELETE' then
    select status into v_status
    from public.service_instances
    where id = new.published_instance_id;

    if v_status is distinct from 'published' then
      raise exception 'the publication head must point at a published instance';
    end if;
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$fn$;

create function private.guard_roster_write()
returns trigger
language plpgsql
security definer
set search_path = ''
as $fn$
begin
  if not private.is_publishing() then
    raise exception 'roster rows are written only inside publish_service_draft()';
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$fn$;

create function private.sync_training_resource_status()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $fn$
begin
  if new.status = 'published'
    and (tg_op = 'INSERT' or old.status is distinct from 'published') then
    new.published_at = pg_catalog.now();
  elsif new.status = 'draft' then
    new.published_at = null;
  end if;
  return new;
end;
$fn$;

revoke all on function private.touch_updated_at() from public, anon, authenticated, service_role;
revoke all on function private.guard_admin_only() from public, anon, authenticated, service_role;
revoke all on function private.guard_family_contact_write() from public, anon, authenticated, service_role;
revoke all on function private.guard_server_write() from public, anon, authenticated, service_role;
revoke all on function private.guard_service_instance() from public, anon, authenticated, service_role;
revoke all on function private.fill_slot_role_name() from public, anon, authenticated, service_role;
revoke all on function private.guard_instance_slot() from public, anon, authenticated, service_role;
revoke all on function private.guard_assignment() from public, anon, authenticated, service_role;
revoke all on function private.guard_publication_head() from public, anon, authenticated, service_role;
revoke all on function private.guard_roster_write() from public, anon, authenticated, service_role;
revoke all on function private.sync_training_resource_status() from public, anon, authenticated, service_role;

create trigger trg_touch_updated_at
before update on public.parish_settings
for each row execute function private.touch_updated_at();

create trigger trg_touch_updated_at
before update on public.serving_roles
for each row execute function private.touch_updated_at();

create trigger trg_touch_updated_at
before update on public.families
for each row execute function private.touch_updated_at();

create trigger trg_touch_updated_at
before update on public.family_contacts
for each row execute function private.touch_updated_at();

create trigger trg_touch_updated_at
before update on public.servers
for each row execute function private.touch_updated_at();

create trigger trg_touch_updated_at
before update on public.mass_templates
for each row execute function private.touch_updated_at();

create trigger trg_touch_updated_at
before update on public.template_slots
for each row execute function private.touch_updated_at();

create trigger trg_touch_updated_at
before update on public.service_instances
for each row execute function private.touch_updated_at();

create trigger trg_touch_updated_at
before update on public.training_resources
for each row execute function private.touch_updated_at();

create trigger trg_guard_admin_only
before insert or update or delete on public.parish_settings
for each row execute function private.guard_admin_only();

create trigger trg_guard_admin_only
before insert or update or delete on public.serving_roles
for each row execute function private.guard_admin_only();

create trigger trg_guard_admin_only
before insert or update or delete on public.user_roles
for each row execute function private.guard_admin_only();

create trigger trg_guard_admin_only
before insert or update or delete on public.families
for each row execute function private.guard_admin_only();

create trigger trg_guard_admin_only
before insert or update or delete on public.family_users
for each row execute function private.guard_admin_only();

create trigger trg_guard_admin_only
before insert or update or delete on public.mass_templates
for each row execute function private.guard_admin_only();

create trigger trg_guard_admin_only
before insert or update or delete on public.template_slots
for each row execute function private.guard_admin_only();

create trigger trg_guard_admin_only
before insert or update or delete on public.training_resources
for each row execute function private.guard_admin_only();

create trigger trg_guard_family_contact_write
before insert or update or delete on public.family_contacts
for each row execute function private.guard_family_contact_write();

create trigger trg_guard_server_write
before insert or update or delete on public.servers
for each row execute function private.guard_server_write();

create trigger trg_guard_service_instance
before insert or update or delete on public.service_instances
for each row execute function private.guard_service_instance();

create trigger trg_fill_slot_role_name
before insert on public.instance_slots
for each row execute function private.fill_slot_role_name();

create trigger trg_guard_instance_slot
before insert or update or delete on public.instance_slots
for each row execute function private.guard_instance_slot();

create trigger trg_guard_assignment
before insert or update or delete on public.assignments
for each row execute function private.guard_assignment();

create trigger trg_guard_publication_head
before insert or update or delete on public.service_publication_heads
for each row execute function private.guard_publication_head();

create trigger trg_guard_roster_write
before insert or update or delete on public.published_roster_entries
for each row execute function private.guard_roster_write();

create trigger trg_sync_training_resource_status
before insert or update on public.training_resources
for each row execute function private.sync_training_resource_status();

-- ---------------------------------------------------------------------------
-- Publish, draft, and generation. security invoker: the signed-in admin's
-- row level security still applies. These functions do not run as the
-- service role and do not read family_contacts.
-- ---------------------------------------------------------------------------

create function private.copy_slots_and_assignments(p_from uuid, p_to uuid)
returns void
language plpgsql
security invoker
set search_path = ''
as $fn$
declare
  v_slot record;
  v_assignment record;
  v_new_slot uuid;
  v_new_assignment uuid;
begin
  if not private.is_admin() then
    raise exception 'admin role required' using errcode = '42501';
  end if;

  create temp table if not exists scheduler_slot_map (
    old_id uuid primary key,
    new_id uuid not null
  ) on commit drop;

  create temp table if not exists scheduler_assignment_map (
    old_id uuid primary key,
    new_id uuid not null
  ) on commit drop;

  truncate pg_temp.scheduler_slot_map;
  truncate pg_temp.scheduler_assignment_map;

  for v_slot in
    select id, role_id, role_name, seat_number
    from public.instance_slots
    where service_instance_id = p_from
    order by role_name, seat_number
  loop
    insert into public.instance_slots (service_instance_id, role_id, role_name, seat_number)
    values (p_to, v_slot.role_id, v_slot.role_name, v_slot.seat_number)
    returning id into v_new_slot;

    insert into pg_temp.scheduler_slot_map (old_id, new_id)
    values (v_slot.id, v_new_slot);
  end loop;

  for v_assignment in
    with recursive chain as (
      select
        assignment.id,
        assignment.instance_slot_id,
        assignment.server_id,
        assignment.replaces_assignment_id,
        0 as depth
      from public.assignments as assignment
      where assignment.instance_slot_id in (select old_id from pg_temp.scheduler_slot_map)
        and assignment.replaces_assignment_id is null
      union all
      select
        assignment.id,
        assignment.instance_slot_id,
        assignment.server_id,
        assignment.replaces_assignment_id,
        chain.depth + 1
      from public.assignments as assignment
      join chain on assignment.replaces_assignment_id = chain.id
      where chain.depth < 20
    )
    select id, instance_slot_id, server_id, replaces_assignment_id, depth
    from chain
    order by depth, id
  loop
    insert into public.assignments (instance_slot_id, server_id, replaces_assignment_id)
    values (
      (select new_id from pg_temp.scheduler_slot_map where old_id = v_assignment.instance_slot_id),
      v_assignment.server_id,
      (
        select new_id
        from pg_temp.scheduler_assignment_map
        where old_id = v_assignment.replaces_assignment_id
      )
    )
    returning id into v_new_assignment;

    insert into pg_temp.scheduler_assignment_map (old_id, new_id)
    values (v_assignment.id, v_new_assignment);
  end loop;
end;
$fn$;

create function private.write_published_roster(p_instance_id uuid)
returns void
language plpgsql
security invoker
set search_path = ''
as $fn$
begin
  if not private.is_admin() then
    raise exception 'admin role required' using errcode = '42501';
  end if;

  -- First name only. The select list is the privacy boundary: last name,
  -- family, phone, and email are not available to copy from here.
  insert into public.published_roster_entries (
    service_instance_id,
    instance_slot_id,
    role_name,
    seat_number,
    server_first_name,
    is_substitute
  )
  select
    p_instance_id,
    slot.id,
    slot.role_name,
    slot.seat_number,
    server.first_name,
    leaf.replaces_assignment_id is not null
  from public.instance_slots as slot
  join lateral (
    with recursive chain as (
      select
        assignment.id,
        assignment.server_id,
        assignment.replaces_assignment_id,
        0 as depth
      from public.assignments as assignment
      where assignment.instance_slot_id = slot.id
        and assignment.replaces_assignment_id is null
      union all
      select
        assignment.id,
        assignment.server_id,
        assignment.replaces_assignment_id,
        chain.depth + 1
      from public.assignments as assignment
      join chain on assignment.replaces_assignment_id = chain.id
      where chain.depth < 20
    )
    select server_id, replaces_assignment_id
    from chain
    order by depth desc
    limit 1
  ) as leaf on true
  join public.servers as server on server.id = leaf.server_id
  where slot.service_instance_id = p_instance_id;
end;
$fn$;

revoke all on function private.copy_slots_and_assignments(uuid, uuid) from public, anon, service_role;
revoke all on function private.write_published_roster(uuid) from public, anon, service_role;
grant execute on function private.copy_slots_and_assignments(uuid, uuid) to authenticated;
grant execute on function private.write_published_roster(uuid) to authenticated;

create function public.publish_service_draft(p_draft_id uuid)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $fn$
declare
  v_draft public.service_instances;
  v_existing uuid;
  v_new_id uuid;
  v_key uuid;
begin
  if not private.is_admin() then
    raise exception 'admin role required' using errcode = '42501';
  end if;

  select occurrence_key into v_key
  from public.service_instances
  where id = p_draft_id;

  if v_key is null then
    raise exception 'draft instance not found';
  end if;

  perform 1
  from public.service_instances
  where occurrence_key = v_key
  order by id
  for update;

  select * into v_draft
  from public.service_instances
  where id = p_draft_id;

  if v_draft.status <> 'draft' then
    raise exception 'only a draft can be published';
  end if;

  select id into v_existing
  from public.service_instances
  where occurrence_key = v_key
    and status = 'published'
  order by published_at desc
  limit 1;

  perform set_config('app.publishing', 'on', true);

  if v_existing is null then
    -- Promote. No published row exists, so this update does not touch one.
    update public.service_instances
    set
      status = 'published',
      published_at = pg_catalog.now()
    where id = v_draft.id
      and status = 'draft';

    v_new_id := v_draft.id;
  else
    -- Copy. The existing published row is not in this insert's target list.
    insert into public.service_instances (
      template_id,
      occurrence_key,
      service_date,
      start_time,
      end_time,
      liturgy_kind,
      title,
      location,
      notes,
      status,
      published_at,
      copied_from_id
    ) values (
      v_draft.template_id,
      v_key,
      v_draft.service_date,
      v_draft.start_time,
      v_draft.end_time,
      v_draft.liturgy_kind,
      v_draft.title,
      v_draft.location,
      v_draft.notes,
      'published',
      pg_catalog.now(),
      v_draft.id
    )
    returning id into v_new_id;

    perform private.copy_slots_and_assignments(v_draft.id, v_new_id);
  end if;

  perform private.write_published_roster(v_new_id);

  insert into public.service_publication_heads (
    occurrence_key,
    published_instance_id,
    published_at
  ) values (
    v_key,
    v_new_id,
    pg_catalog.now()
  )
  on conflict (occurrence_key) do update
    set
      published_instance_id = excluded.published_instance_id,
      published_at = excluded.published_at;

  perform set_config('app.publishing', 'off', true);
  return v_new_id;
exception
  when others then
    perform set_config('app.publishing', 'off', true);
    raise;
end;
$fn$;

create function public.open_draft_from_published(p_published_id uuid)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $fn$
declare
  v_published public.service_instances;
  v_head uuid;
  v_draft_id uuid;
begin
  if not private.is_admin() then
    raise exception 'admin role required' using errcode = '42501';
  end if;

  select * into v_published
  from public.service_instances
  where id = p_published_id;

  if not found or v_published.status <> 'published' then
    raise exception 'published instance not found';
  end if;

  perform 1
  from public.service_instances
  where occurrence_key = v_published.occurrence_key
  order by id
  for update;

  select published_instance_id into v_head
  from public.service_publication_heads
  where occurrence_key = v_published.occurrence_key;

  if v_head is distinct from v_published.id then
    raise exception 'open the draft from the instance families currently see';
  end if;

  select id into v_draft_id
  from public.service_instances
  where occurrence_key = v_published.occurrence_key
    and status = 'draft';

  -- A draft is already in progress. Do not copy again, and do not touch the
  -- published row.
  if v_draft_id is not null then
    return v_draft_id;
  end if;

  insert into public.service_instances (
    template_id,
    occurrence_key,
    service_date,
    start_time,
    end_time,
    liturgy_kind,
    title,
    location,
    notes,
    status,
    published_at,
    copied_from_id
  ) values (
    v_published.template_id,
    v_published.occurrence_key,
    v_published.service_date,
    v_published.start_time,
    v_published.end_time,
    v_published.liturgy_kind,
    v_published.title,
    v_published.location,
    v_published.notes,
    'draft',
    null,
    v_published.id
  )
  returning id into v_draft_id;

  perform private.copy_slots_and_assignments(v_published.id, v_draft_id);
  return v_draft_id;
end;
$fn$;

create function public.generate_draft_instances(
  p_template_id uuid,
  p_start date,
  p_end date
)
returns integer
language plpgsql
security invoker
set search_path = ''
as $fn$
declare
  v_template public.mass_templates;
  v_day date;
  v_new_id uuid;
  v_created integer := 0;
  v_inserted boolean;
  v_slot record;
  v_seat integer;
begin
  if not private.is_admin() then
    raise exception 'admin role required' using errcode = '42501';
  end if;

  if p_end < p_start then
    raise exception 'end date is before start date';
  end if;

  if p_end - p_start > 366 then
    raise exception 'date range cannot exceed 366 days';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('mass_template:' || p_template_id::text, 0)
  );

  select * into v_template
  from public.mass_templates
  where id = p_template_id
  for update;

  if not found then
    raise exception 'template not found';
  end if;

  if not v_template.active then
    raise exception 'template is inactive';
  end if;

  create temp table if not exists scheduler_template_slots (
    role_id uuid not null,
    quantity integer not null,
    role_name text not null
  ) on commit drop;

  truncate pg_temp.scheduler_template_slots;

  insert into pg_temp.scheduler_template_slots (role_id, quantity, role_name)
  select slot.role_id, slot.quantity, role.name
  from public.template_slots as slot
  join public.serving_roles as role on role.id = slot.role_id
  where slot.template_id = v_template.id;

  for v_day in
    select generated::date
    from pg_catalog.generate_series(
      p_start::timestamp,
      p_end::timestamp,
      interval '1 day'
    ) as generated
  loop
    if pg_catalog.date_part('dow', v_day)::integer <> v_template.weekday then
      continue;
    end if;

    -- A date that already has an instance keeps that row, including its time.
    -- This does not refresh it from the template.
    if exists (
      select 1
      from public.service_instances as instance
      where instance.template_id = v_template.id
        and instance.service_date = v_day
    ) then
      continue;
    end if;

    v_inserted := true;
    begin
      insert into public.service_instances (
        template_id,
        service_date,
        start_time,
        end_time,
        liturgy_kind,
        title,
        location,
        notes,
        status
      ) values (
        v_template.id,
        v_day,
        v_template.start_time,
        v_template.end_time,
        v_template.liturgy_kind,
        v_template.name,
        v_template.location,
        v_template.notes,
        'draft'
      )
      returning id into v_new_id;
    exception
      when unique_violation then
        v_inserted := false;
    end;

    if not v_inserted then
      continue;
    end if;

    for v_slot in
      select role_id, quantity, role_name
      from pg_temp.scheduler_template_slots
    loop
      for v_seat in 1..v_slot.quantity loop
        insert into public.instance_slots (
          service_instance_id,
          role_id,
          role_name,
          seat_number
        ) values (
          v_new_id,
          v_slot.role_id,
          v_slot.role_name,
          v_seat
        );
      end loop;
    end loop;

    v_created := v_created + 1;
  end loop;

  return v_created;
end;
$fn$;

comment on function public.publish_service_draft(uuid) is
  'Promotes a draft when nothing is published for that occurrence. When a published row already exists, inserts a new published copy and points service_publication_heads at it. Does not update the previous published row.';

comment on function public.open_draft_from_published(uuid) is
  'Inserts a draft copied from the published instance families currently see. If a draft already exists, returns it. Does not update the published row.';

comment on function public.generate_draft_instances(uuid, date, date) is
  'Inserts draft instances for matching weekdays that do not already have one. Copies template time, liturgy kind, and seats. Does not update an instance that already exists.';

revoke all on function public.publish_service_draft(uuid) from public, anon, service_role;
revoke all on function public.open_draft_from_published(uuid) from public, anon, service_role;
revoke all on function public.generate_draft_instances(uuid, date, date) from public, anon, service_role;
grant execute on function public.publish_service_draft(uuid) to authenticated;
grant execute on function public.open_draft_from_published(uuid) to authenticated;
grant execute on function public.generate_draft_instances(uuid, date, date) to authenticated;

-- ---------------------------------------------------------------------------
-- Row level security. Every policy is for authenticated and uses auth.uid()
-- through the helpers above. There is no policy for anon and no policy for
-- service_role. The service role is not granted table access either.
-- ---------------------------------------------------------------------------

alter table public.parish_settings enable row level security;
alter table public.parish_settings force row level security;
alter table public.serving_roles enable row level security;
alter table public.serving_roles force row level security;
alter table public.user_roles enable row level security;
alter table public.user_roles force row level security;
alter table public.families enable row level security;
alter table public.families force row level security;
alter table public.family_users enable row level security;
alter table public.family_users force row level security;
alter table public.family_contacts enable row level security;
alter table public.family_contacts force row level security;
alter table public.servers enable row level security;
alter table public.servers force row level security;
alter table public.mass_templates enable row level security;
alter table public.mass_templates force row level security;
alter table public.template_slots enable row level security;
alter table public.template_slots force row level security;
alter table public.service_instances enable row level security;
alter table public.service_instances force row level security;
alter table public.instance_slots enable row level security;
alter table public.instance_slots force row level security;
alter table public.assignments enable row level security;
alter table public.assignments force row level security;
alter table public.service_publication_heads enable row level security;
alter table public.service_publication_heads force row level security;
alter table public.published_roster_entries enable row level security;
alter table public.published_roster_entries force row level security;
alter table public.training_resources enable row level security;
alter table public.training_resources force row level security;

revoke all on table public.parish_settings from public, anon, authenticated, service_role;
revoke all on table public.serving_roles from public, anon, authenticated, service_role;
revoke all on table public.user_roles from public, anon, authenticated, service_role;
revoke all on table public.families from public, anon, authenticated, service_role;
revoke all on table public.family_users from public, anon, authenticated, service_role;
revoke all on table public.family_contacts from public, anon, authenticated, service_role;
revoke all on table public.servers from public, anon, authenticated, service_role;
revoke all on table public.mass_templates from public, anon, authenticated, service_role;
revoke all on table public.template_slots from public, anon, authenticated, service_role;
revoke all on table public.service_instances from public, anon, authenticated, service_role;
revoke all on table public.instance_slots from public, anon, authenticated, service_role;
revoke all on table public.assignments from public, anon, authenticated, service_role;
revoke all on table public.service_publication_heads from public, anon, authenticated, service_role;
revoke all on table public.published_roster_entries from public, anon, authenticated, service_role;
revoke all on table public.training_resources from public, anon, authenticated, service_role;

grant select, insert, update, delete on table public.parish_settings to authenticated;
grant select, insert, update, delete on table public.serving_roles to authenticated;
grant select, insert, update, delete on table public.user_roles to authenticated;
grant select, insert, update, delete on table public.families to authenticated;
grant select, insert, update, delete on table public.family_users to authenticated;
grant select, insert, update, delete on table public.family_contacts to authenticated;
grant select, insert, update, delete on table public.servers to authenticated;
grant select, insert, update, delete on table public.mass_templates to authenticated;
grant select, insert, update, delete on table public.template_slots to authenticated;
grant select, insert, update, delete on table public.service_instances to authenticated;
grant select, insert, update, delete on table public.instance_slots to authenticated;
grant select, insert, update, delete on table public.assignments to authenticated;
grant select, insert, update, delete on table public.service_publication_heads to authenticated;
grant select, insert, update, delete on table public.published_roster_entries to authenticated;
grant select, insert, update, delete on table public.training_resources to authenticated;

create policy parish_settings_select_members
on public.parish_settings
for select
to authenticated
using ((select private.is_admin()) or (select private.is_parent()));

create policy parish_settings_write_admin
on public.parish_settings
for all
to authenticated
using ((select private.is_admin()))
with check ((select private.is_admin()));

create policy serving_roles_select_members
on public.serving_roles
for select
to authenticated
using ((select private.is_admin()) or (select private.is_parent()));

create policy serving_roles_write_admin
on public.serving_roles
for all
to authenticated
using ((select private.is_admin()))
with check ((select private.is_admin()));

-- A parent reads their own role so the app can route them. They do not read
-- or grant anyone else's role. INSERT/UPDATE/DELETE also require the trigger
-- above, so widening this policy is not enough to self-grant admin.
create policy user_roles_select_own_or_admin
on public.user_roles
for select
to authenticated
using (
  user_id = (select auth.uid())
  or (select private.is_admin())
);

create policy user_roles_write_admin
on public.user_roles
for all
to authenticated
using ((select private.is_admin()))
with check ((select private.is_admin()));

create policy families_select_own_or_admin
on public.families
for select
to authenticated
using (
  (select private.is_admin())
  or id = (select private.current_family_id())
);

create policy families_write_admin
on public.families
for all
to authenticated
using ((select private.is_admin()))
with check ((select private.is_admin()));

create policy family_users_select_household_or_admin
on public.family_users
for select
to authenticated
using (
  (select private.is_admin())
  or family_id = (select private.current_family_id())
);

create policy family_users_write_admin
on public.family_users
for all
to authenticated
using ((select private.is_admin()))
with check ((select private.is_admin()));

-- Phone and email live only on this table. The predicate is the caller's own
-- household, from auth.uid() via family_users. Do not replace it with "this
-- server is on a published Mass", and do not read this table with the service
-- role to build a schedule or a swap list.
create policy family_contacts_select_own_household
on public.family_contacts
for select
to authenticated
using (
  (select private.is_admin())
  or family_id = (select private.current_family_id())
);

create policy family_contacts_insert_own_household
on public.family_contacts
for insert
to authenticated
with check (
  (select private.is_admin())
  or (
    (select private.is_parent())
    and family_id = (select private.current_family_id())
  )
);

create policy family_contacts_update_own_household
on public.family_contacts
for update
to authenticated
using (
  (select private.is_admin())
  or family_id = (select private.current_family_id())
)
with check (
  (select private.is_admin())
  or family_id = (select private.current_family_id())
);

create policy family_contacts_delete_own_household
on public.family_contacts
for delete
to authenticated
using (
  (select private.is_admin())
  or family_id = (select private.current_family_id())
);

comment on policy family_contacts_select_own_household on public.family_contacts is
  'Parents read only their own household contacts. Another parent phone or email is not visible. Admins read all contacts because they run the parish.';

comment on policy family_contacts_update_own_household on public.family_contacts is
  'WITH CHECK stops a parent from moving a contact onto another household.';

-- No policy here lets a parent select another household's server row. The
-- published schedule does not join this table for other children. First names
-- are copied into published_roster_entries at publish time.
create policy servers_select_own_household
on public.servers
for select
to authenticated
using (
  (select private.is_admin())
  or family_id = (select private.current_family_id())
);

create policy servers_insert_admin
on public.servers
for insert
to authenticated
with check ((select private.is_admin()));

create policy servers_update_own_household
on public.servers
for update
to authenticated
using (
  (select private.is_admin())
  or family_id = (select private.current_family_id())
)
with check (
  (select private.is_admin())
  or family_id = (select private.current_family_id())
);

create policy servers_delete_admin
on public.servers
for delete
to authenticated
using ((select private.is_admin()));

comment on policy servers_select_own_household on public.servers is
  'A parent sees their own servers, including last name and rank. They do not see another household''s server row. Schedule first names come from published_roster_entries.';

-- Families do not read templates. The time families see is the time stored
-- on the published instance. A template edit must not become a live Mass time
-- through a join.
create policy mass_templates_admin
on public.mass_templates
for all
to authenticated
using ((select private.is_admin()))
with check ((select private.is_admin()));

create policy template_slots_admin
on public.template_slots
for all
to authenticated
using ((select private.is_admin()))
with check ((select private.is_admin()));

comment on policy mass_templates_admin on public.mass_templates is
  'Admin only. Parents have no select policy on templates, so they cannot observe a template time that differs from an already generated instance.';

-- Parents see a published instance only when it is the current head. Drafts
-- fail the status check. An older published row stays published and is not
-- updated when a newer copy is published; it also fails the head check, so
-- families do not see two versions. Both checks are required: status stops a
-- head that was pointed at a draft, and the head stops an old published row
-- from staying on the family schedule without being rewritten.
create policy service_instances_select
on public.service_instances
for select
to authenticated
using (
  (select private.is_admin())
  or (
    (select private.is_parent())
    and status = 'published'
    and id in (
      select head.published_instance_id
      from public.service_publication_heads as head
    )
  )
);

create policy service_instances_insert_admin
on public.service_instances
for insert
to authenticated
with check (
  (select private.is_admin())
  and (
    (status = 'draft' and published_at is null)
    or (
      status = 'published'
      and published_at is not null
      and (select private.is_publishing())
    )
  )
);

-- USING status = draft means a published row is not updatable. WITH CHECK
-- allows the promote path (draft becomes published) only while
-- publish_service_draft() has set the flag. A second published version is
-- an insert, not an update of this row.
create policy service_instances_update_draft
on public.service_instances
for update
to authenticated
using (
  (select private.is_admin())
  and status = 'draft'
)
with check (
  (select private.is_admin())
  and (
    status = 'draft'
    or (
      status = 'published'
      and published_at is not null
      and (select private.is_publishing())
    )
  )
);

create policy service_instances_delete_draft
on public.service_instances
for delete
to authenticated
using (
  (select private.is_admin())
  and status = 'draft'
);

comment on policy service_instances_select on public.service_instances is
  'Families read the current published instance only. Drafts are admin-only. Older published rows remain in the table and are not mutated to unpublish them.';

comment on policy service_instances_update_draft on public.service_instances is
  'A published row does not match USING, so it cannot be edited in place. Promote updates a draft. A later publish inserts a new row.';

create policy instance_slots_select
on public.instance_slots
for select
to authenticated
using (
  (select private.is_admin())
  or (
    (select private.is_parent())
    and service_instance_id in (
      select instance.id from public.service_instances as instance
    )
  )
);

create policy instance_slots_insert_admin
on public.instance_slots
for insert
to authenticated
with check (
  (select private.is_admin())
  and (
    service_instance_id in (
      select instance.id
      from public.service_instances as instance
      where instance.status = 'draft'
    )
    or (select private.is_publishing())
  )
);

create policy instance_slots_update_draft
on public.instance_slots
for update
to authenticated
using (
  (select private.is_admin())
  and service_instance_id in (
    select instance.id
    from public.service_instances as instance
    where instance.status = 'draft'
  )
)
with check (
  (select private.is_admin())
  and service_instance_id in (
    select instance.id
    from public.service_instances as instance
    where instance.status = 'draft'
  )
);

create policy instance_slots_delete_draft
on public.instance_slots
for delete
to authenticated
using (
  (select private.is_admin())
  and service_instance_id in (
    select instance.id
    from public.service_instances as instance
    where instance.status = 'draft'
  )
);

-- A parent sees their own server's assignments on instances they can already
-- see. They do not see every server_id on the Mass. Other children's names
-- are on published_roster_entries, which has no server id to join from.
create policy assignments_select
on public.assignments
for select
to authenticated
using (
  (select private.is_admin())
  or (
    (select private.is_parent())
    and server_id in (select server.id from public.servers as server)
    and instance_slot_id in (select slot.id from public.instance_slots as slot)
  )
);

create policy assignments_insert_admin
on public.assignments
for insert
to authenticated
with check (
  (select private.is_admin())
  and (
    instance_slot_id in (
      select slot.id
      from public.instance_slots as slot
      join public.service_instances as instance
        on instance.id = slot.service_instance_id
      where instance.status = 'draft'
    )
    or (select private.is_publishing())
  )
);

create policy assignments_update_draft
on public.assignments
for update
to authenticated
using (
  (select private.is_admin())
  and instance_slot_id in (
    select slot.id
    from public.instance_slots as slot
    join public.service_instances as instance
      on instance.id = slot.service_instance_id
    where instance.status = 'draft'
  )
)
with check ((select private.is_admin()));

create policy assignments_delete_draft
on public.assignments
for delete
to authenticated
using (
  (select private.is_admin())
  and instance_slot_id in (
    select slot.id
    from public.instance_slots as slot
    join public.service_instances as instance
      on instance.id = slot.service_instance_id
    where instance.status = 'draft'
  )
);

comment on policy assignments_select on public.assignments is
  'Parents do not receive the full assignment list for a published Mass. Own servers only, and only on instances their service_instances policy already allows. The cross-household schedule is the roster of first names.';

-- The head is a pointer (occurrence key, instance id, timestamp). Parents can
-- read it so the instance policy can resolve "current". They cannot move it.
create policy service_publication_heads_select
on public.service_publication_heads
for select
to authenticated
using ((select private.is_admin()) or (select private.is_parent()));

create policy service_publication_heads_insert_publish
on public.service_publication_heads
for insert
to authenticated
with check (
  (select private.is_admin())
  and (select private.is_publishing())
);

create policy service_publication_heads_update_publish
on public.service_publication_heads
for update
to authenticated
using (
  (select private.is_admin())
  and (select private.is_publishing())
)
with check (
  (select private.is_admin())
  and (select private.is_publishing())
);

comment on policy service_publication_heads_update_publish on public.service_publication_heads is
  'Republish updates this pointer. It is not an update of the published service_instances row the pointer used to reference.';

create policy published_roster_select
on public.published_roster_entries
for select
to authenticated
using (
  (select private.is_admin())
  or (
    (select private.is_parent())
    and service_instance_id in (
      select head.published_instance_id
      from public.service_publication_heads as head
    )
  )
);

create policy published_roster_write_publish
on public.published_roster_entries
for insert
to authenticated
with check (
  (select private.is_admin())
  and (select private.is_publishing())
);

comment on policy published_roster_select on public.published_roster_entries is
  'Family schedule: first name, role, and seat for the current published instance. No last name, phone, email, or family id on this table. Drafts have no roster rows.';

-- Draft text is not a parent select. There is no anon policy.
create policy training_resources_select
on public.training_resources
for select
to authenticated
using (
  (select private.is_admin())
  or (
    (select private.is_parent())
    and status = 'published'
  )
);

create policy training_resources_write_admin
on public.training_resources
for all
to authenticated
using ((select private.is_admin()))
with check ((select private.is_admin()));

comment on policy training_resources_select on public.training_resources is
  'Parents read published rubrics and role instructions only. Admins also read drafts. Do not add a policy that selects every row for any signed-in user.';

-- security_invoker so the view uses the caller's policies instead of the
-- view owner's. The head filter keeps drafts and older published copies out
-- of this read even for an admin.
create view public.current_published_schedule
with (security_invoker = true) as
select
  instance.id as service_instance_id,
  instance.occurrence_key,
  instance.service_date,
  instance.start_time,
  instance.end_time,
  instance.liturgy_kind,
  instance.title,
  instance.location,
  instance.notes,
  slot.id as instance_slot_id,
  slot.role_name,
  slot.seat_number,
  roster.server_first_name,
  roster.is_substitute
from public.service_instances as instance
join public.instance_slots as slot
  on slot.service_instance_id = instance.id
left join public.published_roster_entries as roster
  on roster.instance_slot_id = slot.id
where instance.id in (
  select head.published_instance_id
  from public.service_publication_heads as head
);

comment on view public.current_published_schedule is
  'Current published schedule for a signed-in parent or admin. Shows server first names and roles. Does not select family_contacts, last names, or drafts. security_invoker applies the underlying row level security.';

revoke all on table public.current_published_schedule from public, anon, authenticated, service_role;
grant select on table public.current_published_schedule to authenticated;

-- Starting roles. Not a parish name, and not a closed list.
insert into public.serving_roles (name, sort_order)
values
  ('Training', 0),
  ('Assistant', 1),
  ('Cross Bearer', 2),
  ('Thurifer', 3);
