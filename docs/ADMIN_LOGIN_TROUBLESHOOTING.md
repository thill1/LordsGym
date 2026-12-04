# Admin Login Troubleshooting

## Correct credentials

| Field | Correct value | Common mistakes |
|-------|---------------|-----------------|
| **Email** | `lordsgymoutreach@gmail.com` | `lordsjimaoutreach` (typo – "jima" vs "gym") |
| **Password** | `<ADMIN_PASSWORD: stored in the team password manager, never in the repo>` | Typos in case or spacing are the usual cause; reset with `set-admin-password` (below) |

## Login flow

1. **Supabase configured** (anon key in build or pasted in browser):  
   Auth uses Supabase. The password must match what’s in Supabase for `lordsgymoutreach@gmail.com`.

2. **Supabase not configured**:  
   Only works in **local dev** (`npm run dev`). Accepted password: `dev`.  
   In **production**, this path is disabled. You must configure Supabase.

## Fixes (in order)

### 1. Ensure password is set in Supabase

```bash
npm run set-admin-password
```

Needs `SUPABASE_SERVICE_ROLE_KEY` in `.env.local`. This sets the password to `<ADMIN_PASSWORD: stored in the team password manager, never in the repo>` for `lordsgymoutreach@gmail.com`.

### 2. Ensure production build has Supabase keys

GitHub Actions use:

- `VITE_SUPABASE_URL` (e.g. `https://mrptukahxloqpdqiaxkb.supabase.co`)
- `VITE_SUPABASE_ANON_KEY` – **must be the JWT** (starts with `eyJ`), not `sb_publishable_` or similar

Add these under **GitHub → Settings → Secrets and variables → Actions**. Redeploy after adding.

**Common production mistake:** Using the wrong key format. The anon key is a long JWT like `eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9...`. If you use a publishable key instead, you get "Failed to fetch" on login. Get the correct key from [Supabase → Settings → API](https://supabase.com/dashboard/project/mrptukahxloqpdqiaxkb/settings/api) → "anon public".

### 3. If production login fails: paste URL and anon key in browser

On the login page, when Supabase is not configured, you’ll see **“Admin login not configured”**. Use the form to:

1. Paste your Supabase anon key (from [Supabase → Settings → API](https://supabase.com/dashboard/project/mrptukahxloqpdqiaxkb/settings/api))
2. Click “Save anon key & retry”
3. Sign in with `lordsgymoutreach@gmail.com` and `<ADMIN_PASSWORD: stored in the team password manager, never in the repo>`

### 4. Verify login from CLI

```bash
node --env-file=.env.local scripts/diagnose-admin-login.js "<ADMIN_PASSWORD: stored in the team password manager, never in the repo>"
```

If this works but the site doesn’t, the production build likely lacks the anon key.

## Code/config changes that can cause issues

| Change | Effect |
|--------|--------|
| Removing `VITE_SUPABASE_ANON_KEY` from GitHub Secrets | Production build cannot talk to Supabase → login fails |
| Running `create-admin` instead of `set-admin-password` | Random password instead of `<ADMIN_PASSWORD: stored in the team password manager, never in the repo>` |
| Typo in email (`lordsjimaoutreach`) | No matching user in Supabase |
| Wrong password format | Supabase rejects |
| Wrong anon key (e.g. sb_publishable_ instead of JWT) | "Failed to fetch" on production login |
