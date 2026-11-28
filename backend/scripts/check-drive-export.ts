/**
 * Six facts about Google that the Drive export design rests on and could not verify from the
 * documentation alone. Run by the owner, once, by hand, with their own Google account. Never run
 * by an agent, never in CI, never from `pnpm test`.
 *
 *   Q1. Does Google's OAuth one-pick Picker (`trigger_onepick=true`) work with a **Web
 *       application** client and a server-side code exchange? Google's page describes it for
 *       desktop and mobile clients only. If not, plan task W1-6 builds the hosted JS Picker.
 *   Q2. Does `about.get?fields=user(emailAddress,permissionId)` accept `drive.file` alone? If
 *       not, W1-5 adds `openid email` to the connect scope and reads the `id_token`.
 *   Q3. Can the app create a child inside a folder the person *picked* (as opposed to one the app
 *       made)? Map mode depends on this entirely.
 *   Q4. Does a multipart `text/html` upload convert to a Google Doc, and which of `h1`, `h2`,
 *       `ul` and `b` survive as real Doc structure?
 *   Q5. Does `PATCH /upload/drive/v3/files/<id>` with a new HTML body rewrite a native Doc in
 *       place, keeping its id? "Update in place" (decision 4) depends on this.
 *   Q6. Is the `appProperties has { … }` search immediately consistent with a create, or does it
 *       lag? The crash-recovery layer of idempotency depends on how long the lag is.
 *
 * How to run it (from `backend/`):
 *
 *   1. In Google Cloud → Credentials → the "Murmur server" Web client, add the authorised
 *      redirect URI `http://localhost:53682/callback` for the duration of the run. Remove it
 *      afterwards: it is a loopback URI on a Web client, which no deployment needs.
 *   2. `.env.local` must hold `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET`.
 *   3. `pnpm exec dotenv -e .env.local -- tsx scripts/check-drive-export.ts`
 *   4. Open the printed URL, consent, pick **one existing Drive folder** of your own.
 *   5. Paste the JSON report into the "Answers" block of plan task W1-0.
 *
 * What it writes: one new folder named `Murmur export check <timestamp>` inside the folder you
 * picked (or in My Drive if nothing was picked), and one Google Doc inside that. Nothing else in
 * your Drive is touched, and nothing is deleted. Delete the folder by hand when you are done.
 *
 * Secrets: no access token, refresh token, authorization code or client secret is ever printed.
 * The refresh token this run obtains is revoked at the end, so a test run does not count towards
 * Google's 100-refresh-tokens-per-account-per-client limit.
 */
import { createServer } from 'node:http'
import { createHash, randomBytes } from 'node:crypto'

const PORT = 53682
const REDIRECT_URI = `http://localhost:${PORT}/callback`
const DRIVE_FILE_SCOPE = 'https://www.googleapis.com/auth/drive.file'
const FOLDER_MIME = 'application/vnd.google-apps.folder'
const DOC_MIME = 'application/vnd.google-apps.document'
const DRIVE = 'https://www.googleapis.com/drive/v3'
const UPLOAD = 'https://www.googleapis.com/upload/drive/v3'
const FILE_FIELDS = 'id,name,mimeType,parents,trashed,appProperties,createdTime,capabilities(canAddChildren)'
/** Long enough to read Google's consent screen and find a folder; short enough to not hang forever. */
const CALLBACK_WAIT_MS = 10 * 60_000

type Report = Record<string, unknown>

function need(name: string): string {
  const value = process.env[name]
  // Name the variable, never quote it — the same rule as `missingGeneratorConfig`.
  if (!value) throw new Error(`${name} is not set (is .env.local loaded?)`)
  return value
}

const b64url = (buf: Buffer) => buf.toString('base64url')

/** Strip anything token-shaped, in case Google ever echoes one into an error body. */
function scrub(text: string): string {
  return text
    .replace(/ya29\.[\w.-]+/g, 'ya29.[redacted]')
    .replace(/1\/\/[\w.-]+/g, '1//[redacted]')
    .replace(/Bearer\s+[\w.~+/=-]+/gi, 'Bearer [redacted]')
    .replace(/4\/[\w.-]{10,}/g, '4/[redacted]')
}

