import { env, applyD1Migrations } from 'cloudflare:test'
import { beforeEach, describe, it, expect } from 'vitest'
import { handle } from '../src/worker'
import { stubPal } from './support/stub-client'
import { D1MemoryStore } from '../src/stores/memory'
import { Pal, OpenRouterError, type CompletionClient, type ChatMessage } from '../../src/pal'

const BODY = {
  text: 'TK -45,000 VND luc 08:42. ND: NGUYEN THI B ca phe',
  capturedAt: '2026-12-02T01:43:00.000Z',
  utcOffsetMinutes: 420,
  currency: 'VND',
  recentEntries: [{ title: 'Pho', amount: -60000, category: 'Food & Drink', at: '2026-12-02T00:15:00.000Z' }],
  recipients: [{ name: 'NGUYEN THI B', title: 'Coffee cart', category: 'Food & Drink', deleted: false }],
}
const ADD = {
  decision: 'add', reason: null, title: 'Coffee cart', amount: 45000, direction: 'expense',
  category: 'Food & Drink', at: '2026-12-02T01:42:00.000Z', counterparty: 'NGUYEN THI B',
}

async function token(deviceId: string): Promise<string> {
  const res = await handle(new Request('https://x/v1/register', {
    method: 'POST', headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ provisioningKey: env.PAL_PROVISIONING_KEY, deviceId }),
  }), env as any)
  return (await res.json() as any).token
}

const post = (tok: string | null, body: unknown, pal?: Pal) =>
  handle(new Request('https://x/v1/bank/decide', {
    method: 'POST',
    headers: { ...(tok ? { authorization: `Bearer ${tok}` } : {}), 'content-type': 'application/json' },
    body: JSON.stringify(body),
  }), env as any, pal ? { pal } : undefined)

// every table's row count, so a route that writes anything shows up.
async function rowCounts(): Promise<Record<string, number>> {
  const { results } = await env.DB
    .prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE '_cf_%'")
    .all<{ name: string }>()
  const counts: Record<string, number> = {}
  for (const { name } of results) {
    counts[name] = (await env.DB.prepare(`SELECT COUNT(*) AS n FROM "${name}"`).first<{ n: number }>())!.n
  }
  return counts
}

// captures the prompt so the stored memory can be seen reaching it.
class CapturingClient implements CompletionClient {
  prompt = ''
  async complete(messages: ChatMessage[]): Promise<string> {
    this.prompt = messages.map((m) => m.content).join('\n')
    return JSON.stringify({ transactions: [ADD] })
  }
  async completeWithTools(): Promise<never> { throw new Error('not used') }
}

beforeEach(async () => { await applyD1Migrations(env.DB, (env as any).TEST_MIGRATIONS) })

describe('POST /v1/bank/decide', () => {
  it('returns the mapped transactions', async () => {
    const tok = await token('bank-ok')
    const res = await post(tok, BODY, stubPal({ text: JSON.stringify({ transactions: [ADD, { ...ADD, amount: null }] }) }))
    expect(res.status).toBe(200)
    expect(await res.json()).toEqual({
      transactions: [ADD, { ...ADD, decision: 'skip', reason: "couldn't read the amount", amount: null }],
    })
  })

  it("puts the token's memory facts in the prompt and writes nothing to D1", async () => {
    const tok = await token('bank-memory')
    await new D1MemoryStore(env.DB).addFact(tok, 'transfers to MOM are family support, not spending')
    const before = await rowCounts()
    const client = new CapturingClient()
    const res = await post(tok, BODY, new Pal(client))
    expect(res.status).toBe(200)
    expect(client.prompt).toContain('transfers to MOM are family support, not spending')
    expect(await rowCounts()).toEqual(before)
  })

  it.each([
    ['missing text', { ...BODY, text: undefined }],
    ['empty text', { ...BODY, text: '' }],
    ['text over 4000 characters', { ...BODY, text: 'x'.repeat(4001) }],
    ['more than 50 recent entries', { ...BODY, recentEntries: Array(51).fill(BODY.recentEntries[0]) }],
    ['more than 30 recipients', { ...BODY, recipients: Array(31).fill(BODY.recipients[0]) }],
    ['a currency the app does not have', { ...BODY, currency: 'EUR' }],
    ['an offset outside the real UTC range', { ...BODY, utcOffsetMinutes: 900 }],
    ['a capture time that is not ISO-8601', { ...BODY, capturedAt: 'yesterday' }],
  ])('400 on %s', async (_, body) => {
    const tok = await token('bank-400')
    const res = await post(tok, body, stubPal({ text: JSON.stringify({ transactions: [ADD] }) }))
    expect(res.status).toBe(400)
    expect((await res.json() as any).error.code).toBe('bad_request')
  })

  it('accepts text of exactly 4000 characters', async () => {
    const tok = await token('bank-4000')
    const res = await post(tok, { ...BODY, text: 'x'.repeat(4000) }, stubPal({ text: JSON.stringify({ transactions: [ADD] }) }))
    expect(res.status).toBe(200)
  })

  it('401 without a valid token', async () => {
    expect((await post(null, BODY)).status).toBe(401)
    expect((await post('not-a-token', BODY)).status).toBe(401)
  })

  it('502 on OpenRouterError', async () => {
    const tok = await token('bank-502')
    const res = await post(tok, BODY, stubPal({ error: new OpenRouterError(500, 'boom') }))
    expect(res.status).toBe(502)
    expect((await res.json() as any).error.code).toBe('upstream')
  })
})
