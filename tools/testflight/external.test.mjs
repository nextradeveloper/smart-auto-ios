import assert from 'node:assert/strict'
import { test } from 'node:test'
import { release } from './external.mjs'

// No credentials or network. Use the checked-in Thai and English notes for build 184.
const inputs = { BUILD: '184', PREVIOUS: '177', GROUP_COUNT: '2', ACTION: 'distribute' }
function fixture({ prior = ['a', 'b'], assigned = [], internal = false, incomplete = false } = {}) {
  const current = new Set(assigned)
  const writes = []
  const notes = []
  let state = 'READY_FOR_BETA_SUBMISSION'
  const call = async (path, method = 'GET', data) => {
    if (method !== 'GET') {
      writes.push([path, method, data])
      assert.equal(method, 'POST')
      if (path === 'betaBuildLocalizations') notes.push(data)
      else if (path === 'builds/184/relationships/betaGroups') {
        for (const group of data) current.add(group.id)
      } else if (path === 'betaAppReviewSubmissions') state = 'WAITING_FOR_BETA_REVIEW'
      else assert.fail('Unexpected write to ' + path)
      return
    }
    if (path.startsWith('apps?')) return [{ id: 'app', attributes: { primaryLocale: 'en-US' } }]
    if (path.startsWith('betaGroups?')) {
      return ['a', 'b', 'c'].map(id => ({ id, attributes: { isInternalGroup: internal && id === 'b' } }))
    }
    if (path.startsWith('builds?')) return [{
      id: path.split('=').at(-1), attributes: { processingState: 'VALID', expired: false }
    }]
    if (path.endsWith('/buildBetaDetail')) {
      return { attributes: { externalBuildState: state, autoNotifyEnabled: true } }
    }
    if (path.endsWith('/betaBuildLocalizations')) return notes
    if (path.includes('?include=betaGroups')) {
      const ids = path.startsWith('builds/177?') ? prior : [...current]
      return { relationships: { betaGroups: {
        data: ids.map(id => ({ id })), meta: { paging: { total: ids.length + Number(incomplete) } }
      } } }
    }
    assert.fail('Unexpected read from ' + path)
  }
  return { call, writes, notes, current }
}

test('use exactly the two prior groups, preserve notes on retry, submit once', async () => {
  const f = fixture()
  await release(inputs, f.call)
  assert.deepEqual([...f.current], ['a', 'b'])
  assert.deepEqual(f.notes.map(n => n.attributes.locale), ['th', 'en-US'])
  assert.equal(f.writes.at(-1)[0], 'betaAppReviewSubmissions')
  const count = f.writes.length
  await release(inputs, f.call)
  assert.equal(f.writes.length, count)
})

test('add only the remaining group', async () => {
  const f = fixture({ assigned: ['b'] })
  await release(inputs, f.call)
  assert.deepEqual(f.writes.find(([p]) => p.endsWith('/betaGroups'))[2], [{ type: 'betaGroups', id: 'a' }])
})

test('single group remains the default', async () => {
  const f = fixture({ prior: ['b'] })
  await release({ ...inputs, GROUP_COUNT: undefined }, f.call)
  assert.deepEqual([...f.current], ['b'])
})

test('inspection never writes', async () => {
  const f = fixture()
  await release({ ...inputs, ACTION: 'inspect' }, f.call)
  assert.deepEqual(f.writes, [])
})

for (const [name, config, overrides] of [
  ['missing prior', {}, { PREVIOUS: '' }],
  ['same build', {}, { PREVIOUS: '184' }],
  ['wrong count', { prior: ['a'] }, {}],
  ['ambiguous default', {}, { GROUP_COUNT: undefined }],
  ['unrelated current group', { assigned: ['c'] }, {}],
  ['internal group', { internal: true }, {}],
  ['truncated membership', { incomplete: true }, {}]
]) {
  test('stop before writing on ' + name, async () => {
    const f = fixture(config)
    await assert.rejects(release({ ...inputs, ...overrides }, f.call), /prior build|group membership/)
    assert.deepEqual(f.writes, [])
  })
}