async function describeFailure(res: Response): Promise<string> {
  const body = await res.text().catch(() => '')
  return `${res.status} ${scrub(body).slice(0, 600)}`
}

/** One loopback request, answered with a plain page, resolved with its query. */
function waitForCallback(): Promise<URLSearchParams> {
  return new Promise((resolve, reject) => {
    const server = createServer((req, res) => {
      const url = new URL(req.url ?? '/', `http://localhost:${PORT}`)
      if (url.pathname !== '/callback') {
        res.writeHead(404).end()
        return
      }
      res.writeHead(200, { 'content-type': 'text/plain; charset=utf-8' })
      res.end('Murmur export check: you can close this tab and go back to the terminal.')
      server.close()
      clearTimeout(timer)
      resolve(url.searchParams)
    })
    const timer = setTimeout(() => {
      server.close()
      reject(new Error('No callback within 10 minutes'))
    }, CALLBACK_WAIT_MS)
    server.listen(PORT, '127.0.0.1')
  })
}

function multipart(metadata: object, html: string): { body: string; contentType: string } {
  const boundary = `murmur-check-${b64url(randomBytes(12))}`
  const body = [
    `--${boundary}`,
    'Content-Type: application/json; charset=UTF-8',
    '',
    JSON.stringify(metadata),
    `--${boundary}`,
    'Content-Type: text/html; charset=UTF-8',
    '',
    html,
    `--${boundary}--`,
    '',
  ].join('\r\n')
  return { body, contentType: `multipart/related; boundary=${boundary}` }
}

/** What survived conversion, read back through `files.export` as HTML. */
function structureOf(html: string) {
  return {
    h1: /<h1[\s>]/i.test(html),
    h2: /<h2[\s>]/i.test(html),
    ul: /<ul[\s>]/i.test(html),
    li: /<li[\s>]/i.test(html),
    // Docs exports bold as an inline style on a span rather than as <b>.
    bold: /<b[\s>]|<strong[\s>]|font-weight:\s*(700|bold)/i.test(html),
  }
}

