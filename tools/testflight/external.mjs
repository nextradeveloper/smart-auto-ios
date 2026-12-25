// Manual TestFlight delivery. No App Store release, group creation or changes to testers.
import { sign } from 'node:crypto'
import { readFile } from 'node:fs/promises'
import { pathToFileURL } from 'node:url'
import { setTimeout as wait } from 'node:timers/promises'

const bundle = 'com.nextradeveloper.smartauto'
const encode = obj => Buffer.from(JSON.stringify(obj)).toString('base64url')

function token() {
  const { ASC_KEY_ID: kid, ASC_KEY_P8: key, ASC_ISSUER_ID: iss } = process.env
  const iat = Math.floor(Date.now() / 1000)
  const header = encode({ alg: 'ES256', typ: 'JWT', kid })
  const body = encode({ iss, iat, exp: iat + 600, aud: 'appstoreconnect-v1' })
  const input = header + '.' + body
  const signature = sign('sha256', Buffer.from(input), { key, dsaEncoding: 'ieee-p1363' })
  return input + '.' + signature.toString('base64url')
}

async function api(path, method = 'GET', data) {
  const response = await fetch('https://api.appstoreconnect.apple.com/v1/' + path, {
    method, redirect: 'error', signal: AbortSignal.timeout(30000),
    headers: { Authorization: 'Bearer ' + token(), 'Content-Type': 'application/json' },
    body: data ? JSON.stringify({ data }) : undefined
  })
  if (response.status === 204) return
  const body = await response.json()
  if (!response.ok) {
    // Public CI logs must not contain account, group or tester details.
    const codes = body.errors?.map(e => [e.code, e.source?.parameter, e.source?.pointer]
      .filter(Boolean).join(' ')).join(', ') || 'unknown'
    throw new Error([method, path.split(/[/?]/)[0], response.status, codes].join(' '))
  }
  if (body.links?.next) throw new Error('Cannot select from an incomplete list')
  return body.data
}

function one(items, label) {
  if (items.length !== 1) throw new Error('Expected exactly one ' + label)
  return items[0]
}

