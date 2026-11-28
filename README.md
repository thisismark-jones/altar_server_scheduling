# altar_server_scheduling
a platform for parishes to use to schedule altar servers

## Database

The schema is in `supabase/migrations`. Nothing in this repo connects to a hosted database or inserts a parish name.

Apply the files later, in timestamp order, to a **new** Supabase project:

1. Install the [Supabase CLI](https://supabase.com/docs/guides/cli).
2. From this directory, run `supabase init` if this folder does not already have CLI config. That writes local config only.
3. Link the new project: `supabase link --project-ref <the new project ref>`.
4. Apply the migrations: `supabase db push`.

For a local stack instead: `supabase start`, then `supabase db reset`. You can also run the SQL files in order in the Supabase SQL editor.

Do not point the CLI at the database behind the current Lovable app.

The SQL editor connects as the database owner and bypasses row level security, which is how the first admin is granted. After that person has an Auth user:

```sql
insert into public.user_roles (user_id, role)
values ('<that user uuid>', 'admin');
```

An admin then inserts the single settings row (`parish_settings.parish_name`). Family and parent reads use the signed-in user's JWT. The service-role key is not granted on these tables.