async function main() {
  const clientId = need('GOOGLE_CLIENT_ID')
  const clientSecret = need('GOOGLE_CLIENT_SECRET')
  const runId = new Date().toISOString().replace(/[:.]/g, '-')
  const report: Report = { runId }

  // --- Q1: the one-pick authorize URL, for the Web client -----------------------------------
  const verifier = b64url(randomBytes(32))
  const challenge = b64url(createHash('sha256').update(verifier).digest())
  const state = b64url(randomBytes(32))
  const authorize = new URL('https://accounts.google.com/o/oauth2/v2/auth')
  for (const [k, v] of Object.entries({
    client_id: clientId,
    redirect_uri: REDIRECT_URI,
    response_type: 'code',
    scope: DRIVE_FILE_SCOPE,
    access_type: 'offline',
    prompt: 'consent',
    trigger_onepick: 'true',
    allow_folder_selection: 'true',
    mimetypes: FOLDER_MIME,
    allow_multiple: 'false',
    state,
    code_challenge: challenge,
    code_challenge_method: 'S256',
  })) authorize.searchParams.set(k, v)

  console.log('\nOpen this URL, consent, and pick ONE existing Drive folder of yours:\n')
  console.log(authorize.toString())
  console.log(`\nWaiting for ${REDIRECT_URI} …\n`)

  const query = await waitForCallback()
  const pickedRaw = query.get('picked_file_ids')
  report.callbackKeys = [...query.keys()].sort()   // names only; `code` itself is never printed
  if (query.get('state') !== state) throw new Error('state mismatch on callback; aborting')
  if (query.get('error')) {
    report.Q1 = `no: Google returned error=${query.get('error')}`
    console.log(JSON.stringify(report, null, 2))
    return
  }
  const pickedIds = pickedRaw ? pickedRaw.split(',').map((s) => s.trim()).filter(Boolean) : []
  report.Q1 = pickedRaw
    ? `yes: picked_file_ids arrived (${pickedIds.length} id(s))`
    : 'no: the redirect carried no picked_file_ids'

  // --- Token exchange -------------------------------------------------------------------------
  const code = query.get('code')
  if (!code) throw new Error('callback had neither code nor error')
  const tokenRes = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      code, client_id: clientId, client_secret: clientSecret, redirect_uri: REDIRECT_URI,
      grant_type: 'authorization_code', code_verifier: verifier,
    }),
  })
  if (!tokenRes.ok) throw new Error(`token exchange failed: ${await describeFailure(tokenRes)}`)
  const tokens = await tokenRes.json() as {
    access_token: string; refresh_token?: string; expires_in: number; scope: string; token_type: string
  }
  report.tokenExchange = {
    // Shapes only. The values are credentials.
    fields: Object.keys(tokens).sort(),
    gotRefreshToken: Boolean(tokens.refresh_token),
    expiresInS: tokens.expires_in,
    grantedScope: tokens.scope,
  }
  const auth = { authorization: `Bearer ${tokens.access_token}` }

  // --- Q2: about.get under drive.file ---------------------------------------------------------
  const aboutRes = await fetch(`${DRIVE}/about?fields=${encodeURIComponent('user(emailAddress,permissionId)')}`, { headers: auth })
  if (aboutRes.ok) {
    const about = await aboutRes.json() as { user?: { emailAddress?: string; permissionId?: string } }
    report.Q2 = `yes: emailAddress ${about.user?.emailAddress ? 'present' : 'MISSING'}, permissionId ${about.user?.permissionId ? 'present' : 'MISSING'}`
  } else {
    report.Q2 = `no: ${await describeFailure(aboutRes)}`
  }

  // --- The picked folder, as files.get sees it -----------------------------------------------
  let parentId = 'root'
  if (pickedIds[0]) {
    const getRes = await fetch(`${DRIVE}/files/${encodeURIComponent(pickedIds[0])}?supportsAllDrives=true&fields=${encodeURIComponent(FILE_FIELDS)}`, { headers: auth })
    if (getRes.ok) {
      const picked = await getRes.json()
      report.pickedFolder = {
        mimeType: picked.mimeType, trashed: picked.trashed,
        canAddChildren: picked.capabilities?.canAddChildren, fieldsReturned: Object.keys(picked).sort(),
      }
      parentId = pickedIds[0]
    } else {
      report.pickedFolder = `files.get failed: ${await describeFailure(getRes)}`
    }
  }

  // --- Q3: create a child inside the picked folder --------------------------------------------
  const folderRes = await fetch(`${DRIVE}/files?supportsAllDrives=true&fields=${encodeURIComponent(FILE_FIELDS)}`, {
    method: 'POST',
    headers: { ...auth, 'content-type': 'application/json' },
    body: JSON.stringify({
      name: `Murmur export check ${runId}`, mimeType: FOLDER_MIME, parents: [parentId],
      appProperties: { murmurCheckRun: runId },
    }),
  })
  if (!folderRes.ok) {
    report.Q3 = `no: creating a folder in ${parentId === 'root' ? 'My Drive' : 'the picked folder'} failed: ${await describeFailure(folderRes)}`
    console.log(JSON.stringify(report, null, 2))
    return
  }
  const checkFolder = await folderRes.json() as { id: string; parents?: string[] }
  report.Q3 = parentId === 'root'
    ? 'not tested: nothing was picked, so the check folder went into My Drive'
    : `yes: created a folder inside the picked folder (parents ${JSON.stringify(checkFolder.parents)})`

  const firstHtml = '<html><body><h1>Check heading one</h1><h2>Check heading two</h2>'
    + '<ul><li>first item</li><li><b>bold item</b></li></ul><p>version A</p></body></html>'
  const props = { murmurCaptureId: 'check', murmurCheckRun: runId }
  const create = multipart({ name: 'Murmur export check doc', mimeType: DOC_MIME, parents: [checkFolder.id], appProperties: props }, firstHtml)
  const createRes = await fetch(`${UPLOAD}/files?uploadType=multipart&supportsAllDrives=true&fields=${encodeURIComponent(FILE_FIELDS)}`, {
    method: 'POST', headers: { ...auth, 'content-type': create.contentType }, body: create.body,
  })
  if (!createRes.ok) {
    report.Q4 = `create failed: ${await describeFailure(createRes)}`
    console.log(JSON.stringify(report, null, 2))
    return
  }
  const doc = await createRes.json() as { id: string; mimeType: string; appProperties?: Record<string, string> }

  // --- Q6 (first half): search straight after the create --------------------------------------
  const search = async () => {
    const q = "appProperties has { key='murmurCaptureId' and value='check' } and "
      + `appProperties has { key='murmurCheckRun' and value='${runId}' } and trashed = false`
    const res = await fetch(`${DRIVE}/files?supportsAllDrives=true&includeItemsFromAllDrives=true&q=${encodeURIComponent(q)}&fields=${encodeURIComponent('files(id,createdTime)')}`, { headers: auth })
    if (!res.ok) return `search failed: ${await describeFailure(res)}`
    const body = await res.json() as { files: { id: string }[] }
    return body.files.some((f) => f.id === doc.id) ? 'found' : `not found (${body.files.length} results)`
  }
  const immediately = await search()

  const exportHtml = async () => {
    const res = await fetch(`${DRIVE}/files/${doc.id}/export?mimeType=text/html`, { headers: auth })
    return res.ok ? await res.text() : `export failed: ${await describeFailure(res)}`
  }
  const firstExport = await exportHtml()
  report.Q4 = {
    convertedMimeType: doc.mimeType,
    isGoogleDoc: doc.mimeType === DOC_MIME,
    appPropertiesKept: doc.appProperties ?? null,
    structure: structureOf(firstExport),
    exportedHtmlSample: firstExport.replace(/\s+/g, ' ').slice(0, 800),
  }

  // --- Q5: update in place --------------------------------------------------------------------
  const secondHtml = firstHtml.replace('version A', 'version B')
  const update = multipart({ name: 'Murmur export check doc (updated)' }, secondHtml)
  const updateRes = await fetch(`${UPLOAD}/files/${doc.id}?uploadType=multipart&supportsAllDrives=true&fields=${encodeURIComponent(FILE_FIELDS)}`, {
    method: 'PATCH', headers: { ...auth, 'content-type': update.contentType }, body: update.body,
  })
  if (updateRes.ok) {
    const updated = await updateRes.json() as { id: string; name: string; mimeType: string }
    const after = await exportHtml()
    report.Q5 = {
      sameId: updated.id === doc.id,
      stillGoogleDoc: updated.mimeType === DOC_MIME,
      renamed: updated.name === 'Murmur export check doc (updated)',
      contentReplaced: after.includes('version B') && !after.includes('version A'),
    }
  } else {
    report.Q5 = `no: ${await describeFailure(updateRes)}`
  }

  // --- Q6 (second half): search again after five seconds -------------------------------------
  await new Promise((r) => setTimeout(r, 5_000))
  report.Q6 = { immediatelyAfterCreate: immediately, afterFiveSeconds: await search() }

  // --- Tidy the credential, not the files ----------------------------------------------------
  const revokeToken = tokens.refresh_token ?? tokens.access_token
  const revokeRes = await fetch('https://oauth2.googleapis.com/revoke', {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ token: revokeToken }),
  })
  report.revoke = revokeRes.ok ? 'revoked' : `revoke failed: ${await describeFailure(revokeRes)}`
  report.leftInDrive = `folder "Murmur export check ${runId}" and one Doc inside it; delete by hand`

  console.log('\n=== Paste this into plan task W1-0 "Answers" ===\n')
  console.log(JSON.stringify(report, null, 2))
}

main().catch((e: unknown) => {
  console.error(scrub(e instanceof Error ? e.message : String(e)))
  process.exit(1)
})