export async function release({ BUILD, PREVIOUS, ACTION, GROUP_COUNT = '1' }, call = api) {
  const valid = n => /^[1-9][0-9]{0,9}$/.test(n)
  if (!valid(BUILD) || (PREVIOUS && !valid(PREVIOUS))) throw new Error('Invalid build number')
  if (!['inspect', 'distribute'].includes(ACTION)) throw new Error('Invalid action')
  if (!['1', '2'].includes(GROUP_COUNT) || (GROUP_COUNT === '2' && (!PREVIOUS || PREVIOUS === BUILD))) {
    throw new Error('Two groups require a distinct prior build')
  }
  const app = one(await call('apps?filter[bundleId]=' + bundle), 'Smart Auto app')
  const findBuild = n => call('builds?filter[app]=' + app.id + '&filter[preReleaseVersion.platform]=IOS&filter[version]=' + n)
  const groups = await call('betaGroups?filter[app]=' + app.id + '&filter[isInternalGroup]=false' +
    '&fields[betaGroups]=isInternalGroup&limit=200')
  // Apple rejects combining the app and builds filters on betaGroups.
  async function external(buildID) {
    const build = await call('builds/' + buildID + '?include=betaGroups&limit[betaGroups]=50')
    const relation = build.relationships.betaGroups
    if (!Array.isArray(relation.data) || relation.meta?.paging?.total > relation.data.length) {
      throw new Error('Incomplete group membership')
    }
    const ids = new Set(relation.data.map(item => item.id))
    return groups.filter(g => ids.has(g.id))
  }
  const builds = await findBuild(BUILD)
  console.log('Build', BUILD, 'external groups', groups.length, 'matching builds', builds.length)
  if (!builds.length && ACTION === 'inspect') return
  const { id, attributes } = one(builds, 'matching iOS build')
  const path = 'builds/' + id
  const details = () => call(path + '/buildBetaDetail')
  const notes = () => call(path + '/betaBuildLocalizations')
  const state = async () => {
    const { attributes: flags } = await details()
    console.log('External state', flags.externalBuildState, 'auto notify', flags.autoNotifyEnabled)
    return flags.externalBuildState
  }
  console.log('Processing', attributes.processingState, 'expired', attributes.expired)
  if (attributes.processingState !== 'VALID' || attributes.expired) {
    if (ACTION === 'inspect') return
    throw new Error('Build unavailable')
  }
  let status = await state()
  const assigned = await external(id)
  const existing = await notes()
  console.log('Assigned external groups', assigned.length, 'locales', existing.map(x => x.attributes.locale))
  if (ACTION === 'inspect') return
  if (!['READY_FOR_BETA_SUBMISSION', 'WAITING_FOR_BETA_REVIEW', 'IN_BETA_REVIEW',
        'BETA_APPROVED', 'READY_FOR_BETA_TESTING', 'IN_BETA_TESTING'].includes(status)) {
    throw new Error('Build is not eligible for external testing')
  }
  let targets = groups
  if (PREVIOUS) {
    const prior = one(await findBuild(PREVIOUS), 'prior build')
    const previousGroups = await external(prior.id)
    targets = groups.filter(g => previousGroups.some(old => old.id === g.id))
  }
  const targetIDs = new Set(targets.map(g => g.id))
  if (targets.length !== Number(GROUP_COUNT) || targetIDs.size !== targets.length ||
      targets.some(g => !g.id || g.attributes.isInternalGroup !== false) ||
      assigned.some(g => !targetIDs.has(g.id))) {
    throw new Error('Unexpected group membership')
  }
  const relationships = { build: { data: { type: 'builds', id } } }
  const primary = app.attributes.primaryLocale
  const locales = new Set(['th', primary, ...existing.map(n => n.attributes.locale)])
  const expected = new Map()
  for (const locale of locales) {
    const lang = locale.split('-')[0]
    if (!['th', 'en'].includes(lang)) continue
    const text = (await readFile(new URL('./' + BUILD + '.' + lang + '.txt', import.meta.url), 'utf8')).trim()
    if (!text || text.length > 4000) throw new Error('Missing or invalid What to Test')
    expected.set(locale, text)
    const old = existing.find(n => n.attributes.locale === locale)
    if (old?.attributes.whatsNew === text) continue
    if (old?.attributes.whatsNew?.trim()) throw new Error('Build already has different release notes')
    const type = 'betaBuildLocalizations'
    if (old) await call(type + '/' + old.id, 'PATCH', { type, id: old.id, attributes: { whatsNew: text } })
    else await call(type, 'POST', { type, attributes: { locale, whatsNew: text }, relationships })
  }
  const saved = await notes()
  for (const [locale, text] of expected) {
    if (!saved.some(n => n.attributes.locale === locale && n.attributes.whatsNew === text)) {
      throw new Error('Release notes not confirmed')
    }
  }
  console.log('Verified What to Test', [...expected.keys()])
  // Limit notification settings to the requested build. Never change group defaults.
  const detail = await details()
  if (status === 'READY_FOR_BETA_SUBMISSION' && detail.attributes.autoNotifyEnabled === false) {
    await call('buildBetaDetails/' + detail.id, 'PATCH', {
      type: 'buildBetaDetails', id: detail.id, attributes: { autoNotifyEnabled: true }
    })
  }
  const missing = targets.filter(g => !assigned.some(a => a.id === g.id))
  if (missing.length) {
    await call(path + '/relationships/betaGroups', 'POST', missing.map(({ id }) => ({ type: 'betaGroups', id })))
    status = await state()
  }
  if (status === 'READY_FOR_BETA_SUBMISSION') {
    await call('betaAppReviewSubmissions', 'POST', { type: 'betaAppReviewSubmissions', relationships })
    console.log('Submitted for TestFlight beta review')
  }
  for (let i = 0; i < 6; i++) {
    if (i) await wait(5000)
    const confirmed = await external(id)
    if (confirmed.length === targetIDs.size && confirmed.every(g => targetIDs.has(g.id))) {
      console.log('Confirmed external group assignment', confirmed.length)
      await state()
      return
    }
  }
  throw new Error('External group not confirmed')
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  await release(process.env)
}
