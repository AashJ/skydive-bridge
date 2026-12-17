import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { cp, mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { test } from 'node:test'
import { promisify } from 'node:util'

async function fixture(t) {
  const home = await mkdtemp('/tmp/sky-')
  await mkdir(join(home, 'bridge'))
  await mkdir(join(home, 'cli'))
  const cli = join(home, 'cli/skybridge.mjs')
  await cp(new URL('skybridge.mjs', import.meta.url), cli)
  const calls = join(home, 'calls')
  await writeFile(join(home, 'bridge/ask'), '#!' + process.execPath + '\n' + String.raw`
    require('node:fs').appendFileSync(process.env.HOME + '/modes', JSON.stringify(process.argv.slice(2)) + '\n')
    if (process.argv[2] === '--check') { console.log('Checked'); process.exit(0) }
    if (process.argv[2] !== '--jsonl') process.exit(2)
    let pending
    require('node:readline').createInterface({ input:process.stdin }).on('line', line => {
      require('node:fs').appendFileSync(process.env.HOME + '/calls', line + '\n')
      const {id, text, replyTo} = JSON.parse(line)
      if (text === 'unconfirmed') {
        return console.log(JSON.stringify({id, type:'error', code:'title_unconfirmed', text, delivery:'submitted'}))
      }
      if (replyTo !== pending || text === 'crash') process.exit(1)
      if (text === 'malformed') return console.log('invalid reply')
      if (text === 'busy') { console.error('Skydive Relay is already in use.'); process.exit(1) }
      const question = text.endsWith('?')
      if (text === 'long') return console.log(JSON.stringify({id, type:'error', code:'too_long', text, delivery:'not_sent'}))
      pending = question ? id : undefined
      setTimeout(() => console.log(JSON.stringify({
        id, text, type:question ? 'question':'answer', delivery:'submitted',contextTrimmed:false
      })), text === 'slow' ? 1100 : 0)
    })
  `, {mode:0o700})
  const run = async (...args) => {
    const {stdout, code = 0} = await promisify(execFile)(process.execPath, [cli, ...args], {
      env: {...process.env, HOME:home}, cwd:'/', timeout:5000,
    }).catch(error => error)
    const result = JSON.parse(stdout)
    assert.equal(code, result.type === 'error' ? 1 : 0)
    return result
  }
  t.after(async () => {
    for (const session of (await run('status')).sessions) await run('end', session.conversationId)
    await rm(home, {recursive:true,force:true})
  })
  const lines = async file => (await readFile(file,'utf8')).trim().split('\n').map(JSON.parse)
  return {run, sent: () => lines(calls), modes: () => lines(join(home,'modes'))}
}

test('default replies keep the session across CLI calls and never fall back after dispatch', async t => {
  const {run, modes, sent} = await fixture(t)
  assert.equal((await run('check')).type, 'check')
  const {conversationId:id} = await run('ask','--async','Which?')
  const question = await run('wait',id)
  assert.equal(question.type,'question')
  assert.equal((await run('reply',id,'--title','invalid')).delivery,'not_sent')
  const answer = await run('reply',id,'--question',question.questionId,'Red')
  assert.equal(answer.type,'answer')
  assert.equal((await sent())[1].replyTo, question.questionId)
  const failure = await run('ask','unconfirmed')
  assert.equal(failure.code, 'title_unconfirmed')
  assert.equal(failure.delivery, 'submitted')
  assert.deepEqual(await run('wait',failure.conversationId),failure)
  assert.equal((await run('ask','--window','unsupported')).delivery, 'not_sent')
  assert.equal((await run('ask','--title','compatibility')).type,'answer')
  assert.deepEqual(await modes(), [['--check'],['--jsonl'],['--jsonl'],['--jsonl']])
  assert.equal((await sent()).length,4)
})

test('follow-ups survive CLI exits and stale replies never reach the bridge', async t => {
  const {run,sent} = await fixture(t)
  const first = await run('ask', 'Which?')
  assert.equal(first.type, 'question')
  const id = first.conversationId
  assert.deepEqual(await run('status', id), first)
  assert.equal((await run('reply',id,'long')).code, 'too_long')
  const next = await run('reply',id,'--question',first.questionId,'Next?')
  assert.equal(next.type,'question')
  assert.notEqual(first.questionId, next.questionId)
  assert.equal((await run('reply',id,'--question',first.questionId,'stale')).code,'wrong_turn')
  const final = await run('reply',id,'--question',next.questionId,'🌍\nanswer')
  assert.equal(final.type,'answer')
  assert.equal(final.text,'🌍\nanswer')
  assert.equal((await run('reply',id,'again')).code,'wrong_turn')
  assert.deepEqual((await sent()).map(x=>x.replyTo), [undefined,first.questionId,first.questionId,next.questionId])
  assert.equal((await run('end',id)).type,'ended')
  assert.equal((await run('status',id)).code,'missing')
})

test('background requests can be checked and waited on without re-dispatch', async t => {
  const {run,sent} = await fixture(t)
  const {conversationId:id,type} = await run('ask','--async','slow')
  assert.equal(type,'running')
  assert.equal((await run('status')).sessions[0].type,'running')
  assert.equal((await run('reply',id,'more')).code,'busy')
  assert.equal((await run('end',id)).code,'busy')
  const final = await run('wait',id)
  assert.equal(final.text,'slow')
  assert.deepEqual(await run('wait',id), final)
  assert.equal((await sent()).length, 1)
})

test('failures, payload validation and end', async t => {
  const {run,sent} = await fixture(t)
  assert.equal((await run('ask','--async')).delivery,'not_sent')
  assert.equal((await run('ask','   ')).delivery,'not_sent')
  assert.equal((await run('ask','🌍'.repeat(1025))).delivery,'not_sent')
  assert.equal((await run('end','../bad')).type,'error')
  assert.equal((await run('ask','crash')).delivery,'unknown')
  assert.equal((await run('ask','malformed')).delivery,'unknown')
  assert.equal((await run('ask','busy')).code,'busy')
  const {conversationId:id} = await run('ask','Which?')
  assert.equal((await run('end',id)).type,'ended')
  assert.equal((await run('reply',id,'late')).code,'missing')
  assert.equal((await sent()).length,4)
})
