# smileyobu.com – put the website online (GitHub Pages + GoDaddy)

Free hosting on GitHub Pages; the domain stays at GoDaddy. About 20 minutes of clicks, then up to a few
hours for the address to start working worldwide.

Pages in this folder: `index.html` (home + Become a rider + contact), `privacy.html`, `terms.html`,
`paid.html` (after a Modem Pay payment), `track.html` (live tracking link), `404.html`, `CNAME`, `assets/`.
(This guide file itself does not need to be uploaded.)

## 1. GitHub – create the site
1. Go to **github.com** and sign in as **msbittaye**.
2. Top right **+ → New repository**.
   - Repository name: `smileyobu-website`
   - **Public** (free GitHub Pages needs public; the site is public anyway – no secrets are in these files)
   - Do **not** tick "Add a README". Click **Create repository**.
3. On the empty repository page click the link **"uploading an existing file"**.
4. Unzip the website zip on your computer. Open the unzipped folder, select **everything inside it**
   (index.html, privacy.html, terms.html, paid.html, track.html, 404.html, CNAME and the **assets** folder)
   and drag it into the GitHub page. Wait until all files are listed, then click **Commit changes**.
5. Repository **Settings → Pages** (left menu):
   - Source: **Deploy from a branch** · Branch: **main** · folder **/ (root)** → **Save**.
   - Custom domain: `smileyobu.com` → **Save** (it may say "DNS check unsuccessful" – normal until step 2 is done).

## 2. GoDaddy – point smileyobu.com to GitHub
GoDaddy → **My Products → smileyobu.com → DNS** (Manage DNS).

**Do not touch** the Zoho records (type **MX**, the **TXT** with `v=spf1 …`, `zmail._domainkey`, any Zoho verification TXT).

1. Look for an **A** record with Name **@** (often "Parked" or "WebsiteBuilder"). **Edit** it to point to `185.199.108.153`
   (or delete it and add the four below).
2. Add three more **A** records, Name **@**, TTL default:
   - `185.199.109.153`
   - `185.199.110.153`
   - `185.199.111.153`
   (so there are four A records for @: …108…, …109…, …110…, …111….153)
3. Find the **CNAME** record with Name **www** (if it exists, edit it; otherwise add it):
   Type **CNAME**, Name `www`, Value `msbittaye.github.io`
4. If GoDaddy shows "Domain forwarding" for smileyobu.com, remove it.

## 3. Back on GitHub – switch on https
After 15 minutes to a few hours: Repository **Settings → Pages**. When it shows
"Your site is live at https://smileyobu.com", tick **Enforce HTTPS**.

Test on the phone: https://smileyobu.com · https://smileyobu.com/privacy.html · https://smileyobu.com/terms.html

## 4. Then (I will guide you)
- Google Cloud → Google Auth Platform → **Branding**: home page `https://smileyobu.com`, privacy
  `https://smileyobu.com/privacy.html`, terms `https://smileyobu.com/terms.html`, authorized domain `smileyobu.com`,
  new logo (`assets/logo-120.png`, 120×120) → Save → **Audience → Publish app**.
- Live tracking page: needs the Supabase publishable key and a Google Maps key for the website.
- Modem Pay: send customers back to `https://smileyobu.com/paid.html` after paying.
- Play Console: privacy policy link `https://smileyobu.com/privacy.html`.

## "Get notified at launch" sign-ups
1. Supabase → SQL Editor → run `202612190036_launch_signups.sql` (in the app project's supabase/migrations).
2. Supabase → Project Settings → API Keys → copy the **Publishable key** (starts `sb_publishable_`; it is public by design).
3. Open `index.html` in `C:\GitHub\smileyobu-website` with VS Code, find `PASTE_SUPABASE_PUBLISHABLE_KEY` near the bottom
   and replace it with the key (keep the quotes). Save → GitHub Desktop → Commit → Push.
4. Test: fill in the form on https://smileyobu.com → "Thank you!". See the list: run the last query of SQL 036.
Never paste the **secret** / service_role key here.

## Changing the website later
Open the repository on github.com → click a file → pencil ✏️ to edit, or **Add file → Upload files** to replace
files → **Commit changes**. The site updates within a minute or two.
