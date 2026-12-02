import { env, applyD1Migrations } from 'cloudflare:test'
import { beforeEach, describe, it, expect } from 'vitest'
import { handle } from '../src/worker'

beforeEach(async () => { await applyD1Migrations(env.DB, (env as any).TEST_MIGRATIONS) })

describe('POST /v1/email/extract', () => {
  it('is gone: 404 even with a valid token', async () => {
    const registered = await handle(new Request('https://x/v1/register', {
      method: 'POST', headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ provisioningKey: env.PAL_PROVISIONING_KEY, deviceId: 'd1' }),
    }), env as any)
    const { token } = await registered.json() as { token: string }

    const res = await handle(new Request('https://x/v1/email/extract', {
      method: 'POST', headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
      body: JSON.stringify({ candidates: [] }),
    }), env as any)

    expect(res.status).toBe(404)
  })
})
