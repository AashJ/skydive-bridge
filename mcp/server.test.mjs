import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { cp, mkdir, mkdtemp, readFile, realpath, rm, symlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { Client } from '@modelcontextprotocol/client'
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio'

test('Codex setup stays in the checkout and preserves existing settings', async t => {
  const root = await mkdtemp(join(await realpath(tmpdir()), 'skydive setup-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const project = join(root, 'My "Mac"')
  const home = join(root, 'user')
  await mkdir(home)
  await mkdir(join(project, 'mcp'), { recursive: true })
  const script = join(project, 'mcp/configure-codex.mjs')
  await cp(new URL('configure-codex.mjs', import.meta.url), script)
  const setup = () => execFileSync(process.execPath, [script], {
    cwd: home, env: { ...process.env, CODEX_HOME: home }, stdio: 'pipe',
  })
  const dir = join(project, '.codex')
  const file = join(dir, 'config.toml')
  setup()
  setup()
  const config = await readFile(file, 'utf8')
  assert.ok(config.includes(JSON.stringify(join(project, 'mcp/server.mjs'))))
  assert.ok(config.includes('default_tools_approval_mode = "prompt"'))
  await writeFile(file, '# existing')
  assert.throws(setup)
  assert.equal(await readFile(file, 'utf8'), '# existing')
  await rm(dir, { recursive: true })
  await symlink(home, dir)
  assert.throws(setup)
  await assert.rejects(readFile(join(home, 'config.toml')), { code: 'ENOENT' })
})

// Exercise the real stdio protocol in a separate tree with no desktop executable.
async function fixture(t) {
  const root = await mkdtemp(join(tmpdir(), 'skydive test-'))
  const client = new Client({ name: 'skydive-test', version: '1' })
  t.after(async () => {
    await client.close()
    await rm(root, { recursive: true, force: true })
  })
  const dir = fileURLToPath(new URL('.', import.meta.url))
  await mkdir(join(root, 'mcp'))
  await mkdir(join(root, 'bridge'))
  await cp(join(dir, 'server.mjs'), join(root, 'mcp/server.mjs'))
  await symlink(join(dir, 'node_modules'), join(root, 'mcp/node_modules'))
  const log = join(root, 'sent')
  await writeFile(log, '')
  await writeFile(join(root, 'bridge/ask'), '#!' + process.execPath + '\n' + String.raw`
    const { appendFileSync } = require('node:fs')
    const { createInterface } = require('node:readline')
    const log = require('node:path').join(__dirname, '../sent')
    if (process.argv[2] !== '--jsonl') process.exit(1)
    appendFileSync(log, process.argv[3] === '--title' ? 'title\n' : 'start\n')
    createInterface({input: process.stdin}).on('line', line => {
      appendFileSync(log, line + '\n')
      const {id, text} = JSON.parse(line)
      if (text === 'crash') process.exit(1)
      if (text === 'busy') { console.error('Already busy: bridge already in use'); process.exit(1) }
      if (text === 'malformed') return console.log('bad json')
      if (text === 'wait') return
      const event = {id, text, type: 'answer', delivery: 'submitted', contextTrimmed: false}
      if (text === 'question') event.type = 'question'
      if (text === 'mismatch') event.id = 'old'
      if (text === 'large') Object.assign(event, {type:'error', delivery:'not_sent', code:'too_long'})
      console.log(JSON.stringify(event))
    })
  `, { mode: 0o700 })
  await client.connect(new StdioClientTransport({
    command: process.execPath, args: [join(root, 'mcp/server.mjs')], cwd: tmpdir(),
  }))
  return {
    client,
    sent: async () => (await readFile(log, 'utf8')).split('\n').filter(Boolean),
    call: async (name, args, options) => {
      const r = await client.callTool({name: 'skydive_' + name, arguments: args}, options)
      assert.deepEqual(JSON.parse(r.content[0].text), r.structuredContent)
      assert.equal(!!r.isError, r.structuredContent.type === 'error')
      return r.structuredContent
    },
  }
}

test('lazy discovery, correlated questions, failed validation and final release', async t => {
  const { client, call, sent } = await fixture(t)
  assert.deepEqual((await client.listTools()).tools.map(tool => tool.name).sort(),
    ['skydive_ask', 'skydive_end', 'skydive_reply'])
  assert.equal((await call('reply', {questionId: randomUUID(), text: 'stale'})).code, 'wrong_turn')
  assert.deepEqual(await sent(), [])
  const {questionId} = await call('ask', {text: 'question'})
  assert.ok(questionId)
  assert.equal((await call('ask', {text:'new'})).code, 'wrong_turn')
  assert.equal((await call('reply', {questionId, text:'large'})).questionId, questionId)
  const next = await call('reply', {questionId, text:'question'})
  assert.notEqual(next.questionId, questionId)
  assert.equal((await call('reply', {questionId, text:'old'})).code, 'wrong_turn')
  const text = 'literal: "$(exit 1)" 🪂\n--setup'
  const answer = await call('reply', {questionId:next.questionId, text})
  assert.equal(answer.text, text)
  assert.equal(answer.questionId, undefined)
  assert.equal((await call('reply', {questionId:next.questionId, text:'again'})).code, 'wrong_turn')
  const logs = await sent()
  assert.equal(logs.length, 5)
  assert.equal(JSON.parse(logs.at(-1)).replyTo, next.questionId)
  const again = await call('ask', {text:'question'})
  assert.equal((await sent()).filter(s => s === 'start').length, 2)
  assert.equal((await call('end', {questionId})).code, 'wrong_turn')
  assert.equal((await call('end', {questionId:again.questionId})).type, 'ended')
})

test('MCP uses the same headless bridge with or without the legacy title flag', async t => {
  const { call, sent } = await fixture(t)
  const q = await call('ask', {text:'question', title:true})
  const a = await call('reply', {questionId:q.questionId, text:'Blue'})
  assert.equal(a.type,'answer')
  assert.equal((await call('ask', {text:'Again'})).type,'answer')
  assert.deepEqual((await sent()).filter(s => !s.startsWith('{')), ['start','start'])
})

test('no replay after ambiguous delivery or a malformed response', async t => {
  const { call, sent } = await fixture(t)
  for (const text of ['crash', 'mismatch', 'malformed']) {
    const r = await call('ask', {text})
    assert.equal(r.delivery, 'unknown')
    assert.equal(r.code, 'unconfirmed')
  }
  assert.equal((await call('ask', {text:'busy'})).delivery, 'not_sent')
  assert.equal((await sent()).length, 8)
})

test('reject concurrent sends and release on cancellation', async t => {
  const { call, sent } = await fixture(t)
  const cancel = new AbortController()
  const hanging = call('ask', {text:'wait'}, {signal:cancel.signal})
  for (let i = 0; i < 100 && (await sent()).length < 2; i++) {
    await new Promise(resolve => setTimeout(resolve, 20))
  }
  assert.equal((await call('ask', {text:'no'})).code, 'busy')
  cancel.abort()
  await assert.rejects(hanging)
  assert.equal((await sent()).length, 2)
})
